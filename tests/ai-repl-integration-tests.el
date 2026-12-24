;;; ai-repl-integration-tests.el --- ai-repl against the real agent-shell -*- lexical-binding: t; -*-

;;; Commentary:

;; Runs ai-repl on the real agent-shell, talking to tests/mock-acp-agent.py.
;; No network, credentials or real agents.  Only minibuffer input is stubbed.
;; Run with `make test-integration'.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'json)
(require 'map)
(require 'seq)

;; ── Isolation: must happen before agent-shell loads ──

(defconst ai-repl-it--root
  (file-name-as-directory (file-truename (make-temp-file "ai-repl-it-" t)))
  "Temporary directory holding everything these tests write.")

(add-hook 'kill-emacs-hook
          (lambda () (ignore-errors (delete-directory ai-repl-it--root t)))
          90)

(setq user-emacs-directory (expand-file-name "emacs.d/" ai-repl-it--root))
(make-directory user-emacs-directory t)
(setenv "HOME" ai-repl-it--root)
(setenv "XDG_CACHE_HOME" (expand-file-name "cache" ai-repl-it--root))
(setenv "XDG_CONFIG_HOME" (expand-file-name "config" ai-repl-it--root))
(setenv "GIT_CONFIG_NOSYSTEM" "1")
;; Stubbing primitives such as `completing-read' compiles trampolines.
(when (native-comp-available-p)
  (startup-redirect-eln-cache (expand-file-name "eln-cache" ai-repl-it--root)))

