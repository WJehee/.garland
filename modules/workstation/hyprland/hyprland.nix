{
    flake.modules.homeManager.hyprland = { config, lib, ... }:
    let
        inherit (lib.generators) mkLuaInline;
        inherit (lib) range;

        # `mainMod .. " + <combo>"` -- key combo prefixed with the main modifier
        mod = combo: mkLuaInline ''mainMod .. " + ${combo}"'';
        # raw Lua expression (dispatcher call, etc.)
        raw = expr: mkLuaInline expr;

        # hl.bind(keys, dispatch[, opts])
        bind = keys: dispatch: { _args = [ keys dispatch ]; };
        bindOpt = keys: dispatch: opts: { _args = [ keys dispatch opts ]; };

        # workspace 10 lives on the `0` key
        wsKey = n: if n == 10 then "0" else toString n;
    in {
        # Auto-mount removable media on insert (backend enabled in
        # workstation). Network and bluetooth are handled by noctalia's own
        # bar widgets, so no nm-applet / blueman-applet, and no tray icon
        # here either: the bar's tray is kept for KeePassXC alone.
        services.udiskie = {
            enable = true;
            automount = true;
            notify = true;
            tray = "never";
        };

        wayland.windowManager.hyprland = {
            enable = true;
            systemd.enable = true;
            configType = "lua";
            settings = {
                # local mainMod = "SUPER"
                mainMod = { _var = "SUPER"; };

                # Static keyword sections -> hl.config({ ... })
                config = {
                    general = {
                        gaps_in = 0;
                        gaps_out = 0;
                        border_size = 2;
                        layout = "master";
                        # Drag the edge between two tiles to resize them; the
                        # grab zone reaches 30px into the windows so the 2px
                        # border itself is not the target
                        resize_on_border = true;
                        extend_border_grab_area = 30;
                    };
                    input = {
                        kb_layout = "us";
                        kb_variant = "";
                        kb_model = "";
                        kb_options = "eurosign:e,caps:escape";
                        kb_rules = "";

                        follow_mouse = 2;

                        touchpad = {
                            natural_scroll = false;
                        };
                        sensitivity = 0; # -1.0 - 1.0, 0 means no modification.
                    };
                    decoration = {
                        rounding = 5;
                        shadow = {
                            enabled = true;
                            range = 4;
                            render_power = 3;
                        };
                    };
                    animations = {
                        enabled = true;
                    };
                    misc = {
                        # Font for Hyprland's own prompts and error banners
                        font_family = config.stylix.fonts.monospace.name;
                        disable_hyprland_logo = true;
                        disable_splash_rendering = true;
                        mouse_move_focuses_monitor = false;
                        middle_click_paste = false;
                    };
                    ecosystem = {
                        no_update_news = true;
                    };
                    # Software cursors: with hardware cursor planes the pointer
                    # vanishes shortly after it stops moving and flickers now
                    # and then (first seen on wisteria, an RTX 3060 on the nouveau driver).
                    cursor.no_hardware_cursors = 1;
                };

                # hl.curve("myBezier", { type = "bezier", points = { ... } })
                curve = {
                    _args = [
                        "myBezier"
                        { type = "bezier"; points = [ [ 0.05 0.9 ] [ 0.1 1.05 ] ]; }
                    ];
                };

                # hl.animation({ ... }) per leaf
                animation = [
                    { leaf = "windows"; enabled = true; speed = 7; bezier = "myBezier"; }
                    { leaf = "windowsOut"; enabled = true; speed = 7; bezier = "default"; style = "popin 80%"; }
                    { leaf = "border"; enabled = true; speed = 10; bezier = "default"; }
                    { leaf = "borderangle"; enabled = true; speed = 8; bezier = "default"; }
                    { leaf = "fade"; enabled = true; speed = 7; bezier = "default"; }
                    # turn off workspace animations
                    { leaf = "workspaces"; enabled = false; speed = 6; bezier = "default"; }
                ];

                # hl.env("NAME", "value")
                env = [
                    { _args = [ "XCURSOR_SIZE" "24" ]; }
                    { _args = [ "MOZ_ENABLE_WAYLAND" "1" ]; }
                    # Nixpkgs-wrapped Chromium/Electron apps (spotify, chromium,
                    # ...) run natively on Wayland instead of XWayland, so their
                    # dialogs (e.g. file pickers) are placed by Hyprland on the
                    # focused monitor instead of at X11 coordinates on the
                    # primary output.
                    { _args = [ "NIXOS_OZONE_WL" "1" ]; }
                    { _args = [ "_JAVA_AWT_WM_NONREPARENTING" "1" ]; }
                ];

                # hl.bind(keys, dispatcher[, opts])
                bind =
                    [
                        (bind (mod "F") (raw ''hl.dsp.exec_cmd("$BROWSER")''))                                          # Open browser
                        (bind (mod "Return") (raw ''hl.dsp.exec_cmd("$TERMINAL")''))                                    # Open terminal
                        (bind (mod "SHIFT + Return") (raw ''hl.dsp.exec_cmd("noctalia msg panel-toggle launcher")''))  # Application launcher
                        (bind (mod "Q") (raw "hl.dsp.window.close()"))                                                  # Kill focused window
                        (bind (mod "SHIFT + L") (raw ''hl.dsp.exec_cmd("noctalia msg session lock")''))                 # Lock screen immediately
                        (bind (mod "M") (raw ''hl.dsp.exec_cmd("noctalia msg volume-mute")''))                          # Mute toggle (with OSD)

                        # Move focus with mainMod + h j k l
                        (bind (mod "L") (raw ''hl.dsp.focus({ direction = "right" })''))
                        (bind (mod "H") (raw ''hl.dsp.focus({ direction = "left" })''))
                        (bind (mod "K") (raw ''hl.dsp.focus({ direction = "up" })''))
                        (bind (mod "J") (raw ''hl.dsp.focus({ direction = "down" })''))

                        # Master layout: swap the focused window into the master tile
                        (bind (mod "SHIFT + M") (raw ''hl.dsp.layout("swapwithmaster")''))

                        # Hacking stuff -- [[ ]] keeps the embedded "\n" literal for tr
                        (bind (mod "SHIFT + W") (raw ''hl.dsp.exec_cmd([[find $(wordlists_path) | wofi -i --dmenu -M fuzzy | tr --delete "\n" | wl-copy]])''))

                        # Move/resize windows with mainMod + LMB/RMB and dragging
                        (bindOpt (mod "mouse:272") (raw "hl.dsp.window.drag()") { mouse = true; })
                        (bindOpt (mod "mouse:273") (raw "hl.dsp.window.resize()") { mouse = true; })
                    ]
                    # Switch workspaces with mainMod + [0-9]
                    ++ map (n: bind (mod (wsKey n)) (raw "hl.dsp.focus({ workspace = ${toString n} })")) (range 1 10)
                    # Move active window to a workspace with mainMod + SHIFT + [0-9]
                    ++ map (n: bind (mod ("SHIFT + " + wsKey n)) (raw "hl.dsp.window.move({ workspace = ${toString n} })")) (range 1 10);

                # Autostart -> hl.on("hyprland.start", function() ... end)
                on = {
                    _args = [
                        "hyprland.start"
                        (mkLuaInline ''
                            function()
                                -- noctalia and udiskie run as systemd user services bound to
                                -- graphical-session.target so they survive the
                                -- hyprland-session.target restart that systemd.enable triggers at
                                -- startup; processes exec'd directly here would be killed by it.
                                hl.exec_cmd("hyprpaper")
                                hl.exec_cmd("systemctl --user start hyprpolkitagent")
                            end
                        '')
                    ];
                };

                # hl.window_rule({ ... })
                window_rule = [
                    # Tile everything; per-window float rules must come after this one
                    {
                        match = { class = ".*"; };
                        float = false;
                    }
                    # Menus, dropdowns and tooltips of X11 apps (vlc) are
                    # override-redirect windows that request floating; tiling
                    # them breaks them. They cannot be singled out by title
                    # (vlc titles its menu popups "vlc", not ""), so keep every
                    # float-requesting window floating. The same goes for
                    # Wayland dialogs (child toplevels, e.g. the spotify file
                    # picker). Since 0.55 rules match after the requested float
                    # state is set, so the float match works at map time.
                    # Wayland tool windows (gimp) and normal X11 windows
                    # (hex-kit's Tool Box) request no floating and stay tiled
                    # by the rule above.
                    {
                        match = { float = true; };
                        float = true;
                    }
                    # GTK file choosers (librewolf's own dialog, and the portal
                    # one other apps get) restore a remembered size that can
                    # exceed the monitor, pushing the Cancel/Save buttons off
                    # screen. Force a size that always fits. Firefox-based
                    # browsers use their native GTK dialog (not the portal)
                    # outside flatpak, so their dialogs carry the browser's
                    # class and can only be told apart by the English titles
                    # Firefox and GTK give them; add titles here when a picker
                    # slips through (check with `hyprctl activewindow`).
                    {
                        match = {
                            float = true;
                            title = "^(Save As|Save File|Save Image|Open File|Open Files|File Upload|Enter name of file to save to.*|Select (a )?(Folder|File).*|Choose .*(Folder|Directory|File).*)$";
                        };
                        size = "monitor_w*0.5 monitor_h*0.6";
                        center = true;
                    }
                    {
                        match = { class = "xdg-desktop-portal-gtk"; };
                        float = true;
                        size = "monitor_w*0.5 monitor_h*0.6";
                        center = true;
                    }
                    # wofi (still used as dmenu for the wordlist picker) floats
                    # centered above the tiled windows
                    {
                        match = { class = "wofi"; };
                        float = true;
                        center = true;
                        border_size = 0;
                        stay_focused = true;
                    }
                    # The polkit password prompt (e.g. KeePassXC quick unlock
                    # after the database locks) maps while the requesting app
                    # still holds focus, which takes it right back, so typing
                    # went to the app instead of the prompt. stay_focused pins
                    # focus to the prompt until it closes. The regex also
                    # covers the org.hyprland.hyprpolkitagent app id, since
                    # the class string differs between hyprpolkitagent
                    # releases.
                    {
                        match = { class = "(org\\.hyprland\\.)?hyprpolkitagent"; };
                        float = true;
                        center = true;
                        stay_focused = true;
                    }
                ];
            };
        };
    };
}
