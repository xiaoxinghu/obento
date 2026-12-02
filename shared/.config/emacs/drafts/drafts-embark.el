;;; drafts-embark.el --- Embark actions for drafts.el -*- lexical-binding: t; -*-

;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (embark "1.0"))
;; Keywords: convenience, files

;;; Commentary:

;; Optional Embark actions for draft completion candidates.  Enable
;; `drafts-embark-mode' to act on drafts directly from `drafts-find' or
;; `consult-buffer' without opening them first.

;;; Code:

(require 'drafts)

(defvar embark-file-map)
(defvar embark-keymap-alist)
(defvar embark-transformer-alist)

(defun drafts-embark--transform (type target)
  "Transform a `draft' Embark TARGET of TYPE into its backing file path."
  (cons type (or (drafts-candidate-file target) target)))

(defun drafts-embark-open (file)
  "Open draft FILE."
  (find-file file))

(defun drafts-embark-dispatch (file)
  "Open the dispatch palette for draft FILE."
  (drafts-dispatch-draft (drafts-from-file file)))

(defun drafts-embark-copy (file)
  "Copy the text of draft FILE to the kill ring."
  (drafts-action-copy (drafts-from-file file)))

(defun drafts-embark-archive (file)
  "Archive draft FILE."
  (let ((dest (drafts-archive-file file)))
    (message "Archived draft to %s" (abbreviate-file-name dest))
    dest))

(defun drafts-embark-delete (file)
  "Delete draft FILE."
  (drafts-delete-file file)
  (message "Deleted draft"))

(defvar-keymap drafts-embark-map
  :doc "Embark action keymap for `draft' targets.
Inherits `embark-file-map' when `drafts-embark-mode' is enabled."
  "RET" #'drafts-embark-open
  "x" #'drafts-embark-dispatch
  "c" #'drafts-embark-copy
  "a" #'drafts-embark-archive
  "d" #'drafts-embark-delete)

;;;###autoload
(define-minor-mode drafts-embark-mode
  "Register Embark actions for `draft' completion targets."
  :global t
  :group 'drafts
  (if drafts-embark-mode
      (progn
        (require 'embark)
        (set-keymap-parent drafts-embark-map embark-file-map)
        (setf (alist-get 'draft embark-keymap-alist) 'drafts-embark-map)
        (setf (alist-get 'draft embark-transformer-alist) #'drafts-embark--transform))
    (when (boundp 'embark-keymap-alist)
      (setq embark-keymap-alist (assq-delete-all 'draft embark-keymap-alist)))
    (when (boundp 'embark-transformer-alist)
      (setq embark-transformer-alist
            (assq-delete-all 'draft embark-transformer-alist)))))

(provide 'drafts-embark)

;;; drafts-embark.el ends here
