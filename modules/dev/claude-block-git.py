"""Claude Code PreToolUse hook that blocks git in jj workspaces.

Reads the hook input (JSON on stdin), finds every command word in the Bash
command line, and exits 2 with a message on stderr when one of them is git
and the working directory is inside a jj workspace. Claude Code then cancels
the call and shows Claude the message, steering it to the jj equivalent.

Command words are found by tokenising with shlex in punctuation mode, which
splits off shell operators (; & | ( ) and their doubles) so that every token
following an operator starts a new command. Leading VAR=value assignments and
transparent wrappers (sudo, env, rtk, ...) are skipped, so `doas git push` and
`rtk git status` are caught, while `jj git push` is not: there the command
word is jj and git is only its argument. Quoted strings stay single tokens, so
a commit message mentioning git does not match.

In the context of a hook that only has to stop an agent from reaching for
git out of habit, facing a full shell grammar, we chose shlex tokenisation
over a real bash parser to stay dependency free, accepting false positives in
heredoc bodies (each line looks like a command) and misses for git hidden in
eval, sh -c strings or variables.

Outside a jj workspace git is allowed, because jj cannot operate on a plain
git repository and blocking would leave the agent with no tool at all.
"""

import json
import os
import shlex
import sys

OPERATORS = {";", "&", "&&", "|", "||", "|&", "(", ")", "$", "!", "{", "}",
             "then", "do", "else", "elif", "if", "while", "until"}

# Commands that run their arguments as another command. Their option flags
# are skipped too; wrappers that take a positional value before the command
# (timeout 5 git ...) are not handled.
WRAPPERS = {"sudo", "doas", "env", "command", "exec", "builtin", "time",
            "nice", "nohup", "rtk", "xargs", "unbuffer"}

MESSAGE = """\
Blocked: this is a jj (Jujutsu) workspace, so use jj instead of git.
Common equivalents:
  git status            -> jj status
  git log               -> jj log
  git diff              -> jj diff (jj diff --git for git-style output)
  git show <rev>        -> jj show <rev>
  git add + git commit  -> jj commit -m "<msg>" (jj has no staging area)
  git commit --amend    -> jj squash, or jj describe -m "<msg>"
  git checkout/switch   -> jj new <rev>, or jj edit <rev>
  git branch            -> jj bookmark list / create / set
  git stash             -> jj new (the working copy is already a commit)
  git rebase            -> jj rebase
  git blame <file>      -> jj file annotate <file>
  git fetch / push      -> jj git fetch / jj git push
  git clone <url>       -> jj git clone <url>
Git operations that go through jj stay allowed as `jj git ...`. If a task
truly needs plain git and jj has no equivalent, ask the user to run it
themselves with `! git ...` instead of working around this hook."""


def in_jj_workspace(start):
    path = os.path.abspath(start)
    while True:
        if os.path.isdir(os.path.join(path, ".jj")):
            return True
        parent = os.path.dirname(path)
        if parent == path:
            return False
        path = parent


def command_words(command):
    # Newlines separate commands just like ';'. shlex would otherwise treat
    # them as plain whitespace and merge two lines into one command. Inside
    # a quoted token the replacement is harmless, as only command words are
    # inspected.
    lexer = shlex.shlex(command.replace("\n", ";"), posix=True,
                        punctuation_chars=True)
    lexer.whitespace_split = True
    expect_command = True
    for token in lexer:
        if token in OPERATORS or set(token) <= set(";&|()"):
            expect_command = True
            continue
        # An unquoted backtick opens a command substitution mid-argument.
        if token.startswith("`"):
            expect_command = True
        if not expect_command:
            continue
        word = token.lstrip("`")
        if "=" in word and not word.startswith("="):
            continue
        name = os.path.basename(word)
        if name in WRAPPERS or word.startswith("-"):
            continue
        expect_command = False
        yield name


def main():
    data = json.load(sys.stdin)
    command = data.get("tool_input", {}).get("command", "")
    if not in_jj_workspace(data.get("cwd") or os.getcwd()):
        return 0
    try:
        words = list(command_words(command))
    except ValueError:
        # Unbalanced quotes: bash would reject the command anyway, so let it
        # through and let the error surface there.
        return 0
    if "git" in words:
        print(MESSAGE, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
