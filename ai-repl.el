;;; ai-repl.el --- Menu and side-window panel for agent-shell -*- lexical-binding: t; -*-

;; Author: matty
;; Version: 0.3.0
;; Package-Requires: ((emacs "29.1") (agent-shell "1.1.7"))
;; Keywords: tools, processes
;; URL: https://github.com/matty/ai-repl

;;; Commentary:

;; A thin layer over agent-shell, which owns the sessions, agents, models and
;; permissions.  ai-repl adds a menu, a side-window panel, and commands that
;; send code/text from editing buffers to an agent.
;;
;; Features:
;; - Any number of agent instances, side by side in one panel
;; - Panel management (toggle, resize, move to any edge)
;; - Send text to an agent's prompt (no submit)
;; - Send text with a prompt and submit
;; - Hierarchical keybindings (C-c a prefix, with s/p/m submenus)
;; - Spacemacs layer with SPC a a prefix

;;; Code:

(require 'agent-shell)
(require 'map)
(require 'seq)

;; ──────────────────────────────────────────────────────────────────
;; Customization
;; ──────────────────────────────────────────────────────────────────

(defgroup ai-repl nil
  "Menu and side-window panel for agent-shell."
  :group 'tools
  :prefix "ai-repl-")

(defcustom ai-repl-default-agent 'claude-code
  "Agent preselected by `ai-repl-open' and `ai-repl-resume'.
An agent-shell identifier, such as `claude-code' or `codex'."
  :type 'symbol
  :group 'ai-repl)

(defcustom ai-repl-window-side 'bottom
  "Side of the frame to display the panel."
  :type '(choice (const :tag "Bottom" bottom)
                 (const :tag "Top" top)
                 (const :tag "Left" left)
                 (const :tag "Right" right))
  :group 'ai-repl)

(defcustom ai-repl-window-size 0.35
  "Size of the panel as a fraction of the frame (0.0-1.0)."
  :type 'float
  :group 'ai-repl)

;; ──────────────────────────────────────────────────────────────────
;; Internal state
;; ──────────────────────────────────────────────────────────────────

(defvar ai-repl-prompt-history nil
  "History list for AI REPL prompts.")

(defvar-local ai-repl--slot nil
  "Side-window slot of this buffer, or nil if it was never displayed.")
(put 'ai-repl--slot 'permanent-local t)

(defvar-local ai-repl--pending-prompts nil
  "Prompts to submit, in order, once this instance's session is ready.")

;; ──────────────────────────────────────────────────────────────────
;; Instances
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--instances ()
  "Return every live agent-shell buffer, this project's first."
  (seq-uniq (append (agent-shell-project-buffers) (agent-shell-buffers)) #'eq))

(defun ai-repl--ensure-instances ()
  "Return `ai-repl--instances', signaling an error if there are none."
  (or (ai-repl--instances)
      (user-error "No active AI REPL.  Run `ai-repl-open' first")))

(defun ai-repl--read-choice (prompt choices)
  "Read one of CHOICES, an alist of (NAME . VALUE), with PROMPT.
Completion keeps the order of CHOICES.  Return the chosen value."
  (let ((name (completing-read
               prompt
               (lambda (string pred action)
                 (if (eq action 'metadata)
                     '(metadata (display-sort-function . identity)
                                (cycle-sort-function . identity))
                   (complete-with-action action choices string pred)))
               nil t nil nil (caar choices))))
    (cdr (assoc name choices))))

(defun ai-repl--buffer-choices (buffers)
  "Return an alist of (NAME . BUFFER) for BUFFERS."
  (mapcar (lambda (buf) (cons (buffer-name buf) buf)) buffers))

(defun ai-repl--target (&optional pick)
  "Return the instance to act on.
That is this project's most recently used one, or with PICK non-nil one
chosen from all instances."
  (if pick
      (ai-repl--read-choice "AI REPL: "
                            (ai-repl--buffer-choices (ai-repl--ensure-instances)))
    (or (car (agent-shell-project-buffers))
        (user-error "No AI REPL in this project.  Run `ai-repl-open', or use a prefix argument to pick another"))))

;; ──────────────────────────────────────────────────────────────────
;; Window management
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--buffer-slot (buf)
  "Return the side-window slot of BUF, assigning the lowest free one if needed."
  (or (buffer-local-value 'ai-repl--slot buf)
      (let ((taken (delq nil (mapcar (lambda (b) (buffer-local-value 'ai-repl--slot b))
                                     (buffer-list))))
            (slot 0))
        (while (memq slot taken)
          (setq slot (1+ slot)))
        (with-current-buffer buf
          (setq ai-repl--slot slot)))))

(defun ai-repl--display-buffer (buffer alist)
  "Display BUFFER in a side window at the configured edge and size.
A `display-buffer' action function; ALIST is its action alist.  Each
buffer has a slot of its own, as windows sharing one replace each other."
  (let ((size-param (if (memq ai-repl-window-side '(left right))
                        'window-width
                      'window-height)))
    (display-buffer-in-side-window
     buffer
     (append `((side . ,ai-repl-window-side)
               (slot . ,(ai-repl--buffer-slot buffer))
               (window-parameters . ((no-delete-other-windows . t)))
               (,size-param . ,ai-repl-window-size))
             alist))))

(defun ai-repl--restore-focus (window buffer)
  "Select WINDOW again if displaying BUFFER took the focus from it."
  (when (and (window-live-p window)
             (eq (window-buffer (selected-window)) buffer))
    (select-window window)))

(setq agent-shell-display-action '(ai-repl--display-buffer))

(defun ai-repl--panel-windows (&optional buffers all-frames)
  "Return the side windows showing BUFFERS, by default every instance.
Look in the selected frame only, unless ALL-FRAMES is non-nil."
  (seq-filter (lambda (win) (window-parameter win 'window-side))
              (mapcan (lambda (buf) (get-buffer-window-list buf 'nomini all-frames))
                      (or buffers (agent-shell-buffers)))))

(defun ai-repl--delete-windows (windows)
  "Delete those of WINDOWS that are still live."
  (dolist (win windows)
    (when (window-live-p win)
      (delete-window win))))

;; ──────────────────────────────────────────────────────────────────
;; Text extraction helpers
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--current-line ()
  "Return the text of the current line."
  (buffer-substring-no-properties (line-beginning-position) (line-end-position)))

(defun ai-repl--region ()
  "Return the text of the active region."
  (unless (use-region-p)
    (user-error "No active region"))
  (buffer-substring-no-properties (region-beginning) (region-end)))

(defun ai-repl--defun ()
  "Return the text of the current defun."
  (save-excursion
    (let ((end (progn (end-of-defun) (point)))
          (beg (progn (beginning-of-defun) (point))))
      (buffer-substring-no-properties beg end))))

(defun ai-repl--file-mention ()
  "Return an @ mention of the current buffer's file."
  (let ((path (expand-file-name
               (or buffer-file-name
                   (user-error "Buffer is not visiting a file")))))
    (format (if (string-match-p "[[:space:]]" path) "@\"%s\"" "@%s") path)))

(defun ai-repl--buffer-contents ()
  "Return the contents of the current buffer, as narrowed."
  (buffer-substring-no-properties (point-min) (point-max)))

;; ──────────────────────────────────────────────────────────────────
;; Sending text to an instance
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--send (text pick)
  "Insert TEXT at the target's prompt without submitting or moving focus.
PICK is as in `ai-repl--target'."
  (let ((target (ai-repl--target pick)))
    ;; From elsewhere, agent-shell may insert into a viewport, which
    ;; does not support keeping the focus.
    (with-current-buffer target
      (agent-shell-insert :text text :no-focus t :shell-buffer target))))

(defun ai-repl--send-with-prompt (text pick)
  "Submit TEXT followed by a prompt read from the user.
If the target is busy, agent-shell queues it.  PICK is as in
`ai-repl--target'."
  (let* ((target (ai-repl--target pick))
         (prompt (read-string "AI prompt: " nil 'ai-repl-prompt-history)))
    (ai-repl--submit target (concat text "\n" prompt))))

(defun ai-repl--once (buffer event function)
  "Call FUNCTION the next time agent-shell emits EVENT in BUFFER."
  (let (token)
    (setq token (agent-shell-subscribe-to
                 :shell-buffer buffer
                 :event event
                 :on-event (lambda (_event)
                             (with-current-buffer buffer
                               (agent-shell-unsubscribe :subscription token))
                             (funcall function))))))

(defun ai-repl--submit (buffer prompt)
  "Submit PROMPT to BUFFER's agent, or queue it if the agent is busy.
Until the session is ready, prompts are held here: agent-shell would
deliver only the last of several."
  (with-current-buffer buffer
    (cond ((eq (agent-shell-status) 'failed)
           (user-error "%s failed to start; see its buffer" (buffer-name)))
          (ai-repl--pending-prompts
           (setq ai-repl--pending-prompts
                 (append ai-repl--pending-prompts (list prompt))))
          ((agent-shell-session-id)
           (ai-repl--submit-now prompt))
          (t
           (setq ai-repl--pending-prompts (list prompt))
           (ai-repl--once buffer 'prompt-ready
                          (lambda () (ai-repl--submit-pending buffer)))
           (agent-shell-subscribe-to
            :shell-buffer buffer
            :event 'error
            ;; The status changes only after this event, and not every
            ;; error is fatal.
            :on-event (lambda (_event)
                        (run-at-time 0 nil #'ai-repl--return-pending buffer)))))))

(defun ai-repl--submit-now (prompt)
  "Submit PROMPT in the current instance, after any text waiting there.
If the agent is busy, queue PROMPT and leave that text alone."
  (agent-shell-prompt-queue
   (if (and (eq (agent-shell-status) 'ready) (ai-repl--draft-p))
       (concat "\n\n" prompt)
     prompt)))

(defun ai-repl--draft-p ()
  "Return non-nil if the current instance holds text not yet submitted."
  (when-let* ((process (get-buffer-process (current-buffer))))
    (string-match-p "[^[:space:]]"
                    (buffer-substring-no-properties (process-mark process)
                                                    (point-max)))))

(defun ai-repl--submit-pending (buffer)
  "Submit the prompts held for BUFFER, oldest first."
  (with-current-buffer buffer
    (let ((prompts ai-repl--pending-prompts))
      (setq ai-repl--pending-prompts nil)
      (mapc #'ai-repl--submit-now prompts))))

(defun ai-repl--return-pending (buffer)
  "If BUFFER's agent failed to start, move its held prompts to the kill ring."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (when (and ai-repl--pending-prompts
                 (eq (agent-shell-status) 'failed))
        (kill-new (string-join ai-repl--pending-prompts "\n\n"))
        (setq ai-repl--pending-prompts nil)
        (message "%s failed to start; your prompt is in the kill ring"
                 (buffer-name))))))

;; ──────────────────────────────────────────────────────────────────
;; Session management
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--installed-configs ()
  "Return the agent-shell configs whose agent command is installed.
Keep those with invalid settings, so that choosing one says what is wrong."
  (seq-filter
   (lambda (config)
     (when-let* ((client-maker (map-elt config :client-maker)))
       (condition-case nil
           (when-let* ((command (map-elt (funcall client-maker (current-buffer))
                                         :command)))
             (executable-find command))
         (error t))))
   (mapcar (lambda (entry)
             (if (functionp entry) (funcall entry) entry))
           (if (functionp agent-shell-agent-configs)
               (funcall agent-shell-agent-configs)
             agent-shell-agent-configs))))

(defun ai-repl--read-agent ()
  "Ask for one of the installed agents and return its config."
  (let ((agent-shell-agent-configs
         (or (ai-repl--installed-configs)
             (user-error "No agent installed; see `agent-shell-agent-configs'")))
        (agent-shell-preferred-agent-config
         (cons 'preselect ai-repl-default-agent)))
    (or (agent-shell-select-config :prompt "AI agent: ")
        (user-error "No agent selected"))))

(defun ai-repl--start (strategy)
  "Start a new instance with session STRATEGY, keeping the selected window.
Return its buffer."
  (let ((config (ai-repl--read-agent))
        (agent-shell-session-strategy strategy))
    (save-selected-window
      (agent-shell-start :config config))))

;;;###autoload
(defun ai-repl-open ()
  "Open a new AI REPL in the panel, asking which agent to run.
Existing instances are never reused."
  (interactive)
  (ai-repl--start 'new))

;;;###autoload
(defun ai-repl-resume ()
  "Open a new AI REPL, asking which agent to run and which session to resume."
  (interactive)
  (let ((buf (ai-repl--start 'prompt)))
    ;; agent-shell displays the buffer later, once a session is chosen.
    (when (buffer-live-p buf)
      (ai-repl--once buf 'session-selected
                     (lambda ()
                       ;; It also selects it, once its own subscriber has run.
                       (run-at-time 0 nil #'ai-repl--restore-focus
                                    (selected-window) buf))))
    buf))

(defun ai-repl--kill (buf)
  "Kill BUF and delete its panel windows, unless killing it is refused."
  (when (buffer-live-p buf)
    (let ((windows (ai-repl--panel-windows (list buf) t)))
      (when (kill-buffer buf)
        (ai-repl--delete-windows windows)))))

;;;###autoload
(defun ai-repl-quit ()
  "Quit an AI REPL, shutting down its agent.
If multiple instances exist, ask for one of them or all."
  (interactive)
  (let ((instances (ai-repl--instances)))
    (if (null instances)
        (message "No active AI REPL")
      (let* ((choice (if (cdr instances)
                         (ai-repl--read-choice
                          "Quit AI REPL: "
                          (append (ai-repl--buffer-choices instances)
                                  '(("All" . all))))
                       (car instances)))
             (all (eq choice 'all)))
        (when (and choice
                   (y-or-n-p (if all
                                 (format "Quit all %d AI REPLs? " (length instances))
                               (format "Quit AI REPL %s? " (buffer-name choice)))))
          (mapc #'ai-repl--kill (if all instances (list choice))))))))

(defun ai-repl--show (buffers)
  "Show BUFFERS in the panel without selecting it."
  (dolist (buf buffers)
    (ai-repl--display-buffer buf nil)))

;;;###autoload
(defun ai-repl-toggle-visibility ()
  "Toggle the visibility of the panel.
If any instance is visible in it, hide them all (buffers stay alive).
Otherwise show every instance."
  (interactive)
  (let ((instances (ai-repl--ensure-instances)))
    (if-let* ((windows (ai-repl--panel-windows)))
        (progn
          (ai-repl--delete-windows windows)
          (message "AI REPL hidden"))
      (ai-repl--show instances)
      (message "AI REPL shown"))))

;;;###autoload
(defun ai-repl-set-model (&optional pick)
  "Set the session model of the target AI REPL.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (with-current-buffer (ai-repl--target pick)
    (agent-shell-set-session-model)))

;;;###autoload
(defun ai-repl-set-mode (&optional pick)
  "Set the session mode of the target AI REPL.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (with-current-buffer (ai-repl--target pick)
    (agent-shell-set-session-mode)))

;;;###autoload
(defun ai-repl-interrupt (&optional pick)
  "Interrupt the target AI REPL.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (with-current-buffer (ai-repl--target pick)
    (agent-shell-interrupt)))

;; ──────────────────────────────────────────────────────────────────
;; Move commands
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--move-to-side (side)
  "Move the panel to SIDE (top, bottom, left, right).
Redisplay the visible instances there, or all if none is visible."
  (let* ((instances (ai-repl--ensure-instances))
         (windows (ai-repl--panel-windows))
         (focused (and (memq (selected-window) windows)
                       (window-buffer (selected-window)))))
    (setq ai-repl-window-side side)
    (when windows
      (setq instances (seq-uniq (mapcar #'window-buffer windows) #'eq)))
    (ai-repl--delete-windows windows)
    (ai-repl--show instances)
    (when focused
      (select-window (car (ai-repl--panel-windows (list focused)))))
    (message "AI REPL moved to %s" side)))

;;;###autoload
(defun ai-repl-move-to-bottom ()
  "Move the panel to the bottom."
  (interactive)
  (ai-repl--move-to-side 'bottom))

;;;###autoload
(defun ai-repl-move-to-top ()
  "Move the panel to the top."
  (interactive)
  (ai-repl--move-to-side 'top))

;;;###autoload
(defun ai-repl-move-to-left ()
  "Move the panel to the left."
  (interactive)
  (ai-repl--move-to-side 'left))

;;;###autoload
(defun ai-repl-move-to-right ()
  "Move the panel to the right."
  (interactive)
  (ai-repl--move-to-side 'right))

;; ──────────────────────────────────────────────────────────────────
;; Resize
;; ──────────────────────────────────────────────────────────────────

(defun ai-repl--resize-window ()
  "Return the panel window to resize: the selected one if possible, or nil."
  (let ((windows (ai-repl--panel-windows)))
    (or (car (memq (selected-window) windows))
        (car windows))))

(defun ai-repl--save-window-size (win)
  "Save the size of WIN as a fraction of its frame to `ai-repl-window-size'."
  (let ((horizontal (memq (window-parameter win 'window-side) '(left right))))
    (setq ai-repl-window-size
          (/ (float (window-size win horizontal))
             (window-size (frame-root-window win) horizontal)))))

(defun ai-repl--resize-delta (delta horizontal)
  "Resize a panel window by DELTA lines/columns, as far as it can.
If HORIZONTAL is non-nil, resize width; otherwise resize height."
  (when-let* ((win (ai-repl--resize-window)))
    (window-resize win (window-resizable win delta horizontal) horizontal)
    ;; The other axis only shares out the panel between instances.
    (when (eq (and horizontal t)
              (and (memq (window-parameter win 'window-side) '(left right)) t))
      (ai-repl--save-window-size win))))

;;;###autoload
(defun ai-repl-resize ()
  "Enter resize mode for the panel.
Use arrow keys to adjust size, q or ESC to confirm."
  (interactive)
  (unless (ai-repl--resize-window)
    (user-error "AI REPL is not visible"))
  (let ((help "Resize: ↑/↓/←/→ to adjust | q/ESC to confirm")
        (map (make-sparse-keymap))
        exit)
    (pcase-dolist (`(,key ,delta ,horizontal) '(("<up>" -2 nil)
                                                ("<down>" 2 nil)
                                                ("<left>" -2 t)
                                                ("<right>" 2 t)))
      (define-key map (kbd key) (lambda () (interactive)
                                  (ai-repl--resize-delta delta horizontal)
                                  (message "%s" help))))
    (dolist (key '("q" "<escape>"))
      (define-key map (kbd key) (lambda () (interactive) (funcall exit))))
    (setq exit (set-transient-map map t (lambda () (message "Resize confirmed"))))
    (message "%s" help)))

;; ──────────────────────────────────────────────────────────────────
;; Send functions (insert, no submit)
;; ──────────────────────────────────────────────────────────────────

;;;###autoload
(defun ai-repl-send-line (&optional pick)
  "Send the current line to the target AI REPL.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (ai-repl--send (ai-repl--current-line) pick))

;;;###autoload
(defun ai-repl-send-region (&optional pick)
  "Send the active region to the target AI REPL.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (ai-repl--send (ai-repl--region) pick))

;;;###autoload
(defun ai-repl-send-defun (&optional pick)
  "Send the current defun to the target AI REPL.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (ai-repl--send (ai-repl--defun) pick))

;;;###autoload
(defun ai-repl-send-file (&optional pick)
  "Send an @ mention of the current file to the target AI REPL.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (ai-repl--send (ai-repl--file-mention) pick))

;;;###autoload
(defun ai-repl-send-buffer (&optional pick)
  "Send the buffer, or its narrowed part, to the target AI REPL.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (ai-repl--send (ai-repl--buffer-contents) pick))

;; ──────────────────────────────────────────────────────────────────
;; Send-with-prompt functions (insert + prompt + submit)
;; ──────────────────────────────────────────────────────────────────

;;;###autoload
(defun ai-repl-send-line-with-prompt (&optional pick)
  "Send the current line with a prompt to the target AI REPL and submit.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (ai-repl--send-with-prompt (ai-repl--current-line) pick))

;;;###autoload
(defun ai-repl-send-region-with-prompt (&optional pick)
  "Send the active region with a prompt to the target AI REPL and submit.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (ai-repl--send-with-prompt (ai-repl--region) pick))

;;;###autoload
(defun ai-repl-send-defun-with-prompt (&optional pick)
  "Send the current defun with a prompt to the target AI REPL and submit.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (ai-repl--send-with-prompt (ai-repl--defun) pick))

;;;###autoload
(defun ai-repl-send-file-with-prompt (&optional pick)
  "Send the current file's @ mention with a prompt to the AI REPL and submit.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (ai-repl--send-with-prompt (ai-repl--file-mention) pick))

;;;###autoload
(defun ai-repl-send-buffer-with-prompt (&optional pick)
  "Send the buffer, as narrowed, with a prompt to the AI REPL and submit.
With prefix argument PICK, choose the instance."
  (interactive "P")
  (ai-repl--send-with-prompt (ai-repl--buffer-contents) pick))

;; ──────────────────────────────────────────────────────────────────
;; Keybindings — hierarchical prefix keymaps
;; ──────────────────────────────────────────────────────────────────

(defvar ai-repl-command-map)
(defvar ai-repl-send-map)
(defvar ai-repl-send-prompt-map)
(defvar ai-repl-move-map)

(define-prefix-command 'ai-repl-command-map)
(define-prefix-command 'ai-repl-send-map)
(define-prefix-command 'ai-repl-send-prompt-map)
(define-prefix-command 'ai-repl-move-map)

;; Top-level commands
(define-key ai-repl-command-map (kbd "o") #'ai-repl-open)
(define-key ai-repl-command-map (kbd "R") #'ai-repl-resume)
(define-key ai-repl-command-map (kbd "q") #'ai-repl-quit)
(define-key ai-repl-command-map (kbd "v") #'ai-repl-toggle-visibility)
(define-key ai-repl-command-map (kbd "r") #'ai-repl-resize)
(define-key ai-repl-command-map (kbd "M") #'ai-repl-set-model)
(define-key ai-repl-command-map (kbd "S") #'ai-repl-set-mode)
(define-key ai-repl-command-map (kbd "i") #'ai-repl-interrupt)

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
