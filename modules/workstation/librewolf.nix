{
    flake.modules.homeManager.workstation = { pkgs, ... }: {
        programs.librewolf = {
            enable = true;
            # Links the manifest that the keepassxc package ships into
            # ~/.librewolf/native-messaging-hosts, so the browser extension
            # (force installed below) can start keepassxc-proxy. KeePassXC
            # only knows the Firefox location (~/.mozilla) on its own; see
            # keepassxc.nix for the matching KeePassXC side.
            nativeMessagingHosts = [ pkgs.keepassxc ];
            profiles.default = {
                isDefault = true;
                settings = {
                    "layout.css.prefers-color-scheme.content-override" = 0;
                    "privacy.resistFingerprinting" = false;
                    "privacy.fingerprintingProtection" = true;
                    # All fingerprinting protections except the ones that
                    # break everyday use: the colour scheme (dark mode),
                    # the locale, and the timezone (JSDateTimeUTC makes
                    # every site show times in UTC instead of local time).
                    "privacy.fingerprintingProtection.overrides" = "+AllTargets,-CSSPrefersColorScheme,-JSLocale,-JSDateTimeUTC";
                    "intl.regional_prefs.use_os_locales" = false;
                    "intl.date_time.pattern_override.date_short" = "dd-MM-yyyy";
                    "intl.date_time.pattern_override.time_short" = "HH:mm";
                };
                search = {
                    force = true;
                    default = "ddg";
                    order = [ "ddg" "My NixOS" ];
                    engines = {
                        "My NixOS" = {
                            urls = [
                                {
                                    template = "https://mynixos.com/search";
                                    params = [
                                        { name = "q"; value= "{searchTerms}"; }
                                    ];
                                }
                            ];
                            definedAliases = [ "@np" ];
                        };
                        "google".metaData.hidden = true;
                        "bing".metaData.hidden = true;
                        "amazon".metaData.hidden = true;
                        "wikipedia".metaData.hidden = true;
                    };
                };
            };
            policies = {
                DisplayBookmarksToolbar = "always";
                Bookmarks = [
                    { Title = ""; URL = "https://github.com/WJehee"; Placement = "toolbar"; }
                    { Title = ""; URL = "https://tangled.org/wouterjehee.com"; Placement = "toolbar"; }
                    { Title = ""; URL = "https://mail.startmail.com/mail/folders/INBOX"; Placement = "toolbar"; }

                    { Title = "Syncthing"; URL = "http://localhost:8384/"; Placement = "toolbar"; Folder = "Tech"; }
                    { Title = "Hetzner"; URL = "https://console.hetzner.com/projects"; Placement = "toolbar"; Folder = "Tech"; }
                    { Title = "Claude"; URL = "https://claude.ai/"; Placement = "toolbar"; Folder = "Tech"; }
                    { Title = "Open WebUI"; URL = "http://localhost:9090"; Placement = "toolbar"; Folder = "Tech"; }

                    { Title = "Intigriti"; URL = "https://app.intigriti.com/researcher/dashboard"; Placement = "toolbar"; Folder = "Hacking"; }
                    { Title = "HackerOne"; URL = "https://hackerone.com/opportunities/all"; Placement = "toolbar"; Folder = "Hacking"; }
                    { Title = "Hack The Box"; URL = "https://app.hackthebox.com/home"; Placement = "toolbar"; Folder = "Hacking"; }
                ];
                DisableTelemetry = true;
                DisablePocket = true;
                DisableProfileImport = true;
                DisableSetDesktopBackground	= true;

                DisableFirefoxStudies = true;
                DisableFirefoxScreenshots = true;
                DisableFirefoxAccounts = true;

                OfferToSaveLogins = false;
                OfferToSaveLoginsDefault = false;
                PasswordManagerEnabled = false;
                EnableTrackingProtection = true;
                SearchSuggestEnabled = false;
                TranslateEnabled = false;
                # Firefox 149+ moved translations under the AIControls policy and
                # librewolf ships Translations = "available" in its default policies;
                # the wrapper merges policies shallowly so this whole block must be
                # replicated (librewolf blocks all other AI features, keep that)
                AIControls = {
                    Translations.Value = "blocked";
                    PDFAltText.Value = "blocked";
                    SmartTabGroups.Value = "blocked";
                    LinkPreviewKeyPoints.Value = "blocked";
                    SidebarChatbot.Value = "blocked";
                    SmartWindow.Value = "blocked";
                };
                SanitizeOnShutdown = false;

                HardwareAcceleration = true;

                FirefoxHome = {
                    Search = true;
                    Pocket = false;
                    Snippets = false;
                    TopSites = false;
                    Highlights = false;
                };
                FirefoxSuggest = {
                    WebSuggestions = false;
                    SponsoredSuggestions = false;
                    ImproveSuggest = false;
                    Locked = false;
                };
                UserMessaging = {
                    ExtensionRecommendations = false;
                    SkipOnboarding = true;
                };
                Preferences = {
                    "dom.security.https_only_mode" = true;
                    "general.smoothScroll" = true;
                    "webgl.disabled" = false;
                    "browser.toolbars.bookmarks.showOtherBookmarks" = true;
                };
                SearchEngines = {
                    Remove = [
                        "DuckDuckGo Lite"
                        "MetaGer"
                        "Mojeek"
                        "SearXNG - searx.be"
                        "StartPage"
                    ];
                };
                ExtensionSettings = let
                    moz = short: "https://addons.mozilla.org/firefox/downloads/latest/${short}/latest.xpi";
                in {
                    "uBlock0@raymondhill.net" = {
                        install_url = moz "ublock-origin";
                        installation_mode = "force_installed";
                        private_browsing = true;
                        default_area = "menupanel";
                    };
                    "addon@darkreader.org" = {
                        install_url = moz "darkreader";
                        installation_mode = "force_installed";
                        private_browsing = true;
                    };
                    "keepassxc-browser@keepassxc.org" = {
                        install_url = moz "keepassxc-browser";
                        installation_mode = "force_installed";
                    };
                    "foxyproxy@eric.h.jung" = {
                        install_url = moz "foxyproxy-standard";
                        installation_mode = "force_installed";
                        private_browsing = true;
                        default_area = "navbar";
                    };
                };
            };
        };
    };
}
