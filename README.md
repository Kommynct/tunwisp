# Tunwisp

Tunwisp is the shared PIA WireGuard service, CLI, and frontend client library for NixOS. It manages the host tunnel, kill switch, app network namespaces, and incident reports. It works with IWD and either openresolv or systemd-resolved.

## Install

Import `inputs.tunwisp.nixosModules.default` with the flake input `github:Kommynct/tunwisp`, or import `default.nix` from a checkout. The module authorizes the sole normal account in `wheel`. When there are several, set `services.tunwisp.user` to the intended desktop account.

Install [Tunwisp for Walker](https://github.com/Kommynct/tunwisp-for-walker) for the Walker menu and Waybar widget, or [Tunwisp for KDE](https://github.com/Kommynct/tunwisp-for-kde) for the Plasma applet. Both frontends can use the same service and share its settings.

Existing installations can replace the old Walker VPN module with Tunwisp. Tunwisp recognizes `services.walker-vpn.user` and the older `walker-vpn` command. It retains the existing socket, systemd unit names, credential store and routing records. Existing menu commands need the Walker frontend installed.

## VPN and kill switch

**Connect to VPN…** or **Change VPN location…** searches the PIA locations. **Optimal** ranks reachable locations by TLS connection time. A connection attempt arms the system kill switch by default and leaves it armed if the connection fails. An explicit **Turn off kill switch** keeps automatic arming off for the rest of the boot. You can turn it back on from the menu.

**Disconnect and restore regular internet** stops recovery, tears down the host tunnel and opens the kill switch. A dropped tunnel keeps the armed policy in place and triggers recovery through the timer. If a location stays unavailable, select a different one. The saved login remains available across reboots. The host VPN starts off by default. Set the next-boot policy with `tunwisp api 1 startup-set off|on|remember` (choose one value). Remember resumes the last successful location unless you disconnected. On connects with the saved login and uses Optimal when no connected state was saved. An automatically started connection uses the normal kill switch and retries if the provider is unavailable.

To reopen networking immediately, use **Turn off kill switch** or run this in Fish:

```fish
tunwisp kill-off
```

The administrator recovery command is `run0 systemctl start walker-vpn-emergency-open.service`. Rebooting also clears this version's tunnel and kill switch. Before removing or deactivating the module during the current boot, disconnect and close routed apps.

## App routing

- **VPN-only apps** use a WireGuard tunnel. **Follow the system VPN location** uses the host tunnel when it is up. If it is down at launch, Tunwisp starts a dedicated **Optimal** PIA tunnel for the app and leaves the host disconnected. Choose **Optimal** or a named location to always start a dedicated tunnel. An app keeps the tunnel selected for its running session. If that tunnel drops, its network access stops. Quit and reopen an app that was using the host tunnel to give it a dedicated connection while the host is down.
- **Excluded apps** run in a namespace restricted to the physical IPv4 uplink and its DNS. They retain this route when the host VPN or kill switch is active. Restart an excluded app after changing uplinks.
- **System services** have separate settings in Routing → System services. Running services in system.slice and saved policies appear here. Core networking, session infrastructure and Tunwisp units are filtered out. Default follows host routing. Excluded uses the physical network. VPN only blocks external traffic while the host tunnel is absent or its location does not match. A location pin does not start another tunnel.
- Rules match sockets by systemd cgroup, including child processes. Sockets passed in by other units, proxies, other network namespaces and shared resolver processes have their own policies. Managed bridges are discovered from Nix-packaged dnsmasq bindings. The route applies to all their guests. Known VPN-only bridge names are retained through restarts. New bridges can take one maintenance cycle to be detected. IPv4 DNS addressed to an excluded bridge uses physical DNS when protected and can bypass bridge-local names.
- A one-time migration imports previous direct command policies that have a matching live service with managed bridges. Later command edits do not change services. Unit policies live in /var/lib/walker-vpn/service-routes.json. Tunwisp owns only the 65-tunwisp-routing.conf drop-in per selected unit. Returning to Default removes it.
- If an app is still running when you change its route or location, save your work and choose **Close and reopen app**. Tunwisp applies the change after the process exits and reopens the selected launcher. **Cancel** keeps the current setting. At the route menu, **Follow system VPN** restores the original launcher.
- Desktop actions and native shortcuts that resolve to the same executable share the saved route. Flatpak shortcuts that launch the same exported app share its route and keep their own commands. Opening another shortcut, file or URI for a running routed app uses its existing protected namespace. Its firewall and uplink stay in place if the original launcher exits while the app is still running. Tunwisp refreshes Elephant after changing a launcher.
- Managed apps receive the desktop session's theme settings. Native apps use a filtered D-Bus connection for tray icons, notifications and theme settings. Flatpaks retain their filtered desktop bus. Native apps launched by an explicit path to the underlying executable still follow the host policy.
- Routed native apps use the normal desktop session and system buses. Drag and drop, desktop portals, and service activation use the same desktop services as other native apps. The app and its ordinary child processes keep their assigned IP route. Host services that handle delegated requests use their own network routes. NixOS administrators can restrict a specific native app's system bus with `services.tunwisp.nativeSystemBusTalk`.
- App policies survive updates that keep the same application ID or command name. Flatpak launches read the installed version’s executable at launch. The Flatpak network override also stays in place across updates.

The same commands work in Fish without aliases or shell functions:

```fish
tunwisp run vpn -- curl -4 https://ifconfig.co/ip
tunwisp run direct -- curl -4 https://ifconfig.co/ip
```

Use `tunwisp restore --all` before uninstalling to restore your desktop launchers and the managed Flatpak network permissions.

The NixOS login environment, Fish, and UWSM add Tunwisp's managed commands to their command search paths. After you save a policy, normal desktop launches, named native commands, and plain `flatpak run APP_ID` launches follow it. Existing Hyprland autostart commands use the same paths. For a package without a desktop entry, choose **Installed system commands** from the routing menu. Command routing applies to the executable name recorded by Walker.

## Diagnose failures

```fish
tunwisp logs
tunwisp logs latest
tunwisp logs INCIDENT_ID
tunwisp status
```

`tunwisp logs` prints one compact JSON report, newest incident first. Each incident groups its client (`cli`) and service (`svc`) steps by ID, includes exit statuses other than 1, and reports relevant policy, host state, generation, supervisor outcome and error details when available. Pass `latest` to get one incident or paste the ID shown in a notification. `tunwisp logs --raw` and the versioned `logs` API provide individual events. `backendAvailable` indicates whether the service supplied its events. Service events persist across reboots. Each side retains two approximately 128 KiB log files and returns its latest 100 events.

The logs omit credentials, tokens, WireGuard keys, request bodies, app arguments, environment values and raw app output. Service events may include the systemd invocation ID. Administrators can use it to find lower-level command output with `journalctl _SYSTEMD_INVOCATION_ID=ID`.

The generic network-policy launch notification and the notification for a missing exit result include an incident ID. Search the system journal for `Tunwisp app launch job ID` to locate the original launch request, including when systemd stopped it before it wrote an exit result.

During a NixOS switch, existing routed apps keep their supervisors and network namespaces. New requests use the current backend. Close a routed app to retire its old supervisor after a Tunwisp security update. Keep `networking.nftables.flushRuleset` disabled when using the NixOS nftables service so its reload preserves the VPN firewall tables.

## Frontend API

Call `tunwisp api 1 <command>` as the configured desktop user. The client handles the socket protocol and the unprivileged desktop launcher policies. Both frontends use the same saved settings. The CLI prints one JSON object to stdout and returns zero on success. On failure it returns nonzero and includes a stable error code, a message and an incident ID when available.

| Command | Successful `data` |
| --- | --- |
| `version` | API version number |
| `status` | `connection` (`disconnected`, `connecting`, `connected`, `reconnecting`), `kill` (`on`, `off`, `degraded`), `region`, and Boolean `login` |
| `locations`, `refresh` | Array of locations with `id`, `name` and `country` |
| `connect REGION`, `disconnect` | Status. Use `optimal` to select the fastest reachable location. |
| `kill-on`, `kill-off`, `kill-preview` | Status |
| `login`, `forget` | Status. For login, pipe one newline-terminated JSON object containing `username` and `password` to stdin. |
| `app-list` | Array of desktop launchers with `id`, `name`, `icon`, `mode` and `region` |
| `service-list` | Running eligible and configured system services, current policy, location, bridge names and waiting state. |
| `service-set UNIT MODE [REGION]` | Set a full unit name to `default`, `direct`, or `vpn`. Use `host` for any connected host location or specify a PIA location ID for VPN only. |
| `app-set ID MODE [REGION]` | The requested app ID, mode (`default`, `vpn` or `direct`) and region. VPN routes default to `host`. Close a running app before changing its route through the CLI. |
| `logs` | `backendAvailable` and `events` |

Successful responses have the shape `{"ok":true,"data":…}`. Errors have the shape `{"ok":false,"error":{"code":…,"message":…,"id":…}}`. Pass credential values through stdin so they stay out of the process argument list.

## Security scope

The desktop account owns the control socket, launcher overrides, and saved routing choices. These policies protect ordinary launches against accidental use of the wrong network. Software with the same account's access to the control socket or configuration can change those choices. Network namespaces govern direct socket traffic. A host service contacted through local IPC can make its own connections under its own policy.

The [security model](SECURITY.md) describes the routing guarantees and trust boundaries.

## Bash frontend integration

Source `lib/frontend.sh` from the directory returned by `tunwisp frontend-library` to use the shared client and desktop policy helpers. `client_api 1 …` returns the JSON envelope and `frontend_request …` returns the data or prints an error with its incident ID. An interactive Bash frontend can supply a `choose` function to confirm a close-and-reopen when changing app policy. Other languages can call `tunwisp api 1` directly.

### Native applications that launch other managed apps

Use the NixOS option `services.tunwisp.managedNativeChildren` when a routed native
app needs to launch another native app under the child's saved policy. The
parent and child each need a saved Tunwisp policy. The parent key is its desktop
ID without `.desktop`, and each entry gives a command name, the child's desktop
ID, and the exact Nix store executable. For example:

```nix
services.tunwisp.managedNativeChildren.syncplay.mpv = {
  desktopId = "mpv.desktop";
  executable = lib.getExe pkgs.mpv;
};
```

Restart the parent after adding or changing a mapping. It gets a command
shim on its PATH and a private bind mount over the configured executable.
Absolute paths and profile symlinks that resolve to that same store file work
within the parent's mount namespace. The child launches through Tunwisp's
ordinary policy and namespace checks. The relay preserves standard files,
pipes and Unix sockets, the working directory, and the exit status. The usual session
environment allowlist applies. When the caller disappears, the relay stops the
child's process group. A separately launched instance keeps its own lifetime.

Copies, other versions or wrappers that reach an unmapped store file, launches
through an already-open executable descriptor outside the parent's mount
namespace, and commands started by host services do not go through this shim.
Flatpak and arbitrary inherited file descriptors are outside this mechanism.
An app with its own startup deadline can still time out if network setup is slow.
