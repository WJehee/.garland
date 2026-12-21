# Nitrokey 3 as the SSH and commit-signing key.
#
# The key is a FIDO2 resident credential (ssh-keygen -t ed25519-sk -O resident)
# rather than an OpenPGP card key: an OpenPGP card refuses to sign or
# authenticate without a PIN, while a FIDO2 credential only asks for a touch.
# That also means no gpg-agent in the SSH path; ssh and ssh-keygen talk to the
# token directly through libfido2. The FIDO2 PIN exists only because the
# standard demands one for creating and listing resident credentials; daily
# use never asks for it.
#
# FIDO2 tokens do not store the private key, they store (for resident
# credentials) a handle that only the token can turn back into the key. ssh
# needs that handle as a file, so every machine enrolls once, with the token
# plugged in:
#   cd ~/.ssh && ssh-keygen -K
# which asks the PIN and writes id_ed25519_sk_rk_<username stored on the token>,
# the file everything below points at. The backup token holds its own credential
# under its own username; swapping it in means pointing `handle` at that file.
# Until a machine is enrolled, ssh falls back to its other identities and git/jj
# refuse to sign.
{ config, lib, ... }: let
    keys = import ../_ssh-keys.nix;
    handle = ".ssh/id_ed25519_sk_rk_wouter@nitrokey-1";
    # Desktop notification with summary "Nitrokey", the given body and an
    # optional urgency (low, normal or critical). All
    # touch notifications go through here and share one slot: the id of the
    # last one is kept in the runtime directory and the next one replaces it
    # instead of stacking a second popup on top. Two can legitimately follow
    # each other within seconds (several connections opened before the first
    # touch, signing followed by pushing), and only the latest one says
    # anything useful. A stale id is harmless: the notification daemon treats
    # a replacement for an id it no longer knows as a new notification.
    notify = pkgs: pkgs.writeShellScript "nitrokey-notify" ''
        slot="''${XDG_RUNTIME_DIR:-/tmp}/nitrokey-notification-id"
        previous=$(cat "$slot" 2>/dev/null)
        id=$(${lib.getExe pkgs.libnotify} --expire-time=15000 --print-id \
            ''${previous:+--replace-id="$previous"} ''${2:+--urgency="$2"} \
            Nitrokey "$1" 2>/dev/null) || exit 1
        { echo "$id" > "$slot"; } 2>/dev/null
        exit 0
    '';
    # Announce a pending touch: on the terminal when the calling process has
    # one, otherwise as a desktop notification (a GUI client or editor plugin
    # invoking git, a process without a controlling tty). Arguments: what the
    # touch is for, completing "Touch the Nitrokey to ..." (or empty), and an
    # optional detail.
    #
    # A sandboxed caller (Claude Code's bubblewrap, ../dev/claude-sandbox.nix)
    # gets a /dev without hidraw nodes but still reaches the session bus, so
    # it showed the touch prompt for a token it could never talk to, and the
    # operation then failed with nothing on screen saying why. The token is
    # recognised in sysfs, which bubblewrap leaves visible, by the Nitrokey
    # USB vendor id 20A0. When it is plugged in but none of its /dev nodes is
    # readable and writable, the announcement becomes a failure on stderr and
    # the desktop, and the exit status is 1. An unplugged token is left
    # alone: the caller may fall back to another identity, and libfido2
    # reports a missing device itself.
    #
    # The terminal write first returns to column 0 and erases the line: the
    # caller may have left an unterminated progress line on screen (jj prints
    # "Signing <id>" without a newline while signing on push and erases it
    # afterwards), and writing after it glued the message to that line.
    # Erasing it costs nothing, since the caller would have erased it anyway,
    # and jj's own erase then hits the empty line left behind.
    #
    # NITROKEY_ANNOUNCE=desktop skips the terminal. Callers set it when the
    # process holding the terminal redraws it: tack (`just update`) keeps a
    # live progress list on screen and its redraw wipes the line within
    # milliseconds, so the touch for a git+ssh pin went unannounced.
    announce = pkgs: pkgs.writeShellScript "nitrokey-announce" ''
        unreachable() {
            local dev uevent found=
            for dev in /sys/class/hidraw/*; do
                { uevent=$(< "$dev/device/uevent"); } 2>/dev/null || continue
                case $uevent in *HID_ID=????:000020A0:*) ;; *) continue ;; esac
                [ -r "/dev/''${dev##*/}" ] && [ -w "/dev/''${dev##*/}" ] && return 1
                found=1
            done
            [ -n "$found" ]
        }
        if unreachable; then
            msg="Nitrokey not reachable from this sandbox''${1:+, cannot $1}"
            echo "$msg''${2:+ ($2)}" >&2
            ${notify pkgs} "$msg''${2:+: $2}" critical || true
            exit 1
        fi
        msg="Touch the Nitrokey''${1:+ to $1}"
        { [ "''${NITROKEY_ANNOUNCE:-}" != desktop ] \
            && printf '\r\033[K%s\n' "$msg''${2:+ ($2)}" > /dev/tty; } 2>/dev/null \
            || ${notify pkgs} "$msg''${2:+: $2}" \
            || true
    '';
