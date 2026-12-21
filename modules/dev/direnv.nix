{
    flake.modules.homeManager.dev = {
        programs.direnv = {
            enable = true;
            nix-direnv.enable = true;
            silent = true;

            # `use secretspec`, called from a project's .envrc after `use devenv`,
            # exports the secrets declared in ./secretspec.toml into the shell.
            # With the sops provider and Nitrokey (age-fido2-hmac) recipients
            # every decrypt costs a touch on the token, so this aims for exactly
            # one decrypt per direnv load.
            #
            # Why not devenv's own integration (`secretspec: { enable: true }` in
            # devenv.yaml): devenv then decrypts every secret on each evaluation,
            # only to pass them to devenv.nix as the `secretspec` argument, and
            # putting those values in `env` would land them in the world-readable
            # Nix store and devenv's eval cache.
            #
            # Why not an `enterShell` hook running `secretspec export`: it runs
            # twice per load, once inside `devenv direnv-export` and once when
            # direnv evaluates the captured environment. The first run happens
            # in a clean environment, so a marker variable cannot dedupe it.
            #
            # A failed export (no touch, missing values) only logs, so the dev
            # shell still loads without the secrets.
            stdlib = ''
                use_secretspec() {
                    [[ -f secretspec.toml ]] || return 0
                    has secretspec || return 0
                    # Reload after `secretspec set` rewrites secrets.enc.yaml.
                    watch_file secretspec.toml secrets.enc.yaml
                    local secretspec_exports
                    if secretspec_exports=$(secretspec export --format shell); then
                        eval "$secretspec_exports"
                    else
                        log_error "secretspec: could not load secrets, continuing without them"
                    fi
                    unset secretspec_exports
                }
            '';
        };
    };
}
