from pathlib import Path
import runpy

m = runpy.run_path(str(Path(__file__).resolve().parents[1]/'lib/unit-routes.py'))
assert not any(m['eligible'](s) for s in ['../incus.service', 'incus.service\n[Unit]', 'systemd-logind.service', 'walker-vpn-maintain.service', '/bad.service', 'a@.service'])
assert m['eligible']('sample.service')
unit = 'sample.service'
p = {unit:dict(mode='vpn',region='eu',bridges=['testbr'])}
for region, idx, permitted in [('us',3,False),('eu',3,True),('eu',None,False),('',None,False)]:
    rules = m['rules'](p, {}, region, idx, 2)
    assert ('oif 3 accept' in rules) == permitted
    assert 'iifname "testbr" counter drop' in rules
    assert 'meta mark set 51872 ct mark' not in rules
p[unit]['mode']='direct'
assert 'iifname "testbr" counter drop' not in m['rules'](p, {}, '', None, 2)
print('Unit validation, host location, disconnect and bridge restrictions passed.')
