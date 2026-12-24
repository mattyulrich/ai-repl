;;; run-frames.el --- Run the tests that need two frames -*- lexical-binding: t; -*-

;;; Commentary:

;; Loaded by `make test-frames' in a terminal Emacs.  Writes ~/result and
;; exits non-zero unless every selected test ran and passed.

;;; Code:

(require 'ert)

(let* ((stats (ert-run-tests "stay-in-frame" #'ignore))
       (ok (and (= 1 (ert-stats-total stats))
                (= 1 (ert-stats-completed-expected stats))
                (zerop (ert-stats-skipped stats)))))
  (write-region (format "Frame tests: %s %S\n" (if ok "passed" "FAILED")
                        (unless ok
                          (mapcar (lambda (result)
                                    (and (ert-test-result-with-condition-p result)
                                         (ert-test-result-with-condition-condition result)))
                                  (append (ert--stats-test-results stats) nil))))
                nil "~/result")
  (kill-emacs (if ok 0 1)))

;;; run-frames.el ends here
