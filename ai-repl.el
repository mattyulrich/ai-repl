;;; ai-repl.el --- CIDER-style REPL for AI coding agents -*- lexical-binding: t; -*-

;; Author: matty
;; Version: 0.2.0
;; Package-Requires: ((emacs "28.1"))
;; Keywords: tools, processes
;; URL: https://github.com/matty/ai-repl

;;; Commentary:

;; A CIDER-style REPL integration for AI coding agents (Claude Code, Codex CLI).
;; Opens a terminal buffer running an AI agent in a side window and provides
;; functions to send code/text from editing buffers to the agent.
;;
;; Features:
;; - Side window management (toggle, resize, move to any edge)
;; - Instance-numbered buffer naming (*claude:ai-repl(N):project*)
;; - Send text with agent-specific newline (no submit)
;; - Send text with prompt and submit
;; - Hierarchical keybindings (C-c a prefix, with s/p/m submenus)
;; - Spacemacs layer with SPC a a prefix

;;; Code:

(require 'vterm nil t)
(require 'term)

;; ──────────────────────────────────────────────────────────────────
;; Customization
;; ──────────────────────────────────────────────────────────────────

(defgroup ai-repl nil
  "CIDER-style REPL for AI coding agents."
  :group 'tools
  :prefix "ai-repl-")

(defcustom ai-repl-agent 'claude-code
  "Active AI agent."
  :type '(choice (const :tag "Claude Code" claude-code)
                 (const :tag "Codex CLI" codex-cli))
  :group 'ai-repl)

(defcustom ai-repl-claude-command "claude"
  "Command to launch Claude Code CLI."
  :type 'string
  :group 'ai-repl)

(defcustom ai-repl-codex-command "codex"
  "Command to launch Codex CLI."
  :type 'string
  :group 'ai-repl)

(defcustom ai-repl-backend 'vterm
  "Terminal backend for the REPL buffer."
  :type '(choice (const :tag "vterm" vterm)
                 (const :tag "term" term))
  :group 'ai-repl)

(defcustom ai-repl-window-side 'bottom
  "Side of the frame to display the REPL window."
  :type '(choice (const :tag "Bottom" bottom)
                 (const :tag "Top" top)
                 (const :tag "Left" left)
                 (const :tag "Right" right))
  :group 'ai-repl)

(defcustom ai-repl-window-size 0.35
  "Size of the REPL window as a fraction of the frame (0.0-1.0)."
  :type 'float
  :group 'ai-repl)

;; ──────────────────────────────────────────────────────────────────
;; Internal state
;; ──────────────────────────────────────────────────────────────────

(defvar ai-repl-prompt-history nil
  "History list for AI REPL prompts.")

(defvar ai-repl--last-buffer nil
  "The most recently created REPL buffer.")

;; ──────────────────────────────────────────────────────────────────
;; Internal helpers
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--agent-command ()
  "Return the shell command for the current agent."
  (pcase ai-repl-agent
    ('claude-code ai-repl-claude-command)
    ('codex-cli ai-repl-codex-command)
    (_ (error "Unknown agent: %s" ai-repl-agent))))

(defun ai-repl--agent-display-name ()
  "Return a short display name for the current agent."
  (pcase ai-repl-agent
    ('claude-code "claude")
    ('codex-cli "codex")))

(defun ai-repl--project-name ()
  "Return the current project name.
Uses `project-current' if available, falls back to `default-directory' basename."
  (if-let ((proj (project-current)))
      (file-name-nondirectory (directory-file-name (project-root proj)))
    (file-name-nondirectory (directory-file-name default-directory))))

(defun ai-repl--effective-backend ()
  "Return the effective backend, falling back to term if vterm unavailable."
  (if (and (eq ai-repl-backend 'vterm)
           (featurep 'vterm))
      'vterm
    'term))

;; ──────────────────────────────────────────────────────────────────
;; Buffer naming — *agent:ai-repl(N):project*
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--buffer-name-pattern ()
  "Return a regex matching all REPL buffers for the current agent and project."
  (format "\\`\\*%s:ai-repl(\\([0-9]+\\)):%s\\*\\'"
          (regexp-quote (ai-repl--agent-display-name))
          (regexp-quote (ai-repl--project-name))))

(defun ai-repl--next-instance-number ()
  "Return the next available instance number for a REPL buffer.
Scans the buffer list for matching buffers and returns max + 1."
  (let* ((pat (ai-repl--buffer-name-pattern))
         (nums (delq nil
                     (mapcar
                      (lambda (b)
                        (when (string-match pat (buffer-name b))
                          (string-to-number (match-string 1 (buffer-name b)))))
                      (buffer-list)))))
    (if nums (1+ (apply #'max nums)) 1)))

(defun ai-repl--make-buffer-name (n)
  "Return a REPL buffer name with instance number N."
  (format "*%s:ai-repl(%d):%s*"
          (ai-repl--agent-display-name) n (ai-repl--project-name)))

(defun ai-repl--all-repl-buffers ()
  "Return a list of all live REPL buffers for the current agent and project."
  (let ((pat (ai-repl--buffer-name-pattern)))
    (seq-filter (lambda (b)
                  (and (buffer-live-p b)
                       (string-match pat (buffer-name b))))
                (buffer-list))))

(defun ai-repl--current-buffer ()
  "Return the current REPL buffer (most recent), or nil."
  (if (and ai-repl--last-buffer (buffer-live-p ai-repl--last-buffer))
      ai-repl--last-buffer
    (setq ai-repl--last-buffer (car (ai-repl--all-repl-buffers)))))

(defun ai-repl--ensure-buffer ()
  "Return the current REPL buffer, signaling an error if none exists."
  (or (ai-repl--current-buffer)
      (error "No active AI REPL buffer.  Run `ai-repl-open' first")))

;; ──────────────────────────────────────────────────────────────────
;; Window management
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--display-in-side-window (buf)
  "Display BUF in a side window at the configured edge and size."
  (let ((size-param (if (memq ai-repl-window-side '(left right))
                        'window-width
                      'window-height)))
    (display-buffer buf
                    `((display-buffer-in-side-window)
                      (side . ,ai-repl-window-side)
                      (slot . 0)
                      (window-parameters . ((no-delete-other-windows . t)))
                      (,size-param . ,ai-repl-window-size)))))

(defun ai-repl--repl-window ()
  "Return the window displaying the current REPL buffer, or nil."
  (when-let ((buf (ai-repl--current-buffer)))
    (get-buffer-window buf t)))

;; ──────────────────────────────────────────────────────────────────
;; Text extraction helpers
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--current-line ()
  "Return the text of the current line."
  (buffer-substring-no-properties (line-beginning-position) (line-end-position)))

(defun ai-repl--region ()
  "Return the text of the active region."
  (unless (use-region-p)
    (error "No active region"))
  (buffer-substring-no-properties (region-beginning) (region-end)))

(defun ai-repl--defun ()
  "Return the text of the current defun."
  (save-excursion
    (let ((end (progn (end-of-defun) (point)))
          (beg (progn (beginning-of-defun) (point))))
      (buffer-substring-no-properties beg end))))

(defun ai-repl--file-path ()
  "Return the current buffer's file path."
  (or buffer-file-name
      (error "Buffer is not visiting a file")))

(defun ai-repl--buffer-contents ()
  "Return the full contents of the current buffer."
  (buffer-substring-no-properties (point-min) (point-max)))

;; ──────────────────────────────────────────────────────────────────
;; Sending text to the REPL
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--send-string (str)
  "Send STR to the REPL buffer via bracketed paste without submitting."
  (let ((buf (ai-repl--ensure-buffer)))
    (with-current-buffer buf
      (pcase (ai-repl--effective-backend)
        ('vterm (vterm-send-string str t))
        ('term
         (term-send-raw-string "\e[200~")
         (term-send-raw-string str)
         (term-send-raw-string "\e[201~"))))))

(defun ai-repl--send-enter ()
  "Send Enter/Return to the REPL buffer to submit input."
  (let ((buf (ai-repl--ensure-buffer)))
    (with-current-buffer buf
      (pcase (ai-repl--effective-backend)
        ('vterm (vterm-send-return))
        ('term (term-send-raw-string "\r"))))))

(defun ai-repl--send-agent-newline ()
  "Send an agent-specific newline (new line within input, not submit).
Claude Code uses Shift+Return, Codex uses Ctrl+J."
  (let ((buf (ai-repl--ensure-buffer)))
    (with-current-buffer buf
      (pcase ai-repl-agent
        ('claude-code
         (pcase (ai-repl--effective-backend)
           ('vterm (vterm-send-key "<return>" t))
           ('term (term-send-raw-string "\e[13;2u"))))
        ('codex-cli
         (pcase (ai-repl--effective-backend)
           ('vterm (vterm-send-key "j" nil nil t))
           ('term (term-send-raw-string "\x0a"))))))))

(defun ai-repl--send-and-newline (text)
  "Send TEXT to the REPL via bracketed paste, then send an agent-specific newline.
Does NOT submit — the newline creates a new line within the input."
  (ai-repl--send-string text)
  (ai-repl--send-agent-newline))

(defun ai-repl--send-with-prompt (text)
  "Compose TEXT with a user-supplied prompt, send to REPL, and submit."
  (let ((prompt (read-string "AI prompt: " nil 'ai-repl-prompt-history)))
    (ai-repl--send-string (concat text "\n" prompt))
    (ai-repl--send-enter)))

;; ──────────────────────────────────────────────────────────────────
;; Session management
;; ──────────────────────────────────────────────────────────────────

;;;###autoload
(defun ai-repl-open ()
  "Open a new AI REPL session in a side window.
Creates a new instance-numbered buffer running the configured agent."
  (interactive)
  (let* ((n (ai-repl--next-instance-number))
         (buf-name (ai-repl--make-buffer-name n))
         (cmd (ai-repl--agent-command))
         (buf (pcase (ai-repl--effective-backend)
                ('vterm
                 (let ((vterm-buffer-name buf-name)
                       (vterm-shell cmd))
                   (save-window-excursion
                     (vterm)
                     (current-buffer))))
                ('term
                 (save-window-excursion
                   (ansi-term cmd buf-name)
                   (current-buffer))))))
    (setq ai-repl--last-buffer buf)
    (ai-repl--display-in-side-window buf)
    (message "Opened %s REPL: %s" (ai-repl--agent-display-name) buf-name)))

(defun ai-repl--graceful-shutdown (buf callback)
  "Send the agent's quit command in BUF, then call CALLBACK when the process ends.
Claude Code receives \"/exit\", Codex CLI receives Ctrl+C.
Polls every 0.5s for up to 5s, then force-kills the process."
  (with-current-buffer buf
    (pcase ai-repl-agent
      ('claude-code
       (pcase (ai-repl--effective-backend)
         ('vterm (vterm-send-string "/exit" nil) (vterm-send-return))
         ('term (term-send-raw-string "/exit\r"))))
      ('codex-cli
       (pcase (ai-repl--effective-backend)
         ('vterm (vterm-send-key "c" nil nil t))
         ('term (term-send-raw-string "\x03"))))))
  (let ((proc (get-buffer-process buf)))
    (if (or (null proc) (not (process-live-p proc)))
        (funcall callback)
      (let ((attempts 0)
            (timer nil))
        (setq timer
              (run-with-timer
               0.5 0.5
               (lambda ()
                 (setq attempts (1+ attempts))
                 (cond
                  ((or (not (buffer-live-p buf))
                       (let ((p (get-buffer-process buf)))
                         (or (null p) (not (process-live-p p)))))
                   (cancel-timer timer)
                   (funcall callback))
                  ((>= attempts 10)
                   (cancel-timer timer)
                   (let ((p (get-buffer-process buf)))
                     (when (and p (process-live-p p))
                       (delete-process p)))
                   (funcall callback))))))))))

;;;###autoload
(defun ai-repl-quit ()
  "Quit the AI REPL, gracefully shutting down the agent first.
If multiple instances exist, use `completing-read' to pick one."
  (interactive)
  (let ((buffers (ai-repl--all-repl-buffers)))
    (cond
     ((null buffers)
      (message "No active AI REPL buffer"))
     (t
      (let* ((buf (if (= 1 (length buffers))
                      (car buffers)
                    (get-buffer
                     (completing-read "Quit REPL: "
                                      (mapcar #'buffer-name buffers)
                                      nil t))))
             (win (get-buffer-window buf t)))
        (when (y-or-n-p (format "Quit AI REPL %s? " (buffer-name buf)))
          (message "Shutting down AI agent...")
          (ai-repl--graceful-shutdown
           buf
           (lambda ()
             (when (and win (window-live-p win))
               (delete-window win))
             (when (buffer-live-p buf)
               (kill-buffer buf))
             (when (eq buf ai-repl--last-buffer)
               (setq ai-repl--last-buffer (car (ai-repl--all-repl-buffers))))
             (message "AI REPL quit")))))))))

;;;###autoload
(defun ai-repl-toggle-visibility ()
  "Toggle the visibility of the REPL window.
If visible, hide it (buffer stays alive).  If hidden, show it in the side window."
  (interactive)
  (let ((buf (ai-repl--ensure-buffer)))
    (if-let ((win (get-buffer-window buf t)))
        (progn
          (delete-window win)
          (message "AI REPL hidden"))
      (ai-repl--display-in-side-window buf)
      (message "AI REPL shown"))))

;;;###autoload
(defun ai-repl-toggle-agent ()
  "Toggle `ai-repl-agent' between claude-code and codex-cli.
If a REPL buffer is active, prompt to restart it."
  (interactive)
  (setq ai-repl-agent
        (if (eq ai-repl-agent 'claude-code) 'codex-cli 'claude-code))
  (message "AI agent set to %s" (ai-repl--agent-display-name))
  (when (ai-repl--current-buffer)
    (when (y-or-n-p "REPL is active.  Restart with new agent? ")
      (let ((buf (ai-repl--current-buffer)))
        (when-let ((win (get-buffer-window buf t)))
          (delete-window win))
        (kill-buffer buf)
        (setq ai-repl--last-buffer nil))
      (ai-repl-open))))

;; ──────────────────────────────────────────────────────────────────
;; Move commands
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--move-to-side (side)
  "Move the REPL window to SIDE (top, bottom, left, right)."
  (let ((buf (ai-repl--ensure-buffer)))
    (setq ai-repl-window-side side)
    (when-let ((win (get-buffer-window buf t)))
      (delete-window win))
    (ai-repl--display-in-side-window buf)
    (message "AI REPL moved to %s" side)))

;;;###autoload
(defun ai-repl-move-to-bottom ()
  "Move the REPL window to the bottom."
  (interactive)
  (ai-repl--move-to-side 'bottom))

;;;###autoload
(defun ai-repl-move-to-top ()
  "Move the REPL window to the top."
  (interactive)
  (ai-repl--move-to-side 'top))

;;;###autoload
(defun ai-repl-move-to-left ()
  "Move the REPL window to the left."
  (interactive)
  (ai-repl--move-to-side 'left))

;;;###autoload
(defun ai-repl-move-to-right ()
  "Move the REPL window to the right."
  (interactive)
  (ai-repl--move-to-side 'right))

;; ──────────────────────────────────────────────────────────────────
;; Resize
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--resize-delta (delta horizontal)
  "Resize the REPL window by DELTA lines/columns.
If HORIZONTAL is non-nil, resize width; otherwise resize height."
  (when-let ((win (ai-repl--repl-window)))
    (with-selected-window win
      (window-resize win delta horizontal))
    (ai-repl--save-window-size)))

(defun ai-repl--save-window-size ()
  "Save the current REPL window size as a fraction to `ai-repl-window-size'."
  (when-let ((win (ai-repl--repl-window)))
    (let ((frac (if (memq ai-repl-window-side '(left right))
                    (/ (float (window-width win)) (frame-width))
                  (/ (float (window-height win)) (frame-height)))))
      (setq ai-repl-window-size frac))))

;;;###autoload
(defun ai-repl-resize ()
  "Enter resize mode for the REPL window.
Use arrow keys to adjust size, q or ESC to confirm."
  (interactive)
  (unless (ai-repl--repl-window)
    (error "AI REPL window is not visible"))
  (let ((horizontal (memq ai-repl-window-side '(left right)))
        (map (make-sparse-keymap)))
    (define-key map (kbd "<up>") (lambda () (interactive) (ai-repl--resize-delta -2 horizontal)
                                   (message "Resize: ↑/↓ to adjust | q/ESC to confirm")))
    (define-key map (kbd "<down>") (lambda () (interactive) (ai-repl--resize-delta 2 horizontal)
                                     (message "Resize: ↑/↓ to adjust | q/ESC to confirm")))
    (define-key map (kbd "<left>") (lambda () (interactive) (ai-repl--resize-delta -2 t)
                                     (message "Resize: ←/→ to adjust | q/ESC to confirm")))
    (define-key map (kbd "<right>") (lambda () (interactive) (ai-repl--resize-delta 2 t)
                                      (message "Resize: ←/→ to adjust | q/ESC to confirm")))
    (define-key map (kbd "q") (lambda () (interactive) (message "Resize confirmed")))
    (define-key map (kbd "<escape>") (lambda () (interactive) (message "Resize confirmed")))
    (set-transient-map map t (lambda () (message "Resize confirmed")))
    (message "Resize: ↑/↓/←/→ to adjust | q/ESC to confirm")))

;; ──────────────────────────────────────────────────────────────────
;; Send functions (paste + agent-specific newline, no submit)
;; ──────────────────────────────────────────────────────────────────

;;;###autoload
(defun ai-repl-send-line ()
  "Send the current line to the AI REPL with an agent-specific newline."
  (interactive)
  (ai-repl--send-and-newline (ai-repl--current-line)))

;;;###autoload
(defun ai-repl-send-region ()
  "Send the active region to the AI REPL with an agent-specific newline."
  (interactive)
  (ai-repl--send-and-newline (ai-repl--region)))

;;;###autoload
(defun ai-repl-send-defun ()
  "Send the current defun to the AI REPL with an agent-specific newline."
  (interactive)
  (ai-repl--send-and-newline (ai-repl--defun)))

;;;###autoload
(defun ai-repl-send-file ()
  "Send the current file path to the AI REPL with an agent-specific newline."
  (interactive)
  (ai-repl--send-and-newline (ai-repl--file-path)))

;;;###autoload
(defun ai-repl-send-buffer ()
  "Send the full buffer contents to the AI REPL with an agent-specific newline."
  (interactive)
  (ai-repl--send-and-newline (ai-repl--buffer-contents)))

;; ──────────────────────────────────────────────────────────────────
;; Send-with-prompt functions (paste + prompt + submit)
;; ──────────────────────────────────────────────────────────────────

;;;###autoload
(defun ai-repl-send-line-with-prompt ()
  "Send the current line with a prompt to the AI REPL and submit."
  (interactive)
  (ai-repl--send-with-prompt (ai-repl--current-line)))

;;;###autoload
(defun ai-repl-send-region-with-prompt ()
  "Send the active region with a prompt to the AI REPL and submit."
  (interactive)
  (ai-repl--send-with-prompt (ai-repl--region)))

;;;###autoload
(defun ai-repl-send-defun-with-prompt ()
  "Send the current defun with a prompt to the AI REPL and submit."
  (interactive)
  (ai-repl--send-with-prompt (ai-repl--defun)))

;;;###autoload
(defun ai-repl-send-file-with-prompt ()
  "Send the current file path with a prompt to the AI REPL and submit."
  (interactive)
  (ai-repl--send-with-prompt (ai-repl--file-path)))

;;;###autoload
(defun ai-repl-send-buffer-with-prompt ()
  "Send the full buffer contents with a prompt to the AI REPL and submit."
  (interactive)
  (ai-repl--send-with-prompt (ai-repl--buffer-contents)))

;; ──────────────────────────────────────────────────────────────────
;; Keybindings — hierarchical prefix keymaps
;; ──────────────────────────────────────────────────────────────────

(define-prefix-command 'ai-repl-command-map)
(define-prefix-command 'ai-repl-send-map)
(define-prefix-command 'ai-repl-send-prompt-map)
(define-prefix-command 'ai-repl-move-map)

;; Top-level commands
(define-key ai-repl-command-map (kbd "o") #'ai-repl-open)
(define-key ai-repl-command-map (kbd "q") #'ai-repl-quit)
(define-key ai-repl-command-map (kbd "v") #'ai-repl-toggle-visibility)
(define-key ai-repl-command-map (kbd "r") #'ai-repl-resize)
(define-key ai-repl-command-map (kbd "t") #'ai-repl-toggle-agent)

;; Sub-maps
(define-key ai-repl-command-map (kbd "s") 'ai-repl-send-map)
(define-key ai-repl-command-map (kbd "p") 'ai-repl-send-prompt-map)
(define-key ai-repl-command-map (kbd "m") 'ai-repl-move-map)

;; Send map
(define-key ai-repl-send-map (kbd "l") #'ai-repl-send-line)
(define-key ai-repl-send-map (kbd "r") #'ai-repl-send-region)
(define-key ai-repl-send-map (kbd "d") #'ai-repl-send-defun)
(define-key ai-repl-send-map (kbd "f") #'ai-repl-send-file)
(define-key ai-repl-send-map (kbd "b") #'ai-repl-send-buffer)

;; Send-with-prompt map
(define-key ai-repl-send-prompt-map (kbd "l") #'ai-repl-send-line-with-prompt)
(define-key ai-repl-send-prompt-map (kbd "r") #'ai-repl-send-region-with-prompt)
(define-key ai-repl-send-prompt-map (kbd "d") #'ai-repl-send-defun-with-prompt)
(define-key ai-repl-send-prompt-map (kbd "f") #'ai-repl-send-file-with-prompt)
(define-key ai-repl-send-prompt-map (kbd "b") #'ai-repl-send-buffer-with-prompt)

;; Move map
(define-key ai-repl-move-map (kbd "b") #'ai-repl-move-to-bottom)
(define-key ai-repl-move-map (kbd "t") #'ai-repl-move-to-top)
(define-key ai-repl-move-map (kbd "l") #'ai-repl-move-to-left)
(define-key ai-repl-move-map (kbd "r") #'ai-repl-move-to-right)

;;;###autoload
(define-minor-mode ai-repl-mode
  "Global minor mode that activates ai-repl keybindings under `C-c a'."
  :global t
  :lighter " AI-REPL"
  :keymap (let ((map (make-sparse-keymap)))
            (define-key map (kbd "C-c a") 'ai-repl-command-map)
            map))

(provide 'ai-repl)

;;; ai-repl.el ends here
