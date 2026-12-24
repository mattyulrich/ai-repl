# ai-repl: a Spacemacs menu over agent-shell

ai-repl v0.3.0 is a thin layer over [agent-shell](https://github.com/xenodium/agent-shell).
agent-shell owns sessions, agents, models and permissions. ai-repl owns the menu,
the side-window panel, and sending text from code buffers. Requires Emacs 29.1
and agent-shell 1.1.7. This file is the contract the code and tests are written against.

## Files

- `ai-repl.el`: core package
- `layers/ai-repl/packages.el`: Spacemacs layer (`SPC a a`)
- `tests/ai-repl-tests.el`: unit tests, agent-shell calls stubbed
- `tests/ai-repl-integration-tests.el`: real agent-shell against `tests/mock-acp-agent.py`
- `Makefile`: `make deps`, then `make test`
- `AGENTS.md`: how to test, debug and change ai-repl

## Terms

- **Instance**: a live buffer in `(agent-shell-buffers)`, across all projects.
- **Project instances**: `(agent-shell-project-buffers)`, most recently used first.
- **Panel window**: a side window (non-nil `window-side` parameter) showing an instance.
  Panel commands never touch an instance shown in an ordinary window.
  Show/hide, move and resize act on the selected frame; Quit cleans up every frame.

## Variables

- `ai-repl-default-agent` (default `claude-code`): agent-shell identifier preselected by Open
- `ai-repl-window-side` (default `bottom`): `bottom`, `top`, `left` or `right`
- `ai-repl-window-size` (default `0.35`): fraction of the frame
- `ai-repl-prompt-history`: minibuffer history for send-with-prompt
- Loading ai-repl sets `agent-shell-display-action` to `(ai-repl--display-buffer)`.

Removed: `ai-repl-agent`, `ai-repl-backend`, `ai-repl-claude-command`,
`ai-repl-codex-command`, `ai-repl-toggle-agent`, and all vterm/term code.

## Behaviour

### Display: `ai-repl--display-buffer (buffer alist)`
A `display-buffer` action function. Shows BUFFER in a side window at the configured
side and size, with `no-delete-other-windows`, and returns the window. Each buffer keeps
its own slot in the permanent buffer-local `ai-repl--slot`: the lowest non-negative
integer no other live buffer holds. Instances therefore sit side by side and never replace each other.

### Open (`o`): `ai-repl-open`
1. `ai-repl--read-agent` calls `agent-shell-select-config` with `agent-shell-agent-configs`
   bound to the installed agents only, and `agent-shell-preferred-agent-config` bound to
   `(preselect . <ai-repl-default-agent>)`. It always asks. No agent installed: `user-error`.
2. Installed means the command of the config's client is found by `executable-find`.
   `ai-repl--installed-configs` returns the resolved config alists. A config whose
   client maker signals is kept, so that choosing it shows the reason.
3. Calls `agent-shell-start :config CONFIG` with `agent-shell-session-strategy` bound to `new`.
4. Always a new instance, never a reused one. The previously selected window stays selected.

### Resume (`R`): `ai-repl-resume`
As Open, but with the strategy bound to `prompt`, so agent-shell offers past sessions.

### Quit (`q`): `ai-repl-quit`
- No instances: message `No active AI REPL`, nothing else.
- One: `y-or-n-p`, then kill it.
- Several: `completing-read` over every instance's buffer name, this project's first, plus
  a final `All` entry. Then one `y-or-n-p`, and kill the choice, or every instance for `All`.
- Killing uses `kill-buffer`; agent-shell shuts the agent down. Panel windows of killed
  buffers are deleted. If `kill-buffer` is refused (queued prompts), keep that window.

### Show/hide (`v`): `ai-repl-toggle-visibility`
Any panel window visible: hide them all. Otherwise show every instance. No instances:
`user-error`. Buffers stay alive and the selected window does not change.

### Move (`m b/t/l/r`): `ai-repl-move-to-bottom`, `-top`, `-left`, `-right`
Set the side, then redisplay the visible instances there, or all if none is visible.
No instances: `user-error`.

### Resize (`r`): `ai-repl-resize`, `ai-repl--resize-delta (delta horizontal)`
Resizes a panel window, then saves the new fraction to `ai-repl-window-size` when the
change was along the panel's own axis (height for top/bottom, width for left/right).
Not visible: `user-error` from `ai-repl-resize`; `ai-repl--resize-delta` does nothing.

### Target: `ai-repl--target (&optional pick)`
- PICK non-nil: `completing-read` over all instances, this project's first.
- Otherwise the first project instance; none: `user-error` naming Open and the prefix argument.

Every command below takes a prefix argument and passes it as PICK.

### Send (`s l/r/d/f/b`): `ai-repl-send-line`, `-region`, `-defun`, `-file`, `-buffer`
Calls `(agent-shell-insert :text TEXT :no-focus t :shell-buffer TARGET)`. Never submits,
never moves focus. File sends an absolute `@path` mention, `@"path"` if it contains whitespace.
Buffer respects narrowing. Region without an active region, or file without a visited file: `user-error`.

### Send with prompt (`p l/r/d/f/b`): the same names plus `-with-prompt`
Resolve the text and target first, then `read-string` with `ai-repl-prompt-history`. With
TARGET current, call `(agent-shell-prompt-queue (concat TEXT "\n" PROMPT))`: it submits
when idle and queues when busy. Until the session is ready, ai-repl holds prompts and
submits them in order on `prompt-ready`, because agent-shell would deliver only the last.
Text already waiting at an idle prompt is submitted first, separated by a blank line, so
Send can stage context for it. While the agent is busy that text stays where it is.
If the agent failed to start: `user-error`, and held prompts move to the kill ring.

### Session controls, run with the target buffer current
- `M` `ai-repl-set-model`: `agent-shell-set-session-model`
- `S` `ai-repl-set-mode`: `agent-shell-set-session-mode`
- `i` `ai-repl-interrupt`: `agent-shell-interrupt`

## Keys

The same letters work under `SPC a a` (Spacemacs) and `C-c a` (`ai-repl-mode`):
`o` open, `R` resume, `q` quit, `v` show/hide, `r` resize, `M` model, `S` mode, `i` interrupt,
`s` send, `p` send with prompt, `m` move. `t` is unbound.
Keymaps: `ai-repl-command-map`, `ai-repl-send-map`, `ai-repl-send-prompt-map`, `ai-repl-move-map`.
In the layer, Return in an agent-shell buffer inserts a newline in Evil insert state and
submits in normal state.
