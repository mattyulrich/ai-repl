#!/usr/bin/env bash
# Try ai-repl in a throwaway copy of your Spacemacs, driven from the shell.
# See "Spacemacs sandbox" in AGENTS.md.
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
box=$HOME/.cache/ai-repl-sandbox
name=ai-repl-sandbox

in_box() {
  env -u DISPLAY -u WAYLAND_DISPLAY HOME="$box" XDG_RUNTIME_DIR="$box/run" \
    XDG_CONFIG_HOME="$box/.config" XDG_CACHE_HOME="$box/.cache" TERM=xterm-256color "$@"
}
evaluate() { in_box timeout "${TIMEOUT:-30}" emacsclient -s "$name" --eval "$1"; }
running() { [ -S "$box/run/emacs/$name" ] && evaluate t >/dev/null 2>&1; }

start() {
  if running; then echo "Already running; use stop first." >&2; exit 1; fi
  mkdir -p "$box/run" "$box/project"
  chmod 700 "$box" "$box/run"
  # Copies are refreshed each time, but packages the sandbox installed are kept.
  rsync -a "$HOME/.emacs.d" "$HOME/.spacemacs" "$box/"
  if [ -f "$HOME/.spacemacs.env" ]; then cp "$HOME/.spacemacs.env" "$box/"; fi
  # Always load the layer from this checkout.
  rm -f "$box/.emacs.d/private/ai-repl"
  ln -s "$repo/layers/ai-repl" "$box/.emacs.d/private/ai-repl"
  [ -d "$box/project/.git" ] || git init -q "$box/project"
  printf '(defun one ()\n  1)\n\n(defun two ()\n  2)\n' > "$box/project/code.el"

  # Redirect the whole subshells: a stray copy of stdout would hang `start | ...'.
  (cd "$box/project" && in_box setsid emacs --fg-daemon="$name" &) \
    >"$box/daemon.log" 2>&1 </dev/null
  echo "Starting; the first run installs packages. Log: $box/daemon.log"
  for _ in $(seq 180); do
    if running; then break; fi
    sleep 0.5
  done
  running || { tail -n 20 "$box/daemon.log" >&2; exit 1; }

  # A terminal frame of a useful size, for the window commands.
  (in_box setsid script -qfc "stty cols 200 rows 60; exec emacsclient -t -s $name" \
    /dev/null &) </dev/null >/dev/null 2>&1
  for _ in $(seq 40); do
    [ "$(evaluate "(and (seq-find (lambda (f) (frame-parameter f 'tty)) (frame-list)) t)")" = t ] && break
    sleep 0.25
  done
  evaluate "(progn (setenv \"AI_REPL_PYTHON\" \"$(command -v python3)\")
                   (setenv \"AI_REPL_ROOT\" \"$repo\")
                   (load \"$repo/scripts/sandbox.el\" nil t) 'ready)"
}

stop() {
  if running; then
    evaluate '(let (kill-emacs-query-functions) (kill-emacs))' >/dev/null 2>&1 || true
  fi
  if running; then echo "Still running" >&2; exit 1; fi
  echo "Stopped"
}

case "${1:-}" in
  start) start ;;
  eval) evaluate "${2:?usage: $0 eval EXPRESSION}" ;;
  stop) stop ;;
  clean) stop; rm -rf -- "$box"; echo "Removed $box" ;;
  *) echo "usage: $0 start | eval EXPRESSION | stop | clean" >&2; exit 2 ;;
esac
