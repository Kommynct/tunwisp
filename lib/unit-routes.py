"""System service routing. Only root-owned policy data reaches systemd and nft."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess as sp
import sys
import tempfile

STATE = Path('/var/lib/walker-vpn')
RUN = Path('/run/walker-vpn')
POLICY = STATE / 'service-routes.json'
CONTROL = Path('/etc/systemd/system.control')
GROUP = Path('/sys/fs/cgroup/system.slice')
NET = Path('/sys/class/net')
TABLE = 'tunwisp_units'
TAG = '0x575653'
UNIT = re.compile(r'[A-Za-z0-9_][A-Za-z0-9_.-]{0,150}\.service')
DEVICE = re.compile(r'[A-Za-z0-9_][A-Za-z0-9_.-]{0,14}')
REGION = re.compile(r'[A-Za-z0-9_-]{1,64}')


def cmd(*args, data=None):
    return sp.run(args, input=data, text=True, stdout=sp.PIPE, check=True,
                  timeout=25).stdout.strip()


def write(path, data, mode=0o600):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False, mode='w') as f:
        f.write(data)
        os.fchmod(f.fileno(), mode)
    os.replace(f.name, path)


def eligible(unit):
    return (isinstance(unit, str) and UNIT.fullmatch(unit)
            and not unit.startswith(('walker-vpn', 'tunwisp-', 'systemd-', 'dbus-', 'nix-daemon'))
            and unit not in {'dbus.service', 'nftables.service', 'firewall.service',
                             'polkit.service', 'networking.service', 'dhcpcd.service', 'iwd.service',
                             'NetworkManager.service', 'wpa_supplicant.service'})


def running():
    lines = cmd('systemctl', 'list-units', '--type=service', '--state=running',
                '--plain', '--no-legend', '--no-pager').splitlines()
    return {u for line in lines if line and eligible(u := line.split()[0]) and (GROUP/u).is_dir()}


def bridges(unit):
    found = set()
    group = GROUP/unit
    try:
        pids = (group/'cgroup.procs').read_text().split()
    except FileNotFoundError:
        return found
    for pid in pids:
        proc = Path('/proc')/pid
        try:
            if not re.fullmatch('/nix/store/[^/]+/bin/dnsmasq', os.readlink(proc/'exe')):
                continue
            for arg in (proc/'cmdline').read_bytes().split(b'\0'):
                if not arg.startswith(b'--interface='):
                    continue
                dev = os.fsdecode(arg[12:])
                if (DEVICE.fullmatch(dev) and (NET/dev/'bridge').is_dir()
                        and (proc/'cgroup').read_text().strip() == '0::/system.slice/' + unit):
                    found.add(dev)
        except (OSError, ValueError):
            continue
    return found


def setname(unit):
    return 'u_' + hashlib.sha256(unit.encode()).hexdigest()[:20]


def dropin(unit):
    return CONTROL/(unit + '.d')/'65-tunwisp-routing.conf'


def install(unit):
    text = ('[Unit]\nRequires=walker-vpn-routes.service\nAfter=walker-vpn-routes.service\n'
            '[Service]\nNFTSet=cgroup:inet:' + TABLE + ':' + setname(unit) + '\n')
    path = dropin(unit)
    if not path.exists() or path.read_text() != text:
        write(path, text, 0o644)
        return True
    return False


def selected():
    try:
        return (RUN/'region').read_text().strip(), int((NET/'walkvpn0/ifindex').read_text())
    except FileNotFoundError:
        return '', None


def rules(policies, active, location, tunnel, uplink):
    lines = [f'destroy table inet {TABLE}', f'table inet {TABLE} {{']
    route, output, forward, nat = [], [], [], []
    for unit, p in sorted(policies.items()):
        key = setname(unit)
        group = f'"system.slice/{unit}"'
        seed = f'elements = {{ {group} }};' if unit in active else ''
        lines.append(f' set {key} {{ type cgroupsv2; {seed} }}')
        match = f'socket cgroupv2 level 2 @{key}'
        if p['mode'] == 'direct':
            route.append(f'{match} meta mark set 51872 ct mark set {TAG}')
            if uplink and not nat:
                nat.append(f'ct mark {TAG} meta mark 51872 oif {uplink} masquerade')
            continue
        allowed = tunnel and location and p['region'] in ('host', location)
        for dev in p['bridges']:
            # Keep address assignment and replies on the managed local bridge.
            output.extend([f'{match} oifname "{dev}" udp sport 67 udp dport 68 accept',
                           f'{match} oifname "{dev}" udp sport 547 udp dport 546 accept',
                           f'{match} oifname "{dev}" ct state established,related accept'])
        if allowed:
            output.append(f'{match} oif {tunnel} accept')
        output.append(f'{match} counter drop')
        for dev in p['bridges']:
            if allowed:
                forward.append(f'iifname "{dev}" oif {tunnel} accept')
                forward.append(f'oifname "{dev}" iif {tunnel} ct state established,related accept')
            forward.extend([f'iifname "{dev}" counter drop', f'oifname "{dev}" counter drop'])
    for name, kind, hook, priority, items in [
        ('route_units', 'route', 'output', -149, ['oifname "lo" return'] + route),
        ('check_units', 'filter', 'output', -12, ['oifname "lo" return'] + output),
        ('check_guests', 'filter', 'forward', -12, forward),
        ('unit_nat', 'nat', 'postrouting', 99, nat),
        ('return_units', 'filter', 'prerouting', -152,
         [f'ct mark {TAG} ct direction reply meta mark set 51872'])]:
        lines.append(f' chain {name} {{ type {kind} hook {hook} priority {priority}; policy accept;')
        lines.extend('  ' + item for item in items)
        lines.append(' }')
    return '\n'.join(lines + ['}', ''])


def sync(policies, link, force=False):
    active = {}
    dirty = False
    for unit, p in policies.items():
        if not eligible(unit) or p['mode'] not in ('direct', 'vpn'):
            raise ValueError('Invalid service policy')
        try:
            active[unit] = (GROUP/unit).stat().st_ino
        except FileNotFoundError:
            pass
        current = bridges(unit)
        known = {d for d in p['bridges'] if DEVICE.fullmatch(d)}
        # Retain previously observed names for VPN restrictions before bridge creation.
        keep = sorted(current | known if p['mode'] == 'vpn' else current)
        if keep != p['bridges']:
            p['bridges'] = keep
            dirty = True
    uplink = int((NET/link/'ifindex').read_text()) if DEVICE.fullmatch(link) and (NET/link).exists() else None
    text = rules(policies, active, *selected(), uplink)
    stamp = RUN/'service-routes.stamp'
    digest = hashlib.sha256((text + repr(active)).encode()).hexdigest()
    if (force or not stamp.exists() or stamp.read_text() != digest or
            sp.run(['nft','list','table','inet',TABLE],stdout=sp.DEVNULL,stderr=sp.DEVNULL).returncode):
        cmd('nft', '-f', '-', data=text)
        write(stamp, digest)
    if dirty:
        write(POLICY, json.dumps(policies, sort_keys=True))
    for p in policies.values():
        if p['mode'] == 'direct':
            for dev in p['bridges']:
                print(dev)


def main(action, link=''):
    policies = json.loads(POLICY.read_text()) if POLICY.exists() else {}
    if action == 'list':
        live = running()
        region, tunnel = selected()
        items = []
        for unit in sorted(live | policies.keys(), key=lambda u: (u not in policies, u)):
            p = policies.get(unit, dict(mode='default', region='host'))
            blocked = p['mode'] == 'vpn' and not (tunnel and region and p['region'] in ('host', region))
            items.append(dict(unit=unit, mode=p['mode'], region=p['region'], active=unit in live,
                              bridges=sorted(bridges(unit)), waiting=blocked))
        print(json.dumps(items))
        return
    if action == 'migrate':
        if POLICY.exists():
            return
        for name in sys.stdin.read().splitlines():
            unit = name + '.service'
            if eligible(unit) and bridges(unit):
                policies[unit] = dict(mode='direct', region='host', bridges=sorted(bridges(unit)))
        write(POLICY, json.dumps(policies))
        return
    if action == 'set':
        req = json.load(sys.stdin)
        unit, mode, region = req['unit'], req['mode'], req.get('region', 'host')
        if not eligible(unit) or (unit not in policies and unit not in running()):
            raise ValueError('Choose a running system service')
        if mode not in ('direct','vpn','default') or not REGION.fullmatch(region):
            raise ValueError('Invalid service route')
        if region != 'host' and (mode != 'vpn' or region not in
                {r['id'] for r in json.loads((STATE/'catalog.json').read_text())}):
            raise ValueError('Invalid VPN location')
        if mode == 'default' and unit not in policies:
            return
        if mode == 'default':
            policies.pop(unit, None)
        else:
            known = set(policies.get(unit, {}).get('bridges', [])) if mode == 'vpn' else set()
            policies[unit] = dict(mode=mode, region=region, bridges=sorted(known | bridges(unit)))
        old = json.loads(POLICY.read_text()) if POLICY.exists() else {}
        try:
            sync(policies, link, True)
            if mode == 'default':
                dropin(unit).unlink(missing_ok=True)
            else:
                install(unit)
            cmd('systemctl', 'daemon-reload')
            sync(policies, link, True)
            write(POLICY, json.dumps(policies, sort_keys=True))
        except Exception:
            if unit in old:
                install(unit)
            else:
                dropin(unit).unlink(missing_ok=True)
            write(POLICY, json.dumps(old, sort_keys=True))
            sync(old, link, True)
            cmd('systemctl', 'daemon-reload')
            raise
        return
    if action == 'boot':
        changed = [install(u) for u in policies if eligible(u)]
        sync(policies, link, True)
        if any(changed):
            cmd('systemctl', 'daemon-reload')
        return
    if action == 'sync':
        sync(policies, link)


if __name__ == '__main__':
    main(*sys.argv[1:])