(require 'agent-shell)
(require 'ai-repl)

(defconst ai-repl-it--mock
  (expand-file-name "mock-acp-agent.py"
                    (file-name-directory (or load-file-name buffer-file-name))))

(defvar ai-repl-it--timeout 10 "Seconds to wait for any single condition.")

;; ── Per-test state ──

(defvar ai-repl-it--dir nil "Directory of the running test.")
(defvar ai-repl-it--log nil "File the mock agents log what they receive to.")
(defvar ai-repl-it--release nil "File whose creation ends SLOW turns early.")
(defvar ai-repl-it--startup-seconds 0 "Delay before mock agents answer initialize.")
(defvar ai-repl-it--answers nil "Pending answers for `completing-read', regexps.")
(defvar ai-repl-it--strings nil "Pending answers for `read-string'.")
(defvar ai-repl-it--confirm nil "Function from a y-or-n-p prompt to its answer.")
(defvar ai-repl-it--asked nil "Prompts shown, newest first: (KIND PROMPT CANDIDATES).")

;; ── Fake agents ──

(defun ai-repl-it--config (identifier name &rest arguments)
  "Return an agent config running the mock as IDENTIFIER, shown as NAME.
ARGUMENTS are extra command line arguments for the mock."
  (let ((params (append (list ai-repl-it--mock
                              "--name" (symbol-name identifier)
                              "--log" ai-repl-it--log
                              "--release" ai-repl-it--release
                              "--slow-seconds" "2"
                              "--startup-seconds"
                              (number-to-string ai-repl-it--startup-seconds))
                        arguments)))
    (agent-shell-make-agent-config
     :identifier identifier
     :mode-line-name name
     :buffer-name name
     :shell-prompt (concat name "> ")
     :shell-prompt-regexp (concat name "> ")
     :client-maker (lambda (buffer)
                     (agent-shell--make-acp-client
                      :command "python3" :command-params params
                      :context-buffer buffer)))))

(defun ai-repl-it--configs ()
  "Return the fake agents: two installed ones and a missing one."
  (list (ai-repl-it--config 'claude-code "Claude Code")
        ;; Uses the older models/modes protocol, to cover both.
        (ai-repl-it--config 'codex "Codex" "--legacy")
        (agent-shell-make-agent-config
         :identifier 'missing
         :mode-line-name "Missing Agent"
         :buffer-name "Missing Agent"
         :shell-prompt "Missing> "
         :shell-prompt-regexp "Missing> "
         :client-maker (lambda (buffer)
                         (agent-shell--make-acp-client
                          :command "ai-repl-it-no-such-command"
                          :context-buffer buffer)))))

;; ── Waiting ──

(defun ai-repl-it--wait (what predicate)
  "Process events until PREDICATE returns non-nil, and return its value.
Fail the test, naming WHAT, after `ai-repl-it--timeout' seconds."
  (let ((deadline (+ (float-time) ai-repl-it--timeout))
        value)
    (while (not (setq value (funcall predicate)))
      (when (> (float-time) deadline)
        (ert-fail (format "Timed out waiting for %s" what)))
      (accept-process-output nil 0.01))
    value))

;; ── What the agents saw ──

(defun ai-repl-it--log-entries ()
  "Return every logged entry, oldest first."
  (when (file-exists-p ai-repl-it--log)
    (with-temp-buffer
      (insert-file-contents ai-repl-it--log)
      ;; A line still being written has no newline yet.
      (goto-char (point-max))
      (delete-region (line-beginning-position) (point-max))
      (mapcar (lambda (line)
                (json-parse-string line :object-type 'alist :array-type 'list))
              (split-string (buffer-string) "\n" t)))))

(defun ai-repl-it--process (shell)
  "Return the agent process of SHELL, or nil."
  (map-nested-elt (buffer-local-value 'agent-shell--state shell)
                  '(:client :process)))

(defun ai-repl-it--pid (shell)
  "Return the process id of SHELL's agent."
  (process-id (ai-repl-it--process shell)))

(defun ai-repl-it--received (pid method)
  "Return the params of each METHOD message the agent PID received."
  (seq-keep (lambda (entry)
              (when (and (= (map-elt entry 'pid) pid)
                         (equal (map-nested-elt entry '(message method)) method))
                (or (map-nested-elt entry '(message params)) t)))
            (ai-repl-it--log-entries)))

(defun ai-repl-it--methods (pid)
  "Return the methods of the messages the agent PID received, in order."
  (seq-keep (lambda (entry)
              (when (= (map-elt entry 'pid) pid)
                (map-nested-elt entry '(message method))))
            (ai-repl-it--log-entries)))

(defun ai-repl-it--prompts (pid)
  "Return the text of each prompt the agent PID received.
Linked files are included as their URI."
  (mapcar (lambda (params)
            (mapconcat (lambda (block)
                         (or (map-elt block 'text) (map-elt block 'uri) ""))
                       (map-elt params 'prompt) ""))
          (ai-repl-it--received pid "session/prompt")))

(defun ai-repl-it--wait-prompts (pid count)
  "Wait until agent PID received COUNT prompts, and return them."
  (ai-repl-it--wait (format "prompt %d" count)
                    (lambda ()
                      (let ((prompts (ai-repl-it--prompts pid)))
                        (and (>= (length prompts) count) prompts)))))

(defun ai-repl-it--alive-p (pid)
  "Return non-nil when process PID exists and is not a zombie."
  (when-let* ((attributes (process-attributes pid)))
    (not (equal (map-elt attributes 'state) "Z"))))

(defun ai-repl-it--agent-pids ()
  "Return the pids of this test's running agents, from the system's list."
  (seq-filter (lambda (pid)
                (let ((attributes (process-attributes pid)))
                  (and (not (equal (map-elt attributes 'state) "Z"))
                       (string-search ai-repl-it--log
                                      (or (map-elt attributes 'args) "")))))
              (list-system-processes)))

;; ── Shells ──

(defun ai-repl-it--ready-p (shell)
  "Return non-nil when SHELL finished starting."
  (map-elt (buffer-local-value 'agent-shell--state shell) :init-finished))

(defun ai-repl-it--busy-p (shell)
  "Return non-nil while SHELL runs a turn."
  (with-current-buffer shell (shell-maker-busy)))

(defun ai-repl-it--input (shell)
  "Return the unsubmitted input of SHELL."
  (with-current-buffer shell
    (buffer-substring-no-properties (agent-shell--prompt-input-start) (point-max))))

(defun ai-repl-it--contains-p (shell text)
  "Return non-nil when SHELL's buffer contains TEXT."
  (with-current-buffer shell
    (string-search text (buffer-substring-no-properties (point-min) (point-max)))))

(defun ai-repl-it--sync (shell)
  "Round-trip a harmless request to SHELL's agent and return its pid.
Messages arrive in order, so anything sent earlier has been logged by then."
  (let ((done nil))
    (with-current-buffer shell
      (acp-send-request
       :client (map-elt agent-shell--state :client)
       :request (acp-make-session-list-request :cwd default-directory)
       :on-success (lambda (_) (setq done t))
       :on-failure (lambda (&rest _) (setq done t))))
    (ai-repl-it--wait "agent round trip" (lambda () done))
    (ai-repl-it--pid shell)))

(defun ai-repl-it--panel-window (shell)
  "Return the side window showing SHELL, or nil."
  (seq-find (lambda (window) (window-parameter window 'window-side))
            (get-buffer-window-list shell 'no-minibuffer)))

(defun ai-repl-it--panel-windows ()
  "Return all side windows."
  (seq-filter (lambda (window) (window-parameter window 'window-side))
              (window-list nil 'no-minibuffer)))

(defun ai-repl-it--visit (shell)
  "Select SHELL's window, then return to the code window, as a user would."
  (let ((code (selected-window)))
    (select-window (get-buffer-window shell))
    (select-window code)))

;; ── Driving ai-repl ──

(defun ai-repl-it--call (command &optional prefix)
  "Call COMMAND interactively, with a prefix argument when PREFIX.
Check that the selected window and its buffer stay the same."
  (let ((window (selected-window))
        (buffer (current-buffer))
        (current-prefix-arg (and prefix '(4))))
    (call-interactively command)
    (should (eq (selected-window) window))
    (should (eq (window-buffer window) buffer))))

(defun ai-repl-it--open (name &optional no-wait)
  "Open the agent called NAME and return its new shell.
Wait until it is ready unless NO-WAIT."
  (let ((before (agent-shell-buffers)))
    (push (concat "\\`" (regexp-quote name) "\\'") ai-repl-it--answers)
    (ai-repl-it--call #'ai-repl-open)
    (should-not ai-repl-it--answers)
    (let ((new (seq-difference (agent-shell-buffers) before #'eq)))
      (should (= (length new) 1))
      (unless no-wait
        (ai-repl-it--wait (format "%s to be ready" name)
                          (lambda () (ai-repl-it--ready-p (car new)))))
      (car new))))

(defun ai-repl-it--pick (shell)
  "Answer the next `completing-read' with SHELL's name."
  (push (concat "\\`" (regexp-quote (buffer-name shell)) "\\'") ai-repl-it--answers))

(defun ai-repl-it--send-with-prompt (command prompt &optional prefix)
  "Call COMMAND, answering its prompt with PROMPT; PREFIX as a prefix argument."
  (setq ai-repl-it--strings (list prompt))
  (ai-repl-it--call command prefix)
  (should-not ai-repl-it--strings))

(defun ai-repl-it--code (project)
  "Show a code file of PROJECT in the selected window, creating both if needed.
The file is in a subdirectory, so the project root must be detected."
  (let* ((root (file-name-as-directory (expand-file-name project ai-repl-it--dir)))
         (file (expand-file-name "src/code.el" root)))
    (unless (file-exists-p file)
      (make-directory (file-name-directory file) t)
      (let ((default-directory root))
        (should (eq 0 (call-process "git" nil nil nil "init" "-q"))))
      (write-region "(defun one ()\n  1)\n\n(defun two ()\n  2)\n"
                    nil file nil 'silent))
    (switch-to-buffer (find-file-noselect file))
    (goto-char (point-min))))

;; ── Stubs for minibuffer input ──

(defun ai-repl-it--completing-read (prompt collection &optional predicate &rest _)
  "Answer PROMPT with the one COLLECTION candidate matching the next answer.
PREDICATE filters the candidates."
  (let* ((candidates (mapcar #'substring-no-properties
                             (all-completions "" collection predicate)))
         (regexp (or (pop ai-repl-it--answers)
                     (ert-fail (format "Unexpected completing-read: %s" prompt))))
         (matches (seq-filter (lambda (candidate) (string-match-p regexp candidate))
                              candidates)))
    (push (list 'completing-read prompt candidates) ai-repl-it--asked)
    (unless (= (length matches) 1)
      (ert-fail (format "%S should match one of %S" regexp candidates)))
    (car matches)))

(defun ai-repl-it--asked (kind)
  "Return the KIND prompts asked so far, oldest first."
  (seq-filter (lambda (entry) (eq (car entry) kind)) (reverse ai-repl-it--asked)))

(defun ai-repl-it--clean-up ()
  "Kill every shell and agent of the running test, and its other buffers."
  (dolist (shell (agent-shell-buffers))
    (with-current-buffer shell
      (setq-local kill-buffer-query-functions nil)
      (kill-buffer shell)))
  (let ((deadline (+ (float-time) 5)))
    (while (and (ai-repl-it--agent-pids) (< (float-time) deadline))
      (accept-process-output nil 0.01)))
  (dolist (pid (ai-repl-it--agent-pids))
    (signal-process pid 'SIGKILL))
  (mapc #'delete-window (ai-repl-it--panel-windows))
  (dolist (buffer (buffer-list))
    (when (and (buffer-file-name buffer)
               (file-in-directory-p (buffer-file-name buffer) ai-repl-it--dir))
      (kill-buffer buffer)))
  (delete-directory ai-repl-it--dir t))

(defmacro ai-repl-it--deftest (name docstring &rest body)
  "Define integration test NAME with DOCSTRING, running BODY isolated.
BODY starts in a file of the project \"alpha\"."
  (declare (indent 1) (doc-string 2))
  `(ert-deftest ,name ()
     ,docstring
     (let* ((ai-repl-it--dir (file-name-as-directory
                              (make-temp-file
                               (expand-file-name "test-" ai-repl-it--root) t)))
            (ai-repl-it--log (expand-file-name "agents.log" ai-repl-it--dir))
            (ai-repl-it--release (expand-file-name "release" ai-repl-it--dir))
            (ai-repl-it--startup-seconds 0)
            (ai-repl-it--answers nil)
            (ai-repl-it--strings nil)
            (ai-repl-it--confirm #'always)
            (ai-repl-it--asked nil)
            (agent-shell-agent-configs #'ai-repl-it--configs)
            (agent-shell-show-config-icons nil)
            (ai-repl-default-agent 'claude-code)
            (ai-repl-window-side 'bottom)
            (ai-repl-window-size 0.35)
            (transient-mark-mode t)
            (inhibit-message t))
       (set-frame-size nil 200 60)
       (delete-other-windows)
       (cl-letf (((symbol-function 'completing-read) #'ai-repl-it--completing-read)
                 ((symbol-function 'y-or-n-p)
                  (lambda (prompt)
                    (push (list 'y-or-n-p prompt) ai-repl-it--asked)
                    (funcall ai-repl-it--confirm prompt)))
                 ((symbol-function 'read-string)
                  (lambda (prompt &rest _)
                    (push (list 'read-string prompt) ai-repl-it--asked)
                    (or (pop ai-repl-it--strings)
                        (ert-fail (format "Unexpected read-string: %s" prompt))))))
         (unwind-protect
             (progn (ai-repl-it--code "alpha")
                    ,@body)
           (ai-repl-it--clean-up))))))

;; ── Open ──

(ai-repl-it--deftest ai-repl-it-open-three-instances
  "Open always adds an instance; all show side by side, the code window selected."
  (let* ((shells (list (ai-repl-it--open "Claude Code")
                       (ai-repl-it--open "Claude Code")
                       (ai-repl-it--open "Codex")))
         (windows (mapcar #'ai-repl-it--panel-window shells))
         (pids (mapcar #'ai-repl-it--pid shells)))
    (should (= (length (agent-shell-buffers)) 3))
    ;; Separate, live processes.
    (should (= (length (seq-uniq pids)) 3))
    (should (seq-set-equal-p pids (ai-repl-it--agent-pids)))
    (should (equal (mapcar (lambda (shell)
                             (map-elt (agent-shell-get-config shell) :identifier))
                           shells)
                   '(claude-code claude-code codex)))
    (dolist (pid pids)
      ;; Straight to a new session, without looking for past ones.  (Listing
      ;; comes later: agent-shell refreshes the session title that way.)
      (should (equal (seq-take (ai-repl-it--methods pid) 3)
                     '("$start" "initialize" "session/new")))
      (should (= (length (ai-repl-it--received pid "session/new")) 1)))
    ;; Three windows in one row at the bottom.
    (should (seq-every-p #'window-live-p windows))
    (should (= (length (seq-uniq windows)) 3))
    (should (equal (mapcar (lambda (window) (window-parameter window 'window-side))
                           windows)
                   '(bottom bottom bottom)))
    (should (= (length (seq-uniq (mapcar #'window-top-line windows))) 1))
    (should (= (length (seq-uniq (mapcar #'window-left-column windows))) 3))
    (should-not (window-parameter (selected-window) 'window-side))
    (should (equal (buffer-name) "code.el"))))

(ai-repl-it--deftest ai-repl-it-open-offers-installed-agents
  "Open always asks, offering installed agents only, the default one first."
  (let ((ai-repl-default-agent 'codex))
    (ai-repl-it--open "Claude Code")
    (ai-repl-it--open "Codex"))
  (should (equal (mapcar #'caddr (ai-repl-it--asked 'completing-read))
                 '(("Codex" "Claude Code") ("Codex" "Claude Code")))))

(ai-repl-it--deftest ai-repl-it-resume-loads-past-session
  "Resume goes through agent-shell's session picker, without stealing focus."
  ;; In batch, agent-shell's picker takes the latest past session by itself.
  (let ((code (selected-window)))
    (push "\\`Claude Code\\'" ai-repl-it--answers)
    (ai-repl-it--call #'ai-repl-resume)
    (should (= (length (agent-shell-buffers)) 1))
    (let* ((shell (car (agent-shell-buffers)))
           (pid (ai-repl-it--pid shell)))
      (ai-repl-it--wait "resumed session" (lambda () (ai-repl-it--ready-p shell)))
      (should (equal (seq-take (ai-repl-it--methods pid) 3)
                     '("$start" "initialize" "session/list")))
      (should-not (ai-repl-it--received pid "session/new"))
      (should (equal (map-nested-elt (buffer-local-value 'agent-shell--state shell)
                                     '(:session :id))
                     "past-session"))
      (should (ai-repl-it--panel-window shell))
      (should (eq (selected-window) code)))))

;; ── Send ──

(ai-repl-it--deftest ai-repl-it-send-inserts-without-submitting
  "Send adds text to the last visited instance's input; the agent sees nothing."
  (let* ((first (ai-repl-it--open "Claude Code"))
         (second (ai-repl-it--open "Codex")))
    ;; The newest instance is the most recent until another is visited.
    (ai-repl-it--call #'ai-repl-send-line)
    (should (string-search "(defun one ()" (ai-repl-it--input second)))
    (should (string-empty-p (string-trim (ai-repl-it--input first))))
    (ai-repl-it--visit first)
    (goto-char (point-max))
    (forward-line -1)
    (ai-repl-it--call #'ai-repl-send-defun)
    (should (string-search "(defun two ()\n  2)" (ai-repl-it--input first)))
    (should-not (string-search "two" (ai-repl-it--input second)))
    (dolist (shell (list first second))
      (should-not (ai-repl-it--busy-p shell))
      (should-not (ai-repl-it--prompts (ai-repl-it--sync shell))))))

(ai-repl-it--deftest ai-repl-it-send-every-kind
  "Region, buffer and file each reach the input."
  (let ((shell (ai-repl-it--open "Claude Code"))
        (file buffer-file-name))
    (set-mark (point-min))
    (goto-char (+ (point-min) 10))
    (activate-mark)
    (ai-repl-it--call #'ai-repl-send-region)
    (should (string-search "(defun one" (ai-repl-it--input shell)))
    (should-not (string-search "(defun two" (ai-repl-it--input shell)))
    (deactivate-mark)
    (ai-repl-it--call #'ai-repl-send-buffer)
    (should (string-search "(defun two" (ai-repl-it--input shell)))
    (ai-repl-it--call #'ai-repl-send-file)
    (should (string-search (concat "@" file) (ai-repl-it--input shell)))
    (should-not (ai-repl-it--prompts (ai-repl-it--sync shell)))))

(ai-repl-it--deftest ai-repl-it-send-with-prompt-reaches-agent
  "Send with prompt submits the text and the instruction, once."
  (let* ((other (ai-repl-it--open "Codex"))
         (shell (ai-repl-it--open "Claude Code"))
         (pid (ai-repl-it--pid shell)))
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "explain this")
    (should (equal (mapcar #'string-trim (ai-repl-it--wait-prompts pid 1))
                   '("(defun one ()\nexplain this")))
    (ai-repl-it--wait "the answer"
                      (lambda ()
                        (and (not (ai-repl-it--busy-p shell))
                             (ai-repl-it--contains-p shell "ECHO: (defun one ()"))))
    (ai-repl-it--sync shell)
    (should (= (length (ai-repl-it--prompts pid)) 1))
    (should-not (ai-repl-it--prompts (ai-repl-it--sync other)))))

(ai-repl-it--deftest ai-repl-it-send-file-with-prompt-reaches-agent
  "Send file with prompt gives the agent the file's absolute path."
  (let* ((file buffer-file-name)
         (pid (ai-repl-it--pid (ai-repl-it--open "Claude Code"))))
    (ai-repl-it--send-with-prompt #'ai-repl-send-file-with-prompt "review it")
    (let ((prompt (car (ai-repl-it--wait-prompts pid 1))))
      (should (string-search file prompt))
      (should (string-search "review it" prompt)))))

(ai-repl-it--deftest ai-repl-it-send-with-prompt-while-busy-is-queued
  "A prompt sent during a turn waits for it to end, then is delivered."
  (let* ((shell (ai-repl-it--open "Claude Code"))
         (pid (ai-repl-it--pid shell)))
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "SLOW")
    (ai-repl-it--wait-prompts pid 1)
    (should (ai-repl-it--busy-p shell))
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "and then this")
    (ai-repl-it--sync shell)
    (should (= (length (ai-repl-it--prompts pid)) 1))
    (should (ai-repl-it--busy-p shell))
    (write-region "" nil ai-repl-it--release nil 'silent)
    (should (equal (string-trim (cadr (ai-repl-it--wait-prompts pid 2)))
                   "(defun one ()\nand then this"))
    (ai-repl-it--wait "the queue to drain"
                      (lambda () (not (ai-repl-it--busy-p shell))))
    (should-not (ai-repl-it--received pid "session/cancel"))
    (should (= (length (ai-repl-it--prompts pid)) 2))))

(ai-repl-it--deftest ai-repl-it-send-with-prefix-picks-instance
  "With a prefix argument, sending asks for the instance to use."
  (let* ((first (ai-repl-it--open "Claude Code"))
         (second (ai-repl-it--open "Codex")))
    (ai-repl-it--pick first)
    (ai-repl-it--call #'ai-repl-send-line t)
    (should (string-search "(defun one ()" (ai-repl-it--input first)))
    (ai-repl-it--pick first)
    (ai-repl-it--send-with-prompt #'ai-repl-send-defun-with-prompt "go" t)
    (should (string-search "go" (car (ai-repl-it--wait-prompts
                                      (ai-repl-it--pid first) 1))))
    (should (string-empty-p (string-trim (ai-repl-it--input second))))
    (should-not (ai-repl-it--prompts (ai-repl-it--sync second)))))

(ai-repl-it--deftest ai-repl-it-send-before-ready
  "Text sent while the agent starts ends up in the input, unsubmitted."
  (setq ai-repl-it--startup-seconds 0.5)
  (let ((shell (ai-repl-it--open "Claude Code" t)))
    (ai-repl-it--call #'ai-repl-send-line)
    (should-not (ai-repl-it--ready-p shell))
    (ai-repl-it--wait "ready" (lambda () (ai-repl-it--ready-p shell)))
    (should (equal (string-trim (ai-repl-it--input shell)) "(defun one ()"))
    (should-not (ai-repl-it--prompts (ai-repl-it--sync shell)))))

(ai-repl-it--deftest ai-repl-it-send-with-prompt-before-ready
  "A prompt sent while the agent starts is delivered once it is ready."
  (setq ai-repl-it--startup-seconds 0.5)
  (let* ((shell (ai-repl-it--open "Claude Code" t))
         (pid (ai-repl-it--pid shell)))
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "early")
    (should-not (ai-repl-it--ready-p shell))
    (should (equal (string-trim (car (ai-repl-it--wait-prompts pid 1)))
                   "(defun one ()\nearly"))
    (ai-repl-it--sync shell)
    (should (= (length (ai-repl-it--prompts pid)) 1))))

(ai-repl-it--deftest ai-repl-it-send-two-prompts-before-ready
  "Several prompts sent while the agent starts are all delivered."
  (setq ai-repl-it--startup-seconds 0.5)
  (let* ((shell (ai-repl-it--open "Claude Code" t))
         (pid (ai-repl-it--pid shell)))
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "early-1")
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "early-2")
    (should-not (ai-repl-it--ready-p shell))
    (ai-repl-it--wait "both prompts"
                      (lambda ()
                        (let ((received (string-join (ai-repl-it--prompts pid) "\n")))
                          (and (string-search "early-1" received)
                               (string-search "early-2" received)))))))

(ai-repl-it--deftest ai-repl-it-send-staged-text-goes-with-prompt
  "Text staged by Send is submitted before the prompt, on lines of its own."
  (let* ((shell (ai-repl-it--open "Claude Code"))
         (pid (ai-repl-it--pid shell)))
    (ai-repl-it--call #'ai-repl-send-line)
    (goto-char (point-min))
    (search-forward "(defun two")
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "compare")
    (should (equal (string-trim (car (ai-repl-it--wait-prompts pid 1)))
                   "(defun one ()\n\n(defun two ()\ncompare"))))

(ai-repl-it--deftest ai-repl-it-send-with-viewport-preferred
  "Send works when agent-shell is set to prefer viewports."
  (let ((agent-shell-prefer-viewport-interaction t)
        (shell (ai-repl-it--open "Claude Code")))
    (ai-repl-it--call #'ai-repl-send-line)
    (should (string-search "(defun one ()" (ai-repl-it--input shell)))))

(ai-repl-it--deftest ai-repl-it-send-with-prompt-when-startup-fails
  "Prompts held for an agent that fails to start are handed back."
  (setq ai-repl-it--startup-seconds 0.3)
  (dolist (failure '("--fail-startup" "--exit-startup"))
    (ert-info (failure)
      (let ((kill-ring nil)
            (agent-shell-agent-configs
             (list (ai-repl-it--config 'claude-code "Claude Code" failure))))
        (let ((shell (ai-repl-it--open "Claude Code" t)))
          (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "early-1")
          (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "early-2")
          (ai-repl-it--wait "prompts in the kill ring" (lambda () kill-ring))
          (should (equal (car kill-ring)
                         "(defun one ()\nearly-1\n\n(defun one ()\nearly-2"))
          (setq ai-repl-it--strings (list "late"))
          (should-error (ai-repl-it--call #'ai-repl-send-line-with-prompt)
                        :type 'user-error)
          (should (= 1 (length kill-ring)))
          (ai-repl-it--call #'ai-repl-quit)
          (should-not (buffer-live-p shell)))))))

(ai-repl-it--deftest ai-repl-it-send-is-isolated-by-project
  "Send only targets this project's instances, however recent the others are."
  (let ((alpha (ai-repl-it--open "Claude Code")))
    (ai-repl-it--code "beta")
    (should-error (ai-repl-it--call #'ai-repl-send-line) :type 'user-error)
    (let ((beta (ai-repl-it--open "Claude Code")))
      (dolist (case (list (cons "alpha" alpha) (cons "beta" beta)))
        (should (file-equal-p
                 (map-elt (car (ai-repl-it--received
                                (ai-repl-it--pid (cdr case)) "session/new"))
                          'cwd)
                 (expand-file-name (car case) ai-repl-it--dir))))
      (ai-repl-it--code "alpha")
      (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "for alpha")
      (ai-repl-it--wait-prompts (ai-repl-it--pid alpha) 1)
      (should-not (ai-repl-it--prompts (ai-repl-it--sync beta)))
      ;; A prefix argument still reaches the other project, listed last.
      (ai-repl-it--pick beta)
      (ai-repl-it--call #'ai-repl-send-line t)
      (should (equal (caddr (car (last (ai-repl-it--asked 'completing-read))))
                     (list (buffer-name alpha) (buffer-name beta))))
      (should (string-search "(defun one ()" (ai-repl-it--input beta))))))

;; ── Session controls ──

(ai-repl-it--deftest ai-repl-it-set-model-and-mode
  "Model and mode changes reach the agent, whichever protocol it speaks."
  (dolist (case '(("Claude Code"
                   ("session/set_config_option" (configId . "model") (value . "mock-large"))
                   ("session/set_config_option" (configId . "mode") (value . "auto")))
                  ("Codex"
                   ("session/set_model" (modelId . "mock-large"))
                   ("session/set_mode" (modeId . "auto")))))
    (pcase-let* ((`(,name ,model ,mode) case)
                 (shell (ai-repl-it--open name))
                 (pid (ai-repl-it--pid shell))
                 (state (buffer-local-value 'agent-shell--state shell))
                 (received-p
                  (lambda (request)
                    (seq-some (lambda (params)
                                (seq-every-p (lambda (pair) (member pair params))
                                             (cdr request)))
                              (ai-repl-it--received pid (car request))))))
      (push "Mock Large" ai-repl-it--answers)
      (ai-repl-it--call #'ai-repl-set-model)
      (ai-repl-it--wait "the model" (lambda ()
                                      (equal (agent-shell--current-model-id state)
                                             "mock-large")))
      (should (funcall received-p model))
      (push "Auto Accept" ai-repl-it--answers)
      (ai-repl-it--call #'ai-repl-set-mode)
      (ai-repl-it--wait "the mode" (lambda ()
                                     (equal (agent-shell--current-mode-id state)
                                            "auto")))
      (should (funcall received-p mode)))))

(ai-repl-it--deftest ai-repl-it-interrupt-cancels-turn
  "Interrupt cancels the running turn and leaves the instance usable."
  (let* ((shell (ai-repl-it--open "Claude Code"))
         (pid (ai-repl-it--pid shell)))
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "SLOW")
    (ai-repl-it--wait-prompts pid 1)
    (should (ai-repl-it--busy-p shell))
    (ai-repl-it--call #'ai-repl-interrupt)
    (ai-repl-it--wait "the turn to end" (lambda () (not (ai-repl-it--busy-p shell))))
    (should (= (length (ai-repl-it--received pid "session/cancel")) 1))
    ;; Shown for a cancelled turn only, not for one that ran its course.
    (should (ai-repl-it--contains-p shell (agent-shell--stop-reason-description
                                           "cancelled")))
    (should (ai-repl-it--alive-p pid))
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "still there?")
    (should (string-search "still there?" (cadr (ai-repl-it--wait-prompts pid 2))))))

;; ── Windows ──

(ai-repl-it--deftest ai-repl-it-hide-and-show
  "Hiding and showing every panel keeps agents, slots and the send target."
  (let* ((first (ai-repl-it--open "Claude Code"))
         (second (ai-repl-it--open "Codex"))
         (shells (list first second))
         (pids (mapcar #'ai-repl-it--pid shells))
         (columns (lambda ()
                    (mapcar (lambda (shell)
                              (window-left-column (ai-repl-it--panel-window shell)))
                            shells)))
         (before (funcall columns)))
    (ai-repl-it--visit first)
    (ai-repl-it--call #'ai-repl-toggle-visibility)
    (should-not (ai-repl-it--panel-windows))
    (should (seq-every-p #'buffer-live-p shells))
    (should (seq-every-p #'ai-repl-it--alive-p pids))
    ;; Sending works while hidden, and does not bring the panel back.
    (ai-repl-it--call #'ai-repl-send-line)
    (should (string-search "(defun one ()" (ai-repl-it--input first)))
    (should-not (ai-repl-it--panel-windows))
    (ai-repl-it--call #'ai-repl-toggle-visibility)
    (should (equal (funcall columns) before))
    (should (equal (mapcar #'ai-repl-it--pid shells) pids))
    (should (seq-every-p #'ai-repl-it--alive-p pids))
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "after")
    (ai-repl-it--wait-prompts (car pids) 1)))

(ai-repl-it--deftest ai-repl-it-move
  "Moving puts every panel on the new side and keeps the agents running."
  (let* ((shells (list (ai-repl-it--open "Claude Code") (ai-repl-it--open "Codex")))
         (pids (mapcar #'ai-repl-it--pid shells)))
    (dolist (case '((ai-repl-move-to-left . left)
                    (ai-repl-move-to-top . top)
                    (ai-repl-move-to-right . right)
                    (ai-repl-move-to-bottom . bottom)))
      (ai-repl-it--call (car case))
      (should (eq ai-repl-window-side (cdr case)))
      (should (= (length (ai-repl-it--panel-windows)) 2))
      (dolist (shell shells)
        (should (eq (window-parameter (ai-repl-it--panel-window shell) 'window-side)
                    (cdr case))))
      (should (equal (mapcar #'ai-repl-it--pid shells) pids))
      (should (seq-every-p #'ai-repl-it--alive-p pids)))
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "moved")
    (ai-repl-it--wait-prompts (cadr pids) 1)))

;; ── Quit ──

(ai-repl-it--deftest ai-repl-it-quit-one-of-several
  "Quit kills only the chosen agent and its window."
  (ai-repl-it--code "beta")
  (let ((beta (ai-repl-it--open "Codex")))
    (ai-repl-it--code "alpha")
    (let* ((first (ai-repl-it--open "Claude Code"))
           (second (ai-repl-it--open "Claude Code"))
           (kept (list beta second))
           (kept-pids (mapcar #'ai-repl-it--pid kept))
           (pid (ai-repl-it--pid first))
           (window (ai-repl-it--panel-window first))
           (names (list (buffer-name second) (buffer-name first)
                        (buffer-name beta) "All")))
      (setq ai-repl-it--asked nil)
      ;; Visit the other project last: this project must still be listed first.
      (ai-repl-it--visit beta)
      (ai-repl-it--pick first)
      (ai-repl-it--call #'ai-repl-quit)
      (should (equal (mapcar #'caddr (ai-repl-it--asked 'completing-read))
                     (list names)))
      (should (= (length (ai-repl-it--asked 'y-or-n-p)) 1))
      (should-not (buffer-live-p first))
      (should-not (window-live-p window))
      (ai-repl-it--wait "the agent to exit" (lambda () (not (ai-repl-it--alive-p pid))))
      (should (seq-set-equal-p (agent-shell-buffers) kept))
      (should (seq-every-p #'ai-repl-it--panel-window kept))
      (should (seq-set-equal-p (ai-repl-it--agent-pids) kept-pids)))))

(ai-repl-it--deftest ai-repl-it-quit-all
  "Quit All kills every agent in every project, even a busy one."
  (ai-repl-it--code "beta")
  (ai-repl-it--open "Codex")
  (ai-repl-it--code "alpha")
  (ai-repl-it--open "Claude Code")
  (let* ((busy (ai-repl-it--open "Claude Code"))
         (pids (mapcar #'ai-repl-it--pid (agent-shell-buffers))))
    (should (seq-set-equal-p pids (ai-repl-it--agent-pids)))
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "SLOW")
    (ai-repl-it--wait-prompts (ai-repl-it--pid busy) 1)
    (push "\\`All\\'" ai-repl-it--answers)
    (setq ai-repl-it--asked nil)
    (ai-repl-it--call #'ai-repl-quit)
    (should (= (length (ai-repl-it--asked 'y-or-n-p)) 1))
    (should-not (agent-shell-buffers))
    (should-not (ai-repl-it--panel-windows))
    (ai-repl-it--wait "every agent to exit"
                      (lambda () (not (seq-some #'ai-repl-it--alive-p pids))))
    (should-not (ai-repl-it--agent-pids))))

(ai-repl-it--deftest ai-repl-it-quit-declined
  "Declining the confirmation keeps the only instance."
  (let ((shell (ai-repl-it--open "Claude Code")))
    (setq ai-repl-it--confirm #'ignore)
    (ai-repl-it--call #'ai-repl-quit)
    (should (= (length (ai-repl-it--asked 'y-or-n-p)) 1))
    (should (buffer-live-p shell))
    (should (ai-repl-it--panel-window shell))
    (should (ai-repl-it--alive-p (ai-repl-it--pid shell)))))

(ai-repl-it--deftest ai-repl-it-quit-refused-by-queued-prompt
  "When agent-shell refuses the kill over queued prompts, the window stays."
  (let* ((shell (ai-repl-it--open "Claude Code"))
         (pid (ai-repl-it--pid shell)))
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "SLOW")
    (ai-repl-it--wait-prompts pid 1)
    (ai-repl-it--send-with-prompt #'ai-repl-send-line-with-prompt "queued")
    (setq ai-repl-it--confirm (lambda (prompt)
                                (not (string-match-p "queued\\.  Kill anyway" prompt))))
    ;; agent-shell only asks about queued prompts outside batch mode.
    (let ((noninteractive nil))
      (ai-repl-it--call #'ai-repl-quit))
    (should (= (length (ai-repl-it--asked 'y-or-n-p)) 2))
    (should (buffer-live-p shell))
    (should (ai-repl-it--panel-window shell))
    (should (ai-repl-it--alive-p pid))))

(provide 'ai-repl-integration-tests)

;;; ai-repl-integration-tests.el ends here
