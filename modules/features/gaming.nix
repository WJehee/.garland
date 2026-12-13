{
    flake.modules.nixos.gaming = { pkgs, ... }: {
        programs = {
            # Also enables hardware.steam-hardware, the udev rules that give
            # the logged-in user access to Steam Controllers, the Steam Deck
            # and other pads Steam Input handles.
            steam = {
                enable = true;
                gamescopeSession.enable = true;
                # Selectable per game under Properties > Compatibility.
                extraCompatPackages = [ pkgs.proton-ge-bin ];
            };
            gamescope = {
                enable = true;
                # capSysNice stays off: it replaces `gamescope` with a
                # capability wrapper in /run/wrappers, and such wrappers
                # refuse to run inside Steam's bubblewrap sandbox (it sets
                # no_new_privs). A `gamescope ... -- %command%` launch option
                # then exits before the game starts. The cost is that
                # gamescope cannot raise its own scheduling priority.
                capSysNice = false;
            };
            gamemode.enable = true;
        };
        # gamemoded only applies the CPU governor and renice requests of
        # members of this group; for everyone else `gamemoderun` starts the
        # game without changing anything.
        users.users.wouter.extraGroups = [ "gamemode" ];
    };

    flake.modules.homeManager.gaming = { lib, ... }: {
        # Frametime and load overlay: `mangohud %command%` as a Steam launch
        # option, or `gamescope --mangoapp` inside gamescope.
        programs.mangohud.enable = true;

        wayland.windowManager.hyprland.settings = {
            config = {
                # 2 = variable refresh rate only while a window is fullscreen,
                # so the desktop does not flicker on monitors whose brightness
                # shifts with the refresh rate.
                misc.vrr = 2;
                # Only permits tearing; a window tears when it is fullscreen
                # and also carries the `immediate` rule below.
                general.allow_tearing = true;
            };
            # mkAfter for the same reason as the other feature modules: rules
            # must come after hyprland.nix's catch-all "tile everything" rule.
            window_rule = lib.mkAfter [
                {
                    # steam_app_<id> is the class Proton gives every game
                    # window; gamescope is the nested compositor itself.
                    match.class = "^(steam_app_.*|gamescope)$";
                    immediate = true;
                }
                {
                    # Elden Ring (Steam app id 1245620) reports "fullscreen" in
                    # its own settings but only opens a monitor-sized X11
                    # window, which Hyprland then tiles below the bar like any
                    # other window. Fullscreening it from the compositor side
                    # does not depend on what the game requests. The Easy
                    # Anti-Cheat splash shares the class, so it is fullscreened
                    # too for the few seconds it is shown.
                    match.class = "^steam_app_1245620$";
                    fullscreen = true;
                }
                {
                    # Cyberpunk 2077 (Steam app id 1091500) under Proton maps
                    # its window as a floating XWayland window partly
                    # off-screen, in both its "Fullscreen" and "Windowed
                    # Borderless" modes, and Wine then asks to leave
                    # fullscreen again, undoing `fullscreen = true` on its own.
                    # suppress_event makes Hyprland ignore the game's own
                    # fullscreen and maximize requests so the rule sticks. The
                    # REDlauncher runs under the same class, so the game
                    # window is singled out by its title.
                    match = {
                        class = "^steam_app_1091500$";
                        title = "^Cyberpunk 2077.*";
                    };
                    fullscreen = true;
                    suppress_event = "fullscreen maximize";
                }
            ];
        };

        # The `fullscreen` window rule above only applies when the window
        # maps, so a Cyberpunk window that loses fullscreen later (it did
        # after being moved to another workspace) cannot get it back: its own
        # requests are suppressed. Re-fullscreen it after every move instead.
        # The dispatch is deferred because one issued from inside the
        # move_to_workspace handler is undone by the rest of the move.
        wayland.windowManager.hyprland.extraLuaFiles."gaming.lua" = ''
            hl.on("window.move_to_workspace", function(w)
                if w.class == "steam_app_1091500" and w.title:match("^Cyberpunk 2077") then
                    local target = "address:" .. w.address
                    hl.timer(function()
                        hl.dispatch(hl.dsp.window.fullscreen({ action = "set", window = target }))
                    end, { timeout = 100, type = "oneshot" })
                end
            end)
        '';
    };
}
