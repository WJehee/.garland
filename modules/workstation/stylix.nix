# System and home stylix in one place
{ inputs, ... }: {
    flake.modules.nixos.workstation = { pkgs, lib, ... }: {
        imports = [ inputs.stylix.nixosModules.stylix ];
        stylix = {
            enable = true;
            autoEnable = false;
            # Stylix master still declares release 26.11 while nixos-unstable
            # and home-manager master moved to 27.05, so its release checks
            # warn on every evaluation. Setting this on the NixOS side also
            # silences the home-manager check, because the home-manager
            # integration inherits enableReleaseChecks from the system config.
            # TODO: remove once stylix/release.nix on master says 27.05
            # (https://github.com/nix-community/stylix/blob/master/stylix/release.nix);
            # no upstream issue tracks the bump yet.
            enableReleaseChecks = false;

            base16Scheme = "${pkgs.base16-schemes}/share/themes/nord.yaml";
            polarity = "dark";
            # Hosts set their own wallpaper on top of this fallback
            image = lib.mkDefault ../../wallpapers/default.jpg;
            targets = {
                plymouth.enable = true;
                grub = {
                    enable = true;
                    useWallpaper = true;
                };
                nixvim = {
                    enable = true;
                    transparentBackground = {
                        main = false;
                        signColumn = false;
                    };
                };

            };
            cursor = {
                name = "Bibata-Modern-Ice";
                package = pkgs.bibata-cursors;
                size = 24;
            };
            fonts = {
                sansSerif = {
                    package = pkgs.geist-font;
                    name = "Geist";
                };
                monospace = {
                    package = pkgs.nerd-fonts.geist-mono;
                    name = "Geist Mono";
                };
                emoji = {
                    package = pkgs.noto-fonts-color-emoji;
                    name = "Noto Color Emoji";
                };
            };
        };
    };

    flake.modules.homeManager.workstation = { lib, ... }: {
        stylix = {
            enable = true;
            autoEnable = true;
            targets = {
                hyprpaper.enable = lib.mkForce false;
                # Stylix's river target still sets
                # wayland.windowManager.river.settings, which home-manager
                # renamed to river-classic.settings, so autoEnable makes every
                # evaluation warn even though no host runs river.
                # TODO: drop this once stylix's modules/river/hm.nix targets
                # river-classic (https://github.com/nix-community/stylix/tree/master/modules/river);
                # no upstream issue tracks the rename yet.
                river.enable = false;
                librewolf.profileNames = [ "default" ];
            };
            opacity.terminal = 0.95;
        };
    };
}
