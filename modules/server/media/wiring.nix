{
    # Connects the media services to each other, which the nixpkgs modules
    # cannot do: download clients, root folders and Prowlarr applications live
    # in each app's SQLite database rather than in config.xml, so there is no
    # option for them. A oneshot unit instead calls the apps' HTTP APIs after
    # they start, using the API key each app generates into its config.xml on
    # first start (no secret to manage in sops).
    #
    # Every step only adds what is missing and never updates or deletes, so
    # changes made later in the web UIs survive, and the unit is safe to run on
    # every boot. It covers:
    #   - transmission as download client in Sonarr, Radarr and Lidarr, each
    #     with its own category, which Transmission turns into a subdirectory
    #     of the downloads directory, keeping tv, movies and music apart
    #   - the library root folder in each of the three
    #   - Sonarr, Radarr and Lidarr as applications in Prowlarr, so indexers
    #     added there are synced to them
    # Bazarr and Seerr still need their setup in the web UI.
    flake.modules.nixos.media = { config, lib, pkgs, ... }: let
        media = import ./_lib.nix;
        svc = config.services;
        transmissionPort = svc.transmission.settings.rpc-port;

        # The schemas the requests are built from come from the apps
        # themselves, so only the fields that matter here are filled in and
        # everything else keeps the app's default. Sonarr and Radarr serve API
        # v3, Lidarr and Prowlarr v1.
        arrs = [
            { name = "Sonarr"; unit = "sonarr"; api = "v3"; port = svc.sonarr.settings.server.port; dataDir = svc.sonarr.dataDir; root = media.dirs.tv; }
            { name = "Radarr"; unit = "radarr"; api = "v3"; port = svc.radarr.settings.server.port; dataDir = svc.radarr.dataDir; root = media.dirs.movies; }
            { name = "Lidarr"; unit = "lidarr"; api = "v1"; port = svc.lidarr.settings.server.port; dataDir = svc.lidarr.dataDir; root = media.dirs.music; }
        ];
        prowlarrPort = svc.prowlarr.settings.server.port;

        script = pkgs.writeShellApplication {
            name = "media-wiring";
            runtimeInputs = with pkgs; [ curl jq gnused coreutils ];
            text = ''
                # Reads the API key an app wrote to its config.xml on first
                # start, waiting for the file to appear.
                api_key() {
                    local file="$1/config.xml"
                    for _ in $(seq 120); do
                        if [ -s "$file" ]; then
                            sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$file"
                            return
                        fi
                        sleep 1
                    done
                    echo "no API key in $file" >&2
                    return 1
                }

                # The apps accept connections a while before their API answers.
                wait_api() {
                    for _ in $(seq 120); do
                        curl -fsS -o /dev/null -H "X-Api-Key: $3" "$1/api/$2/system/status" && return
                        sleep 1
                    done
                    echo "$1 did not come up" >&2
                    return 1
                }

                get() { curl -fsS -H "X-Api-Key: $2" "$1"; }
                post() {
                    curl -fsS -o /dev/null -H "X-Api-Key: $2" -H "Content-Type: application/json" \
                        -X POST --data-binary @- "$1"
                }

                # $1 base url, $2 api version, $3 key, $4 name, $5 root folder
                wire_arr() {
                    local base="$1/api/$2"
                    local category
                    category=$(echo "$4" | tr '[:upper:]' '[:lower:]')

                    if [ "$(get "$base/downloadclient" "$3" | jq 'any(.implementation == "Transmission")')" = false ]; then
                        echo "$4: adding transmission download client"
                        # The category field is tvCategory, movieCategory or
                        # musicCategory depending on the app.
                        get "$base/downloadclient/schema" "$3" \
                            | jq --arg cat "$category" --argjson port ${toString transmissionPort} '
                                .[] | select(.implementation == "Transmission")
                                | .name = "Transmission" | .enable = true
                                | .fields |= map(
                                    if .name == "host" then .value = "localhost"
                                    elif .name == "port" then .value = $port
                                    elif (.name | test("^(tv|movie|music)Category$")) then .value = $cat
                                    else . end)' \
                            | post "$base/downloadclient" "$3"
                    fi

                    if [ "$(get "$base/rootfolder" "$3" | jq --arg p "$5" 'any(.path == $p)')" = false ]; then
                        echo "$4: adding root folder $5"
                        if [ "$4" = Lidarr ]; then
                            # Lidarr root folders also carry the defaults for
                            # artists added to them; take the first profiles,
                            # which are the ones Lidarr ships with.
                            jq -n --arg p "$5" \
                                --argjson q "$(get "$base/qualityprofile" "$3" | jq '.[0].id')" \
                                --argjson m "$(get "$base/metadataprofile" "$3" | jq '.[0].id')" \
                                '{name: "Music", path: $p,
                                  defaultQualityProfileId: $q, defaultMetadataProfileId: $m,
                                  defaultMonitorOption: "all", defaultNewItemMonitorOption: "all"}'
                        else
                            jq -n --arg p "$5" '{path: $p}'
                        fi | post "$base/rootfolder" "$3"
                    fi
                }

                # $1 prowlarr base, $2 prowlarr key, $3 name, $4 app url, $5 app key
                wire_prowlarr() {
                    local base="$1/api/v1"
                    if [ "$(get "$base/applications" "$2" | jq --arg i "$3" 'any(.implementation == $i)')" = false ]; then
                        echo "Prowlarr: adding $3"
                        get "$base/applications/schema" "$2" \
                            | jq --arg i "$3" --arg purl "$1" --arg url "$4" --arg key "$5" '
                                .[] | select(.implementation == $i)
                                | .name = $i | .syncLevel = "fullSync"
                                | .fields |= map(
                                    if .name == "prowlarrUrl" then .value = $purl
                                    elif .name == "baseUrl" then .value = $url
                                    elif .name == "apiKey" then .value = $key
                                    else . end)' \
                            | post "$base/applications" "$2"
                    fi
                }

                prowlarr=http://localhost:${toString prowlarrPort}
                prowlarr_key=$(api_key ${lib.escapeShellArg svc.prowlarr.dataDir})
                wait_api "$prowlarr" v1 "$prowlarr_key"

                ${lib.concatMapStrings (a: ''
                    url=http://localhost:${toString a.port}
                    key=$(api_key ${lib.escapeShellArg a.dataDir})
                    wait_api "$url" ${a.api} "$key"
                    wire_arr "$url" ${a.api} "$key" ${a.name} ${lib.escapeShellArg a.root}
                    wire_prowlarr "$prowlarr" "$prowlarr_key" ${a.name} "$url" "$key"
                '') arrs}
            '';
        };

        units = [ "prowlarr.service" "transmission.service" ] ++ map (a: "${a.unit}.service") arrs;
    in {
        systemd.services.media-wiring = {
            description = "Connect the arr apps to transmission, their library and Prowlarr";
            wantedBy = [ "multi-user.target" ];
            after = units;
            wants = units;
            serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
                ExecStart = lib.getExe script;
            };
        };
    };
}
