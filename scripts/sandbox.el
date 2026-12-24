;;; sandbox.el --- Helpers for spacemacs-sandbox.sh -*- lexical-binding: t; -*-

;;; Commentary:

;; Loaded into the sandbox by scripts/spacemacs-sandbox.sh.  Replaces the real
;; agents with tests/mock-acp-agent.py, so nothing costs money or needs a login.

;;; Code:

(require 'cl-lib)
(require 'ai-repl)

(defun sandbox--config (identifier name)
  "Return an agent config that runs the mock as IDENTIFIER, shown as NAME."
  (agent-shell-make-agent-config
   :identifier identifier
   :mode-line-name name
   :buffer-name name
   :shell-prompt (concat name "> ")
   :shell-prompt-regexp (concat name "> ")
   :client-maker (lambda (buffer)
                   (agent-shell--make-acp-client
                    :command (getenv "AI_REPL_PYTHON")
                    :command-params
                    (list (expand-file-name "tests/mock-acp-agent.py"
                                            (getenv "AI_REPL_ROOT"))
                          "--name" name)
                    :context-buffer buffer))))

(setq agent-shell-agent-configs
      (list (sandbox--config 'claude-code "Claude")
            (sandbox--config 'codex "Codex")))

(defun sandbox-key (keys &optional choice text prefix)
  "Run the command on leader KEYS, such as \"aao\", and return the state.
CHOICE is a regexp answering any `completing-read', TEXT answers any
`read-string', and PREFIX non-nil passes a prefix argument."
  (select-frame (seq-find (lambda (f) (frame-parameter f 'tty)) (frame-list)))
  (set-buffer (window-buffer))
  (cl-letf (((symbol-function 'completing-read)
             (lambda (prompt collection &rest _)
               (let ((all (all-completions "" collection)))
                 (or (seq-find (lambda (c) (string-match-p (or choice "") c)) all)
                     (error "%s: nothing matches %S in %S" prompt choice all)))))
            ((symbol-function 'read-string) (lambda (&rest _) (or text "")))
            ((symbol-function 'y-or-n-p) #'always))
    (let ((current-prefix-arg (and prefix '(4))))
      (call-interactively (lookup-key spacemacs-default-map keys))))
  (sandbox-state))

(defun sandbox-state ()
  "Return the selected buffer and the windows and status of each instance."
  (list :selected (buffer-name (window-buffer))
        :windows (mapcar (lambda (w)
                           (list (buffer-name (window-buffer w))
                                 (window-parameter w 'window-side)
                                 (window-total-width w) (window-total-height w)))
                         (window-list nil 'never))
        :instances (mapcar (lambda (b)
                             (cons (buffer-name b) (agent-shell-status :shell-buffer b)))
                           (agent-shell-buffers))))

(defun sandbox-tail (name &optional count)
  "Return the last COUNT characters, default 500, of an instance's buffer.
NAME is the start of its name, as titles are added to names later."
  (with-current-buffer (or (seq-find (lambda (b) (string-prefix-p name (buffer-name b)))
                                     (agent-shell-buffers))
                           (error "No instance called %s" name))
    (buffer-substring-no-properties
     (max (point-min) (- (point-max) (or count 500))) (point-max))))

(select-frame (seq-find (lambda (f) (frame-parameter f 'tty)) (frame-list)))
(switch-to-buffer (find-file-noselect "~/project/code.el"))
(goto-char (point-min))

;;; sandbox.el ends here
