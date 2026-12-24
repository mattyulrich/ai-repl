# Dependency checkouts; override with e.g. make test DEPS="/path/a /path/b /path/c"
DEPS ?= ../agent-shell ../acp.el ../shell-maker
EMACS ?= emacs

LOAD_PATH = -L . $(foreach dir,$(DEPS),-L $(dir))

# Each run gets its own throwaway HOME, so nothing reaches the real ~/.emacs.d
# and targets can run at the same time (make -j3 -O test).
define run-emacs
	@tmp=$$(mktemp -d) && trap 'rm -rf "$$tmp"' EXIT && \
	HOME="$$tmp" XDG_CONFIG_HOME="$$tmp/.config" XDG_CACHE_HOME="$$tmp/.cache" \
	$(EMACS) -Q --batch $(LOAD_PATH)
endef

# The integration suite in two halves; the second takes whatever the first does not.
SEND_TESTS = "^ai-repl-it-send"

.PHONY: test test-unit test-frames test-integration test-integration-send \
	test-integration-other compile check-deps

test: test-unit test-frames test-integration

test-unit: check-deps
	$(run-emacs) -l tests/ai-repl-tests.el -f ert-run-tests-batch-and-exit

# Needs two frames, so a real terminal, which script (util-linux) provides.
test-frames: check-deps
	@tmp=$$(mktemp -d) && trap 'rm -rf "$$tmp"' EXIT && \
	HOME="$$tmp" TERM=xterm timeout 30 script -qec "stty cols 160 rows 50; \
	  $(EMACS) -Q -nw $(LOAD_PATH) -l tests/ai-repl-tests.el -l tests/run-frames.el" \
	  /dev/null >/dev/null </dev/null; status=$$?; cat "$$tmp/result"; exit $$status

test-integration: test-integration-send test-integration-other

test-integration-send: check-deps
	$(run-emacs) -l tests/ai-repl-integration-tests.el \
	  --eval '(ert-run-tests-batch-and-exit $(SEND_TESTS))'

test-integration-other: check-deps
	$(run-emacs) -l tests/ai-repl-integration-tests.el \
	  --eval '(ert-run-tests-batch-and-exit (quote (not $(SEND_TESTS))))'

# The .elc goes to the throwaway HOME, never into the tree.
compile: check-deps
	$(run-emacs) \
	  --eval '(setq byte-compile-dest-file-function (lambda (_) (expand-file-name "~/ai-repl.elc")))' \
	  -f batch-byte-compile ai-repl.el

check-deps:
	@for dir in $(DEPS); do \
	  test -d "$$dir" || { echo "Missing dependency directory: $$dir (set DEPS)" >&2; exit 1; }; \
	done
