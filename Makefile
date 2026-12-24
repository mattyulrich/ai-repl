# Dependencies at the versions last tested, downloaded by `make deps'.
# To use other checkouts: make test DEPS="/path/a /path/b /path/c"
AGENT_SHELL_REV = f514d2b022195d5e9d8ab8d8f905ac5a9f4e8fb0
ACP_REV = d88257acea098a4777366a42c177a27f0b2ca103
SHELL_MAKER_REV = 6745635b4f5e62c3fe07a0f09b8dd4d92b79839d
DEPS ?= .deps/agent-shell .deps/acp.el .deps/shell-maker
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
	test-integration-other compile check-deps deps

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
	  test -d "$$dir" || { echo "Missing dependency directory: $$dir (run 'make deps', or set DEPS)" >&2; exit 1; }; \
	done

deps:
	@set -e; fetch() { \
	  test -d ".deps/$$1/.git" || git init -q ".deps/$$1"; \
	  git -C ".deps/$$1" fetch -q --depth 1 "https://github.com/xenodium/$$1" "$$2"; \
	  git -C ".deps/$$1" checkout -q --detach "$$2"; echo "$$1 $$2"; }; \
	fetch agent-shell $(AGENT_SHELL_REV); \
	fetch acp.el $(ACP_REV); \
	fetch shell-maker $(SHELL_MAKER_REV)
