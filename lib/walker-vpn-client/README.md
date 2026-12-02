# Walker VPN client library

This Bash library implements the versioned Walker VPN client. Walker calls it in-process. A frontend in another language, such as the KDE WireGuard applet, uses the same library through the installed `walker-vpn api 1` command.

```sh
walker-vpn api 1 version
walker-vpn api 1 status
walker-vpn api 1 app-list
walker-vpn api 1 logs
```

The CLI returns one JSON object. Success returns `{"ok":true,"data":…}` and exit status zero. Failure returns `{"ok":false,"error":{"code":…,"message":…,"id":…}}` and a nonzero exit status. The incident ID, when present, can be passed to `walker-vpn logs ID`. Login accepts one JSON object on standard input with `username` and `password` fields. Keep credentials out of command arguments.

The API supports `version`, `status`, `locations`, `refresh`, `connect REGION`, `disconnect`, `kill-on`, `kill-off`, `kill-preview`, `login`, `forget`, `app-list`, `app-set ID MODE [REGION]`, and `logs`. See the [Walker VPN API reference](https://github.com/Kommynct/walker-vpn#frontend-api) for the response fields.

## Bash integration

Source `client-api.sh` from a Bash host that supplies the Walker VPN socket path as `socket`, its read-only status directory as `view`, and the local diagnostic file as `diagnostic_file`. The host provides `diagnostic_failure`, `diagnostic_read`, `desktop_id`, `desktop_catalog`, and `install_desktop` from its diagnostics and desktop policy modules. The library uses `jq` and `socat`. Its status watcher also uses `inotifywait`.

Call `client_api 1 …` for the public JSON envelope. Call `frontend_request …` to emit only the data on success and a diagnostic message on standard error on failure. For JSON-only clients, use the installed command.

The installed [Walker VPN service and NixOS module](https://github.com/Kommynct/walker-vpn) provide the socket, routing policy, firewall and credential storage. This library runs as the desktop account.

Run the fixture tests with `bash tests/client-api.sh`.
