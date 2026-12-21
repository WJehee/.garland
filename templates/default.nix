{
    default = {
        path = ./default;
        description = "Default project";
        welcomeText = ''
            ## Getting started

            - just init      # set the project name from the directory name
            - direnv allow
        '';
    };
    rust = {
        path = ./rust;
        description = "A rust project";
        welcomeText = ''
            ## Getting started

            - just init      # set the project name from the directory name
            - direnv allow
        '';
    };
    zig = {
        path = ./zig;
        description = "A zig project";
        welcomeText = ''
            ## Getting started

            - just init      # set the project name from the directory name
            - direnv allow
            - zig init
        '';
    };
    elixir = {
        path = ./elixir;
        description = "An elixir project";
        welcomeText = ''
            ## Getting started

            - just init      # set the project name from the directory name
            - direnv allow
            - mix new .
        '';
    };
    elixir-nerves = {
        path = ./elixir-nerves;
        description = "An elixir Nerves project for embedded linux firmware";
        welcomeText = ''
            ## Getting started

            - just init      # set the project name from the directory name
            - set env.MIX_TARGET in devenv.nix to your board (default rpi3)
            - direnv allow
            - just scaffold  # mix nerves.new, device ssh key, deps
            - just burn      # first flash; afterwards `just upload`
        '';
    };
    python = {
        path = ./python;
        description = "A python project";
        welcomeText = ''
            ## Getting started

            - just init      # set the project name from the directory name
            - direnv allow
            - uv init
        '';
    };
    gleam = {
        path = ./gleam;
        description = "A gleam project";
        welcomeText = ''
            ## Getting started

            - just init      # set the project name from the directory name
            - direnv allow
            - gleam new .
        '';
    };
    typst = {
        path = ./typst;
        description = "A typst document";
        welcomeText = ''
            ## Getting started

            - just init      # set the project name from the directory name
            - direnv allow
            - just build     # or just watch; <leader>tp in neovim for the live preview
        '';
    };
    android = {
        path = ./android;
        description = "An android project";
        welcomeText = ''
            ## Getting started

            - just init      # set the project name from the directory name
            - direnv allow
            - create the project in this directory with Android Studio
        '';
    };
    secretspec = {
        path = ./secretspec;
        description = "Add-on: secretspec declarations plus sops config for secrets";
        welcomeText = ''
            Added secretspec.toml (declarations, committed) and .sops.yaml
            (both Nitrokeys as age recipients for the encrypted
            secrets.enc.yaml; decrypting asks for a touch).

            - just init      # set the project name from the directory name
            - declare secrets in secretspec.toml
            - set values with `secretspec set`, verify with `secretspec check`
            - `use secretspec` in .envrc exports them into the direnv shell
              (one decrypt per load). Enable devenv's own integration
              (`secretspec: { enable: true }` in devenv.yaml) only if devenv.nix
              needs a secret at evaluation time: it costs an extra decrypt per
              load, and a value put in `env` lands in the Nix store.
        '';
    };
    github-ci = {
        path = ./github-ci;
        description = "Add-on: GitHub Actions nix build workflow";
        welcomeText = ''
            Added .github/workflows/ci.yml (nix build).
            See the comments in the workflow for CI secrets via secretspec + sops.
        '';
    };
    rust-fuzz = {
        path = ./rust-fuzz;
        description = "Add-on: LibAFL fuzzing skeleton for a rust project";
        welcomeText = ''
            Added fuzz/ (standalone LibAFL workspace, cargo-fuzz style layout).

            - point the harness in fuzz/src/main.rs at your crate
              (uncomment the path dependency in fuzz/Cargo.toml)
            - rename the crate if the project is not named changeme:
              sed -i "s/changeme/<name>/g" fuzz/Cargo.toml
            - run: cargo run --manifest-path fuzz/Cargo.toml --release
        '';
    };
    rust-supply-chain = {
        path = ./rust-supply-chain;
        description = "Add-on: cargo-vet, cargo-deny and cargo-supply-chain config for a rust project";
        welcomeText = ''
            Added supply-chain/ (cargo-vet), deny.toml (cargo-deny) and
            .github/workflows/supply-chain.yml.

            - add cargo-vet, cargo-deny and cargo-supply-chain to packages in devenv.nix
            - set `publish = false` or a `license` in Cargo.toml, or cargo-deny
              reports the crate itself as unlicensed
            - baseline existing dependencies as exemptions and fetch the imported
              audits, then commit supply-chain/ (CI runs with --locked):
                cargo vet regenerate exemptions && cargo vet
            - justfile recipes: `cargo deny check`, `cargo vet`, `cargo vet suggest`,
              `cargo supply-chain publishers`
        '';
    };
    codeql-ci = {
        path = ./codeql-ci;
        description = "Add-on: GitHub Actions CodeQL analysis workflow";
        welcomeText = ''
            Added .github/workflows/codeql.yml.
            Set the language matrix in the workflow to match the project.
        '';
    };
    semgrep-ci = {
        path = ./semgrep-ci;
        description = "Add-on: GitHub Actions semgrep scan workflow";
        welcomeText = ''
            Added .github/workflows/semgrep.yml (semgrep scan --config auto).
        '';
    };
}
