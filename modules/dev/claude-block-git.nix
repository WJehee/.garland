# Claude Code hook that blocks git commands in jj workspaces and tells Claude
# the jj equivalent (./claude-block-git.py). Enforcing this with a hook instead
# of asking in the global CLAUDE.md context (./llm.nix) makes it hold on every
# call rather than whenever the model remembers.
{
    flake.modules.homeManager.dev = { config, lib, pkgs, ... }: let
        settings = "${config.programs.claude-code.configDir}/settings.json";

        hook = pkgs.writers.writePython3 "claude-block-git" {
            # The script is written to the default line length; E501 is only
            # ignored so a long help line can never break the build.
            flakeIgnore = [ "E501" ];
        } (builtins.readFile ./claude-block-git.py);
    in {
        # Registered by editing the mutable settings.json at activation, like
        # rtk's hook (./llm.nix), instead of through programs.claude-code
        # settings, which would turn the file into a read-only store symlink.
        # The jq `*` merge of ./claude-sandbox.nix cannot be reused, since it
        # replaces arrays and would drop rtk's PreToolUse entry. Instead any
        # earlier entry of this hook is removed (its store path changes with
        # every build) and the current one appended. Runs after the other two
        # writers of settings.json so none of them overwrites the result.
        home.activation.claudeBlockGitHook = lib.hm.dag.entryAfter
            [ "writeBoundary" "rtkClaudeHook" "claudeSandboxSettings" ] ''
            settings=${lib.escapeShellArg settings}
            current='{}'
            if [ -s "$settings" ]; then current=$(< "$settings"); fi
            merged=$(${lib.getExe pkgs.jq} -n --argjson cur "$current" --arg cmd ${hook} '
                $cur
                | .hooks.PreToolUse = (
                    [(.hooks.PreToolUse // [])[]
                        | select(any(.hooks[]?; .command | test("-claude-block-git$")) | not)]
                    + [{ matcher: "Bash", hooks: [{ type: "command", command: $cmd }] }]
                )')
            run ${pkgs.coreutils}/bin/install -m 0644 /dev/stdin "$settings" <<< "$merged"
        '';
    };
}
