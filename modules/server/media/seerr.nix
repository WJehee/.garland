# Seerr (formerly Jellyseerr) is the request front end: users log in with
# their Jellyfin account, search for a movie or series, and the request is
# forwarded to Radarr or Sonarr.
#
# Secrets, add with `just secrets <host>`:
#   jellyfin-admin-password: the password of the Jellyfin administrator
#                            (`jellyfinAdmin` below), chosen by you (keep a
#                            copy in KeePass, it is the Jellyfin and Seerr
#                            admin login). Only used once, to finish the
#                            Jellyfin startup wizard and to sign Seerr in to
#                            Jellyfin; changing it here later does not change
#                            the Jellyfin password, so after the first start
#                            change both together in the Jellyfin dashboard.
{
    flake.modules.nixos.media = { config, lib, pkgs, ... }: let
        media = import ./_lib.nix;
        jellyfinPort = 8096;
        seerrPort = config.services.seerr.port;

        # The admin account shared by the whole media stack. Created by the
        # Jellyfin startup wizard below on a fresh install (on wisteria it was
        # created by hand before this script existed, so the name must match
        # that account), and the account that becomes Seerr's admin, since
        # Seerr makes the first Jellyfin user to sign in its administrator.
        jellyfinAdmin = "wouter";

        # Takes Jellyfin and Seerr through their first-run wizards over their
        # HTTP APIs, which is the only way to configure either: Seerr can only
        # be connected to Jellyfin by signing in to it as a Jellyfin
        # administrator, after which Seerr creates its own Jellyfin API key
        # (POST /api/v1/auth/jellyfin in Seerr's routes/auth). Each wizard is
        # skipped once it reports itself complete, so the unit is safe to run
        # on every boot and changes made later in the web UIs survive.
        #
        # Seerr talks to Jellyfin over localhost; the public jellyfin virtual
        # host is set as its external address, which is what the "Play on
        # Jellyfin" links that users click point to. Every library Jellyfin
        # has at this point (jellyfin.nix creates them before Jellyfin
        # starts) is enabled for Seerr's availability scans.
        script = pkgs.writeShellApplication {
            name = "seerr-jellyfin";
            runtimeInputs = with pkgs; [ curl jq coreutils ];
            text = ''
                jellyfin=http://localhost:${toString jellyfinPort}
                seerr=http://localhost:${toString seerrPort}/api/v1
                password_file=${lib.escapeShellArg config.sops.secrets.jellyfin-admin-password.path}

                # Both apps accept connections a while before their API answers.
                wait_for() {
                    for _ in $(seq 120); do
                        curl -fsS -o /dev/null "$1" && return
                        sleep 1
                    done
                    echo "$1 did not come up" >&2
                    return 1
                }

                # $1 url, body on stdin; extra curl arguments after the url.
                # The response body is only printed on failure, since both
                # apps explain a rejected request there (a 401 from a wrong
                # password, or Seerr's "hostname already configured").
                post() {
                    local url="$1" out; shift
                    if ! out=$(curl --fail-with-body -sS -H "Content-Type: application/json" \
                        -X POST --data-binary @- "$@" "$url"); then
                        echo "POST $url failed: $out" >&2
                        return 1
                    fi
                }

                credentials() {
                    jq -n --rawfile p "$password_file" --arg u ${lib.escapeShellArg jellyfinAdmin} \
                        '{username: $u, password: ($p | rtrimstr("\n"))}'
                }

                wait_for "$jellyfin/System/Info/Public"
                if [ "$(curl -fsS "$jellyfin/System/Info/Public" | jq .StartupWizardCompleted)" = false ]; then
                    echo "Jellyfin: completing the startup wizard"
                    # Allowed without authentication only while the wizard
                    # is incomplete. Renames the user Jellyfin creates on
                    # first start and sets its password; language and
                    # metadata settings keep their defaults.
                    credentials | jq '{Name: .username, Password: .password}' \
                        | post "$jellyfin/Startup/User"
                    post "$jellyfin/Startup/Complete" < /dev/null
                fi

                wait_for "$seerr/settings/public"
                public=$(curl -fsS "$seerr/settings/public")
                if [ "$(echo "$public" | jq .initialized)" = true ]; then
                    exit 0
                fi

                cookies=$(mktemp)
                trap 'rm -f "$cookies"' EXIT

                # mediaServerType 4 is NOT_CONFIGURED. Seerr rejects the
                # hostname once a server is configured, which happens when an
                # earlier run stopped between signing in and initializing; it
                # then signs in against the stored server instead.
                echo "Seerr: signing in to Jellyfin as ${jellyfinAdmin}"
                if [ "$(echo "$public" | jq .mediaServerType)" = 4 ]; then
                    credentials | jq --argjson port ${toString jellyfinPort} \
                        '. + {hostname: "localhost", port: $port, useSsl: false, urlBase: "", serverType: 2}'
                else
                    credentials
                fi | post "$seerr/auth/jellyfin" -c "$cookies"

                jq -n '{externalHostname: "https://jellyfin.${media.domain}"}' \
                    | post "$seerr/settings/jellyfin" -b "$cookies"

                curl -fsS -X POST -b "$cookies" "$seerr/settings/jellyfin/library/sync" \
                    | jq -r '.[].id' \
                    | while read -r id; do
                        curl -fsS -o /dev/null -b "$cookies" -H "Content-Type: application/json" \
                            -X PUT --data '{"enabled": true}' "$seerr/settings/jellyfin/library/$id"
                    done

                echo "Seerr: finishing setup"
                post "$seerr/settings/initialize" -b "$cookies" < /dev/null
            '';
        };
    in {
        services.caddy.virtualHosts."requests.${media.domain}".extraConfig = ''
            reverse_proxy http://localhost:${toString seerrPort}
        '';

        services.seerr.enable = true;

        sops.secrets.jellyfin-admin-password = {};

        systemd.services.seerr-jellyfin = {
            description = "Complete the Jellyfin and Seerr setup wizards and connect Seerr to Jellyfin";
            wantedBy = [ "multi-user.target" ];
            after = [ "jellyfin.service" "seerr.service" ];
            wants = [ "jellyfin.service" "seerr.service" ];
            serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
                ExecStart = lib.getExe script;
            };
        };
    };
}
