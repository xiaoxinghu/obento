;;; drafts-consult.el --- Consult integration for drafts.el -*- lexical-binding: t; -*-

;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (consult "1.0"))
;; Keywords: convenience, files

;;; Commentary:

;; Optional Consult source and preview-enabled picker for `drafts.el'.
;; Enable `drafts-consult-mode' to upgrade `drafts-find' with live file
;; preview and register `drafts-consult-source' in `consult-buffer-sources'.

;;; Code:

(require 'drafts)

(defvar consult-buffer-sources)
(declare-function consult--file-preview "consult" ())
(declare-function consult--multi "consult" (sources &rest options))

(defvar drafts-consult-source
  `( :name "Draft"
     :narrow ?d
     :hidden t
     :category draft
     :annotate ,#'drafts-annotate-file
     :state ,#'consult--file-preview
     :action ,#'find-file
     :items ,#'drafts-candidate-pairs)
  "Consult source for active drafts, newest first.
Enabling `drafts-consult-mode' appends this source to
`consult-buffer-sources', hidden until narrowed with `d'.")

;;;###autoload
(defun drafts-consult-find ()
  "Select and open an active draft using Consult with live preview."
  (interactive)
  (require 'consult)
  (let ((candidates (drafts-candidates)))
    (unless candidates
      (user-error "No drafts in %s" (abbreviate-file-name (drafts-directory-path))))
    (consult--multi
     (list (plist-put (copy-sequence drafts-consult-source) :hidden nil))
     :prompt "Draft: "
     :require-match t
     :sort nil)))

;;;###autoload
(define-minor-mode drafts-consult-mode
  "Integrate `drafts.el' with Consult pickers and `consult-buffer'."
  :global t
  :group 'drafts
  (if drafts-consult-mode
      (progn
        (require 'consult)
        (setq drafts-find-function #'drafts-consult-find)
        (add-to-list 'consult-buffer-sources 'drafts-consult-source t))
    (when (eq drafts-find-function #'drafts-consult-find)
      (setq drafts-find-function #'drafts-find-default))
    (when (boundp 'consult-buffer-sources)
      (setq consult-buffer-sources
            (delq 'drafts-consult-source consult-buffer-sources)))))

(provide 'drafts-consult)

;;; drafts-consult.el ends here
