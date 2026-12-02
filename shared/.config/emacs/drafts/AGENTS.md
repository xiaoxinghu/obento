# drafts.el

An Emacs package for instant, auto-saved drafts with a user-extensible dispatch palette.

## Coding rules

- **Never write comments to explain code.**
  - Top-of-file and bottom-of-file comments that follow Emacs Lisp package conventions (`;;; drafts.el --- ...`, `;; Package-Requires:`, `;;; Commentary:`, `;;; Code:`, `;;;###autoload`, `;;; drafts.el ends here`) are fine.
  - Do not write inline comments, block comments, or section divider comments explaining how or why code works.
- **Rely on docstrings** to document every function, macro, variable, and minor mode.
- **Use unit tests as explanation and reasoning.** If a piece of code has non-obvious behavior, edge cases, or design intent that would normally tempt you to add a comment, write an ERT unit test in `test/drafts-test.el` whose name and assertions document that behavior instead.
- Keep the core (`drafts.el`) free of mandatory external dependencies; keep optional integrations (`drafts-consult.el`, `drafts-embark.el`) compiling cleanly under `emacs -Q --batch`.
- Run `make check` after changes (`byte-compile-error-on-warn`, `checkdoc`, and ERT tests must all pass).