in {
    flake.modules.nixos.workstation.imports = [ config.flake.modules.nixos.nitrokey ];
    flake.modules.homeManager.workstation.imports = [ config.flake.modules.homeManager.nitrokey ];

    flake.modules.nixos.nitrokey = { pkgs, ... }: let
        # ssh announces a touch ("Confirm user presence for key ...") on
        # stderr only when stderr is a terminal. Otherwise it runs SSH_ASKPASS
        # with SSH_ASKPASS_PROMPT=none and the message as argument, and if
        # that is unset or missing the token just blinks unnoticed. jj is the
        # main victim: it captures git's stderr to parse progress, so the
        # touch for the push itself (after the one for signing) was never
        # shown. The askpass is also what ssh falls back to for passphrases
        # and host key confirmations without a terminal; there is no sane
        # way to answer those from here, so they fail like they did before,
        # just with a notification saying why.
        askpass = pkgs.writeShellScriptBin "nitrokey-askpass" ''
            if [ "$SSH_ASKPASS_PROMPT" = none ]; then
                exec ${announce pkgs} "" "$1"
            fi
            ${lib.getExe pkgs.libnotify} --expire-time=15000 ssh "No terminal to ask: $1" 2>/dev/null
            exit 1
        '';
        # When stderr is a terminal ssh prints the touch prompt there and
        # never consults the askpass, which is what happens during a deploy:
        # the prompt scrolls by in the middle of deploy-rs output, possibly
        # minutes after the command was typed. This Match exec runs before
        # every connection to a deploy node and sends a desktop notification,
        # unless the multiplexing master from modules/base/ssh.nix is alive,
        # in which case the connection needs no touch. The check uses
        # -F /dev/null so it does not read this config and re-trigger the
        # Match. The control socket path must stay in sync with ssh.nix.
        #
        # It only does so when its own stderr is a terminal. ssh hands its
        # stderr to Match exec commands unchanged, so this is the same test
        # ssh uses to choose between printing the prompt and running the
        # askpass. Without it, a connection whose stderr is captured was
        # announced twice: once from here and once from the askpass.
        touchNotify = pkgs.writeShellScript "nitrokey-touch-notify" ''
            [ -t 2 ] || exit 0
            ${pkgs.openssh}/bin/ssh -F /dev/null -S "$1" -O check x >/dev/null 2>&1 && exit 0
            NITROKEY_ANNOUNCE=desktop ${announce pkgs} "connect to $2"
            exit 0
        '';
        # Delivered through an Include rather than inline in extraConfig: a
        # Match block extends to the next Host or Match line, so inline it
        # would capture whatever another module appends after it (merge
        # order is not under our control), whereas a block in an included
        # file ends with that file.
        touchNotifyConfig = pkgs.writeText "nitrokey-touch-notify.conf" (lib.concatStrings
            (lib.mapAttrsToList (name: node: ''
                Match host ${name},${node.hostname} exec "${touchNotify} ~/.ssh/control-${name} ${name}"
            '') config.flake.deploy.nodes));
        # age-plugin-fido2-hmac waits for the touch without saying so, and
        # sops would not show it anyway: the plugin talks to sops over its
        # stdin and stdout. The wrapper announces the touch itself, only in
        # the identity-v1 state machine (decrypting). Encrypting goes through
        # recipient-v1 and needs no touch, and -g asks for its touches itself.
        # The wrapper cannot tell whether the file actually has a stanza for
        # the token: one encrypted only to host keys still gets the message
        # when sops happens to try this identity first.
        agePlugin = pkgs.writeShellScriptBin "age-plugin-fido2-hmac" ''
            if [ "''${1:-}" = "--age-plugin=identity-v1" ]; then
                ${announce pkgs} "decrypt secrets"
            fi
            exec ${lib.getExe pkgs.age-plugin-fido2-hmac} "$@"
        '';
    in {
        hardware.nitrokey.enable = true;
        services.pcscd.enable = true;

        environment.systemPackages = with pkgs; [
            pynitrokey
            nitrokey-app2
            libfido2
            askpass
            # sops finds age plugins as age-plugin-<name> on PATH.
            agePlugin
        ];

        # Editing secrets with the token instead of a key file. Each token
        # holds a FIDO2 credential whose hmac-secret output is an age X25519
        # key; its recipient (age1fido2-hmac1..., in .sops.yaml) embeds the
        # credential id, so decrypting needs no identity file, only this
        # "magic identity" that tells sops to ask the plugin, which then
        # asks the token. It is a constant printed by
        # `age-plugin-fido2-hmac -m` and contains nothing secret. sops also
        # still reads ~/.config/sops/age/keys.txt when present, so setting
        # this variable does not lock out a machine that has a key file.
        # Setting up a token: docs/nitrokey.adoc.
        environment.variables.SOPS_AGE_KEY = "AGE-PLUGIN-FIDO2-HMAC-1VE5KGMEJ945X6CTRM2TF76";

        # Offer the token's key for every connection. ssh-keygen -K does not
        # use one of the default identity names, so ssh has to be told.
        programs.ssh.extraConfig = ''
            IdentityFile ~/${handle}
            Include ${touchNotifyConfig}
        '';
        programs.ssh.enableAskPassword = true;
        # A path through /run/current-system rather than the store path:
        # SSH_ASKPASS is copied into every session at login, so a store path
        # kept running the askpass of the generation the session started on,
        # and changes to it only took effect in newly opened terminals.
        programs.ssh.askPassword = "/run/current-system/sw/bin/nitrokey-askpass";
    };

    # Sign git and jj commits with the token, on push rather than on commit
    # (see signPush below for git). Both point at the handle file
    # rather than the public key: ssh-keygen only consults ssh-agent when
    # given a public key, and the handle is never loaded into the agent.
    # jj signs on push instead of on every rewrite because each signature
    # needs a touch, and jj rewrites descendants constantly.
    flake.modules.homeManager.nitrokey = { config, lib, pkgs, ... }: let
        handlePath = "${config.home.homeDirectory}/${handle}";
        # The backup key is listed so its signatures verify should the
        # primary ever be replaced by it.
        allowedSigners = pkgs.writeText "allowed_signers" ''
            wouter@wouterjehee.com ${keys.nitrokey}
            wouter@wouterjehee.com ${keys.nitrokey-backup}
        '';
        # Unlike ssh, `ssh-keygen -Y sign` does not announce the touch at all
        # (its signing path has no notifier, so SSH_ASKPASS does not help
        # either), and git and jj capture its stderr anyway. This wrapper
        # announces the touch itself before handing over to ssh-keygen, and
        # stops there when the token is unreachable: signing always needs the
        # token, so there is nothing for ssh-keygen to fall back to.
        sshKeygen = pkgs.writeShellScriptBin "ssh-keygen-touch" ''
            if [ "$1" = "-Y" ] && [ "$2" = "sign" ]; then
                ${announce pkgs} "sign" || exit 1
            fi
            exec ${pkgs.openssh}/bin/ssh-keygen "$@"
        '';
        # `git sp [push args]`: push, first signing the tip commit when on
        # main. Git commits are not signed by default because every signature
        # costs a touch; only the commit that lands on main gets one, mirroring
        # jj's sign-on-push below.
        #
        # Why not a pre-push hook: the hook runs after git has fixed the
        # commits it is about to send, so amending there cannot change what is
        # pushed. It would also need a global core.hooksPath, which shadows
        # every repository's own .git/hooks (the devenv git-hooks included).
        #
        # The tip is only amended while no remote-tracking branch contains
        # it: amending a commit that was already pushed would rewrite
        # published history and the push would be rejected as non-fast-forward.
        signPush = pkgs.writeShellScript "git-sign-push" ''
            set -eu
            if [ "$(git symbolic-ref --quiet --short HEAD || true)" = main ] \
                && [ "$(git log -1 --format=%G? HEAD)" = N ] \
                && [ -z "$(git branch --remotes --contains HEAD)" ]; then
                git commit --amend --no-edit --no-verify --gpg-sign
            fi
            exec git push "$@"
        '';
    in {
        programs.git.settings = {
            gpg.format = "ssh";
            gpg.ssh.program = lib.getExe sshKeygen;
            gpg.ssh.allowedSignersFile = "${allowedSigners}";
            user.signingkey = handlePath;
            tag.gpgsign = true;
            alias.sp = "!${signPush}";
        };
        programs.jujutsu.settings = {
            signing = {
                backend = "ssh";
                key = handlePath;
                behavior = "drop";
                backends.ssh.program = lib.getExe sshKeygen;
                backends.ssh.allowed-signers = "${allowedSigners}";
            };
            revsets.git-sign-on-push = "~signed() & mine()";
        };
    };

    # FIDO2 LUKS unlock with the Nitrokey. Only the systemd initrd implements
    # fido2 unlocking, so importing this switches stage 1 to systemd.
    #
    # Per host, enroll the key into the LUKS header:
    #   systemd-cryptenroll --fido2-device=auto /dev/<luks-partition>
    # and tell the initrd to try it:
    #   boot.initrd.luks.devices.<name>.crypttabExtraOpts = [ "fido2-device=auto" ];
    flake.modules.nixos."nitrokey/luks" = {
        boot.initrd.systemd.enable = true;
        # make sure usb hid devices work before the unlock prompt
        boot.initrd.availableKernelModules = [ "usbhid" "hid_generic" ];
    };
}
