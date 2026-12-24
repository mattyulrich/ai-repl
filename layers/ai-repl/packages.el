;;; packages.el --- ai-repl layer packages file for Spacemacs -*- lexical-binding: t; -*-

;;; Commentary:

;; Spacemacs layer for ai-repl: a menu and side-window panel over agent-shell.
;; Provides the SPC a a prefix with nested sub-menus for send, prompt, and move.

;;; Code:

(defconst ai-repl-packages
  '(agent-shell                         ; brings in acp and shell-maker
    (ai-repl :location local)))

(defun ai-repl/init-agent-shell ()
  "Initialize the agent-shell package."
  (use-package agent-shell
    :defer t
    :config
    ;; Insert state writes multi-line prompts; normal state submits.
    (evil-define-key 'insert agent-shell-mode-map (kbd "RET") #'newline)
    (evil-define-key 'normal agent-shell-mode-map (kbd "RET") #'agent-shell-submit)
    ;; Evil would shadow the accept, reject, next and quit keys of diffs.
    (evil-set-initial-state 'agent-shell-diff-mode 'emacs)))

(defun ai-repl/init-ai-repl ()
  "Initialize the ai-repl package."
  (use-package ai-repl
    :commands (ai-repl-open
               ai-repl-resume
               ai-repl-quit
               ai-repl-toggle-visibility
               ai-repl-resize
               ai-repl--resize-delta
               ai-repl-set-model
               ai-repl-set-mode
               ai-repl-interrupt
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
    ;; Prefixes
    (spacemacs/declare-prefix "aa" "ai-repl")
    (spacemacs/declare-prefix "aas" "send")
    (spacemacs/declare-prefix "aap" "send+prompt")
    (spacemacs/declare-prefix "aam" "move")

    ;; Instances
    (spacemacs/set-leader-keys
      "aao" 'ai-repl-open
      "aaR" 'ai-repl-resume
      "aaq" 'ai-repl-quit
      "aav" 'ai-repl-toggle-visibility)

    ;; Session controls
    (spacemacs/set-leader-keys
      "aaM" 'ai-repl-set-model
      "aaS" 'ai-repl-set-mode
      "aai" 'ai-repl-interrupt)

    ;; Send (insert, no submit)
    (spacemacs/set-leader-keys
      "aasl" 'ai-repl-send-line
      "aasr" 'ai-repl-send-region
      "aasd" 'ai-repl-send-defun
      "aasf" 'ai-repl-send-file
      "aasb" 'ai-repl-send-buffer)

    ;; Send with prompt (insert + prompt + submit)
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
