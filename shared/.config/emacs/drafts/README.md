# drafts.el

Instant, auto-saved plain-text drafts for Emacs with a customizable `transient` dispatch palette — inspired by [Drafts](https://getdrafts.com/).

## Features

- **`drafts-new`**: Instantly open a fresh, timestamped draft buffer in `drafts-directory` (`~/drafts` by default, `.md` by default, customizable to `.org`, `.txt`, etc.). Auto-saves silently on idle, buffer switch, kill, and exit; empty drafts never leave junk files behind.
- **`drafts-quick`**: Capture from the echo area. Press `RET` to save and move on, `M-RET` / `C-c C-e` to promote into a full draft buffer, or `C-c C-c` to dispatch directly. Pass an action symbol `(drafts-quick 'my-action)` for write-and-fire capture where `C-g` preserves non-empty text as a draft.
- **`drafts-dispatch`**: Open a `transient` dispatch palette built dynamically from `drafts-actions`, grouped by `:group` with per-action lifecycle (`keep`, `archive`, `delete`, or `manual`). Ships with a built-in `copy` action.
- **`drafts-find` & `drafts-search`**: Browse drafts by first non-blank line (newest first), with optional `drafts-consult-mode` (live preview + `consult-buffer` source) and `drafts-embark-mode` (dispatch/archive/delete straight from the minibuffer).

Archiving (`C-c C-a` or an action with `:after 'archive`) moves the file into
`.archived/` inside `drafts-directory`; it does not delete it. Archived files
are excluded from the draft list. Set `drafts-archive-directory` to override
the destination. Existing files in the old `archive/` folder are not moved.
`C-c C-k` deletes the draft and its backing file instead.

## Defining custom actions

```elisp
(drafts-define-action my-send
  :label "Send somewhere"
  :key "s"
  :group "Share"
  :after 'archive
  :fn (lambda (draft)
        (let ((title (drafts-title draft))
              (text (drafts-text draft))
              (origin-dir (plist-get (drafts-context draft) :directory)))
          (message "Dispatched %s from %s (%d chars)" title origin-dir (length text)))))
```

## Testing

```sh
make check
```
