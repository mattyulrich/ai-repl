# Working on ai-repl

ai-repl is a menu and side-window panel over the Emacs package
[agent-shell](https://github.com/xenodium/agent-shell), used from Spacemacs
(`SPC a a`) or plain Emacs (`C-c a`). agent-shell owns sessions, agents, models
and permissions. Keep ai-repl thin: if agent-shell already does it, call it.

**Read `ai-agent-plan.md` first.** It says what every command must do. When behaviour
changes, change that file, the code and the tests together.

## Where things are

- `ai-repl.el`: all the code
- `layers/ai-repl/packages.el`: Spacemacs layer; new commands need a key here and in
  the keymaps at the end of `ai-repl.el`, and an entry in `:commands`
- `tests/ai-repl-tests.el`: unit tests, agent-shell stubbed
- `tests/ai-repl-integration-tests.el`: real agent-shell against `tests/mock-acp-agent.py`
- `scripts/spacemacs-sandbox.sh`: a throwaway copy of the user's Spacemacs

## Test

    make deps                       # once: agent-shell, acp.el, shell-maker into .deps/
    make -j5 -O -k test compile     # everything, about 10 seconds

Needs `python3`, `git` and `script` on PATH. On NixOS: `nix-shell -p python3 gnumake util-linux`.
Targets: `test-unit`, `test-frames` (needs two frames, so it runs in a terminal),
`test-integration-send`, `test-integration-other`. For one test:

    emacs -Q --batch -L . -L .deps/agent-shell -L .deps/acp.el -L .deps/shell-maker \
      -l tests/ai-repl-integration-tests.el \
      --eval '(ert-run-tests-batch-and-exit "resume")'

Fix a bug by first writing a test that fails because of it. Use an integration test
if agent-shell's behaviour is involved: stubs hide exactly those bugs. The mock can fail or
exit at startup, start slowly, and stay busy (a prompt containing SLOW); see its `--help`.

## Spacemacs sandbox

Use it for layer, key and Evil changes, which the tests do not cover. It copies
`~/.emacs.d` to `~/.cache/ai-repl-sandbox`, loads the layer from this checkout, and
swaps the real agents for the mock.

    scripts/spacemacs-sandbox.sh start
    scripts/spacemacs-sandbox.sh eval '(sandbox-key "aao" "Codex")'         # open Codex
    scripts/spacemacs-sandbox.sh eval '(sandbox-key "aapl" nil "explain")'  # line + prompt
    scripts/spacemacs-sandbox.sh eval '(sandbox-key "aaq" "^All$")'         # quit all
    scripts/spacemacs-sandbox.sh stop        # or clean, to delete the copy too

`sandbox-key` returns the windows and instance statuses; `(sandbox-tail "Codex")`
returns the end of that chat. Restart it to pick up code changes.

Real agents cost money and use the user's login: ask before prompting one.

## Debug a live session

In the agent's buffer: `M-x agent-shell-toggle-logging`, reproduce the problem, then
`M-x agent-shell-view-traffic` (protocol messages) or `M-x agent-shell-view-acp-logs`.
Errors in event subscribers appear only in `*Messages*`. Traffic contains the user's prompts
and code, so never commit it; this repository is public.

- **Open says no agent is installed:** Emacs cannot find `claude-agent-acp` or `codex-acp`.
  Spacemacs takes PATH from `~/.spacemacs.env`. The user installs them in `/etc/nixos/claude.nix`.
- **Codex opens but does not answer:** it needs `codex login`.
- **The wrong version is running:** `~/.emacs.d/private/ai-repl` links to this repository's
  layer, so Spacemacs loads whichever branch is checked out when Emacs starts.

## agent-shell behaviour to know

- Use its public functions. `agent-shell--` names may change; only tests and the sandbox use them.
- It starts asynchronously. Before the session is ready it delivers only the last of several
  prompts, which is why ai-repl holds them until `prompt-ready`.
- `error` events arrive before `agent-shell-status` becomes `failed`, and not all are fatal.
- Event subscribers run newest first.
- It renames buffers as session titles change. Keep buffer objects, not names.
- `agent-shell-insert` can go to a viewport, which rejects `:no-focus`, unless the shell
  buffer is current.
- Side windows that share a slot replace each other, so each buffer has its own.
- In batch Emacs its session picker takes the latest session without asking.

To move to a newer agent-shell, change the revisions in `Makefile`, run `make deps`, and test.
Spacemacs installs the latest version from MELPA, so the user may be ahead of the pinned one.
