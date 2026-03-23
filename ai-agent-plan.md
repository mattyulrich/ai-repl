# ai-repl Implementation Plan

## Context

ai-repl is a CIDER-style Emacs REPL integration for AI coding agents (Claude Code, Codex CLI). The current v0.1.0 implementation has basic session management and send functions but needs significant rework to support window management (side windows with toggle/resize/move), hierarchical keybinding menus, instance-numbered buffer naming, and proper submit behavior. The package must work in both vanilla Emacs (C-c a prefix) and Spacemacs (SPC a a prefix).

---

## File Structure

```
ai-repl/
├── ai-repl.el                      # Core package (~540 lines)
├── ai-agent-plan.md                 # This plan (canonical reference)
├── tests/
│   └── ai-repl-tests.el            # ERT test suite
├── layers/ai-repl/
│   ├── packages.el                  # Spacemacs layer
│   └── local/ai-repl -> ../../../   # Symlink (exists)
```

---

## Feature Specifications

### F1: Open (`o`)

**Buffer naming**: `*claude:ai-repl(N):project-name*` or `*codex:ai-repl(N):project-name*`
- N = instance number (1-indexed, auto-incremented)
- Agent name derived from `ai-repl-agent` custom var (`claude-code` → `"claude"`, `codex-cli` → `"codex"`)
- Project name from `project-current` with `default-directory` basename fallback
- Instance number: scan `buffer-list` for matching pattern via regex, take max + 1

**Behavior**:
1. Create vterm (or term fallback) buffer with the agent CLI command
2. Use `save-window-excursion` to create the buffer without auto-displaying it
3. Display the buffer in a side window via `display-buffer-in-side-window`
4. Side window uses `ai-repl-window-side` (default `'bottom`) and `ai-repl-window-size` (default `0.35`)

### F2: Quit (`q`)

1. If no active REPL buffer, message "No active AI REPL buffer"
2. If multiple instances, use `completing-read` to pick which one
3. Prompt with `y-or-n-p "Quit AI REPL ...?"`
4. If yes: gracefully shut down the agent first (Claude: `/exit`, Codex: Ctrl+C)
5. Poll for process exit (0.5s intervals, up to 5s), then force-kill if needed
6. Delete window and kill the buffer

### F3: Toggle Visibility (`v`)

1. If REPL window is visible → `delete-window` on it (buffer stays alive)
2. If REPL window is not visible → `ai-repl--display-in-side-window` to re-show

### F4: Resize (`r`)

1. Enter a transient keymap mode with message: "Resize: ↑/↓ to adjust | q/ESC to confirm"
2. Arrow keys resize by 2 lines/cols
3. q/ESC exits, saves new size as fraction to `ai-repl-window-size`
4. Spacemacs uses `spacemacs|define-transient-state` instead

### F5: Move (`m`) submenu — `b`(bottom), `t`(top), `l`(left), `r`(right)

1. Set `ai-repl-window-side` to chosen side
2. Delete current REPL window, re-display at new side

### F6: Send (`s`) submenu — `l`(line), `r`(region), `d`(defun), `f`(file), `b`(buffer)

Send pastes text + agent-specific newline (no submit):
- Claude Code: Shift+Return
- Codex CLI: Ctrl+J

### F7: Send with Prompt (`p`) submenu — same sub-keys as send

1. Extract text, prompt with `read-string` (with `ai-repl-prompt-history`)
2. Compose: text + "\n" + prompt
3. Send via bracketed paste + Enter (SUBMIT)

### F8: Toggle Agent (`t`)

Toggle between claude-code and codex-cli, prompt to restart if REPL is active.

---

## Customization Variables

| Variable | Type | Default | Description |
|----------|------|---------|-------------|
| `ai-repl-agent` | choice | `'claude-code` | Active agent |
| `ai-repl-claude-command` | string | `"claude"` | Claude CLI command |
| `ai-repl-codex-command` | string | `"codex"` | Codex CLI command |
| `ai-repl-backend` | choice | `'vterm` | Terminal backend |
| `ai-repl-window-side` | choice | `'bottom` | Side to pin REPL window |
| `ai-repl-window-size` | float | `0.35` | Window size as fraction |

---

## Keybinding Structure

### Vanilla Emacs (`C-c a` prefix)

```
C-c a o       → ai-repl-open
C-c a q       → ai-repl-quit
C-c a v       → ai-repl-toggle-visibility
C-c a r       → ai-repl-resize
C-c a t       → ai-repl-toggle-agent

C-c a m b/t/l/r  → move bottom/top/left/right
C-c a s l/r/d/f/b → send line/region/defun/file/buffer
C-c a p l/r/d/f/b → send-with-prompt line/region/defun/file/buffer
```

### Spacemacs (`SPC a a` prefix)

Same structure under `SPC a a`, with resize using `spacemacs|define-transient-state`.

---

## Implementation Status: COMPLETE (v0.2.0)

All features implemented and tested:
- 49/49 ERT tests passing
- Batch-mode tests for pure functions and keymaps
- Window management tests for side window, toggle, and move

### Manual Verification Checklist

- [ ] `SPC a a o` opens a Claude Code session in a bottom side window
- [ ] Buffer is named `*claude:ai-repl(1):ai-repl*`
- [ ] Running `SPC a a o` again creates instance (2)
- [ ] `SPC a a q` prompts and closes on yes
- [ ] `SPC a a v` hides the REPL; pressing again shows it
- [ ] `SPC a a r` enters resize transient state
- [ ] `SPC a a m t` moves REPL to top; `SPC a a m r` moves to right
- [ ] `SPC a a t` toggles agent, prompts restart if active
- [ ] `SPC a a s l` sends current line + agent-specific newline (does not submit)
- [ ] `SPC a a p l` prompts for text, sends line + prompt, SUBMITS
- [ ] Prompt history works (up arrow recalls previous prompts)
- [ ] `C-c a o` works in vanilla Emacs mode
- [ ] Which-key shows proper labels for all prefix keys
