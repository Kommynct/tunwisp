# Walker VPN

A PIA WireGuard service for NixOS with a versioned CLI for desktop frontends. Systemd manages the host tunnel, kill switch, recovery and app network namespaces. The bundled Walker menu and Waybar status widget are optional. The KDE WireGuard Applet can use the same backend. The service works with IWD and either openresolv or systemd-resolved.

## Install

1. Place this directory at `/etc/nixos/walker-vpn` or next to your tracked `sys.nix`. Add `./walker-vpn` to the imports in `sys.nix`. The module authorizes the sole normal user in `wheel`. If there are several, set `services.walker-vpn.user` to the intended desktop account.
2. Add `"custom/vpn"` to the desired Waybar module list and merge [module.json](waybar/module.json) into the top-level Waybar config. The [CSS snippet](waybar/style.css) is optional. If your Waybar configuration is generated, add the module to the source template.
3. Rebuild NixOS and reload Waybar. Walker must already be available in your graphical session. Flatpak support uses the desktop's existing Flatpak installation.
4. Click the VPN button and choose **Set up VPN → Private Internet Access (PIA)**. Enter your PIA VPN username and password in Walker. Choose a location or **Optimal**.

For a Plasma-only setup, set `services.walker-vpn.walkerFrontend.enable = false` and install the Walker VPN API version of the [KDE WireGuard Applet](https://github.com/minkytown/KDE-Wireguard-applet). Both frontends can also run in the same account and share any existing login and routing settings.

Systemd encrypts the login with the machine's credential key and saves it under `/var/lib/walker-vpn`, owned by root. The encryption key and generated WireGuard profiles stay on the machine. Use **Change VPN login…** or **Forget VPN login…** under **VPN settings…** to manage the saved login. PIA is the only provider listed. Its login, catalog and WireGuard registration are implemented in `lib/pia.sh` for future provider work.

## VPN and kill switch

**Connect to VPN…** or **Change VPN location…** searches the PIA locations. **Optimal** ranks reachable locations by TLS connection time. A connection attempt arms the system kill switch by default and leaves it armed if the connection fails. An explicit **Turn off kill switch** keeps automatic arming off for the rest of the boot. You can turn it back on from the menu.

**Disconnect and restore regular internet** stops recovery, tears down the host tunnel and opens the kill switch. A dropped tunnel keeps the armed policy in place and triggers recovery through the timer. If a location stays unavailable, select a different one. The kill switch and the active tunnel reset on reboot. The saved login remains available.

To reopen networking immediately, use **Turn off kill switch** or run this in Fish:

```fish
walker-vpn kill-off
```

The administrator recovery command is `run0 systemctl start walker-vpn-emergency-open.service`. Rebooting also clears this version's tunnel and kill switch. Before removing or deactivating the module during the current boot, disconnect and close routed apps.

## App routing

- **VPN-only apps** use either the system VPN location or their own PIA WireGuard tunnel. In **App routing…**, select an app, choose **VPN only**, and pick **Follow the system VPN location**, **Optimal**, or a named location. Launching an app that follows the system VPN can reconnect the host tunnel using the saved login and last successful location. If you disconnected manually during this boot, connect the host VPN from the menu first. While the host tunnel is down these apps lose connectivity. A named location or **Optimal** keeps the app on its own tunnel, even with the system kill switch on. If its dedicated tunnel drops, the app loses network access. Existing VPN-only apps follow the system location until you choose a different one.
- **Excluded apps** run in a namespace restricted to the physical IPv4 uplink and its DNS. They retain this route when the host VPN or kill switch is active. Restart an excluded app after changing uplinks.
- If an app is still running when you change its route or location, save your work and choose **Close and reopen app**. Walker VPN applies the change after the process exits and reopens the selected launcher. **Cancel** keeps the current setting. At the route menu, **Follow system VPN** restores the original launcher.
- Desktop actions and native shortcuts that resolve to the same executable share the saved route. Flatpak shortcuts that launch the same exported app share its route and keep their own commands. Opening another shortcut, file or URI for a running routed app uses its existing protected namespace. Its firewall and uplink stay in place if the original launcher exits while the app is still running. Walker VPN refreshes Elephant after changing a launcher.
- Managed apps receive the desktop session's theme settings. Native apps use a filtered D-Bus connection for tray icons, notifications and theme settings. Flatpaks retain their filtered desktop bus. Native apps launched by an explicit path to the underlying executable still follow the host policy.
- App policies survive updates that keep the same application ID or command name. Flatpak launches read the installed version’s executable at launch. The Flatpak network override also stays in place across updates.

The same commands work in Fish without aliases or shell functions:

```fish
walker-vpn run vpn -- curl -4 https://ifconfig.co/ip
walker-vpn run direct -- curl -4 https://ifconfig.co/ip
```

Use `walker-vpn restore --all` before uninstalling to restore your desktop launchers and the managed Flatpak network permissions.

The NixOS login environment, Fish, and UWSM add Walker VPN's managed commands to their command search paths. After you save a policy, normal desktop launches, named native commands, and plain `flatpak run APP_ID` launches follow it. Existing Hyprland autostart commands use the same paths. For a package without a desktop entry, choose **Installed system commands** from the routing menu. Command routing applies to the executable name recorded by Walker.

## Diagnose failures

```fish
walker-vpn logs
walker-vpn logs latest
walker-vpn logs INCIDENT_ID
walker-vpn status
```

`walker-vpn logs` prints one compact JSON report, newest incident first. Each incident groups its client (`cli`) and service (`svc`) steps by ID, includes exit statuses other than 1, and reports relevant policy, host state, generation, supervisor outcome and error details when available. Pass `latest` to get one incident or paste the ID shown in a notification. `walker-vpn logs --raw` and the versioned `logs` API provide individual events. `backendAvailable` indicates whether the service supplied its events. Service events persist across reboots. Each side retains two approximately 128 KiB log files and returns its latest 100 events.

The logs omit credentials, tokens, WireGuard keys, request bodies, app arguments, environment values and raw app output. Service events may include the systemd invocation ID. Administrators can use it to find lower-level command output with `journalctl _SYSTEMD_INVOCATION_ID=ID`.

The generic network-policy launch notification and the notification for a missing exit result include an incident ID. Search the system journal for `Walker VPN app launch job ID` to locate the original launch request, including when systemd stopped it before it wrote an exit result.

During a NixOS switch, existing routed apps keep their supervisors and network namespaces. New requests use the current backend. Close a routed app to retire its old supervisor after a Walker VPN security update. Keep `networking.nftables.flushRuleset` disabled when using the NixOS nftables service so its reload preserves the VPN firewall tables.

## Frontend API

Walker and the CLI share the [Walker VPN client library](https://github.com/Kommynct/walker-vpn-client). This module vendors the library as a Git subtree under `lib/walker-vpn-client` so a checkout contains everything needed by the module. Maintainers can update the subtree to a reviewed library commit with `git subtree pull --prefix=lib/walker-vpn-client https://github.com/Kommynct/walker-vpn-client.git COMMIT --squash`.

Call `walker-vpn api 1 <command>` as the configured desktop user. The client handles the socket protocol and the unprivileged desktop launcher policies. Both frontends use the same saved settings. The CLI prints one JSON object to stdout and returns zero on success. On failure it returns nonzero and includes a stable error code, a message and an incident ID when available.

| Command | Successful `data` |
| --- | --- |
| `version` | API version number |
| `status` | `connection` (`disconnected`, `connecting`, `connected`, `reconnecting`), `kill` (`on`, `off`, `degraded`), `region`, and Boolean `login` |
| `locations`, `refresh` | Array of locations with `id`, `name` and `country` |
| `connect REGION`, `disconnect` | Status. Use `optimal` to select the fastest reachable location. |
| `kill-on`, `kill-off`, `kill-preview` | Status |
| `login`, `forget` | Status. For login, pipe one newline-terminated JSON object containing `username` and `password` to stdin. |
| `app-list` | Array of desktop launchers with `id`, `name`, `icon`, `mode` and `region` |
| `app-set ID MODE [REGION]` | The requested app ID, mode (`default`, `vpn` or `direct`) and region. VPN routes default to `host`. Close a running app before changing its route through the CLI. |
| `logs` | `backendAvailable` and `events` |

Successful responses have the shape `{"ok":true,"data":…}`. Errors have the shape `{"ok":false,"error":{"code":…,"message":…,"id":…}}`. Pass credential values through stdin so they stay out of the process argument list.

## Security scope

The desktop account owns the control socket, launcher overrides, and saved routing choices. These policies protect ordinary launches against accidental use of the wrong network. Software with the same account's access to the control socket or configuration can change those choices. Network namespaces govern direct socket traffic. A host service contacted through local IPC can make its own connections under its own policy.

The [security model](SECURITY.md) describes the routing guarantees and trust boundaries.
