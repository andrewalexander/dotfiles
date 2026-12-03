# ye-olde-server. Synced to /etc/nixos/configuration.nix by `make sync`.
# hardware-configuration.nix stays on the host, same as the laptop, and this
# network's addresses are in the gitignored nixos-server-private.nix, which
# exists only in the server's checkout: edit it there.

{
  lib,
  config,
  pkgs,
  ...
}:

let
  private = import ./nixos-server-private.nix;

  # The monitoring tool and the Jellyfin stack, pinned. To work against local
  # checkouts instead, set monitoringSrc/jellyfinSrc in nixos-server-private.nix.
  # Bump: change rev, then sha256 from `nix-prefetch-url --unpack <url>`.
  github =
    repo: rev: sha256:
    builtins.fetchTarball {
      url = "https://github.com/andrewalexander/${repo}/archive/${rev}.tar.gz";
      inherit sha256;
    };
  monitoringSrc =
    private.monitoringSrc or (github "ye-olde-monitoring" "9b28db95768891b4217535586f4cd96ee6e3ade9"
      "0zwgzcgqpka6wzy57lknwh7nkn5g3qz5x5wglqz55h38pi1psmzg"
    );
  jellyfinSrc =
    private.jellyfinSrc or (github "ye-olde-jellyfin" "ac58416154f7f1e25aa6af5c21ec25a48b218d97"
      "03ridd926czdhzrcz26d083zsmrn2lkgh2jn3v3j23m45hg881k6"
    );

  # WebDAV: Caddy on the LAN ports, the server itself on localhost.
  webdavLanPort = 8088;
  webdavTlsPort = 8443; # only with private.webdavDomain
  webdavPort = 8089;
  webdavPorts = [ webdavLanPort ] ++ lib.optional (private ? webdavDomain) webdavTlsPort;
  # Both sites: drop anything not from `lans`, before it reaches the server.
  webdavSite = {
    logFormat = config.services.dnscount.caddyLog.format;
    extraConfig = ''
      @notlan not remote_ip ${lib.concatStringsSep " " private.lans}
      abort @notlan
      reverse_proxy 127.0.0.1:${toString webdavPort}
    '';
  };
  hasWebdavDomain = private ? webdavDomain;
  # What the internet gets for the name on 443: one static page and the counter.
  # The repo copy says @domain@; the name itself stays in the private file.
  webdavPublicSite = pkgs.runCommand "webdav-site" { } ''
    cp -r ${./sites/webdav} $out
    chmod -R u+w $out
    substituteInPlace $out/index.html --replace-fail @domain@ ${lib.escapeShellArg private.webdavDomain}
  '';
  # The only folders on big-boi WebDAV can reach; anything not listed doesn't
  # exist for it. The names are in the private file.
  webdavFolders = private.webdavFolders;
  # Quoted, because systemd splits these settings on spaces.
  webdavPaths = map (f: ''"/mnt/big-boi/${f}"'') webdavFolders;
  # 443's per-source limit on new connections, for bursts faster than the
  # guard's polling. The LANs are exempt.
  httpsLimit = {
    rate = 20; # per second
    burst = 60;
  };
