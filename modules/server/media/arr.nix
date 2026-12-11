{
    # The *arr automation layer: Prowlarr manages indexers and pushes them to
    # Sonarr (series), Radarr (movies) and Lidarr (music), which send grabs to
    # transmission and move finished downloads into the library. Bazarr fetches
    # subtitles for what Sonarr and Radarr imported.
    #
    # These are admin tools, so unlike Jellyfin they get no public virtual
    # host. They run in the VPN namespace of vpn.nix, and a proxy exposes
    # each one's default port on all host interfaces; the host firewall only
    # lets that through on tailscale0 (garland's tailscale module trusts that
    # interface). Reach them at http://<host>:<port> over
    # the tailnet: sonarr 8989, radarr 7878, lidarr 8686, prowlarr 9696,
    # bazarr 6767. Each app still enforces its own login.
    #
    # Root folders, the transmission download client, the Prowlarr
    # application entries and the connections to Seerr and Bazarr are added
    # by wiring.nix. What remains for the web UIs is adding indexers in
    # Prowlarr and choosing subtitle languages and providers in Bazarr.
    flake.modules.nixos.media = { lib, ... }: let
        media = import ./_lib.nix;
        # Everything that creates files or directories inside the library.
        libraryWriters = [ "sonarr" "radarr" "lidarr" "bazarr" ];

        # No login for requests from local addresses (this machine and private
        # ranges); anything else gets the login form. These apps refuse to run
        # without an authentication method, and before an account exists the
        # form cannot be passed at all. The firewall already keeps everyone
        # but the tailnet away from these ports. Whether tailscale's
        # 100.64.0.0/10 counts as local depends on the app version, so over
        # the tailnet the form may still appear: create the account under
        # Settings > General from the host itself. Rendered as
        # <APP>__AUTH__* environment variables, which override config.xml, so
        # changing these two settings in the web UI does not stick.
        auth = {
            method = "Forms";
            required = "DisabledForLocalAddresses";
        };
    in {
        services = {
            sonarr = {
                enable = true;
                group = media.group;
                settings.auth = auth;
            };
            radarr = {
                enable = true;
                group = media.group;
                settings.auth = auth;
            };
            lidarr = {
                enable = true;
                group = media.group;
                settings.auth = auth;
            };
            bazarr = {
                enable = true;
                group = media.group;
            };
            # Prowlarr only talks to indexers and to the other apps over HTTP
            # and never touches the library, so it keeps the nixpkgs default
            # of running under a dynamic user.
            prowlarr = {
                enable = true;
                settings.auth = auth;
            };
        };

        # UMask 0002 so directories come out 0775 and files 0664. The nixpkgs
        # units hardcode 0022 (hence mkForce), which makes the series and
        # movie folders Sonarr and Radarr create read-only for the group: then
        # Bazarr cannot save subtitles next to the video and Lidarr cannot
        # write into a folder another app created. The setgid bit on the
        # library handles ownership; this handles the mode.
        systemd.services = lib.genAttrs libraryWriters (_: {
            serviceConfig.UMask = lib.mkForce "0002";
        });
    };
}
