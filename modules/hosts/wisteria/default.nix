# Desktop computer
{ config, ... }: let
    nixos = config.flake.modules.nixos;
    hm = config.flake.modules.homeManager;
in {
    flake.modules.nixos."hosts/wisteria" = {
        imports = [
            ./_hardware-configuration.nix
            nixos.base
            nixos.home-manager
            nixos.workstation
            nixos."disk/luks-lvm-span"
            nixos.dev
            nixos."dev/android"
            nixos."dev/embedded"
            nixos.podman
            nixos.playground-key
            nixos."gpu/nvidia"
            nixos.virtualization
            nixos.hacking
            nixos."3d-printing"
            nixos.osint
            nixos.music
            nixos.gaming
            # nixos.backup
            nixos.llm
            # Jellyfin, Seerr, Navidrome and the arr stack (modules/server/media).
            # Caddy is not enabled here, so the module's public virtual hosts
            # stay inert and everything is reached on localhost at its port.
            nixos.media
        ];

        networking.hostName = "wisteria";
        # The two NVMe drives that disk/luks-lvm-span partitions at install
        # time; the first one gets the ESP. Kernel names such as nvme0n1 can
        # swap between boots, so confirm them with `lsblk` in the installer
        # right before running `just remote-install`, or replace them with
        # /dev/disk/by-id paths.
        _module.args.disks = [ "/dev/nvme0n1" "/dev/nvme1n1" ];
        # Without this, grub is installed with --no-nvram: the files land on the
        # ESP but the firmware gets no boot entry, and since grub is not at the
        # removable fallback path either, the disk does not show up in the
        # firmware boot menu at all.
        boot.loader.efi.canTouchEfiVariables = true;
        stylix.image = ../../../wallpapers/wisteria-landscape.jpg;

        # Navidrome on the LAN, for Subsonic clients on phones at home. The
        # media module keeps it on 127.0.0.1 because on oleander caddy fronts
        # it; this host has no caddy and is not on the tailnet. Plain http,
        # accepted for the home network only; the 4533 rule opens the port on
        # every interface, so revisit it if this machine ever sits on an
        # untrusted network.
        # The tunnel of the media download apps (modules/server/media/vpn.nix),
        # from Mullvad's configuration for the device "Dreamy Imp", relay
        # nl-ams-wg-201. Its private key is `mullvad-wireguard-key` in
        # secrets/wisteria.yaml.
        media.vpn = {
            addresses = [ "10.69.75.243/32" "fc00:bbbb:bbbb:bb01::6:4bf2/128" ];
            dns = [ "100.64.0.7" ];
            publicKey = "vt+yTcpxWvH8qiSncd1wSPV/78vt2aE2BBU8ZbG7x1Q=";
            endpoint = "169.150.196.2:51820";
        };

        services.navidrome.settings.Address = "0.0.0.0";
        networking.firewall.allowedTCPPorts = [ 4533 ];

        # NVENC transcoding on the RTX 3060. The nixpkgs module asserts that
        # device is set whenever acceleration is enabled and only adds that one
        # node to DeviceAllow, but nvenc does not write the device into
        # encoding.xml; CUDA needs the control and uvm nodes as well. Only
        # written to encoding.xml on first start, later changes are made in the
        # jellyfin dashboard.
        services.jellyfin.hardwareAcceleration = {
            enable = true;
            type = "nvenc";
            device = "/dev/nvidia0";
        };
        systemd.services.jellyfin.serviceConfig.DeviceAllow = [
            "/dev/nvidiactl rw"
            "/dev/nvidia-uvm rw"
            "/dev/nvidia-uvm-tools rw"
        ];

        home-manager.users.wouter = {
            imports = [
                hm.workstation
                hm.hyprland
                hm.shell
                hm.dev
                hm.gaming
                # A toolbar folder for the media stack imported above. Here
                # rather than in the media module because the localhost URLs
                # only hold on this host. The ports come from the NixOS
                # options so they follow any change there; Jellyfin's 8096 is
                # fixed by the nixpkgs module, which has no option for it.
                ({ osConfig, ... }: let
                    s = osConfig.services;
                    bookmark = title: port: {
                        Title = title;
                        URL = "http://localhost:${toString port}/";
                        Placement = "toolbar";
                        Folder = "Media";
                    };
                in {
                    programs.librewolf.policies.Bookmarks = [
                        (bookmark "Jellyfin" 8096)
                        (bookmark "Navidrome" s.navidrome.settings.Port)
                        (bookmark "Seerr" s.seerr.port)
                        (bookmark "Lidarr - Music" s.lidarr.settings.server.port)
                        (bookmark "Sonarr - Series" s.sonarr.settings.server.port)
                        (bookmark "Radarr - Movies" s.radarr.settings.server.port)
                        (bookmark "Prowlarr - Trackers" s.prowlarr.settings.server.port)
                        (bookmark "Bazarr - Subtitles" s.bazarr.settings.general.port)
                        (bookmark "Transmission" s.transmission.settings.rpc-port)
                    ];
                })
            ];
            # DO NOT CHANGE THIS after first install
            home.stateVersion = "26.11";

            wayland.windowManager.hyprland.settings = {
                monitor = [
                    { output = "DP-2"; mode = "preferred"; position = "0x0"; scale = 1; }
                    { output = "DP-1"; mode = "preferred"; position = "auto-right"; scale = 1; transform = 1; }
                    # { output = "HDMI-A-1"; mode = "preferred"; position = "auto-right"; scale = 1; }
                ];
                workspace_rule = [
                    { workspace = "1"; monitor = "DP-2"; default = true; }
                    { workspace = "2"; monitor = "DP-2"; }
                    { workspace = "3"; monitor = "DP-2"; }
                    { workspace = "4"; monitor = "DP-2"; }
                    { workspace = "5"; monitor = "DP-2"; }

                    { workspace = "6"; monitor = "DP-1"; layout_opts = { orientation = "top"; }; }
                    { workspace = "7"; monitor = "DP-1"; layout_opts = { orientation = "top"; }; }
                    { workspace = "8"; monitor = "DP-1"; layout_opts = { orientation = "top"; }; }

                    { workspace = "9"; monitor = "HDMI-A-1"; }
                    { workspace = "10"; monitor = "HDMI-A-1"; }
                ];
            };
            # The RTX 3060 runs the large model in about a second
            herdr.dictationModel = "large-v3-turbo";

            # Notifications go to the portrait monitor, where herdr runs, so
            # they stay out of the way of work on the main one. Entries are
            # noctalia output selectors; the connector name is the form its
            # example config documents.
            programs.noctalia.settings.notification.monitors = [ "DP-1" ];
            xdg.configFile."hypr/hyprpaper.conf".text = ''
                splash = 0

                wallpaper {
                    monitor = DP-2
                    path = ${../../../wallpapers/wisteria-landscape.jpg}
                    fit_mode = cover
                }

                wallpaper {
                    monitor = DP-1
                    path = ${../../../wallpapers/wisteria-portrait.jpg}
                    fit_mode = cover
                }

                wallpaper {
                    monitor = HDMI-A-1
                    path = ${../../../wallpapers/wisteria-landscape.jpg}
                    fit_mode = cover
                }
            '';
        };
    };
}
