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
    #   - Radarr and Sonarr as the default servers in Seerr, so approved
    #     requests are sent on to them (Seerr has no music support, so no
    #     Lidarr); Seerr itself is connected to Jellyfin by seerr.nix
    #   - Sonarr and Radarr in Bazarr
    # Seerr and Bazarr keep their API key in their own config file (JSON and
    # YAML), read the same way. What is left for the web UIs is choosing:
    # indexers in Prowlarr, and subtitle languages and providers in Bazarr.
    flake.modules.nixos.media = { config, lib, pkgs, ... }: let
        media = import ./_lib.nix;
        svc = config.services;
        transmissionPort = svc.transmission.settings.rpc-port;

        # The schemas the requests are built from come from the apps
        # themselves, so only the fields that matter here are filled in and
        # everything else keeps the app's default. Sonarr and Radarr serve API
        # v3, Lidarr and Prowlarr v1.
        # `requests` and `subtitles` say whether the app is added to Seerr and
        # Bazarr.
        arrs = [
            { name = "Sonarr"; unit = "sonarr"; api = "v3"; port = svc.sonarr.settings.server.port; dataDir = svc.sonarr.dataDir; root = media.dirs.tv; requests = true; subtitles = true; }
            { name = "Radarr"; unit = "radarr"; api = "v3"; port = svc.radarr.settings.server.port; dataDir = svc.radarr.dataDir; root = media.dirs.movies; requests = true; subtitles = true; }
            { name = "Lidarr"; unit = "lidarr"; api = "v1"; port = svc.lidarr.settings.server.port; dataDir = svc.lidarr.dataDir; root = media.dirs.music; requests = false; subtitles = false; }
        ];
        prowlarrPort = svc.prowlarr.settings.server.port;
        bazarrPort = svc.bazarr.settings.general.port;
        host = config.networking.hostName;

        script = pkgs.writeShellApplication {
            name = "media-wiring";
            runtimeInputs = with pkgs; [ curl jq yq-go gnused coreutils ];
            text = ''
                # Every app writes its config file, API key included, on first
                # start; wait for it to appear.
                wait_file() {
                    for _ in $(seq 120); do
                        [ -s "$1" ] && return
                        sleep 1
                    done
                    echo "$1 was not created" >&2
                    return 1
                }

                # The API key Sonarr, Radarr, Lidarr and Prowlarr write to
                # their config.xml.
                api_key() {
                    wait_file "$1/config.xml"
                    sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "$1/config.xml"
                }

                # The apps accept connections a while before their API
                # answers. $1 status url, $2 key.
                wait_api() {
                    for _ in $(seq 120); do
                        curl -fsS -o /dev/null -H "X-Api-Key: $2" "$1" && return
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

                # Added only when Seerr has no server of that kind yet, so one
                # set up by hand is left alone. Seerr stores the body as given
                # (routes/settings/radarr.js and sonarr.js), so it must carry
                # every field its web UI would send. The quality profile is
                # HD-1080p, one of the profiles Sonarr and Radarr ship with,
                # or their first profile if that one was renamed or removed;
                # requests are searched for right away. The external URL is
                # what the "Open in Radarr/Sonarr" links for admins point to.
                # $1 seerr api base, $2 seerr key, $3 name, $4 port, $5 app
                # key, $6 root folder
                wire_seerr() {
                    local kind
                    kind=$(echo "$3" | tr '[:upper:]' '[:lower:]')
                    if [ "$(get "$1/settings/$kind" "$2" | jq length)" != 0 ]; then
                        return
                    fi
                    echo "Seerr: adding $3"
                    local profile
                    profile=$(get "http://localhost:$4/api/v3/qualityprofile" "$5" \
                        | jq 'first(.[] | select(.name == "HD-1080p")) // .[0] | {id, name}')
                    jq -n --arg name "$3" --argjson port "$4" --arg key "$5" --arg root "$6" \
                        --argjson p "$profile" --arg ext "http://${host}:$4" '
                        {name: $name, hostname: "localhost", port: $port, apiKey: $key,
                         useSsl: false, baseUrl: "", externalUrl: $ext,
                         activeProfileId: $p.id, activeProfileName: $p.name,
                         activeDirectory: $root, tags: [], tagRequests: false,
                         is4k: false, isDefault: true, syncEnabled: true, preventSearch: false}
                        + if $name == "Radarr" then {minimumAvailability: "released"}
                          else {enableSeasonFolders: true, seriesType: "standard",
                                monitorNewItems: "all", animeSeriesType: "anime",
                                activeAnimeProfileId: $p.id, activeAnimeProfileName: $p.name,
                                activeAnimeDirectory: $root, animeTags: []} end' \
                        | post "$1/settings/$kind" "$2"
                }

                # Added only while Bazarr has the app switched off. Bazarr
                # takes its settings as form fields named
                # settings-<section>-<key> (save_settings in app/config.py).
                # $1 bazarr base, $2 bazarr key, $3 name, $4 port, $5 app key
                wire_bazarr() {
                    local app
                    app=$(echo "$3" | tr '[:upper:]' '[:lower:]')
                    if [ "$(get "$1/api/system/settings" "$2" | jq --arg a "use_$app" '.general[$a]')" = true ]; then
                        return
                    fi
                    echo "Bazarr: adding $3"
                    curl -fsS -o /dev/null -H "X-Api-Key: $2" -X POST \
                        --data-urlencode "settings-general-use_$app=true" \
                        --data-urlencode "settings-$app-ip=127.0.0.1" \
                        --data-urlencode "settings-$app-port=$4" \
                        --data-urlencode "settings-$app-apikey=$5" \
                        "$1/api/system/settings"
                }

                prowlarr=http://localhost:${toString prowlarrPort}
                prowlarr_key=$(api_key ${lib.escapeShellArg svc.prowlarr.dataDir})
                wait_api "$prowlarr/api/v1/system/status" "$prowlarr_key"

                seerr=http://localhost:${toString svc.seerr.port}/api/v1
                seerr_settings=${lib.escapeShellArg "${svc.seerr.configDir}/settings.json"}
                wait_file "$seerr_settings"
                seerr_key=$(jq -r .main.apiKey "$seerr_settings")
                wait_api "$seerr/settings/public" "$seerr_key"

                bazarr=http://localhost:${toString bazarrPort}
                bazarr_config=${lib.escapeShellArg "${svc.bazarr.dataDir}/config/config.yaml"}
                wait_file "$bazarr_config"
                bazarr_key=$(yq -r .auth.apikey "$bazarr_config")
                wait_api "$bazarr/api/system/status" "$bazarr_key"

                ${lib.concatMapStrings (a: ''
                    url=http://localhost:${toString a.port}
                    key=$(api_key ${lib.escapeShellArg a.dataDir})
                    wait_api "$url/api/${a.api}/system/status" "$key"
                    wire_arr "$url" ${a.api} "$key" ${a.name} ${lib.escapeShellArg a.root}
                    wire_prowlarr "$prowlarr" "$prowlarr_key" ${a.name} "$url" "$key"
                    ${lib.optionalString a.requests ''
                        wire_seerr "$seerr" "$seerr_key" ${a.name} ${toString a.port} "$key" ${lib.escapeShellArg a.root}
                    ''}
                    ${lib.optionalString a.subtitles ''
                        wire_bazarr "$bazarr" "$bazarr_key" ${a.name} ${toString a.port} "$key"
                    ''}
                '') arrs}
            '';
        };

        # seerr-jellyfin finishes Seerr's setup wizard; waiting for it keeps
        # the two units from writing Seerr's settings at the same time.
        units = [ "prowlarr.service" "transmission.service" "seerr.service" "seerr-jellyfin.service" "bazarr.service" ]
            ++ map (a: "${a.unit}.service") arrs;
    in {
        systemd.services.media-wiring = {
            description = "Connect the media apps to transmission, their library, Prowlarr, Seerr and Bazarr";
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
