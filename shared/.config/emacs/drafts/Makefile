.PHONY: check test

EMACS ?= emacs
BATCH = $(EMACS) -Q --batch -L .
FILES = drafts.el drafts-consult.el drafts-embark.el

check:
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(FILES)
	rm -f $(FILES:.el=.elc)
	$(BATCH) --eval '(dolist (f (list "drafts.el" "drafts-consult.el" "drafts-embark.el")) (checkdoc-file f))'
	$(MAKE) test

test:
	$(BATCH) -l test/drafts-test.el -f ert-run-tests-batch-and-exit
