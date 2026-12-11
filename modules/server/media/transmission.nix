{
    # Transmission is the download client behind Sonarr, Radarr and Lidarr,
    # and the one torrent client on hosts that import media: the workstation
    # desktop.nix leaves out transmission-gtk when this daemon runs. Torrents
    # added by hand go through the web UI on port 9091 and land in the same
    # downloads directory.
    flake.modules.nixos.media = { config, lib, pkgs, ... }: let
        media = import ./_lib.nix;
        incomplete = "${media.dirs.downloads}/incomplete";
        host = config.networking.hostName;
    in {
        services.transmission = {
            enable = true;
            # Required: the nixpkgs module throws on hosts whose stateVersion
            # predates 25.11 unless the package is chosen explicitly.
            package = pkgs.transmission_4;
            group = media.group;
            settings = {
                download-dir = media.dirs.downloads;
                # Incomplete downloads in their own directory so the arr apps
                # never try to import a half-written file.
                incomplete-dir-enabled = true;
                incomplete-dir = incomplete;
                # Transmission applies this umask itself, overriding the
                # unit's UMask=0066. 002 makes downloads group-writable so the
                # arr apps can rename and hardlink them into the library; see
                # arr.nix for the full reasoning.
                umask = "002";

                # No password: the RPC port is only reachable from localhost
                # and the tailnet (the firewall trusts tailscale0 and nothing
                # else opens 9091), and the arr apps connect from localhost,
                # so their download-client entries stay credential-less. 100.*
                # is wider than tailscale's 100.64.0.0/10, but Transmission's
                # whitelist only takes wildcards, and the firewall already
                # limits who gets that far.
                rpc-bind-address = "0.0.0.0";
                rpc-whitelist-enabled = true;
                rpc-whitelist = "127.0.0.1,::1,100.*.*.*";
                # Kept enabled as protection against DNS rebinding, which
                # would otherwise let any web page open in a browser on this
                # host drive the RPC. localhost is always allowed; this adds
                # the tailnet name of the host.
                rpc-host-whitelist-enabled = true;
                rpc-host-whitelist = "${host},${host}.*";
            };
        };

        # Same mode and owner as the rest of the tree, see library.nix.
        #   - incomplete-dir: the unit bind-mounts it into its root directory
        #     and fails to start when it is missing.
        #   - one directory per arr category: Transmission only creates a
        #     category directory when the first torrent for it arrives, and
        #     until then each arr app reports in its health check that it
        #     cannot see its download directory. The names must match the
        #     categories wiring.nix sets, which are the lowercased app names.
        systemd.tmpfiles.settings."10-media" = lib.genAttrs
            ([ incomplete ] ++ map (c: "${media.dirs.downloads}/${c}") [ "sonarr" "radarr" "lidarr" ])
            (_: {
                d = {
                    mode = "2775";
                    user = "root";
                    group = media.group;
                };
            });
    };
}
