EMACS ?= emacs
SRCS = opwx-core.el opwx-icon.el opwx-tramp.el opwx-backend.el opwx-macos.el opwx-linux.el opwx-windows.el opwx-ui.el opwx-mode.el opwx-dired.el opwx.el

.PHONY: test compile clean

test:
	$(EMACS) --batch -L . -L test -l test/opwx-test.el -f ert-run-tests-batch-and-exit

compile:
	$(EMACS) --batch -L . --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(SRCS)

clean:
	rm -f *.elc test/*.elc
