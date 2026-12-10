# Security model

Tunwisp protects direct IP traffic from apps started through a managed launcher. Its privileged service owns the network namespaces and installs the firewall before handing execution to the desktop user. VPN-only apps use the host tunnel or a separate WireGuard tunnel. Excluded apps use the selected physical uplink. Per-app routing currently allows IPv4 egress. IPv6 egress is blocked in managed namespaces.

## Trust boundaries

- The configured desktop account owns the control socket and can change routing preferences. Software with that account’s permissions can request the same changes or invoke unmanaged launch paths.
- Native apps use the desktop user's normal session and system buses. Host services retain their usual authorization policy. A routed app can ask a host service to perform work, and that service uses its own network namespace. VPN-only routing protects direct IP connections from the managed app and its children. It does not constrain work delegated to desktop services. Flatpak apps continue to use their filtered session bus and sandbox permissions.
- The optional native system D-Bus proxy replaces the normal system bus for apps with an administrator-configured service list. Its socket is private to the launch mount namespace. The proxy runs in the desktop user's systemd scope so the host can apply the user's ordinary service authorization.
- The desktop link socket is owned by the user and accepts HTTP and HTTPS URLs and existing absolute local directory paths. The desktop opens the target using its configured browser or file manager, so the handler’s own routing policy applies. Ordinary files and remote file URIs stay with the routed app’s opener. The socket does not run commands supplied by routed apps.
- The root-owned runtime registry associates repeat launches with the original app’s route and namespace. Policy changes require the app to stop. Shared leases keep the namespace in place during repeat launches. Detached processes keep it alive until they exit.
- A dedicated VPN location gives the app a namespace with only loopback and WireGuard. The WireGuard UDP socket stays in the host namespace. The armed firewall checks the WireGuard mark, local UDP port, peer IPv4 address, and peer UDP port for both host and dedicated transports.
- Saved PIA credentials are encrypted with a machine credential key. WireGuard private keys and generated profiles belong to the privileged service. The bounded diagnostic logs use predefined failure stages and selected context. They omit credential values, provider response bodies, keys, app arguments, and environment values. The privileged log is readable through the account-owned control socket.

## Checks

A launch requires a separate mount and network namespace, the expected interface, DNS configuration, and the namespace’s default-drop output chain. Host routing rules stop forwarded app traffic when its selected routing table has no route. This applies to excluded apps using the main table and VPN-only apps using the host tunnel. The Flatpak launcher also checks for the expected network interface and resolver configuration from inside its sandbox. The regression tests cover shortcut migration, MIME arguments, route mismatch rejection, and detached-process lifetime.

The maintenance timer can rebuild a missing or incomplete host firewall table from runtime state. An armed switch reports degraded while its required firewall layout is missing. Tunwisp enables IPv4 forwarding on its own host-side app links and host WireGuard interface. Excluded apps require IPv4 forwarding on the selected physical uplink. The administrator can configure that interface through `boot.kernel.sysctl."net.ipv4.conf.<interface>.forwarding" = 1` on NixOS. A privileged firewall flush can remove host kill-switch enforcement until that rebuild completes.

Testing the kernel, Flatpak, systemd, and PIA implementations themselves is outside the scope of this project.