in
{
  imports = [
    ./hardware-configuration.nix
    ./nixos-common.nix
    "${monitoringSrc}/nix/module.nix"
    "${jellyfinSrc}/nix/vpn-netns.nix"
    "${jellyfinSrc}/nix/wifi-watchdog.nix"
    "${jellyfinSrc}/nix/media.nix"
    "${jellyfinSrc}/nix/lidarr.nix"
  ]
  # Host-only modules, kept in nixos-server-private.nix.
  ++ (private.imports or [ ]);

  # Only Transmission and Jackett use the tunnel. They can't reach anything else
  # if it's down, and the rest of the machine never touches it. Key:
  # /var/lib/secrets/mullvad.key
  services.vpnNamespace = {
    inherit (private.mullvad) address publicKey endpoint;
    downloadDir = "/mnt/big-boi/Downloads";
    # Unfinished downloads stay out of Downloads, so Lidarr only sees whole ones.
    incompleteDir = "/mnt/big-boi/Downloads/.incomplete";
    transmissionCredentialsFile = "/var/lib/secrets/transmission.json";
  };

  # No Ethernet on this laptop, and the wl driver can stop receiving while still
  # reporting "connected". The router's syslog never stops for long, so a quiet
  # raw directory means inbound traffic has died. See
  # ye-olde-jellyfin's nix/wifi-watchdog.nix.
  services.wifiWatchdog = {
    enable = true;
    interface = "wlp2s0";
    inherit (private) gateway;
    driver = "wl";
    inboundPath = "/var/lib/dnscount/raw";
  };
  networking.networkmanager.wifi.powersave = false;

  # ye-olde-monitoring: requests, DNS lookups, alerts and bans. The steps for
  # this host are in homelab.private.md (gitignored); the generic version is
  # ye-olde-jellyfin's docs/runbook.md.
  # Listens on all addresses so a DHCP change can't stop it binding: the
  # firewall rule and the allow list both limit senders to the router.
  services.dnscount = {
    enable = true;
    package = pkgs.callPackage "${monitoringSrc}/nix/package.nix" { };
    environmentFile = "/var/lib/secrets/dnscount.env";
    syslog = {
      enable = true;
      allow = [ private.gateway ];
      # ~380 MB a day. Finished days move here nightly; today's stays on the
      # SSD for the writer and for wifiWatchdog's inboundPath.
      rawArchiveDir = "/mnt/big-boi/backup/dnscount/raw";
    };
    # Full copies of a database that's 1.3 GB and growing. Both jobs need
    # big-boi mounted and fail without it, rather than fill the SSD.
    backup = {
      keep = 14;
      dir = "/mnt/big-boi/backup/dnscount/db";
    };
  };

  networking.hostName = "ye-olde-server";

  # This box serves things, so it must never go to sleep on its own. Plasma's
  # idle settings can't override these.
  systemd.targets = {
    sleep.enable = false;
    suspend.enable = false;
    hibernate.enable = false;
    hybrid-sleep.enable = false;
  };
  services.logind.settings.Login = {
    HandleLidSwitch = "ignore";
    HandleLidSwitchExternalPower = "ignore";
    HandleLidSwitchDocked = "ignore";
  };

  # Mounted at boot, by UUID, instead of by udisks at desktop login. udisks
  # picks the path at mount time: when big-boi's USB connection dropped and it
  # came back under a new device name, the old mount was still there and it
  # landed on /run/media/mac/big-boi1. nofail so a missing drive can't hold up
  # boot.
  fileSystems."/mnt/big-boi" = {
    device = "/dev/disk/by-uuid/56445c81-510e-4d4f-99db-257989f3fc1d";
    fsType = "btrfs";
    options = [
      "nofail"
      "x-systemd.device-timeout=30s"
    ];
  };
  fileSystems."/mnt/Media" = {
    device = "/dev/disk/by-uuid/68f95af7-f7c6-4ec8-867b-1f712524b36e";
    fsType = "xfs";
    options = [
      "nofail"
      "x-systemd.device-timeout=30s"
    ];
  };

  # Weekly updates from the 26.05 channel. Never reboots by itself, so a new
  # kernel waits for a manual reboot. Failures are in journalctl -u nixos-upgrade.
  system.autoUpgrade = {
    enable = true;
    dates = "Sun 04:00";
    randomizedDelaySec = "45min";
    allowReboot = false;
  };
  # hardware-configuration.nix allows broadcom-sta by an exact name that includes
  # the kernel version, so any kernel update would break the upgrade. wl is
  # insecure, but this laptop has no other way onto the network.
  nixpkgs.config.allowInsecurePredicate = pkg: lib.getName pkg == "broadcom-sta";

  # Define a user account. Don't forget to set a password with ‘passwd’.
  users.users."mac" = {
    isNormalUser = true;
    description = "mac";
    shell = pkgs.zsh;
    extraGroups = [
      "networkmanager"
      "wheel"
      "media"
    ];
    packages = with pkgs; [
      kdePackages.kate
    ];
    openssh.authorizedKeys.keys = private.authorizedKeys;
  };

  # Allow unfree packages
  nixpkgs.config.allowUnfree = true;

  # Jellyfin behind Caddy, so dnscount sees every request. Its port and network
  # settings are managed by media.nix.
  services.mediaStack = {
    inherit (private) lans serverAddress domain;
  };
  # Without the drive, stay down rather than scan an empty library.
  systemd.services.jellyfin.unitConfig.RequiresMountsFor = [ "/mnt/big-boi" ];

  # Lidarr on http://ye-olde-server:8686 (LAN and tailnet). It copies finished
  # albums from Downloads into the library Jellyfin already scans; its UI
  # settings are in ye-olde-jellyfin's docs/runbook.md.
  services.mediaStack.lidarr = {
    enable = true;
    musicDir = "/mnt/big-boi/Music";
    # Root-only: the API key and the UI login (ye-olde-jellyfin's runbook).
    environmentFile = "/var/lib/secrets/lidarr.env";
    credentialsFile = "/var/lib/secrets/lidarr-login.json";
  };

  # WebDAV for big-boi, from the LAN and the tailnet only: Finder's ⌘K
  # (http://ye-olde-server:8088), iOS Files, rclone. Same shape as media.nix's
  # LAN-only sites: the server on localhost, Caddy in front so every request
  # lands in dnscount, and the firewall opening the port to `lans` alone.
  # It runs in `media`, so it writes wherever the library's group can (see
  # homelab.private.md for the chgrp). It serves webdavFolders and nothing
  # else: see its unit below.
  # With private.webdavDomain set, it's also on https://<webdavDomain>:8443, for
  # clients that insist on TLS (Seedvault). The router doesn't forward 8443; the
  # certificate is issued through the 443 forward the Jellyfin site already uses
  # (Caddy answers the TLS-ALPN challenge there), and split-horizon DNS points
  # the name at this host. Both ports are firewalled to `lans` and guarded alike.
  # On 443 the name is a public page (sites/webdav: a note and dnscount's
  # counter) that never reaches WebDAV. It's logged like every site, so the
  # guard's jails apply, and webdav-flood below bans bursts even of 200s.
  # Login: /var/lib/secrets/webdav.env (WEBDAV_USER=, WEBDAV_PASSWORD=).
  services.webdav = {
    enable = true;
    group = "media";
    environmentFile = "/var/lib/secrets/webdav.env";
    settings = {
      address = "127.0.0.1";
      port = webdavPort;
      behindProxy = true;
      directory = "/mnt/big-boi";
      permissions = "CRUD";
      users = [
        {
          username = "{env}WEBDAV_USER";
          password = "{env}WEBDAV_PASSWORD";
        }
      ];
    };
  };
  systemd.services.webdav = {
    # Without the drive, uploads would fill the SSD under the empty mountpoint.
    unitConfig.RequiresMountsFor = [ "/mnt/big-boi" ];
    serviceConfig = {
      UMask = "0002"; # new files stay writable for the rest of `media`
      # In this unit's mount namespace /mnt is an empty read-only tmpfs, with
      # only webdavFolders bound back in at their own paths. Everything else on
      # big-boi doesn't exist for the process, so no request path reaches it,
      # and its top level is read-only.
      TemporaryFileSystem = [ "/mnt:ro" ];
      BindPaths = webdavPaths;
      ProtectSystem = "strict";
      ReadWritePaths = webdavPaths;
      ProtectHome = true;
      PrivateTmp = true;
      PrivateDevices = true;
      NoNewPrivileges = true;
      RestrictAddressFamilies = [
        "AF_INET"
        "AF_INET6"
        "AF_UNIX"
      ];
      CapabilityBoundingSet = "";
      SystemCallFilter = [
        "@system-service"
        "~@privileged"
      ];
      SystemCallArchitectures = "native";
      MemoryDenyWriteExecute = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectKernelLogs = true;
      ProtectControlGroups = true;
      ProtectClock = true;
      ProtectHostname = true;
      ProtectProc = "invisible";
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      LockPersonality = true;
      RemoveIPC = true;
    };
  };
  services.caddy.virtualHosts = {
    "http://:${toString webdavLanPort}" = webdavSite;
  }
  // lib.optionalAttrs hasWebdavDomain {
    "${private.webdavDomain}:${toString webdavTlsPort}" = webdavSite;
    # Unknown paths are 404s, so the 404 and probe jails count them.
    ${private.webdavDomain} = {
      logFormat = config.services.dnscount.caddyLog.format;
      extraConfig = ''
        handle /counter.svg {
          reverse_proxy ${config.services.dnscount.serve.addr}
        }
        handle {
          root * ${webdavPublicSite}
          file_server
        }
      '';
    };
  };
  services.dnscount.counterSites = lib.optional hasWebdavDomain private.webdavDomain;
  # Our own name: never sent to the lookup providers. Requests are still logged.
  services.dnscount.lookups.neverLookup = lib.optional hasWebdavDomain private.webdavDomain;
  # The guard's jails count 404s, 401s and probe paths, not 200s. This one
  # counts every request to the public page: a visit is about 5, so 60 in a
  # minute is a script. Bans escalate like the guard's own; LANs are exempt.
  services.dnscount.guard.extraJails = lib.optionalAttrs hasWebdavDomain {
    webdav-flood = {
      filter.Definition = {
        failregex = ''"client_ip":"<HOST>",.*?"host":"${lib.escapeRegex private.webdavDomain}"'';
        datepattern = ''"ts":{EPOCH}'';
      };
      settings = {
        backend = "polling";
        logpath = config.services.dnscount.caddyLog.path;
        port = config.services.dnscount.guard.ports;
        maxretry = 60;
        findtime = "1m";
        bantime = "1h";
      };
    };
  };
  networking.firewall =
    if config.networking.nftables.enable then
      {
        extraInputRules = ''
          ip saddr { ${lib.concatStringsSep ", " private.lans} } tcp dport { ${
            lib.concatMapStringsSep ", " toString webdavPorts
          } } accept
        '';
      }
    else
      {
        extraCommands =
          lib.concatMapStrings (
            lan:
            lib.concatMapStrings (port: ''
              iptables -I nixos-fw -p tcp -s ${lan} --dport ${toString port} -j nixos-fw-accept
            '') webdavPorts
          ) private.lans
          + ''
            iptables -N https-limit 2>/dev/null || iptables -F https-limit
            ${lib.concatMapStrings (lan: "iptables -A https-limit -s ${lan} -j RETURN\n") private.lans}
            iptables -A https-limit -m hashlimit --hashlimit-mode srcip --hashlimit-name https \
              --hashlimit-above ${toString httpsLimit.rate}/sec --hashlimit-burst ${toString httpsLimit.burst} -j DROP
            iptables -I nixos-fw -p tcp --dport 443 --syn -j https-limit
          '';
        extraStopCommands = ''
          iptables -D nixos-fw -p tcp --dport 443 --syn -j https-limit 2>/dev/null || true
          iptables -F https-limit 2>/dev/null || true
          iptables -X https-limit 2>/dev/null || true
        '';
      };
  # The same limit under nftables, in its own table so it's checked before
  # the firewall's accepts.
  networking.nftables.tables.https-limit = lib.mkIf config.networking.nftables.enable {
    family = "inet";
    content = ''
      chain input {
        type filter hook input priority -1; policy accept;
        tcp dport 443 ct state new ip saddr != { ${lib.concatStringsSep ", " private.lans} } \
          meter https-limit { ip saddr limit rate over ${toString httpsLimit.rate}/second burst ${toString httpsLimit.burst} packets } drop
      }
    '';
  };

  services.openssh = {
    enable = true;
    openFirewall = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
      AllowUsers = [ "mac" ];
      MaxAuthTries = 3;
      PerSourcePenalties = "crash:3600s authfail:3600s max:86400s";
      # One mistyped passphrase costs an hour under the penalties above, so
      # the controller is exempt. Not every neighbour on its network is.
      PerSourcePenaltyExemptList = private.sshExempt;
    };
  };

  # Remote access from my own devices, for ssh and the LAN-only sites (the
  # tailnet is in `lans`). Nothing new is forwarded on the router: Tailscale
  # connects out, directly or through DERP relays. Tagged, so its key never
  # expires; the auth key is only needed for the first login and can be
  # deleted after: /var/lib/secrets/tailscale.key. tailscale0 isn't trusted, so
  # the firewall opens only 22, the `lans` ports and WebDAV to it, and the tailnet
  # policy narrows that to my devices.
  services.tailscale = {
    enable = true;
    authKeyFile = "/var/lib/secrets/tailscale.key";
    openFirewall = true; # UDP 41641, for direct (non-relayed) connections
    extraUpFlags = [
      "--advertise-tags=tag:server"
      "--accept-dns=false" # keep this host's resolver; MagicDNS is for clients
    ];
  };

  environment.systemPackages = [
    pkgs.vim
    pkgs.git
    pkgs.ripgrep
    pkgs.gnumake
    pkgs.home-manager
    pkgs.jellyfin
    pkgs.vlc
    pkgs.openssl
  ];

  # This option defines the first version of NixOS you have installed on this particular machine,
  # and is used to maintain compatibility with application data (e.g. databases) created on older NixOS versions.
  # Do NOT change this value unless you have manually inspected all the changes it would make to your configuration,
  # and migrated your data accordingly.
  system.stateVersion = "26.05"; # Did you read the comment?
}
