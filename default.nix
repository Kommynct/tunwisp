{ config, lib, pkgs, ... }:

let
  cfg = config.services.tunwisp;
  desktopOpener = lib.getExe' pkgs.xdg-utils "xdg-open";
  unwrappedOpener = pkgs.runCommand "walker-vpn-unwrapped-xdg-open" { } ''
    install -Dm755 ${desktopOpener} "$out/bin/xdg-open"
  '';
  linkHandler = pkgs.writeShellScript "walker-vpn-link-handler" (builtins.readFile ./bin/open-link);
  linkOpener = pkgs.writeShellScriptBin "xdg-open" ''
    exec ${linkHandler} client ${unwrappedOpener}/bin/xdg-open ${lib.getExe' pkgs.socat "socat"} "$@"
  '';
  childLauncher = pkgs.writeText "tunwisp-child-launch.py" (builtins.readFile ./lib/child-launch.py);
  nativeChildren = lib.mapAttrs (_: children:
    let
      shims = lib.mapAttrs (command: child: pkgs.writeShellScriptBin command ''
        exec ${lib.getExe pkgs.python3} ${childLauncher} caller ${client}/bin/tunwisp \
          ${lib.escapeShellArg child.desktopId} ${lib.escapeShellArg child.executable} "$@"
      '') children;
      path = pkgs.linkFarm "tunwisp-child-commands" (lib.mapAttrsToList (command: shim: {
        name = command;
        path = lib.getExe' shim command;
      }) shims);
    in {
      inherit path;
      targets = lib.mapAttrsToList (command: child: {
        target = child.executable;
        shim = lib.getExe' shims.${command} command;
      }) children;
    }) cfg.managedNativeChildren;
  nativeChildPolicy = pkgs.writeText "tunwisp-managed-native-children.json" (builtins.toJSON nativeChildren);
  clientPath = lib.makeBinPath (with pkgs; [
    coreutils gawk jq socat util-linux ripgrep procps libnotify glib desktop-file-utils inotify-tools systemd python3
  ]);
  client = pkgs.runCommand "tunwisp-client" {
    nativeBuildInputs = [ pkgs.makeWrapper ];
  } ''
    install -Dm755 ${./bin/tunwisp} "$out/bin/tunwisp"
    ln -s tunwisp "$out/bin/walker-vpn"
    install -Dm644 ${./lib/desktop.sh} "$out/lib/desktop.sh"
    install -Dm644 ${./lib/frontend.sh} "$out/lib/frontend.sh"
    install -Dm644 ${./lib/client-api.sh} "$out/lib/client-api.sh"
    install -Dm644 ${./lib/status-watch.py} "$out/lib/status-watch.py"
    install -Dm644 ${./lib/diagnostics.sh} "$out/lib/diagnostics.sh"
    install -Dm644 ${./lib/incident-report.jq} "$out/lib/incident-report.jq"
    install -Dm644 ${./lib/desktop-entry.sh} "$out/lib/desktop-entry.sh"
    install -Dm644 ${./lib/session-env.sh} "$out/lib/session-env.sh"
    patchShebangs "$out/bin"
    wrapProgram "$out/bin/tunwisp" --prefix PATH : ${clientPath} \
      --set TUNWISP_CHILD_WORKER "${lib.getExe pkgs.python3}:${childLauncher}" \
      --set WALKER_VPN_FLATPAK ${lib.getExe pkgs.flatpak}
  '';
  routedFlatpak = pkgs.writeShellScriptBin "flatpak" ''
    case "''${1:-}" in
      run|-v|--verbose|--ostree-verbose) ;;
      *) exec ${lib.getExe pkgs.flatpak} "$@" ;;
    esac
    exec ${client}/bin/tunwisp flatpak "$@"
  '';
  routingEnvironment = ''
    walker_vpn_bin="''${XDG_STATE_HOME:-$HOME/.local/state}/walker-vpn/apps/bin"
    case ":$PATH:" in
      *":$walker_vpn_bin:"*) ;;
      *) export PATH="$walker_vpn_bin:$PATH" ;;
    esac
    unset walker_vpn_bin
  '';
  backend = pkgs.runCommand "walker-vpn-backend" { } ''
    mkdir -p "$out"
    install -m644 ${./lib/service.sh} "$out/service.sh"
    install -m644 ${./lib/diagnostics.sh} "$out/diagnostics.sh"
    install -m644 ${./lib/guard.sh} "$out/guard.sh"
    install -m644 ${./lib/unit-routes.py} "$out/unit-routes.py"
    install -m644 ${./lib/service-bridges.sh} "$out/service-bridges.sh"
    install -m644 ${./lib/pia.sh} "$out/pia.sh"
    install -m644 ${./lib/pia-ca.crt} "$out/pia-ca.crt"
    install -m644 ${./lib/app-service.sh} "$out/app-service.sh"
    install -m644 ${./lib/child-mounts.sh} "$out/child-mounts.sh"
    install -m644 ${./lib/app-inside.sh} "$out/app-inside.sh"
    install -m644 ${./lib/app-system-bus.sh} "$out/app-system-bus.sh"
    install -m644 ${./lib/session-env.sh} "$out/session-env.sh"
  '';
  hasNativeSystemBusPolicy = cfg.nativeSystemBusTalk != { };
  nativeSystemBusPolicy = pkgs.writeText "tunwisp-native-system-bus.json"
    (builtins.toJSON cfg.nativeSystemBusTalk);
  backendPath = with pkgs; [
    python3 bash coreutils findutils gawk getent gnugrep gnused jq iproute2 iptables nftables wireguard-tools
    openresolv systemd curl util-linux procps ripgrep dbus xdg-dbus-proxy pkgs.flatpak
  ];
  backendCommand = "${pkgs.bash}/bin/bash ${backend}/service.sh ${backend} ${cfg.user}";
  commonService = {
    path = backendPath;
    environment = {
      HOME = "/var/lib/walker-vpn";
      XDG_CONFIG_HOME = "/var/lib/walker-vpn";
      SSL_CERT_FILE = "/etc/ssl/certs/ca-bundle.crt";
      WALKER_VPN_FLATPAK = lib.getExe pkgs.flatpak;
      WALKER_VPN_LINK_OPENER = lib.getExe' linkOpener "xdg-open";
      WALKER_VPN_DESKTOP_OPENER = desktopOpener;
    };
    serviceConfig = {
      UMask = "0077";
      NoNewPrivileges = true;
      TimeoutStopSec = "12s";
    };
  };
  eligible = lib.filterAttrs (_: user: user.isNormalUser && lib.elem "wheel" user.extraGroups) config.users.users;
  inferredUser = if builtins.length (builtins.attrNames eligible) == 1 then
    builtins.head (builtins.attrNames eligible)
  else
    "";
