# Herdr (https://herdr.dev), the terminal multiplexer the agents of
# ./agents.nix run side by side in, plus two helpers that drive it over its
# socket CLI:
#
# - herdr-dictate toggles speech input: the first call starts recording from
#   the default PipeWire source, the second stops it, after which it is
#   transcribed locally with whisper.cpp. Where the text goes depends on how
#   recording started:
#   - plain: typed into the herdr pane that was focused, without pressing
#     Enter, so it can be reviewed first. Bound to prefix+d inside herdr
#     (ctrl+b, then d) and to mod+shift+d in Hyprland.
#   - --dispatch: submitted as a prompt to the dispatcher, a Claude session
#     named `dispatch` in its own herdr workspace that hands each task to the
#     right project's session (see the Herdr section of the global CLAUDE.md
#     in ./llm.nix). The dispatcher is started on first use. Bound to mod+d
#     in Hyprland, so a task can be delegated from any window.
# - herdr-show <target> | --none moves one project's pane into the dispatch
#   workspace, below the dispatcher at two thirds of the height for the
#   portrait monitor herdr lives on; the dispatcher switches it on request.
# - herdr-dev [--no-focus] [dir] [command...] opens a workspace for a
#   project: the command on the left, a shell on the right, both in dir.
#   Without a command, claude is started as a herdr agent named after dir.
#
# For herdr-dictate, the target is resolved when recording starts, not when it stops, so moving
# focus while speaking does not send the text somewhere else. Pressing either
# binding stops a running recording, whichever binding started it.
{
    flake.modules.homeManager.dev = { config, lib, pkgs, ... }: let
        models = {
            # English-only small model, 5-bit quantized (about 180 MB). The
            # .en models are more accurate than the multilingual ones of the
            # same size for English, which is what the agents get prompted
            # in. Fast enough on an iGPU, but misses words in normal speech.
            "small.en" = pkgs.fetchurl {
                url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en-q5_1.bin";
                hash = "sha256-v9/0iU3Ldrv2R9ViY+oqlmRUI/FmkXb0hEob+OR4rTA=";
            };
            # large-v3 with the decoder cut from 32 to 4 layers: close to
            # large-v3 accuracy at several times its speed, about a second
            # per dictation on a discrete GPU but several on an iGPU. It is
            # multilingual; `-l en` below pins it to English. 8-bit (about
            # 870 MB) rather than 5-bit, since dedicated VRAM has room for
            # it and it loses less accuracy.
            "large-v3-turbo" = pkgs.fetchurl {
                url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q8_0.bin";
                hash = "sha256-MX62nBFnPJ3h4fDUWbJTmZgE7HGsTCPBfs9fviTiWaE=";
            };
        };
        model = models.${config.herdr.dictationModel};

        # Words the small model reliably mishears ("her dear", "JJ" as
        # "Jay Jay"). They are passed to whisper as its initial prompt, which
        # biases decoding towards these spellings; the names of the project
        # directories are appended at runtime so the dispatcher gets project
        # names it can match.
        vocabulary = "herdr, jj, Jujutsu, NixOS, Nix flake, devenv, Hyprland, Claude, garland, justfile, secretspec, sops";

        # Appended to the dispatcher's system prompt. It must reach herdr as
        # one line (hence the lib.trim where it is used): herdr types the
        # agent command into the pane's shell and rejects any argument with
        # a newline as invalid_agent_argument. The general delegation
        # procedure lives in the global CLAUDE.md, which every session reads;
        # this only adds what is specific to being the voice entry point.
        dispatchPrompt = ''
            You are the dispatcher. The user's prompts reach you as voice transcriptions from whisper.cpp, sent while they are working in another window and not watching this session. Expect misheard words, especially project names: match them against the directories in ~/Projects and ~/.garland. Do not do project work yourself; hand every task to that project's herdr session as described in the Herdr section of CLAUDE.md. If the project or the task is ambiguous, ask instead of guessing. After handing off, reply with a single line naming the project and the task. The user keeps herdr on the dispatch workspace, so never run herdr workspace focus, and open new project workspaces with herdr-dev --no-focus followed by the project directory. Below you, the dispatch workspace shows one project session at a time: run herdr-show followed by the project's agent name or workspace label right after handing a task off, and whenever the user asks to see, show, open or read something; herdr-show --none leaves only you. herdr-show moves the real pane, so pane ids change; address project sessions by their agent name, which herdr-dev sets to the lowercased project directory name.
        '';

        herdr-dictate = pkgs.writeShellApplication {
            name = "herdr-dictate";
            # Vulkan runs on both the nvidia and the intel hosts, unlike
            # CUDA, and ggml falls back to the CPU without a Vulkan device
            runtimeInputs = [ pkgs.herdr pkgs.whisper-cpp-vulkan pkgs.pipewire pkgs.jq pkgs.coreutils pkgs.findutils pkgs.util-linux pkgs.gnused pkgs.libnotify pkgs.glib pkgs.wl-clipboard ];
            text = ''
                state="''${XDG_RUNTIME_DIR:-/tmp}/herdr-dictate"
                mkdir -p "$state"
                audio="$state/audio.wav"
                projects="$HOME/Projects"

                # A desktop notification rather than a herdr toast, since
                # the Hyprland binding fires while herdr may not be visible.
                # Each one replaces the previous, so "Recording" turns into
                # "Transcribing" instead of stacking up. Progress messages
                # never expire, since recording can outlast the daemon's
                # default timeout, and are closed once the dictation is
                # done; outcomes pass a timeout in ms and disappear on their
                # own.
                notify() {
                    local id=0
                    [[ -f "$state/notification" ]] && id=$(<"$state/notification")
                    notify-send -a herdr-dictate -p -r "$id" -t "''${2:-0}" "Dictation" "$1" > "$state/notification" 2>/dev/null || true
                }

                dismiss() {
                    [[ -f "$state/notification" ]] || return 0
                    gdbus call --session --dest org.freedesktop.Notifications \
                        --object-path /org/freedesktop/Notifications \
                        --method org.freedesktop.Notifications.CloseNotification \
                        "$(<"$state/notification")" >/dev/null 2>&1 || true
                    rm -f "$state/notification"
                }

                # Keeps a transcript that could not be delivered, so a long
                # dictation is never lost to a busy or missing dispatcher.
                # Shown longer than a success, since it asks for action.
                keep() {
                    printf '%s' "$1" | wl-copy
                    notify "$2. The transcript is on the clipboard." 15000
                }

                # Makes sure an agent named `dispatch` is running. The agent
                # name is cleared when claude exits, so the dispatcher's pane
                # is remembered separately and claude restarted in it, rather
                # than opening another dispatch workspace every time.
                ensure_dispatcher() {
                    herdr agent get dispatch >/dev/null 2>&1 && return 0

                    local pane=""
                    if [[ -f "$state/dispatch-pane" ]]; then
                        pane=$(<"$state/dispatch-pane")
                        herdr pane get "$pane" >/dev/null 2>&1 || pane=""
                    fi
                    if [[ -z "$pane" ]]; then
                        pane=$(herdr workspace create --cwd "$projects" --label dispatch --no-focus \
                            | jq -er '.result.root_pane.pane_id')
                        printf '%s' "$pane" > "$state/dispatch-pane"
                    fi

                    # agent start needs the shell at its prompt, which a just
                    # created pane may not have reached yet, so retry for a
                    # few seconds before giving up.
                    local _
                    for _ in $(seq 10); do
                        if herdr agent start dispatch --kind claude --pane "$pane" --timeout 60000 \
                            -- --append-system-prompt ${lib.escapeShellArg (lib.trim dispatchPrompt)} \
                            >/dev/null 2>>"$state/dispatch.log"; then
                            return 0
                        fi
                        herdr agent get dispatch >/dev/null 2>&1 && return 0
                        sleep 0.5
                    done
                    return 1
                }

                # One dictation, from recording to delivery, run detached by
                # the key press that starts it. The second key press only
                # signals the recorder; this then transcribes and delivers.
                session() {
                    local target=$1 rec ensure dirs text err
                    # An unexpected failure would otherwise leave "Recording"
                    # or "Transcribing" on screen indefinitely.
                    trap dismiss ERR

                    # whisper.cpp expects 16 kHz mono
                    rm -f "$audio"
                    pw-record --rate 16000 --channels 1 --format s16 "$audio" &
                    rec=$!
                    echo "$rec" > "$state/pid"
                    wait "$rec" || true
                    rm -f "$state/pid"

                    # Starting claude takes a few seconds, so a missing
                    # dispatcher is brought up while whisper runs.
                    if [[ "$target" == dispatch ]]; then
                        ensure_dispatcher &
                        ensure=$!
                    fi

                    notify "Transcribing"
                    dirs=$(find "$projects" -mindepth 1 -maxdepth 1 -type d -not -name '.*' -printf '%f, ' 2>/dev/null || true)
                    # whisper marks silence and noise with bracketed tags
                    # such as [BLANK_AUDIO], which should not be typed
                    text=$(whisper-cli -m ${model} -l en -nt -np -f "$audio" \
                            --prompt "${vocabulary}, ''${dirs%, }" 2>/dev/null \
                        | sed -e 's/\[[^]]*\]//g' | tr -s '\n ' '  ' | sed -e 's/^ *//' -e 's/ *$//')
                    rm -f "$audio"

                    if [[ -z "$text" ]]; then
                        notify "No speech recognized" 5000
                        exit 0
                    fi

                    if [[ "$target" != dispatch ]]; then
                        herdr pane send-text "$target" "$text" >/dev/null
                        dismiss
                        exit 0
                    fi

                    if ! wait "$ensure"; then
                        keep "$text" "Could not start the dispatcher, see $state/dispatch.log"
                        exit 1
                    fi
                    # agent prompt refuses, before sending anything, when the
                    # dispatcher is at an approval or question dialog, where
                    # the text and Enter would otherwise answer the dialog. A
                    # dispatcher that is busy working takes the prompt, since
                    # Claude Code queues messages sent during a turn.
                    if err=$(herdr agent prompt dispatch "$text" 2>&1 >/dev/null); then
                        notify "Sent to dispatcher: $text" 8000
                    elif [[ $(jq -r '.error.code // empty' <<<"$err" 2>/dev/null) == agent_blocked ]]; then
                        keep "$text" "The dispatcher is waiting for an answer"
                    else
                        keep "$text" "Sending to the dispatcher failed"
                        exit 1
                    fi
                }

                if [[ "''${1:-}" == __session ]]; then
                    session "$2"
                    exit 0
                fi

                # A second press while recording stops it. SIGINT, not
                # SIGTERM: pw-record only writes the final WAV header sizes
                # on a clean shutdown.
                if [[ -f "$state/pid" ]] && kill -0 "$(<"$state/pid")" 2>/dev/null; then
                    kill -INT "$(<"$state/pid")"
                    exit 0
                fi

                if ! herdr workspace list >/dev/null 2>&1; then
                    notify "herdr is not running" 5000
                    exit 1
                fi
                if [[ "''${1:-}" == --dispatch ]]; then
                    target=dispatch
                elif ! target=$(herdr pane current 2>/dev/null | jq -er '.result.pane.pane_id'); then
                    notify "No focused herdr pane" 5000
                    exit 1
                fi

                if [[ "$target" == dispatch ]]; then
                    notify "Recording for the dispatcher, press again to stop"
                else
                    notify "Recording, press again to stop"
                fi
                # setsid detaches the session from herdr's process group (the
                # prefix+d binding), so it outlives this script; as a
                # background job it is not a group leader, so setsid execs in
                # place. $0 is this script's own store path.
                setsid "$0" __session "$target" </dev/null >/dev/null 2>&1 &
            '';
        };

        herdr-dev = pkgs.writeShellApplication {
            name = "herdr-dev";
            runtimeInputs = [ pkgs.herdr pkgs.jq pkgs.coreutils ];
            text = ''
                # --no-focus leaves the herdr window where it is; the
                # dispatcher uses it so the user keeps seeing the dispatcher.
                focus=--focus
                if [[ "''${1:-}" == --no-focus ]]; then
                    focus=--no-focus
                    shift
                fi
                dir=$(realpath "''${1:-.}")
                shift || true

                ws=$(herdr workspace create --cwd "$dir" --label "$(basename "$dir")" "$focus")
                agent=$(jq -er '.result.root_pane.pane_id' <<<"$ws")
                herdr pane split "$agent" --direction right --cwd "$dir" --no-focus >/dev/null

                if [[ $# -gt 0 ]]; then
                    herdr pane run "$agent" "$*" >/dev/null
                    exit 0
                fi

                # claude is started as a herdr agent named after the project
                # directory, in herdr's name format ([a-z][a-z0-9_-]{0,31}).
                # herdr-show moves panes between workspaces, which gives
                # them new pane ids, while an agent name follows the agent;
                # so the dispatcher addresses project sessions by name.
                name=$(printf '%s' "$(basename "$dir")" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9_-' '-')
                [[ "$name" =~ ^[a-z] ]] || name="p-$name"
                name=''${name:0:32}
                # The name is taken when the project already has a session
                # elsewhere; agent start also needs the new pane's shell at
                # its prompt, which it may not have reached yet.
                if ! herdr agent get "$name" >/dev/null 2>&1; then
                    for _ in $(seq 10); do
                        if herdr agent start "$name" --kind claude --pane "$agent" >/dev/null 2>&1; then
                            echo "herdr-dev: started claude as agent $name in $agent"
                            exit 0
                        fi
                        sleep 0.5
                    done
                fi
                # Unnamed fallback, unless an attempt above did start claude
                # and only its readiness check failed: typing `claude` into
                # it would send that word as a prompt.
                if [[ $(herdr pane get "$agent" | jq -r '.result.pane.agent // empty') == "" ]]; then
                    herdr pane run "$agent" claude >/dev/null
                fi
                echo "herdr-dev: started claude without an agent name in $agent"
            '';
        };

        # Shows one project pane in the dispatch workspace, below the
        # dispatcher at two thirds of the height (the user's herdr window is
        # on a portrait monitor), by moving the real pane there with `herdr
        # pane move`; the pane shown before goes back to its own workspace.
        #
        # In the context of herdr showing one workspace per window, facing
        # the need to read a project session next to the dispatcher, we
        # chose moving the real pane over mirroring its screen into a pane
        # (`pane read` in a redraw loop, tried first) to get scrolling,
        # typing and correct rendering, accepting that the pane's id changes
        # on every move and that it is missing from its own workspace while
        # shown.
        #
        # No state is stored: the pane shown is whatever pane besides the
        # dispatcher is in the dispatch workspace, and its home is the
        # workspace labelled like its working directory, which is how
        # herdr-dev labels workspaces. The dispatcher runs this inside
        # Claude Code's sandbox, where only the herdr socket is reachable.
        herdr-show = pkgs.writeShellApplication {
            name = "herdr-show";
            runtimeInputs = [ pkgs.herdr pkgs.jq pkgs.coreutils ];
            text = ''
                die() { echo "herdr-show: $*" >&2; exit 1; }

                if [[ $# -ne 1 ]]; then
                    echo "usage: herdr-show <agent name | workspace label or id | pane id>" >&2
                    echo "       herdr-show --none" >&2
                    exit 2
                fi

                dispatcher=$(herdr agent get dispatch 2>/dev/null | jq -er '.result.agent | "\(.pane_id) \(.tab_id)"') \
                    || die "the dispatcher is not running"
                read -r dispatcher dtab <<<"$dispatcher"
                dws=''${dispatcher%%:*}

                send_home() {
                    local pane=$1 label home anchor tab moved
                    label=$(herdr pane get "$pane" | jq -er '.result.pane.cwd | split("/") | last')
                    home=$(herdr workspace list \
                        | jq -r --arg l "$label" 'first(.result.workspaces[] | select(.label == $l)) | .workspace_id')
                    if [[ -z "$home" ]]; then
                        herdr pane move "$pane" --new-workspace --label "$label" --no-focus >/dev/null
                        return 0
                    fi
                    read -r anchor tab < <(herdr pane list --workspace "$home" \
                        | jq -er '.result.panes[0] | "\(.pane_id) \(.tab_id)"')
                    moved=$(herdr pane move "$pane" --tab "$tab" --target-pane "$anchor" --split right --no-focus \
                        | jq -er '.result.move_result.pane.pane_id')
                    # A move can only split right or down, while herdr-dev
                    # keeps the agent on the left of its shell.
                    herdr pane swap --source-pane "$moved" --target-pane "$anchor" >/dev/null
                }

                send_all_home() {
                    local guest
                    for guest in $(herdr pane list --workspace "$dws" \
                            | jq -r --arg d "$dispatcher" '.result.panes[] | select(.pane_id != $d) | .pane_id'); do
                        send_home "$guest"
                    done
                }

                if [[ "$1" == --none ]]; then
                    send_all_home
                    echo "herdr-show: showing only the dispatcher"
                    exit 0
                fi

                # A pane id, a live agent name, or a workspace id or label
                # (case-insensitive). A workspace resolves to its first pane
                # running an agent, which in a herdr-dev workspace is the
                # claude pane, else to its first pane.
                q=$1
                if [[ "$q" =~ ^w[0-9]+:p[0-9]+$ ]]; then
                    target=$q
                elif target=$(herdr agent get "$q" 2>/dev/null | jq -er '.result.agent.pane_id'); then
                    :
                elif ws=$(herdr workspace list | jq -er --arg q "''${q,,}" \
                        'first(.result.workspaces[] | select(.workspace_id == $q or ((.label // "") | ascii_downcase) == $q)) | .workspace_id'); then
                    target=$(herdr pane list --workspace "$ws" \
                        | jq -er 'first(.result.panes[] | select(.agent != null)) // .result.panes[0] | .pane_id')
                else
                    die "nothing called '$q'; give an agent name, workspace label or id, or pane id"
                fi

                if [[ "$target" == "$dispatcher" ]]; then
                    die "that is the dispatcher itself"
                fi
                if [[ "''${target%%:*}" == "$dws" ]]; then
                    echo "herdr-show: $q is already shown"
                    exit 0
                fi

                send_all_home
                # 0.33 is the share of the split the dispatcher keeps.
                herdr pane move "$target" --tab "$dtab" --target-pane "$dispatcher" \
                    --split down --ratio 0.33 --no-focus >/dev/null
                echo "herdr-show: showing $q below the dispatcher"
            '';
        };

        hyprBind = key: command: { _args = [
            (lib.generators.mkLuaInline ''mainMod .. " + ${key}"'')
            (lib.generators.mkLuaInline ''hl.dsp.exec_cmd("${command}")'')
        ]; };
    in {
        # Set per host, since the right size depends on the GPU: hosts with
        # a discrete GPU take large-v3-turbo.
        options.herdr.dictationModel = lib.mkOption {
            type = lib.types.enum (builtins.attrNames models);
            default = "small.en";
            description = "whisper.cpp model herdr-dictate transcribes with.";
        };

        config = {
            home.packages = [ pkgs.herdr herdr-dictate herdr-dev herdr-show ];

            # Merges into the binds of modules/workstation/hyprland/hyprland.nix,
            # whose Lua config defines mainMod. Inert on hosts without Hyprland.
            wayland.windowManager.hyprland.settings.bind = [
                (hyprBind "SHIFT + D" (lib.getExe herdr-dictate))
                (hyprBind "D" "${lib.getExe herdr-dictate} --dispatch")
            ];

            # In the context of a declarative home, facing herdr's settings UI
            # and `herdr config reset-keys` writing to config.toml, we chose a
            # read-only store symlink to keep keybindings and theme in this
            # repo, accepting that changes made from inside herdr fail and have
            # to be made here instead. Reload after a switch with prefix+shift+r.
            #
            # force, because herdr writes config.toml itself (on first launch,
            # from the settings UI) and may replace the symlink with a regular
            # file, which would otherwise fail every later activation with
            # "would be clobbered". Whatever herdr wrote there is discarded.
            xdg.configFile."herdr/config.toml".force = true;
            xdg.configFile."herdr/config.toml".source = (pkgs.formats.toml {}).generate "herdr-config.toml" {
                # The onboarding writes its choice back to this file
                onboarding = false;
                # Follows the terminal palette, so stylix colours herdr too
                theme.name = "terminal";
                # In-app toasts only: herdr lives on its own monitor, so agent
                # progress is checked by looking there rather than by desktop
                # popups.
                ui.toast.delivery = "herdr";
                keys.command = [
                    {
                        key = "prefix+d";
                        type = "shell";
                        command = lib.getExe herdr-dictate;
                    }
                ];
            };
        };
    };
}
