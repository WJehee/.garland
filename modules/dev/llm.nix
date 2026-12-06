{ inputs, ... }: {
    flake.modules.homeManager.dev = { config, lib, pkgs, ... }: let
        claudeDir = lib.escapeShellArg config.programs.claude-code.configDir;

        # Matt Pocock's skills (https://github.com/mattpocock/skills). Only
        # teach, grill-me and improve-codebase-architecture are wanted; the
        # others are what those three load by name through the Skill tool
        # (grill-me is just a trigger for grilling, the architecture review
        # loads codebase-design, grilling and domain-modeling), so dropping
        # one breaks the skill that calls it. Each directory is copied whole
        # because SKILL.md links sibling files such as MISSION-FORMAT.md.
        pocock = path: "${inputs.mattpocock-skills}/skills/${path}";
        pocockSkills = {
            teach = pocock "productivity/teach";
            grill-me = pocock "productivity/grill-me";
            grilling = pocock "productivity/grilling";
            improve-codebase-architecture = pocock "engineering/improve-codebase-architecture";
            codebase-design = pocock "engineering/codebase-design";
            domain-modeling = pocock "engineering/domain-modeling";
        };
    in {
        # rtk lives next to claude-code rather than in the system profile,
        # so the PreToolUse hook below finds it on every host with hm.dev
        home.packages = [ pkgs.rtk ];

        # RTK rewrites Bash tool calls via a PreToolUse hook. Registered with
        # `rtk init` (idempotent, runs on every activation including the first
        # one on a fresh install) instead of programs.claude-code.settings,
        # because the latter makes settings.json a read-only store symlink,
        # which breaks runtime edits from /config. rtk init errors if the config
        # dir does not exist yet, hence the mkdir. rtk honours CLAUDE_CONFIG_DIR
        # but activation does not load session variables, so pass it explicitly.
        home.activation.rtkClaudeHook = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            run mkdir -p ${claudeDir}
            run env CLAUDE_CONFIG_DIR=${claudeDir} \
                ${lib.getExe pkgs.rtk} init -g --hook-only --auto-patch --no-trust-filters
        '';

        programs.claude-code = {
            enable = true;
            # Exports CLAUDE_CONFIG_DIR; ~/.claude.json moves along with it
            configDir = "${config.xdg.configHome}/claude";
            skills = {
                init-project = ../../skills/init-project;
            } // pocockSkills;
            context = ''
                # Projects
                All my machines run NixOS.
                All projects use devenv (devenv.nix + devenv.yaml, direnv with `use devenv`) for the development environment.
                Projects that build a distributable artifact additionally include a nix flake for building it (e.g. rust via naersk); the dev shell always comes from devenv, not the flake.

                Projects that need secrets use secretspec (added with the `secretspec` flake template add-on): declarations live in secretspec.toml (committed), values in a sops encrypted secrets.enc.yaml (committed, age recipients in .sops.yaml). My default provider is configured user level via home-manager. Never put secrets in plaintext files; use `secretspec set/check/run`.

                All projects should have a simple justfile for running common commands for using in the project.
                Project templates for most languages I use live at https://github.com/wjehee/.garland in the templates folder, exposed as nix flake templates (nix flake init -t). After init, `just init` sets the project name from the directory name.

                # Playground
                To show me a static site or build output for review, publish it to the playground on my VPS:
                `rsync -rlt --delete -e "ssh -i ~/.ssh/playground" ./dist/ playground@88.198.175.151:<site>/`
                It is then served at `https://playground.wouterjehee.com/<site>/`, behind authelia. Use the project name as `<site>` unless I say otherwise. Sites must use relative URLs, because they are served from a subdirectory. The `playground` account can only run rsync, confined to the playground web root, and a permission rule already allows rsync to this host.

                # Herdr
                When running inside herdr (`HERDR_SOCKET_PATH` is set), delegate work per project: each project gets its own herdr workspace with its own Claude session, and work on a project goes to that project's session rather than being done from the current one. Reuse a project's existing workspace if there is one (`herdr workspace list`); otherwise open one with `herdr-dev <project dir>`, which starts claude on the left, as a herdr agent named after the lowercased project directory, and a shell on the right. Hand the task over with `herdr agent prompt <agent name> "<task>"` (or the claude pane's id when it has no name; pane ids change when panes are moved, names do not), with enough context for a fresh session to pick it up; it refuses with `agent_blocked` when that session is waiting at a permission dialog, in which case tell me instead of answering the dialog. `herdr agent read <agent name>` shows its progress.

                # Writing
                When writing, please do not use em dashes and emoji's 🙏.

                # Code comments
                Comments explain the why; readable code already explains the how. Write comments for:
                - TODOs, with enough detail that someone else can pick up the work (use TODO, never FIXME)
                - References to papers, posts or repos the code is based on, noting where the implementation diverges
                - Correctness arguments for code whose correctness is not obvious from reading it
                - Hard-learned lessons: fixes or incantations that only work for non-obvious reasons
                - Rationale for constants and magic numbers: where they come from and what breaks if changed
                - Load-bearing choices: invariants where this code silently depends on a detail elsewhere
                - Algorithm outlines: a high-level description at the top of a long or complex implementation
                - Why nots: why the obvious or conventional approach was not used
                - Intentional trade-offs, as a Y-statement: in the context of X, facing Y, we chose Z to achieve W, accepting V

                Write comments as technical writing: complete sentences, precise names, enough words to be clear. Assume the reader (human or LLM agent) lacks the context you have right now. Do not restate what the code does, and do not comment on the process of editing (e.g. "removed X", "changed to Y"); that belongs in the commit message.
            '';
        };
    };
}
