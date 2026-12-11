{
    # Jellyfin streams the movie, tv and music libraries. It is the one
    # user-facing service in the stack, so it gets a public caddy virtual host.
    flake.modules.nixos.media = { config, lib, pkgs, ... }: let
        media = import ./_lib.nix;
        cfg = config.services.jellyfin;

        # Libraries Jellyfin starts out with. Music is left out on purpose:
        # Navidrome serves it (navidrome.nix). `type` is Jellyfin's collection
        # type, which picks the metadata providers and how folders are parsed.
        libraries = [
            { name = "Movies"; type = "movies"; path = media.dirs.movies; }
            { name = "Shows"; type = "tvshows"; path = media.dirs.tv; }
        ];

        # Jellyfin has no config file or option for libraries; it keeps each
        # one as a directory under <dataDir>/root/default named after the
        # library, holding an empty <type>.collection marker and one .mblink
        # file per media folder whose only content is that folder's path
        # (LibraryManager.AddVirtualFolder and MbLinkShortcutHandler in the
        # Jellyfin source). Writing that layout before Jellyfin starts is
        # equivalent to adding the library in the dashboard, and works both
        # before and after the setup wizard, without an API key. Library
        # settings (options.xml) are left out, so Jellyfin uses its defaults
        # until they are changed in the dashboard.
        #
        # A library is only created when no existing library already points at
        # its path, so renaming it in the dashboard (which renames the
        # directory) does not bring back a duplicate. Deleting it does bring it
        # back on the next start; remove it from `libraries` instead.
        createLibraries = pkgs.writeShellApplication {
            name = "jellyfin-libraries";
            runtimeInputs = with pkgs; [ coreutils gnugrep ];
            text = ''
                root=${lib.escapeShellArg "${cfg.dataDir}/root/default"}
                mkdir -p "$root"
                ${lib.concatMapStrings (l: ''
                    if ! grep -qxsF ${lib.escapeShellArg l.path} "$root"/*/*.mblink; then
                        echo "adding library ${l.name}"
                        dir="$root"/${lib.escapeShellArg l.name}
                        mkdir -p "$dir"
                        touch "$dir/${l.type}.collection"
                        printf '%s' ${lib.escapeShellArg l.path} > "$dir/${baseNameOf l.path}.mblink"
                    fi
                '') libraries}
            '';
        };
    in {
        services.caddy.virtualHosts."jellyfin.${media.domain}".extraConfig = ''
            reverse_proxy http://localhost:8096
        '';

        services.jellyfin = {
            enable = true;
            group = media.group;
            # Hardware transcoding is left to the host, because the device and
            # method depend on its GPU: intel/amd hosts set
            # hardwareAcceleration = { enable = true; type = "vaapi"; device =
            # "/dev/dri/renderD128"; }, while nvenc on the nvidia host also
            # needs /dev/nvidia* added through
            # systemd.services.jellyfin.serviceConfig.DeviceAllow. Without it
            # Jellyfin transcodes in software, which works but is slow.
        };

        # The render node on /dev/dri is owned by the render group; without
        # this membership hardware transcoding fails with a permission error
        # even when the host enables it.
        # A separate ExecStartPre rather than preStart: the nixpkgs module's
        # preStart can `exit 0` early (forceEncodingConfig), which would skip
        # anything appended to it. Runs as the jellyfin user under the unit's
        # UMask 0077, so the files get the same owner and mode as the ones
        # Jellyfin writes itself.
        systemd.services.jellyfin.serviceConfig.ExecStartPre = [ (lib.getExe createLibraries) ];

        users.users.jellyfin.extraGroups = [ "video" "render" ];
        # Provides the mesa/VA-API user space drivers that transcoding needs.
        # mkDefault so a host's gpu module wins if it configures this itself.
        hardware.graphics.enable = lib.mkDefault true;
    };
}
