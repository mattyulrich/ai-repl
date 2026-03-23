;;; ai-repl-tests.el --- ERT tests for ai-repl -*- lexical-binding: t; -*-

;;; Commentary:

;; Test suite for ai-repl.  Batch-mode tests cover pure functions (buffer naming,
;; text extraction, keymap structure).  Window tests require xvfb-run.

;;; Code:

(require 'ert)
(require 'ai-repl)

;; ──────────────────────────────────────────────────────────────────
;; Agent display name
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-agent-display-name-claude ()
  "Claude Code agent display name should be \"claude\"."
  (let ((ai-repl-agent 'claude-code))
    (should (equal (ai-repl--agent-display-name) "claude"))))

(ert-deftest ai-repl-test-agent-display-name-codex ()
  "Codex CLI agent display name should be \"codex\"."
  (let ((ai-repl-agent 'codex-cli))
    (should (equal (ai-repl--agent-display-name) "codex"))))

;; ──────────────────────────────────────────────────────────────────
;; Buffer naming
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-make-buffer-name-claude ()
  "Buffer name for Claude instance 1 in a project."
  (let ((ai-repl-agent 'claude-code)
        (default-directory "/tmp/my-project/"))
    (should (equal (ai-repl--make-buffer-name 1)
                   "*claude:ai-repl(1):my-project*"))))

(ert-deftest ai-repl-test-make-buffer-name-codex ()
  "Buffer name for Codex instance 2 in a project."
  (let ((ai-repl-agent 'codex-cli)
        (default-directory "/tmp/my-project/"))
    (should (equal (ai-repl--make-buffer-name 2)
                   "*codex:ai-repl(2):my-project*"))))

(ert-deftest ai-repl-test-make-buffer-name-instance-numbers ()
  "Buffer name correctly inserts different instance numbers."
  (let ((ai-repl-agent 'claude-code)
        (default-directory "/tmp/test-proj/"))
    (should (equal (ai-repl--make-buffer-name 5)
                   "*claude:ai-repl(5):test-proj*"))
    (should (equal (ai-repl--make-buffer-name 10)
                   "*claude:ai-repl(10):test-proj*"))))

(ert-deftest ai-repl-test-buffer-name-pattern ()
  "Buffer name pattern should match instance buffers."
  (let ((ai-repl-agent 'claude-code)
        (default-directory "/tmp/test-proj/"))
    (let ((pat (ai-repl--buffer-name-pattern)))
      (should (string-match pat "*claude:ai-repl(1):test-proj*"))
      (should (string-match pat "*claude:ai-repl(42):test-proj*"))
      (should-not (string-match pat "*codex:ai-repl(1):test-proj*"))
      (should-not (string-match pat "*claude:ai-repl(1):other-proj*")))))

(ert-deftest ai-repl-test-next-instance-number-no-buffers ()
  "Next instance number should be 1 when no REPL buffers exist."
  (let ((ai-repl-agent 'claude-code)
        (default-directory "/tmp/test-proj/"))
    (should (= (ai-repl--next-instance-number) 1))))

(ert-deftest ai-repl-test-next-instance-number-with-existing ()
  "Next instance number should be max + 1."
  (let ((ai-repl-agent 'claude-code)
        (default-directory "/tmp/test-proj/"))
    (let ((buf1 (get-buffer-create "*claude:ai-repl(1):test-proj*"))
          (buf2 (get-buffer-create "*claude:ai-repl(3):test-proj*")))
      (unwind-protect
          (should (= (ai-repl--next-instance-number) 4))
        (kill-buffer buf1)
        (kill-buffer buf2)))))

(ert-deftest ai-repl-test-next-instance-number-gap ()
  "Next instance number skips gaps (returns max + 1, not first gap)."
  (let ((ai-repl-agent 'claude-code)
        (default-directory "/tmp/test-proj/"))
    (let ((buf1 (get-buffer-create "*claude:ai-repl(1):test-proj*"))
          (buf2 (get-buffer-create "*claude:ai-repl(5):test-proj*")))
      (unwind-protect
          (should (= (ai-repl--next-instance-number) 6))
        (kill-buffer buf1)
        (kill-buffer buf2)))))

;; ──────────────────────────────────────────────────────────────────
;; All REPL buffers
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-all-repl-buffers-empty ()
  "Returns empty list when no REPL buffers exist."
  (let ((ai-repl-agent 'claude-code)
        (default-directory "/tmp/test-proj/"))
    (should (null (ai-repl--all-repl-buffers)))))

(ert-deftest ai-repl-test-all-repl-buffers-finds-matching ()
  "Returns only buffers matching current agent and project."
  (let ((ai-repl-agent 'claude-code)
        (default-directory "/tmp/test-proj/"))
    (let ((buf1 (get-buffer-create "*claude:ai-repl(1):test-proj*"))
          (buf2 (get-buffer-create "*claude:ai-repl(2):test-proj*"))
          (buf3 (get-buffer-create "*codex:ai-repl(1):test-proj*"))
          (buf4 (get-buffer-create "*claude:ai-repl(1):other-proj*")))
      (unwind-protect
          (let ((result (ai-repl--all-repl-buffers)))
            (should (= 2 (length result)))
            (should (memq buf1 result))
            (should (memq buf2 result)))
        (kill-buffer buf1)
        (kill-buffer buf2)
        (kill-buffer buf3)
        (kill-buffer buf4)))))

;; ──────────────────────────────────────────────────────────────────
;; Current buffer / ensure buffer
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-current-buffer-nil-when-none ()
  "Returns nil when no REPL buffer exists."
  (let ((ai-repl-agent 'claude-code)
        (ai-repl--last-buffer nil)
        (default-directory "/tmp/test-proj/"))
    (should (null (ai-repl--current-buffer)))))

(ert-deftest ai-repl-test-current-buffer-returns-last ()
  "Returns last-buffer when it is alive."
  (let ((ai-repl-agent 'claude-code)
        (default-directory "/tmp/test-proj/"))
    (let ((buf (get-buffer-create "*claude:ai-repl(1):test-proj*")))
      (unwind-protect
          (let ((ai-repl--last-buffer buf))
            (should (eq (ai-repl--current-buffer) buf)))
        (kill-buffer buf)))))

(ert-deftest ai-repl-test-current-buffer-fallback-when-last-killed ()
  "Falls back to scanning buffer list when last-buffer was killed."
  (let ((ai-repl-agent 'claude-code)
        (default-directory "/tmp/test-proj/"))
    (let ((buf (get-buffer-create "*claude:ai-repl(1):test-proj*"))
          (dead (get-buffer-create "*dead*")))
      (kill-buffer dead)
      (unwind-protect
          (let ((ai-repl--last-buffer dead))
            (should (eq (ai-repl--current-buffer) buf)))
        (kill-buffer buf)))))

(ert-deftest ai-repl-test-ensure-buffer-signals-error ()
  "Ensure-buffer errors when no REPL buffer exists."
  (let ((ai-repl-agent 'claude-code)
        (ai-repl--last-buffer nil)
        (default-directory "/tmp/test-proj-nonexistent/"))
    (should-error (ai-repl--ensure-buffer) :type 'error)))

;; ──────────────────────────────────────────────────────────────────
;; Text extraction
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-current-line ()
  "Extracts the current line text."
  (with-temp-buffer
    (insert "line one\nline two\nline three")
    (goto-char (point-min))
    (forward-line 1)
    (should (equal (ai-repl--current-line) "line two"))))

(ert-deftest ai-repl-test-current-line-first-line ()
  "Extracts the first line."
  (with-temp-buffer
    (insert "first line\nsecond")
    (goto-char (point-min))
    (should (equal (ai-repl--current-line) "first line"))))

(ert-deftest ai-repl-test-region ()
  "Extracts the region text."
  (with-temp-buffer
    (insert "hello world")
    (set-mark 1)
    (goto-char 6)
    (transient-mark-mode 1)
    (should (equal (ai-repl--region) "hello"))))

(ert-deftest ai-repl-test-region-no-region-errors ()
  "Errors when no region is active."
  (with-temp-buffer
    (insert "hello")
    (should-error (ai-repl--region) :type 'error)))

(ert-deftest ai-repl-test-defun ()
  "Extracts the current defun."
  (with-temp-buffer
    (emacs-lisp-mode)
    (insert "(defun foo ()\n  (message \"hi\"))\n\n(defun bar ()\n  nil)")
    (goto-char (point-min))
    (forward-line 1) ; inside foo
    (should (equal (ai-repl--defun) "(defun foo ()\n  (message \"hi\"))\n"))))

(ert-deftest ai-repl-test-file-path ()
  "Returns the buffer's file path."
  (with-temp-buffer
    (setq buffer-file-name "/tmp/test.el")
    (should (equal (ai-repl--file-path) "/tmp/test.el"))))

(ert-deftest ai-repl-test-file-path-no-file-errors ()
  "Errors when buffer has no file."
  (with-temp-buffer
    (should-error (ai-repl--file-path) :type 'error)))

(ert-deftest ai-repl-test-buffer-contents ()
  "Returns full buffer contents."
  (with-temp-buffer
    (insert "full contents here")
    (should (equal (ai-repl--buffer-contents) "full contents here"))))

;; ──────────────────────────────────────────────────────────────────
;; Agent command
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-agent-command-claude ()
  "Agent command returns claude command string."
  (let ((ai-repl-agent 'claude-code)
        (ai-repl-claude-command "claude"))
    (should (equal (ai-repl--agent-command) "claude"))))

(ert-deftest ai-repl-test-agent-command-codex ()
  "Agent command returns codex command string."
  (let ((ai-repl-agent 'codex-cli)
        (ai-repl-codex-command "codex"))
    (should (equal (ai-repl--agent-command) "codex"))))

(ert-deftest ai-repl-test-agent-command-custom ()
  "Agent command respects custom command strings."
  (let ((ai-repl-agent 'claude-code)
        (ai-repl-claude-command "/usr/local/bin/claude --verbose"))
    (should (equal (ai-repl--agent-command) "/usr/local/bin/claude --verbose"))))

;; ──────────────────────────────────────────────────────────────────
;; Effective backend
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-effective-backend-term-fallback ()
  "Falls back to term when vterm is not available."
  (let ((ai-repl-backend 'vterm))
    ;; In batch mode, vterm feature is typically not loaded
    (if (featurep 'vterm)
        (should (eq (ai-repl--effective-backend) 'vterm))
      (should (eq (ai-repl--effective-backend) 'term)))))

(ert-deftest ai-repl-test-effective-backend-term-explicit ()
  "Returns term when explicitly configured."
  (let ((ai-repl-backend 'term))
    (should (eq (ai-repl--effective-backend) 'term))))

;; ──────────────────────────────────────────────────────────────────
;; Keymap structure
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-command-map-is-keymap ()
  "Command map should be a keymap."
  (should (keymapp (symbol-function 'ai-repl-command-map))))

(ert-deftest ai-repl-test-send-map-is-keymap ()
  "Send map should be a keymap."
  (should (keymapp (symbol-function 'ai-repl-send-map))))

(ert-deftest ai-repl-test-send-prompt-map-is-keymap ()
  "Send-with-prompt map should be a keymap."
  (should (keymapp (symbol-function 'ai-repl-send-prompt-map))))

(ert-deftest ai-repl-test-move-map-is-keymap ()
  "Move map should be a keymap."
  (should (keymapp (symbol-function 'ai-repl-move-map))))

(ert-deftest ai-repl-test-command-map-top-level-bindings ()
  "Top-level keys are bound correctly in command map."
  (should (eq (lookup-key ai-repl-command-map "o") 'ai-repl-open))
  (should (eq (lookup-key ai-repl-command-map "q") 'ai-repl-quit))
  (should (eq (lookup-key ai-repl-command-map "v") 'ai-repl-toggle-visibility))
  (should (eq (lookup-key ai-repl-command-map "r") 'ai-repl-resize))
  (should (eq (lookup-key ai-repl-command-map "t") 'ai-repl-toggle-agent)))

(ert-deftest ai-repl-test-command-map-submaps ()
  "Sub-maps are wired into command map."
  (should (eq (lookup-key ai-repl-command-map "s") 'ai-repl-send-map))
  (should (eq (lookup-key ai-repl-command-map "p") 'ai-repl-send-prompt-map))
  (should (eq (lookup-key ai-repl-command-map "m") 'ai-repl-move-map)))

(ert-deftest ai-repl-test-send-map-bindings ()
  "Send map keys are bound correctly."
  (should (eq (lookup-key ai-repl-send-map "l") 'ai-repl-send-line))
  (should (eq (lookup-key ai-repl-send-map "r") 'ai-repl-send-region))
  (should (eq (lookup-key ai-repl-send-map "d") 'ai-repl-send-defun))
  (should (eq (lookup-key ai-repl-send-map "f") 'ai-repl-send-file))
  (should (eq (lookup-key ai-repl-send-map "b") 'ai-repl-send-buffer)))

(ert-deftest ai-repl-test-send-prompt-map-bindings ()
  "Send-with-prompt map keys are bound correctly."
  (should (eq (lookup-key ai-repl-send-prompt-map "l") 'ai-repl-send-line-with-prompt))
  (should (eq (lookup-key ai-repl-send-prompt-map "r") 'ai-repl-send-region-with-prompt))
  (should (eq (lookup-key ai-repl-send-prompt-map "d") 'ai-repl-send-defun-with-prompt))
  (should (eq (lookup-key ai-repl-send-prompt-map "f") 'ai-repl-send-file-with-prompt))
  (should (eq (lookup-key ai-repl-send-prompt-map "b") 'ai-repl-send-buffer-with-prompt)))

(ert-deftest ai-repl-test-move-map-bindings ()
  "Move map keys are bound correctly."
  (should (eq (lookup-key ai-repl-move-map "b") 'ai-repl-move-to-bottom))
  (should (eq (lookup-key ai-repl-move-map "t") 'ai-repl-move-to-top))
  (should (eq (lookup-key ai-repl-move-map "l") 'ai-repl-move-to-left))
  (should (eq (lookup-key ai-repl-move-map "r") 'ai-repl-move-to-right)))

(ert-deftest ai-repl-test-nested-key-lookup ()
  "Two-level key lookup works (C-c a s l → ai-repl-send-line)."
  (should (eq (lookup-key ai-repl-command-map "sl") 'ai-repl-send-line))
  (should (eq (lookup-key ai-repl-command-map "pl") 'ai-repl-send-line-with-prompt))
  (should (eq (lookup-key ai-repl-command-map "mb") 'ai-repl-move-to-bottom)))

;; ──────────────────────────────────────────────────────────────────
;; Project name
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-project-name-fallback ()
  "Project name falls back to directory basename."
  (let ((default-directory "/tmp/my-project/"))
    ;; In batch mode, project-current may return nil for /tmp
    (should (stringp (ai-repl--project-name)))
    (should (not (string-empty-p (ai-repl--project-name))))))

(ert-deftest ai-repl-test-project-name-strips-trailing-slash ()
  "Project name strips trailing slash from directory."
  (let ((default-directory "/tmp/my-project/"))
    (cl-letf (((symbol-function 'project-current) (lambda () nil)))
      (should (equal (ai-repl--project-name) "my-project")))))

;; ──────────────────────────────────────────────────────────────────
;; Custom variables defaults
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-default-window-side ()
  "Default window side is bottom."
  (should (eq (default-value 'ai-repl-window-side) 'bottom)))

(ert-deftest ai-repl-test-default-window-size ()
  "Default window size is 0.35."
  (should (= (default-value 'ai-repl-window-size) 0.35)))

(ert-deftest ai-repl-test-default-agent ()
  "Default agent is claude-code."
  (should (eq (default-value 'ai-repl-agent) 'claude-code)))

(ert-deftest ai-repl-test-default-backend ()
  "Default backend is vterm."
  (should (eq (default-value 'ai-repl-backend) 'vterm)))

;; ──────────────────────────────────────────────────────────────────
;; Prompt history variable
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-prompt-history-exists ()
  "Prompt history variable exists and starts as nil."
  (should (boundp 'ai-repl-prompt-history))
  ;; Reset it for testing
  (let ((ai-repl-prompt-history nil))
    (should (null ai-repl-prompt-history))))

;; ──────────────────────────────────────────────────────────────────
;; Window management (xvfb required)
;; ──────────────────────────────────────────────────────────────────

(ert-deftest ai-repl-test-display-in-side-window ()
  "Side window is created with correct parameters."
  :tags '(:window)
  (let ((ai-repl-window-side 'bottom)
        (ai-repl-window-size 0.25)
        (buf (get-buffer-create "*test-repl-side*")))
    (unwind-protect
        (progn
          (ai-repl--display-in-side-window buf)
          (let ((win (get-buffer-window buf t)))
            (should win)
            (should (window-parameter win 'window-side))))
      (when-let ((win (get-buffer-window buf t)))
        (delete-window win))
      (kill-buffer buf))))

(ert-deftest ai-repl-test-display-in-side-window-left ()
  "Side window on the left uses window-width parameter."
  :tags '(:window)
  (let ((ai-repl-window-side 'left)
        (ai-repl-window-size 0.3)
        (buf (get-buffer-create "*test-repl-left*")))
    (unwind-protect
        (progn
          (ai-repl--display-in-side-window buf)
          (let ((win (get-buffer-window buf t)))
            (should win)
            (should (eq (window-parameter win 'window-side) 'left))))
      (when-let ((win (get-buffer-window buf t)))
        (delete-window win))
      (kill-buffer buf))))

(ert-deftest ai-repl-test-toggle-visibility ()
  "Toggle hides visible window and shows hidden one."
  :tags '(:window)
  (let ((ai-repl-window-side 'bottom)
        (ai-repl-window-size 0.25)
        (buf (get-buffer-create "*test-repl-toggle*")))
    (unwind-protect
        (let ((ai-repl--last-buffer buf)
              (ai-repl-agent 'claude-code)
              (default-directory "/tmp/test-proj/"))
          ;; Show
          (ai-repl--display-in-side-window buf)
          (should (get-buffer-window buf t))
          ;; Hide
          (ai-repl-toggle-visibility)
          (should-not (get-buffer-window buf t))
          ;; Show again
          (ai-repl-toggle-visibility)
          (should (get-buffer-window buf t)))
      (when-let ((win (get-buffer-window buf t)))
        (delete-window win))
      (kill-buffer buf))))

(ert-deftest ai-repl-test-move-to-side ()
  "Move relocates window to requested side."
  :tags '(:window)
  (let ((ai-repl-window-side 'bottom)
        (ai-repl-window-size 0.25)
        (buf (get-buffer-create "*test-repl-move*")))
    (unwind-protect
        (let ((ai-repl--last-buffer buf)
              (ai-repl-agent 'claude-code)
              (default-directory "/tmp/test-proj/"))
          (ai-repl--display-in-side-window buf)
          (ai-repl--move-to-side 'right)
          (should (eq ai-repl-window-side 'right))
          (let ((win (get-buffer-window buf t)))
            (should win)
            (should (eq (window-parameter win 'window-side) 'right))))
      (when-let ((win (get-buffer-window buf t)))
        (delete-window win))
      (kill-buffer buf))))

(provide 'ai-repl-tests)

;;; ai-repl-tests.el ends here
