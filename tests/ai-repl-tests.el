;;; ai-repl-tests.el --- ERT tests for ai-repl -*- lexical-binding: t; -*-

;;; Commentary:

;; Unit tests for the behaviour contract in ai-agent-plan.md.  agent-shell is
;; loaded but its public entry points are stubbed, and instances are plain
;; buffers, so no agent process is ever started.  Everything, including the
;; window tests, runs in batch mode.  The real agent-shell is exercised by
;; ai-repl-integration-tests.el.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'ert-x)
(require 'map)
(require 'seq)
(require 'agent-shell)
(require 'ai-repl)

;; ──────────────────────────────────────────────────────────────────
;; Fake agent-shell
;; ──────────────────────────────────────────────────────────────────

(defvar ai-repl-tests--all nil
  "Fake instances of all projects, most recently used first.")

(defvar ai-repl-tests--project nil
  "Fake instances of the current project, most recently used first.")

(defvar ai-repl-tests--calls nil
  "Recorded calls to stubs, newest first.  See `ai-repl-tests--calls-to'.")

(defvar ai-repl-tests--choice nil
  "Answer given by the `completing-read' stub: a string.")

(defvar ai-repl-tests--confirm t
  "Answer given by the `y-or-n-p' stub.")

(defun ai-repl-tests--record (name &rest details)
  "Record a call to the stub NAME with DETAILS, a plist."
  (push (cons name details) ai-repl-tests--calls))

(defun ai-repl-tests--calls-to (name)
  "Return the details of the calls to the stub NAME, oldest first."
  (mapcar #'cdr (seq-filter (lambda (call) (eq (car call) name))
                            (reverse ai-repl-tests--calls))))

(defun ai-repl-tests--call-order ()
  "Return the names of the stubs called, oldest first."
  (mapcar #'car (reverse ai-repl-tests--calls)))

(defun ai-repl-tests--new-instance (name &optional elsewhere)
  "Create a fake instance called NAME, most recently used.
It belongs to the current project unless ELSEWHERE is non-nil."
  (let ((buffer (generate-new-buffer name)))
    (push buffer ai-repl-tests--all)
    (unless elsewhere
      (push buffer ai-repl-tests--project))
    buffer))

(defun ai-repl-tests--config (identifier name command)
  "Return an agent config with IDENTIFIER and NAME whose client runs COMMAND."
  (list (cons :identifier identifier)
        (cons :mode-line-name name)
        (cons :buffer-name name)
        (cons :client-maker (lambda (_buffer) (list (cons :command command))))))

(defvar ai-repl-tests--claude
  (ai-repl-tests--config 'claude-code "Claude" "fake-claude"))
(defvar ai-repl-tests--codex
  (ai-repl-tests--config 'codex "Codex" "fake-codex"))
(defvar ai-repl-tests--goose
  (ai-repl-tests--config 'goose "Goose" "fake-goose")
  "The only agent that is not installed.")

(defun ai-repl-tests--identifiers (configs)
  "Return the identifiers of CONFIGS."
  (mapcar (lambda (config) (map-elt config :identifier)) configs))

(defun ai-repl-tests--resolve (configs)
  "Resolve CONFIGS, any valid value of `agent-shell-agent-configs'."
  (mapcar (lambda (entry) (if (functionp entry) (funcall entry) entry))
          (if (functionp configs) (funcall configs) configs)))

(defvar ai-repl-tests--pending-display nil
  "Function that displays a shell waiting for its session, or nil.")

(defun ai-repl-tests--fake-start (&rest args)
  "Stand in for `agent-shell-start' called with ARGS.
Like the original, display the new shell and select its window, but wait
for `ai-repl-tests--select-session' if the session strategy is `prompt'."
  (let ((buffer (ai-repl-tests--new-instance "Agent @ new")))
    (ai-repl-tests--record 'start
                           :config (plist-get args :config)
                           :strategy agent-shell-session-strategy
                           :buffer buffer)
    (let ((display (lambda ()
                     (select-window
                      (or (get-buffer-window buffer)
                          (display-buffer buffer agent-shell-display-action))))))
      (if (eq agent-shell-session-strategy 'prompt)
          (setq ai-repl-tests--pending-display display)
        (funcall display)))
    buffer))

(defvar ai-repl-tests--session-id "session"
  "Session of every fake instance, or nil if sessions are not ready.")

(defvar ai-repl-tests--subscriptions nil
  "Live event subscriptions, newest first.")

(defun ai-repl-tests--emit (buffer event)
  "Emit EVENT in BUFFER, calling the newest subscriber first like agent-shell."
  (dolist (subscription (copy-sequence ai-repl-tests--subscriptions))
    (when (and (eq (plist-get subscription :shell-buffer) buffer)
               (eq (plist-get subscription :event) event))
      (funcall (plist-get subscription :on-event) `((:event . ,event))))))

(defun ai-repl-tests--select-session ()
  "Act as if the user chose a session, and run the timers that are due."
  (ai-repl-tests--emit (car ai-repl-tests--all) 'session-selected)
  (funcall ai-repl-tests--pending-display)
  (while (accept-process-output nil 0.001)))

(defun ai-repl-tests--delete-side-windows ()
  "Delete every side window of the selected frame."
  (dolist (window (window-list nil 'never))
    (when (and (window-live-p window) (window-parameter window 'window-side))
      (delete-window window))))

(defun ai-repl-tests--call (body)
  "Call BODY with agent-shell stubbed, in one ordinary window."
  (let ((buffers-before (buffer-list))
        (ai-repl-tests--all nil)
        (ai-repl-tests--project nil)
        (ai-repl-tests--calls nil)
        (ai-repl-tests--pending-display nil)
        (ai-repl-tests--session-id "session")
        (ai-repl-tests--subscriptions nil)
        (ai-repl-tests--choice nil)
        (ai-repl-tests--confirm t)
        (ai-repl-default-agent 'claude-code)
        (ai-repl-window-side 'bottom)
        (ai-repl-window-size 0.35)
        (ai-repl-prompt-history nil)
        (agent-shell-display-action '(ai-repl--display-buffer))
        (agent-shell-session-strategy 'latest)
        (agent-shell-preferred-agent-config nil)
        (agent-shell-agent-configs (list ai-repl-tests--claude
                                         ai-repl-tests--codex
                                         ai-repl-tests--goose)))
    (cl-letf (((symbol-function 'agent-shell-buffers)
               (lambda () (seq-filter #'buffer-live-p ai-repl-tests--all)))
              ((symbol-function 'agent-shell-project-buffers)
               (lambda (&optional _cwd)
                 (seq-filter #'buffer-live-p ai-repl-tests--project)))
              ((symbol-function 'agent-shell-select-config)
               (lambda (&rest _)
                 (let ((configs (ai-repl-tests--resolve agent-shell-agent-configs)))
                   (ai-repl-tests--record
                    'select-config
                    :identifiers (ai-repl-tests--identifiers configs)
                    :preferred agent-shell-preferred-agent-config)
                   (car (last configs)))))
              ((symbol-function 'agent-shell-start) #'ai-repl-tests--fake-start)
              ((symbol-function 'agent-shell-session-id)
               (lambda (&rest _) ai-repl-tests--session-id))
              ((symbol-function 'agent-shell-status)
               (lambda (&rest _) 'ready))
              ((symbol-function 'agent-shell-subscribe-to)
               (lambda (&rest args)
                 (push args ai-repl-tests--subscriptions)
                 args))
              ((symbol-function 'agent-shell-unsubscribe)
               (lambda (&rest args)
                 (setq ai-repl-tests--subscriptions
                       (delq (plist-get args :subscription)
                             ai-repl-tests--subscriptions))))
              ((symbol-function 'agent-shell-insert)
               (lambda (&rest args)
                 (apply #'ai-repl-tests--record 'insert args)))
              ((symbol-function 'agent-shell-prompt-queue)
               (lambda (prompt)
                 (ai-repl-tests--record 'prompt-queue :prompt prompt
                                        :buffer (current-buffer))))
              ((symbol-function 'executable-find)
               (lambda (command &optional _remote)
                 (and (member command '("fake-claude" "fake-codex"))
                      (concat "/bin/" command))))
              ((symbol-function 'completing-read)
               (lambda (_prompt collection &rest _)
                 (ai-repl-tests--record 'completing-read
                                        :candidates (all-completions "" collection))
                 (or ai-repl-tests--choice
                     (error "Unexpected `completing-read'"))))
              ((symbol-function 'y-or-n-p)
               (lambda (&rest _)
                 (ai-repl-tests--record 'y-or-n-p)
                 ai-repl-tests--confirm))
              ((symbol-function 'read-string)
               (lambda (_prompt &optional _initial history &rest _)
                 (ai-repl-tests--record 'read-string :history history)
                 "Explain this")))
      (unwind-protect
          (save-window-excursion
            (ai-repl-tests--delete-side-windows)
            (delete-other-windows)
            (switch-to-buffer (get-buffer-create "*ai-repl-tests-main*"))
            (funcall body))
        (ai-repl-tests--delete-side-windows)
        (dolist (buffer (buffer-list))
          (unless (memq buffer buffers-before)
            (with-current-buffer buffer
              (setq-local kill-buffer-query-functions nil)
              (set-buffer-modified-p nil))
            (kill-buffer buffer)))))))

(defmacro ai-repl-tests--with-fakes (&rest body)
  "Run BODY with agent-shell stubbed, in one ordinary window."
  (declare (indent 0) (debug t))
  `(ai-repl-tests--call (lambda () ,@body)))

(defun ai-repl-tests--refuse-kill (buffer)
  "Make `kill-buffer' refuse to kill BUFFER."
  (with-current-buffer buffer
    (setq-local kill-buffer-query-functions (list #'ignore))))

(defun ai-repl-tests--panel (buffer)
  "Return the side window showing BUFFER, or nil."
  (seq-find (lambda (window) (window-parameter window 'window-side))
            (get-buffer-window-list buffer 'never)))

(defun ai-repl-tests--side (buffer)
  "Return the side on which BUFFER is shown in a side window, or nil."
  (when-let* ((window (ai-repl-tests--panel buffer)))
    (window-parameter window 'window-side)))

(defun ai-repl-tests--show (&rest buffers)
  "Show BUFFERS in the panel."
  (dolist (buffer buffers)
    (display-buffer buffer '(ai-repl--display-buffer))))

(defun ai-repl-tests--show-ordinary (buffer)
  "Show BUFFER in a new ordinary window and return the window."
  (let ((window (split-window (frame-first-window) nil 'right)))
    (set-window-buffer window buffer)
    window))

(defun ai-repl-tests--slot (buffer)
  "Return the slot recorded in BUFFER."
  (buffer-local-value 'ai-repl--slot buffer))

(defun ai-repl-tests--with-prefix (command)
  "Call COMMAND interactively with a prefix argument."
  (let ((current-prefix-arg '(4)))
    (call-interactively command)))

;; ──────────────────────────────────────────────────────────────────
;; Variables
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-option-defaults ()
  "User options have the documented defaults."
  (pcase-dolist (`(,option . ,value) '((ai-repl-default-agent . claude-code)
                                       (ai-repl-window-side . bottom)
                                       (ai-repl-window-size . 0.35)))
    (ert-info ((symbol-name option))
      (should (custom-variable-p option))
      (should (equal (eval (car (get option 'standard-value)) t) value)))))

(ert-deftest ai-repl-test-load-sets-display-action ()
  "Loading ai-repl makes agent-shell display shells in the panel."
  (should (equal agent-shell-display-action '(ai-repl--display-buffer))))

(ert-deftest ai-repl-test-removed-symbols ()
  "Nothing of the terminal implementation is left."
  (dolist (variable '(ai-repl-agent ai-repl-backend
                      ai-repl-claude-command ai-repl-codex-command))
    (ert-info ((symbol-name variable))
      (should-not (boundp variable))))
  (should-not (fboundp 'ai-repl-toggle-agent))
  (should-not (apropos-internal "\\`ai-repl-.*-v?term\\(-\\|\\'\\)"
                                (lambda (symbol)
                                  (or (fboundp symbol) (boundp symbol)))))
  (should-not (featurep 'vterm)))

;; ──────────────────────────────────────────────────────────────────
;; Display and slots
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-display-on-each-side ()
  "The panel opens on the configured side with the configured size."
  (dolist (side '(bottom top left right))
    (ert-info ((symbol-name side))
      (ai-repl-tests--with-fakes
        (let* ((ai-repl-window-side side)
               (ai-repl-window-size 0.5)
               (horizontal (memq side '(left right)))
               (buffer (ai-repl-tests--new-instance "a"))
               (total (window-total-size (frame-root-window) horizontal))
               (window (ai-repl--display-buffer buffer nil)))
          (should (window-live-p window))
          (should (eq (window-buffer window) buffer))
          (should (eq (window-parameter window 'window-side) side))
          (should (<= (abs (- (window-total-size window horizontal)
                              (* 0.5 total)))
                      2)))))))

(ert-deftest ai-repl-test-display-three-side-by-side ()
  "Three instances are visible together and leave the ordinary window alone."
  (ai-repl-tests--with-fakes
    (let ((main (selected-window))
          (main-buffer (window-buffer))
          (buffers (list (ai-repl-tests--new-instance "a")
                         (ai-repl-tests--new-instance "b")
                         (ai-repl-tests--new-instance "c"))))
      (apply #'ai-repl-tests--show buffers)
      (should (seq-every-p #'ai-repl-tests--panel buffers))
      (should (= 4 (length (window-list nil 'never))))
      (should (equal (mapcar #'ai-repl-tests--slot buffers) '(0 1 2)))
      (should (eq (window-buffer main) main-buffer)))))

(ert-deftest ai-repl-test-display-again-reuses-window ()
  "Displaying a visible instance again keeps its window and slot."
  (ai-repl-tests--with-fakes
    (let ((a (ai-repl-tests--new-instance "a"))
          (b (ai-repl-tests--new-instance "b")))
      (ai-repl-tests--show a b a)
      (should (= 3 (length (window-list nil 'never))))
      (should (equal (mapcar #'ai-repl-tests--slot (list a b)) '(0 1))))))

(ert-deftest ai-repl-test-lowest-free-slot-is-reused ()
  "A new instance takes the slot of a killed one, and others keep theirs."
  (ai-repl-tests--with-fakes
    (let ((a (ai-repl-tests--new-instance "a"))
          (b (ai-repl-tests--new-instance "b"))
          (c (ai-repl-tests--new-instance "c")))
      (ai-repl-tests--show a b c)
      (kill-buffer b)
      (let ((d (ai-repl-tests--new-instance "d"))
            (e (ai-repl-tests--new-instance "e")))
        (ai-repl-tests--show d e)
        (should (equal (mapcar #'ai-repl-tests--slot (list a d c e))
                       '(0 1 2 3)))
        (should (seq-every-p #'ai-repl-tests--panel (list a c d e)))))))

(ert-deftest ai-repl-test-hidden-instance-keeps-slot ()
  "A hidden instance still holds its slot, even after a major mode change."
  (ai-repl-tests--with-fakes
    (let ((a (ai-repl-tests--new-instance "a"))
          (b (ai-repl-tests--new-instance "b")))
      (ai-repl-tests--show a)
      (delete-window (ai-repl-tests--panel a))
      (with-current-buffer a (text-mode))
      (ai-repl-tests--show b a)
      (should (equal (mapcar #'ai-repl-tests--slot (list a b)) '(0 1)))
      (should (ai-repl-tests--panel a))
      (should (ai-repl-tests--panel b)))))

(ert-deftest ai-repl-test-panel-survives-delete-other-windows ()
  "\\[delete-other-windows] in a code window keeps the panel."
  (ai-repl-tests--with-fakes
    (let ((a (ai-repl-tests--new-instance "a"))
          (extra (ai-repl-tests--show-ordinary (get-buffer-create "extra"))))
      (ai-repl-tests--show a)
      (delete-other-windows)
      (should-not (window-live-p extra))
      (should (ai-repl-tests--panel a)))))

;; ──────────────────────────────────────────────────────────────────
;; Open and resume
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-open-twice-starts-two-instances ()
  "Each Open asks for an agent and starts a separate, visible instance."
  (ai-repl-tests--with-fakes
    (call-interactively #'ai-repl-open)
    (call-interactively #'ai-repl-open)
    (let* ((starts (ai-repl-tests--calls-to 'start))
           (buffers (mapcar (lambda (start) (plist-get start :buffer)) starts)))
      (should (equal (ai-repl-tests--call-order)
                     '(select-config start select-config start)))
      (should (equal (mapcar (lambda (start) (plist-get start :strategy)) starts)
                     '(new new)))
      ;; The stubbed picker chooses the last agent offered.
      (dolist (start starts)
        (should (eq (map-elt (plist-get start :config) :identifier) 'codex)))
      (should (seq-every-p #'ai-repl-tests--panel buffers))
      (should-not (eq (ai-repl-tests--panel (car buffers))
                      (ai-repl-tests--panel (cadr buffers)))))
    (should (eq agent-shell-session-strategy 'latest))))

(ert-deftest ai-repl-test-open-offers-installed-agents ()
  "The picker lists installed agents only and preselects the default agent."
  (ai-repl-tests--with-fakes
    (let ((ai-repl-default-agent 'codex))
      (call-interactively #'ai-repl-open))
    (let ((picker (car (ai-repl-tests--calls-to 'select-config))))
      (should (equal (plist-get picker :identifiers) '(claude-code codex)))
      (should (equal (plist-get picker :preferred) '(preselect . codex))))))

(ert-deftest ai-repl-test-open-ignores-users-automatic-agent ()
  "Open asks even if agent-shell is set to pick an agent by itself."
  (ai-repl-tests--with-fakes
    (let ((agent-shell-preferred-agent-config 'codex))
      (call-interactively #'ai-repl-open))
    (let ((pickers (ai-repl-tests--calls-to 'select-config)))
      (should (= 1 (length pickers)))
      (should (equal (plist-get (car pickers) :preferred)
                     '(preselect . claude-code))))))

(ert-deftest ai-repl-test-open-asks-with-one-agent-installed ()
  "Open still asks when there is only one agent to choose."
  (ai-repl-tests--with-fakes
    (let ((agent-shell-agent-configs (list ai-repl-tests--claude
                                           ai-repl-tests--goose)))
      (call-interactively #'ai-repl-open))
    (should (equal (ai-repl-tests--call-order) '(select-config start)))))

(ert-deftest ai-repl-test-open-keeps-window-selected ()
  "Open and Resume leave the user's window selected and unchanged."
  (dolist (command '(ai-repl-open ai-repl-resume))
    (ert-info ((symbol-name command))
      (ai-repl-tests--with-fakes
        (let ((window (selected-window))
              (buffer (window-buffer)))
          (call-interactively command)
          (when (eq command 'ai-repl-resume)
            (ai-repl-tests--select-session))
          (should (ai-repl-tests--panel (car ai-repl-tests--all)))
          (should (eq (selected-window) window))
          (should (eq (window-buffer window) buffer)))))))

(ert-deftest ai-repl-test-resume-keeps-focus-if-shown-early ()
  "Showing the panel before a session is chosen does not cost the focus."
  (ai-repl-tests--with-fakes
    (let ((window (selected-window)))
      (call-interactively #'ai-repl-resume)
      (call-interactively #'ai-repl-toggle-visibility)
      (ai-repl-tests--select-session)
      (should (ai-repl-tests--panel (car ai-repl-tests--all)))
      (should (eq (selected-window) window))
      (should-not ai-repl-tests--subscriptions))))

(ert-deftest ai-repl-test-early-prompts-are-held-in-order ()
  "Prompts sent before the session is ready are all submitted, oldest first."
  (ai-repl-tests--with-fakes
    (let ((target (ai-repl-tests--new-instance "a")))
      (setq ai-repl-tests--session-id nil)
      (dolist (line '("one" "two"))
        (erase-buffer)
        (insert line)
        (call-interactively #'ai-repl-send-line-with-prompt))
      (should-not (ai-repl-tests--calls-to 'prompt-queue))
      (setq ai-repl-tests--session-id "session")
      (ai-repl-tests--emit target 'prompt-ready)
      (ai-repl-tests--emit target 'prompt-ready)
      (should (equal (ai-repl-tests--calls-to 'prompt-queue)
                     `((:prompt "one\nExplain this" :buffer ,target)
                       (:prompt "two\nExplain this" :buffer ,target)))))))

(ert-deftest ai-repl-test-open-no-agent-installed ()
  "Open and Resume fail before asking when no agent is installed."
  (dolist (command '(ai-repl-open ai-repl-resume))
    (ert-info ((symbol-name command))
      (ai-repl-tests--with-fakes
        (let ((agent-shell-agent-configs (list ai-repl-tests--goose)))
          (should-error (call-interactively command) :type 'user-error))
        (should-not ai-repl-tests--calls)))))

(ert-deftest ai-repl-test-resume-prompts-for-session ()
  "Resume starts an instance that asks which session to resume."
  (ai-repl-tests--with-fakes
    (call-interactively #'ai-repl-resume)
    (should (equal (ai-repl-tests--call-order) '(select-config start)))
    (should (eq (plist-get (car (ai-repl-tests--calls-to 'start)) :strategy)
                'prompt))
    (let ((picker (car (ai-repl-tests--calls-to 'select-config))))
      (should (equal (plist-get picker :identifiers) '(claude-code codex)))
      (should (equal (plist-get picker :preferred) '(preselect . claude-code))))))

(ert-deftest ai-repl-test-installed-configs-accepts-every-config-form ()
  "Configs may be alists or makers, in a list or behind a function."
  (ai-repl-tests--with-fakes
    (let ((entries (list ai-repl-tests--goose
                         (lambda () ai-repl-tests--codex)
                         ai-repl-tests--claude)))
      (dolist (value (list entries (lambda () entries)))
        (let ((agent-shell-agent-configs value))
          (should (equal (ai-repl--installed-configs)
                         (list ai-repl-tests--codex ai-repl-tests--claude))))))))

(ert-deftest ai-repl-test-installed-configs-keeps-misconfigured ()
  "An agent with invalid settings stays, so that choosing it says why."
  (ai-repl-tests--with-fakes
    (let ((agent-shell-agent-configs
           (list `((:identifier . broken)
                   (:client-maker . ,(lambda (_buffer) (error "No API key"))))
                 ai-repl-tests--claude)))
      (should (equal (ai-repl-tests--identifiers (ai-repl--installed-configs))
                     '(broken claude-code))))))

(ert-deftest ai-repl-test-real-picker ()
  "With agent-shell's own picker, the default agent comes first if installed."
  (pcase-dolist (`(,default . ,candidates)
                 '((codex "Codex" "Claude")
                   (goose "Claude" "Codex")))
    (ert-info ((symbol-name default))
      (let ((select-config (symbol-function 'agent-shell-select-config)))
        (ai-repl-tests--with-fakes
          (cl-letf (((symbol-function 'agent-shell-select-config) select-config))
            (let ((ai-repl-default-agent default)
                  (agent-shell-show-config-icons nil)
                  (ai-repl-tests--choice "Claude"))
              (should (equal (ai-repl--read-agent) ai-repl-tests--claude))
              (should (equal (plist-get (car (ai-repl-tests--calls-to
                                              'completing-read))
                                        :candidates)
                             candidates)))))))))

;; ──────────────────────────────────────────────────────────────────
;; Quit
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-quit-none ()
  "Quit without instances only says so."
  (ai-repl-tests--with-fakes
    (ert-with-message-capture messages
      (call-interactively #'ai-repl-quit)
      (should (string-match-p "No active AI REPL" messages)))
    (should-not ai-repl-tests--calls)))

(ert-deftest ai-repl-test-quit-one ()
  "Quit confirms, then kills the only instance and its panel window."
  (ai-repl-tests--with-fakes
    (let* ((a (ai-repl-tests--new-instance "a" 'elsewhere))
           (ordinary (ai-repl-tests--show-ordinary a)))
      (ai-repl-tests--show a)
      (let ((panel (ai-repl-tests--panel a)))
        (should panel)
        (call-interactively #'ai-repl-quit)
        (should (equal (ai-repl-tests--call-order) '(y-or-n-p)))
        (should-not (buffer-live-p a))
        (should-not (window-live-p panel))
        (should (window-live-p ordinary))))))

(ert-deftest ai-repl-test-quit-lists-project-instances-first ()
  "The menu lists this project's instances, the others, then All."
  (ai-repl-tests--with-fakes
    (ai-repl-tests--new-instance "mine-old")
    (ai-repl-tests--new-instance "other-1" 'elsewhere)
    (ai-repl-tests--new-instance "mine-new")
    (ai-repl-tests--new-instance "other-2" 'elsewhere)
    (let ((ai-repl-tests--choice "All")
          (ai-repl-tests--confirm nil))
      (call-interactively #'ai-repl-quit))
    (let ((candidates (plist-get (car (ai-repl-tests--calls-to 'completing-read))
                                 :candidates)))
      (should (= 5 (length candidates)))
      (should (equal (seq-take candidates 2) '("mine-new" "mine-old")))
      (should (equal (sort (seq-subseq candidates 2 4) #'string<)
                     '("other-1" "other-2")))
      (should (equal (car (last candidates)) "All")))))

(ert-deftest ai-repl-test-quit-chosen-instance ()
  "Quit kills the chosen instance only, whichever project it is in."
  (ai-repl-tests--with-fakes
    (let ((a (ai-repl-tests--new-instance "a"))
          (b (ai-repl-tests--new-instance "b" 'elsewhere))
          (c (ai-repl-tests--new-instance "c"))
          (ai-repl-tests--choice "b"))
      (ai-repl-tests--show a b c)
      (let ((panel (ai-repl-tests--panel b)))
        (call-interactively #'ai-repl-quit)
        (should (equal (ai-repl-tests--call-order) '(completing-read y-or-n-p)))
        (should-not (buffer-live-p b))
        (should-not (window-live-p panel))
        (should (ai-repl-tests--panel a))
        (should (ai-repl-tests--panel c))))))

(ert-deftest ai-repl-test-quit-all ()
  "All kills the instances of every project after one confirmation."
  (ai-repl-tests--with-fakes
    (let ((a (ai-repl-tests--new-instance "a"))
          (b (ai-repl-tests--new-instance "b" 'elsewhere))
          (hidden (ai-repl-tests--new-instance "hidden"))
          (ai-repl-tests--choice "All"))
      (ai-repl-tests--show a b)
      (call-interactively #'ai-repl-quit)
      (should (equal (ai-repl-tests--call-order) '(completing-read y-or-n-p)))
      (should-not (seq-some #'buffer-live-p (list a b hidden)))
      (should (equal (window-list nil 'never) (list (selected-window)))))))

(ert-deftest ai-repl-test-quit-declined ()
  "Declining the confirmation keeps every instance and window."
  (dolist (choice '(nil "b" "All"))
    (ert-info ((format "Choice: %s" choice))
      (ai-repl-tests--with-fakes
        (let ((buffers (list (ai-repl-tests--new-instance "a")))
              (ai-repl-tests--choice choice)
              (ai-repl-tests--confirm nil))
          (when choice
            (push (ai-repl-tests--new-instance "b") buffers))
          (apply #'ai-repl-tests--show buffers)
          (call-interactively #'ai-repl-quit)
          (should (= 1 (length (ai-repl-tests--calls-to 'y-or-n-p))))
          (should (seq-every-p #'buffer-live-p buffers))
          (should (seq-every-p #'ai-repl-tests--panel buffers)))))))

(ert-deftest ai-repl-test-quit-refused-kill-keeps-window ()
  "An instance that refuses to die keeps its window; All goes on to the rest."
  (ai-repl-tests--with-fakes
    (let ((a (ai-repl-tests--new-instance "a"))
          (busy (ai-repl-tests--new-instance "busy"))
          (c (ai-repl-tests--new-instance "c"))
          (ai-repl-tests--choice "All"))
      (ai-repl-tests--show a busy c)
      (ai-repl-tests--refuse-kill busy)
      (let ((panel (ai-repl-tests--panel busy)))
        (call-interactively #'ai-repl-quit)
        (should (buffer-live-p busy))
        (should (eq (ai-repl-tests--panel busy) panel))
        (should-not (buffer-live-p a))
        (should-not (buffer-live-p c))
        (should (= 2 (length (window-list nil 'never))))))))

;; ──────────────────────────────────────────────────────────────────
;; Show/hide
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-toggle-hides-then-shows-all ()
  "Toggle hides the whole panel, then brings every instance back."
  (ai-repl-tests--with-fakes
    (let* ((main (selected-window))
           (a (ai-repl-tests--new-instance "a"))
           (b (ai-repl-tests--new-instance "b" 'elsewhere))
           (buffers (list a b (ai-repl-tests--new-instance "hidden"))))
      ;; Hiding must not wait until all instances are visible.
      (ai-repl-tests--show a b)
      (call-interactively #'ai-repl-toggle-visibility)
      (should (equal (window-list nil 'never) (list main)))
      (should (seq-every-p #'buffer-live-p buffers))
      (call-interactively #'ai-repl-toggle-visibility)
      (should (seq-every-p #'ai-repl-tests--panel buffers))
      (should (eq (selected-window) main)))))

(ert-deftest ai-repl-test-toggle-no-instances ()
  "Toggle without instances is a user error."
  (ai-repl-tests--with-fakes
    (should-error (call-interactively #'ai-repl-toggle-visibility)
                  :type 'user-error)))

(ert-deftest ai-repl-test-toggle-leaves-other-windows ()
  "Hiding spares ordinary windows and side windows of other buffers."
  (ai-repl-tests--with-fakes
    (let* ((a (ai-repl-tests--new-instance "a"))
           (b (ai-repl-tests--new-instance "b"))
           (ordinary (ai-repl-tests--show-ordinary a))
           (help (display-buffer-in-side-window (get-buffer-create "help")
                                                '((side . right)))))
      (ai-repl-tests--show b)
      (call-interactively #'ai-repl-toggle-visibility)
      (should-not (ai-repl-tests--panel b))
      (should (window-live-p help))
      (should (window-live-p ordinary))
      (should (eq (window-buffer ordinary) a)))))

(ert-deftest ai-repl-test-toggle-ordinary-window-is-not-panel ()
  "An instance in an ordinary window does not count as a visible panel."
  (ai-repl-tests--with-fakes
    (let* ((a (ai-repl-tests--new-instance "a"))
           (b (ai-repl-tests--new-instance "b"))
           (ordinary (ai-repl-tests--show-ordinary a)))
      (call-interactively #'ai-repl-toggle-visibility)
      (should (ai-repl-tests--panel b))
      (should (window-live-p ordinary))
      (should (eq (window-buffer ordinary) a))
      (should-not (window-parameter ordinary 'window-side)))))

;; ──────────────────────────────────────────────────────────────────
;; Move
;; ──────────────────────────────────────────────────────────────────

(defconst ai-repl-tests--moves '((ai-repl-move-to-right . right)
                                 (ai-repl-move-to-top . top)
                                 (ai-repl-move-to-left . left)
                                 (ai-repl-move-to-bottom . bottom))
  "Move commands and the side each moves the panel to.")

(ert-deftest ai-repl-test-move-visible-instances ()
  "Moving takes every visible instance along and keeps hidden ones hidden."
  (ai-repl-tests--with-fakes
    (let ((a (ai-repl-tests--new-instance "a"))
          (b (ai-repl-tests--new-instance "b" 'elsewhere))
          (hidden (ai-repl-tests--new-instance "hidden")))
      (ai-repl-tests--show a b)
      (pcase-dolist (`(,command . ,side) ai-repl-tests--moves)
        (ert-info ((symbol-name command))
          (call-interactively command)
          (should (eq ai-repl-window-side side))
          (should (eq (ai-repl-tests--side a) side))
          (should (eq (ai-repl-tests--side b) side))
          (should-not (get-buffer-window hidden))
          (should (= 3 (length (window-list nil 'never)))))))))

(ert-deftest ai-repl-test-move-keeps-focus-in-panel ()
  "Moving from inside the panel leaves the same instance selected."
  (ai-repl-tests--with-fakes
    (let ((a (ai-repl-tests--new-instance "a"))
          (b (ai-repl-tests--new-instance "b")))
      (ai-repl-tests--show a b)
      (select-window (ai-repl-tests--panel b))
      (call-interactively #'ai-repl-move-to-right)
      (should (eq (window-buffer (selected-window)) b))
      (should (eq (ai-repl-tests--side a) 'right)))))

(ert-deftest ai-repl-test-panel-commands-stay-in-frame ()
  "Show/hide and move leave another frame's panel alone; Quit does not."
  ;; Batch Emacs has no second frame; `make test-frames' runs this.
  (skip-when noninteractive)
  (ai-repl-tests--with-fakes
    (let ((a (ai-repl-tests--new-instance "a"))
          (here (selected-frame))
          (other (make-frame)))
      (unwind-protect
          (cl-flet ((other-panel ()
                      (seq-find (lambda (w) (window-parameter w 'window-side))
                                (window-list other 'never))))
            (with-selected-frame other (ai-repl-tests--show a))
            (select-frame here)
            (call-interactively #'ai-repl-toggle-visibility)
            (should (ai-repl-tests--panel a))
            (should (other-panel))
            (call-interactively #'ai-repl-move-to-left)
            (should (eq (ai-repl-tests--side a) 'left))
            (should (other-panel))
            (call-interactively #'ai-repl-quit)
            (should-not (buffer-live-p a))
            (should-not (other-panel)))
        (delete-frame other t)))))

(ert-deftest ai-repl-test-move-shows-all-when-hidden ()
  "Moving a hidden panel shows every instance on the new side."
  (ai-repl-tests--with-fakes
    (let ((a (ai-repl-tests--new-instance "a"))
          (b (ai-repl-tests--new-instance "b" 'elsewhere)))
      (call-interactively #'ai-repl-move-to-left)
      (should (eq (ai-repl-tests--side a) 'left))
      (should (eq (ai-repl-tests--side b) 'left)))))

(ert-deftest ai-repl-test-move-leaves-ordinary-windows ()
  "Moving the panel does not touch an instance in an ordinary window."
  (ai-repl-tests--with-fakes
    (let* ((a (ai-repl-tests--new-instance "a"))
           (b (ai-repl-tests--new-instance "b"))
           (ordinary (ai-repl-tests--show-ordinary a)))
      (ai-repl-tests--show b)
      (call-interactively #'ai-repl-move-to-top)
      (should (eq (ai-repl-tests--side b) 'top))
      (should (window-live-p ordinary))
      (should (eq (window-buffer ordinary) a))
      (should-not (window-parameter ordinary 'window-side)))))

(ert-deftest ai-repl-test-move-no-instances ()
  "Moving without instances is a user error."
  (pcase-dolist (`(,command . ,_) ai-repl-tests--moves)
    (ert-info ((symbol-name command))
      (ai-repl-tests--with-fakes
        (should-error (call-interactively command) :type 'user-error)))))

;; ──────────────────────────────────────────────────────────────────
;; Resize
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-resize-saves-size ()
  "The panel's new size is saved and used the next time it is shown."
  (pcase-dolist (`(,side ,horizontal) '((bottom nil) (top nil)
                                        (left t) (right t)))
    (ert-info ((symbol-name side))
      (ai-repl-tests--with-fakes
        (let* ((ai-repl-window-side side)
               (a (ai-repl-tests--new-instance "a"))
               (b (ai-repl-tests--new-instance "b"))
               (size (lambda ()
                       (window-total-size (ai-repl-tests--panel a) horizontal)))
               (total (window-total-size (frame-root-window) horizontal)))
          (ai-repl-tests--show a b)
          (let ((before (funcall size)))
            (ai-repl--resize-delta 4 horizontal)
            (should (= (funcall size) (+ before 4)))
            (should (< (abs (- ai-repl-window-size (/ (+ before 4.0) total)))
                       0.07))
            (call-interactively #'ai-repl-toggle-visibility)
            (call-interactively #'ai-repl-toggle-visibility)
            (should (<= (abs (- (funcall size) (+ before 4))) 1))
            (should (ai-repl-tests--panel b))
            (ai-repl--resize-delta -4 horizontal)
            (should (<= (abs (- (funcall size) before)) 1))))))))

(ert-deftest ai-repl-test-resize-across-axis-is-not-saved ()
  "Changing how instances share the panel does not change the saved size."
  (pcase-dolist (`(,side ,horizontal) '((bottom t) (left nil)))
    (ert-info ((symbol-name side))
      (ai-repl-tests--with-fakes
        (let* ((ai-repl-window-side side)
               (a (ai-repl-tests--new-instance "a"))
               (b (ai-repl-tests--new-instance "b"))
               (sizes (lambda ()
                        (mapcar (lambda (buffer)
                                  (window-total-size (ai-repl-tests--panel buffer)
                                                     horizontal))
                                (list a b)))))
          (ai-repl-tests--show a b)
          (let ((before (funcall sizes)))
            (ai-repl--resize-delta 2 horizontal)
            (should-not (equal (funcall sizes) before))
            (should (= ai-repl-window-size 0.35))))))))

(ert-deftest ai-repl-test-resize-without-panel ()
  "Without a visible panel nothing is resized, ordinary windows included."
  (ai-repl-tests--with-fakes
    (let* ((ordinary (ai-repl-tests--show-ordinary
                      (ai-repl-tests--new-instance "a")))
           (width (window-total-width ordinary)))
      (should-error (call-interactively #'ai-repl-resize) :type 'user-error)
      (ai-repl--resize-delta 4 t)
      (should (= (window-total-width ordinary) width))
      (should (= ai-repl-window-size 0.35)))))

;; ──────────────────────────────────────────────────────────────────
;; Target
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-target-is-latest-in-project ()
  "The target is the project's most recent instance, without asking."
  (ai-repl-tests--with-fakes
    (ai-repl-tests--new-instance "old")
    (let ((recent (ai-repl-tests--new-instance "recent")))
      (ai-repl-tests--new-instance "elsewhere" 'elsewhere)
      (should (eq (ai-repl--target) recent))
      (should-not ai-repl-tests--calls))))

(ert-deftest ai-repl-test-target-pick ()
  "PICK offers the instances of all projects, this project's first."
  (ai-repl-tests--with-fakes
    (let ((ai-repl-tests--choice "elsewhere"))
      (ai-repl-tests--new-instance "mine")
      (let ((elsewhere (ai-repl-tests--new-instance "elsewhere" 'elsewhere)))
        (should (eq (ai-repl--target t) elsewhere)))
      (should (equal (ai-repl-tests--calls-to 'completing-read)
                     '((:candidates ("mine" "elsewhere"))))))))

(ert-deftest ai-repl-test-target-none-in-project ()
  "Without an instance in the project, the error says what to do."
  (ai-repl-tests--with-fakes
    (ai-repl-tests--new-instance "elsewhere" 'elsewhere)
    (let* ((case-fold-search t)
           (err (should-error (ai-repl--target) :type 'user-error))
           (message (error-message-string err)))
      (should (string-match-p "\\bopen\\b" message))
      (should (string-match-p "prefix\\|C-u" message)))))

;; ──────────────────────────────────────────────────────────────────
;; Send
;; ──────────────────────────────────────────────────────────────────

(defconst ai-repl-tests--code
  ";; Greetings\n(defun hello ()\n  (message \"hi\"))\n\n(defun bye ()\n  nil)\n"
  "Contents of the code buffer.")

(defconst ai-repl-tests--sends
  `((ai-repl-send-line . "  (message \"hi\"))")
    (ai-repl-send-region . "message")
    (ai-repl-send-defun . "(defun hello ()\n  (message \"hi\"))\n")
    (ai-repl-send-file . "@/src/hello.el")
    (ai-repl-send-buffer . ,ai-repl-tests--code))
  "Send commands and the text each sends from the code buffer.")

(defun ai-repl-tests--with-prompt (command)
  "Return the with-prompt variant of the send COMMAND."
  (intern (format "%s-with-prompt" command)))

(defmacro ai-repl-tests--in-code (file &rest body)
  "Run BODY in a buffer of Lisp code visiting FILE, or no file if nil.
Point is in the function `hello', with \"message\" as the active region."
  (declare (indent 1) (debug t))
  `(let ((transient-mark-mode t))
     (switch-to-buffer (generate-new-buffer "code"))
     (emacs-lisp-mode)
     (insert ai-repl-tests--code)
     (setq buffer-file-name ,file)
     (set-buffer-modified-p nil)
     (goto-char (point-min))
     (search-forward "message")
     (push-mark (match-beginning 0) t t)
     ,@body))

(ert-deftest ai-repl-test-send-inserts-without-submitting ()
  "Each send command inserts its text in the target, keeping focus."
  (pcase-dolist (`(,command . ,text) ai-repl-tests--sends)
    (ert-info ((symbol-name command))
      (ai-repl-tests--with-fakes
        (ai-repl-tests--new-instance "old")
        (let ((target (ai-repl-tests--new-instance "target"))
              (window (selected-window)))
          (ai-repl-tests--in-code "/src/hello.el"
            (let ((code (current-buffer))
                  (point (point)))
              (call-interactively command)
              (should (equal (ai-repl-tests--call-order) '(insert)))
              (let ((args (car (ai-repl-tests--calls-to 'insert))))
                (should (equal (plist-get args :text) text))
                (should (eq (plist-get args :no-focus) t))
                (should-not (plist-get args :submit))
                (should (eq (plist-get args :shell-buffer) target)))
              (should (eq (selected-window) window))
              (should (eq (current-buffer) code))
              (should (= (point) point)))))))))

(ert-deftest ai-repl-test-send-with-prefix-picks-target ()
  "A prefix argument lets every send command choose the instance."
  (dolist (command (mapcar #'car ai-repl-tests--sends))
    (ert-info ((symbol-name command))
      (ai-repl-tests--with-fakes
        (ai-repl-tests--new-instance "mine")
        (let ((other (ai-repl-tests--new-instance "other" 'elsewhere))
              (ai-repl-tests--choice "other"))
          (ai-repl-tests--in-code "/src/hello.el"
            (ai-repl-tests--with-prefix command))
          (should (eq (plist-get (car (ai-repl-tests--calls-to 'insert))
                                 :shell-buffer)
                      other)))))))

(ert-deftest ai-repl-test-send-with-prompt-queues ()
  "Each with-prompt command queues its text and the prompt in the target."
  (pcase-dolist (`(,send . ,text) ai-repl-tests--sends)
    (let ((command (ai-repl-tests--with-prompt send)))
      (ert-info ((symbol-name command))
        (ai-repl-tests--with-fakes
          (ai-repl-tests--new-instance "old")
          (let ((target (ai-repl-tests--new-instance "target")))
            (ai-repl-tests--in-code "/src/hello.el"
              (let ((code (current-buffer)))
                (call-interactively command)
                (should (eq (current-buffer) code))))
            (should (equal (ai-repl-tests--call-order)
                           '(read-string prompt-queue)))
            (should (equal (ai-repl-tests--calls-to 'read-string)
                           '((:history ai-repl-prompt-history))))
            (should (equal (ai-repl-tests--calls-to 'prompt-queue)
                           `((:prompt ,(concat text "\nExplain this")
                              :buffer ,target))))))))))

(ert-deftest ai-repl-test-send-with-prompt-with-prefix-picks-target ()
  "With a prefix argument, the instance is chosen before the prompt is read."
  (dolist (send (mapcar #'car ai-repl-tests--sends))
    (let ((command (ai-repl-tests--with-prompt send)))
      (ert-info ((symbol-name command))
        (ai-repl-tests--with-fakes
          (ai-repl-tests--new-instance "mine")
          (let ((other (ai-repl-tests--new-instance "other" 'elsewhere))
                (ai-repl-tests--choice "other"))
            (ai-repl-tests--in-code "/src/hello.el"
              (ai-repl-tests--with-prefix command))
            (should (equal (ai-repl-tests--call-order)
                           '(completing-read read-string prompt-queue)))
            (should (eq (plist-get (car (ai-repl-tests--calls-to 'prompt-queue))
                                   :buffer)
                        other))))))))

(ert-deftest ai-repl-test-send-file-quotes-whitespace ()
  "A file mention is quoted when the path contains whitespace."
  (pcase-dolist (`(,file . ,mention)
                 '(("/my src/hello.el" . "@\"/my src/hello.el\"")
                   ("/src/a\tb.el" . "@\"/src/a\tb.el\"")
                   ("/src/a-b_c.el" . "@/src/a-b_c.el")))
    (ert-info (file)
      (ai-repl-tests--with-fakes
        (ai-repl-tests--new-instance "target")
        (ai-repl-tests--in-code file
          (call-interactively #'ai-repl-send-file)
          (call-interactively #'ai-repl-send-file-with-prompt))
        (should (equal (plist-get (car (ai-repl-tests--calls-to 'insert)) :text)
                       mention))
        (should (equal (plist-get (car (ai-repl-tests--calls-to 'prompt-queue))
                                  :prompt)
                       (concat mention "\nExplain this")))))))

(ert-deftest ai-repl-test-send-nothing-to-send ()
  "Without a region or a file, fail before asking for a prompt."
  (dolist (send '(ai-repl-send-region ai-repl-send-file))
    (dolist (command (list send (ai-repl-tests--with-prompt send)))
      (ert-info ((symbol-name command))
        (ai-repl-tests--with-fakes
          (ai-repl-tests--new-instance "target")
          (ai-repl-tests--in-code nil
            (deactivate-mark)
            (should-error (call-interactively command) :type 'user-error))
          (should-not ai-repl-tests--calls))))))

(ert-deftest ai-repl-test-send-no-instance-in-project ()
  "Without a target, fail before asking for a prompt."
  (dolist (send (mapcar #'car ai-repl-tests--sends))
    (dolist (command (list send (ai-repl-tests--with-prompt send)))
      (ert-info ((symbol-name command))
        (ai-repl-tests--with-fakes
          (ai-repl-tests--new-instance "other" 'elsewhere)
          (ai-repl-tests--in-code "/src/hello.el"
            (should-error (call-interactively command) :type 'user-error))
          (should-not ai-repl-tests--calls))))))

;; ──────────────────────────────────────────────────────────────────
;; Session controls
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-session-controls-run-in-target ()
  "Session controls run in the target, or in the one picked with a prefix.
The prefix must not reach agent-shell, where it means something else."
  (pcase-dolist (`(,command . ,function)
                 '((ai-repl-set-model . agent-shell-set-session-model)
                   (ai-repl-set-mode . agent-shell-set-session-mode)
                   (ai-repl-interrupt . agent-shell-interrupt)))
    (ert-info ((symbol-name command))
      (ai-repl-tests--with-fakes
        (let* ((mine (ai-repl-tests--new-instance "mine"))
               (other (ai-repl-tests--new-instance "other" 'elsewhere))
               (ai-repl-tests--choice "other")
               (caller (current-buffer))
               (runs nil))
          (cl-letf (((symbol-function function)
                     (lambda (&rest args)
                       (interactive)
                       (push (cons (current-buffer) args) runs))))
            (call-interactively command)
            (ai-repl-tests--with-prefix command))
          (should (equal (reverse runs) (list (list mine) (list other))))
          (should (eq (current-buffer) caller)))))))

;; ──────────────────────────────────────────────────────────────────
;; Keys
;; ──────────────────────────────────────────────────────────────────

(defconst ai-repl-tests--keys
  '(("o" . ai-repl-open)
    ("R" . ai-repl-resume)
    ("q" . ai-repl-quit)
    ("v" . ai-repl-toggle-visibility)
    ("r" . ai-repl-resize)
    ("M" . ai-repl-set-model)
    ("S" . ai-repl-set-mode)
    ("i" . ai-repl-interrupt)
    ("s l" . ai-repl-send-line)
    ("s r" . ai-repl-send-region)
    ("s d" . ai-repl-send-defun)
    ("s f" . ai-repl-send-file)
    ("s b" . ai-repl-send-buffer)
    ("p l" . ai-repl-send-line-with-prompt)
    ("p r" . ai-repl-send-region-with-prompt)
    ("p d" . ai-repl-send-defun-with-prompt)
    ("p f" . ai-repl-send-file-with-prompt)
    ("p b" . ai-repl-send-buffer-with-prompt)
    ("m b" . ai-repl-move-to-bottom)
    ("m t" . ai-repl-move-to-top)
    ("m l" . ai-repl-move-to-left)
    ("m r" . ai-repl-move-to-right))
  "Keys under the ai-repl prefix.")

(ert-deftest ai-repl-test-keys ()
  "Every key runs its command, from the map and under C-c a."
  (pcase-dolist (`(,key . ,command) ai-repl-tests--keys)
    (ert-info (key)
      (should (commandp command))
      (should (eq (lookup-key ai-repl-command-map (kbd key)) command))
      (should (eq (lookup-key ai-repl-mode-map (kbd (concat "C-c a " key)))
                  command)))))

(ert-deftest ai-repl-test-toggle-agent-key-is-unbound ()
  "The former agent toggle key does nothing."
  (should-not (lookup-key ai-repl-command-map "t")))

(ert-deftest ai-repl-test-named-submaps ()
  "The named submaps hold the same bindings."
  (pcase-dolist (`(,prefix . ,map) `(("s" . ,ai-repl-send-map)
                                     ("p" . ,ai-repl-send-prompt-map)
                                     ("m" . ,ai-repl-move-map)))
    (pcase-dolist (`(,key . ,command) ai-repl-tests--keys)
      (when (string-prefix-p (concat prefix " ") key)
        (ert-info (key)
          (should (eq (lookup-key map (substring key 2)) command)))))))

(provide 'ai-repl-tests)

;;; ai-repl-tests.el ends here
