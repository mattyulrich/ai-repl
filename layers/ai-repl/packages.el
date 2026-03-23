;;; packages.el --- ai-repl layer packages file for Spacemacs -*- lexical-binding: t; -*-

;;; Commentary:

;; Spacemacs layer for ai-repl: CIDER-style REPL for AI coding agents.
;; Provides SPC a a prefix with nested sub-menus for send, prompt, and move.

;;; Code:

(defconst ai-repl-packages
  '((ai-repl :location local)))

(defun ai-repl/init-ai-repl ()
  "Initialize the ai-repl package."
  (use-package ai-repl
    :commands (ai-repl-open
               ai-repl-quit
               ai-repl-toggle-visibility
               ai-repl-resize
               ai-repl-toggle-agent
               ai-repl-send-line
               ai-repl-send-region
               ai-repl-send-defun
               ai-repl-send-file
               ai-repl-send-buffer
               ai-repl-send-line-with-prompt
               ai-repl-send-region-with-prompt
               ai-repl-send-defun-with-prompt
               ai-repl-send-file-with-prompt
               ai-repl-send-buffer-with-prompt
               ai-repl-move-to-bottom
               ai-repl-move-to-top
               ai-repl-move-to-left
               ai-repl-move-to-right)
    :init
    ;; Top-level prefix
    (spacemacs/declare-prefix "aa" "ai-repl")

    ;; Sub-prefixes
    (spacemacs/declare-prefix "aas" "send")
    (spacemacs/declare-prefix "aap" "send+prompt")
    (spacemacs/declare-prefix "aam" "move")

    ;; Session management
    (spacemacs/set-leader-keys
      "aao" 'ai-repl-open
      "aaq" 'ai-repl-quit
      "aav" 'ai-repl-toggle-visibility
      "aat" 'ai-repl-toggle-agent)

    ;; Send (paste + agent-specific newline, no submit)
    (spacemacs/set-leader-keys
      "aasl" 'ai-repl-send-line
      "aasr" 'ai-repl-send-region
      "aasd" 'ai-repl-send-defun
      "aasf" 'ai-repl-send-file
      "aasb" 'ai-repl-send-buffer)

    ;; Send with prompt (paste + prompt + submit)
    (spacemacs/set-leader-keys
      "aapl" 'ai-repl-send-line-with-prompt
      "aapr" 'ai-repl-send-region-with-prompt
      "aapd" 'ai-repl-send-defun-with-prompt
      "aapf" 'ai-repl-send-file-with-prompt
      "aapb" 'ai-repl-send-buffer-with-prompt)

    ;; Move
    (spacemacs/set-leader-keys
      "aamb" 'ai-repl-move-to-bottom
      "aamt" 'ai-repl-move-to-top
      "aaml" 'ai-repl-move-to-left
      "aamr" 'ai-repl-move-to-right)

    ;; Resize transient state
    (spacemacs|define-transient-state ai-repl-resize
      :title "AI REPL Resize"
      :doc "\n[_↑_/_k_] shrink  [_↓_/_j_] grow  [_←_/_h_] narrower  [_→_/_l_] wider  [_q_] quit"
      :bindings
      ("k" (ai-repl--resize-delta -2 nil))
      ("<up>" (ai-repl--resize-delta -2 nil))
      ("j" (ai-repl--resize-delta 2 nil))
      ("<down>" (ai-repl--resize-delta 2 nil))
      ("h" (ai-repl--resize-delta -2 t))
      ("<left>" (ai-repl--resize-delta -2 t))
      ("l" (ai-repl--resize-delta 2 t))
      ("<right>" (ai-repl--resize-delta 2 t))
      ("q" nil :exit t))

    (spacemacs/set-leader-keys
      "aar" 'spacemacs/ai-repl-resize-transient-state/body)))

;;; packages.el ends here