in {
  imports = [
    (lib.mkRenamedOptionModule [ "services" "walker-vpn" "user" ] [ "services" "tunwisp" "user" ])
    (lib.mkRenamedOptionModule [ "services" "walker-vpn" "voponoPackage" ] [ "services" "tunwisp" "voponoPackage" ])
  ];

  options.services.tunwisp = {
    package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = client;
      description = "Tunwisp CLI and shared desktop client library.";
    };
    frontendPath = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      internal = true;
      default = clientPath;
      description = "Runtime tools for the shared Bash frontend client.";
    };
    user = lib.mkOption {
      type = lib.types.strMatching "[a-z_][a-z0-9_-]*|";
      default = inferredUser;
      defaultText = lib.literalExpression "the only normal user in wheel, when unambiguous";
      description = "Desktop account allowed to use the Tunwisp control socket.";
    };
    nativeSystemBusTalk = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf (lib.types.strMatching
        "[a-zA-Z_][a-zA-Z0-9_-]*(\\.[a-zA-Z_][a-zA-Z0-9_-]*)+"));
      default = { };
      example = { "org.kde.discover" = [ "org.freedesktop.fwupd" ]; };
      description = ''
        Exact host system D-Bus names that a managed native app may contact
        through a filtered proxy instead of the normal system bus. Use the desktop
        ID without the .desktop suffix.
        The individual service still enforces its authorization policy.
      '';
    };
    managedNativeChildren = lib.mkOption {
      default = { };
      type = lib.types.attrsOf (lib.types.attrsOf (lib.types.submodule {
        options = {
          desktopId = lib.mkOption {
            type = lib.types.strMatching "[A-Za-z0-9_][A-Za-z0-9_.-]{0,191}[.]desktop";
            description = "Native child desktop ID whose saved routing policy applies.";
          };
          executable = lib.mkOption {
            type = lib.types.strMatching "/nix/store/[A-Za-z0-9_+./?=-]+";
            description = "Absolute Nix store path to the native child's executable.";
          };
        };
      }));
      example = lib.literalExpression ''
        { parent = { child = { desktopId = "child.desktop"; executable = lib.getExe pkgs.example; }; }; }
      '';
      description = ''
        Per-parent child launchers. Keys are native parent desktop IDs without
        the .desktop suffix, then command names. Each command gets a PATH
        launcher and a private bind over its configured store executable.
      '';
    };
    # Accept existing module configurations. Forwarding no longer uses Vopono.
    voponoPackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.vopono;
      description = "Legacy option retained for existing configurations.";
    };
  };

  config = {
    assertions = [
      {
        assertion = lib.all (parent:
          builtins.match "[A-Za-z0-9_][A-Za-z0-9_.-]{0,190}" parent != null
          && !(lib.hasSuffix ".desktop" parent)
          && lib.all (command:
            builtins.match "[A-Za-z0-9_][A-Za-z0-9_.+-]{0,150}" command != null
            && cfg.managedNativeChildren.${parent}.${command}.desktopId != "${parent}.desktop"
          ) (builtins.attrNames cfg.managedNativeChildren.${parent})
        ) (builtins.attrNames cfg.managedNativeChildren);
        message = "Tunwisp managedNativeChildren requires native parent IDs without .desktop, simple command names, and a distinct child desktop ID.";
      }
      {
        assertion = cfg.user != "" && (config.users.users.${cfg.user}.isNormalUser or false);
        message = "Set services.tunwisp.user to the desktop account when it cannot be inferred.";
      }
      {
        assertion = !config.networking.nftables.enable || !config.networking.nftables.flushRuleset;
        message = "Tunwisp requires networking.nftables.flushRuleset = false so firewall reloads preserve the active kill switch and app routing rules.";
      }
      {
        assertion = lib.all (id: builtins.match "[a-zA-Z0-9_][a-zA-Z0-9_.-]*" id != null
          && !(lib.hasSuffix ".desktop" id)) (builtins.attrNames cfg.nativeSystemBusTalk);
        message = "Tunwisp nativeSystemBusTalk requires desktop IDs without the .desktop suffix.";
      }
    ];
    environment.systemPackages = [ client ] ++ lib.optional config.services.flatpak.enable
      (lib.hiPrio routedFlatpak);
    environment.extraInit = routingEnvironment;
    environment.etc."xdg/uwsm/env.d/80-walker-vpn".text = routingEnvironment;
    programs.fish.shellInit = lib.mkAfter ''
      set -l walker_vpn_state "$HOME/.local/state"
      if set -q XDG_STATE_HOME; and test -n "$XDG_STATE_HOME"
        set walker_vpn_state "$XDG_STATE_HOME"
      end
      set -l walker_vpn_bin "$walker_vpn_state/walker-vpn/apps/bin"
      if not contains -- "$walker_vpn_bin" $PATH
        set -gx PATH "$walker_vpn_bin" $PATH
      end
    '';

    users.groups.walker-vpn-api = { };
    users.users.walker-vpn-api = {
      isSystemUser = true;
      group = "walker-vpn-api";
    };

    systemd.tmpfiles.rules = [
      "d /run/walker-vpn 0700 root root - -"
      "d /run/walker-vpn-view 0755 root root - -"
      "d /var/lib/walker-vpn 0700 root root - -"
    ] ++ lib.optional hasNativeSystemBusPolicy
      "d /run/walker-vpn-view/system-bus 0700 root root - -";

    systemd.sockets.walker-vpn = {
      description = "Walker VPN desktop control";
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = "/run/walker-vpn.sock";
        Accept = true;
        SocketMode = "0600";
        SocketUser = cfg.user;
        MaxConnections = 32;
        RemoveOnStop = true;
      };
    };

    systemd.user.sockets.walker-vpn-links = {
      description = "Open web links and local directories in the desktop session";
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = "%t/walker-vpn-links.sock";
        SocketMode = "0600";
        Accept = true;
        MaxConnections = 16;
      };
    };

    systemd.user.services."walker-vpn-links@" = {
      description = "Open a routed app’s web link or local directory";
      # Desktop entries can name executables from the system or user profile.
      environment.PATH = lib.mkForce (lib.concatStringsSep ":" [
        "/run/wrappers/bin"
        "%h/.nix-profile/bin"
        "%h/.local/state/nix/profile/bin"
        "/etc/profiles/per-user/%u/bin"
        "/run/current-system/sw/bin"
      ]);
      serviceConfig = {
        ExecStart = "${linkHandler} serve ${lib.getExe' pkgs.glib "gio"}";
        StandardInput = "socket";
        StandardOutput = "inherit";
        ExitType = "cgroup";
      };
    };

    systemd.services."walker-vpn@" = lib.recursiveUpdate commonService {
      description = "Walker VPN desktop request";
      # An accepted connection can supervise an app namespace until the app exits.
      # New connections use the updated template after systemd reloads its units.
      restartIfChanged = false;
      # Keep the old backend reachable through the running process for Nix GC.
      environment.WALKER_VPN_BACKEND_ROOT = "${backend}";
      environment.WALKER_VPN_SUPERVISOR_DIAGNOSTICS = "1";
      environment.WALKER_VPN_NATIVE_SYSTEM_BUS_POLICY =
        lib.mkIf hasNativeSystemBusPolicy "${nativeSystemBusPolicy}";
      environment.TUNWISP_NATIVE_CHILD_POLICY =
        lib.mkIf (cfg.managedNativeChildren != { }) "${nativeChildPolicy}";
      environment.TUNWISP_CHILD_PROTECTED_PATH =
        lib.mkIf (cfg.managedNativeChildren != { }) (lib.makeBinPath backendPath);
      unitConfig.CollectMode = "inactive-or-failed";
      serviceConfig = {
        ExecStart = backendCommand;
        ExecStopPost = "${backendCommand} app-stop";
        StandardInput = "socket";
        StandardOutput = "inherit";
        StandardError = "journal";
      };
    };

    systemd.services.walker-vpn-routes = lib.recursiveUpdate commonService {
      description = "Load Tunwisp system service routes";
      wantedBy = [ "multi-user.target" ];
      after = [ "local-fs.target" "systemd-tmpfiles-setup.service" "nftables.service" ];
      before = [ "walker-vpn-maintain.service" ];
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${backendCommand} routes-boot";
      };
    };

    systemd.services.walker-vpn-maintain = lib.recursiveUpdate commonService {
      description = "Recover the Walker VPN tunnel and expire kill switch tests";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${backendCommand} maintain";
      };
    };

    systemd.timers.walker-vpn-maintain = {
      description = "Check the Walker VPN tunnel every ten seconds";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "10s";
        OnUnitInactiveSec = "10s";
        AccuracySec = "1s";
      };
    };

    systemd.services.walker-vpn-emergency-open = lib.recursiveUpdate commonService {
      description = "Disable the Walker VPN system kill switch";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${backendCommand} emergency-open";
      };
    };
  };
}
