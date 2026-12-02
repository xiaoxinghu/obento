;;; drafts.el --- Instant auto-saved drafts with a dispatch palette -*- lexical-binding: t; -*-

;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (transient "0.4"))
;; Keywords: convenience, files, outlines

;;; Commentary:

;; Instant, auto-saved plain-text drafts with a user-extensible transient
;; dispatch palette.  Drafts live as plain files in `drafts-directory',
;; auto-save silently while edited, and can be dispatched to arbitrary
;; destinations via `drafts-define-action'.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'transient)

(defgroup drafts nil
  "Instant auto-saved drafts with a customizable dispatch palette."
  :group 'convenience
  :prefix "drafts-")

(defcustom drafts-directory (expand-file-name "~/drafts")
  "Directory where active draft files are stored."
  :type 'directory
  :group 'drafts)

(defcustom drafts-archive-directory nil
  "Directory where archived draft files are moved.
When nil, defaults to a \".archived\" subdirectory inside `drafts-directory'."
  :type '(choice (const :tag "Subdirectory of `drafts-directory'" nil)
                 directory)
  :group 'drafts)

(defcustom drafts-file-extension ".md"
  "Default file extension for newly created drafts.
May be specified with or without a leading dot, such as \".md\", \".org\",
or \"txt\"."
  :type 'string
  :group 'drafts)

(defcustom drafts-major-mode nil
  "Major mode to use for new draft buffers.
When nil, Emacs selects a mode via `auto-mode-alist' for
`drafts-file-extension' and falls back to `text-mode'."
  :type '(choice (const :tag "Derive from extension" nil)
                 function)
  :group 'drafts)

(defcustom drafts-auto-save-delay 1.0
  "Idle seconds after an edit before a draft buffer auto-saves."
  :type 'number
  :group 'drafts)

(defcustom drafts-context-functions (list #'drafts-default-context)
  "Functions called to capture origin context when starting a draft.
Each function is called with no arguments in the invoking buffer and should
return a plist of context properties to merge into the draft's context."
  :type 'hook
  :group 'drafts)

(defcustom drafts-quick-save-on-quit 'targeted
  "Whether quitting `drafts-quick' with non-empty text saves a draft.
When `targeted', save on quit only when `drafts-quick' was invoked with an
explicit action.  When t, always save non-empty text on quit.  When nil,
never save on quit."
  :type '(choice (const :tag "Only when targeting an action" targeted)
                 (const :tag "Always save non-empty text" t)
                 (const :tag "Never save on quit" nil))
  :group 'drafts)

(defcustom drafts-find-function #'drafts-find-default
  "Function called by `drafts-find' to select and open a draft."
  :type 'function
  :group 'drafts)

(defcustom drafts-actions
  '((copy
     :label "Copy to clipboard"
     :key "c"
     :group "General"
     :after keep
     :fn drafts-action-copy))
  "Alist of registered dispatch actions.
Each entry has the form (ID . PLIST), where PLIST supports `:label', `:key',
`:group', `:after' (`keep', `archive', `delete', or `manual'), and `:fn'."
  :type '(alist :key-type symbol :value-type plist)
  :group 'drafts)

(defvar-local drafts--context nil
  "Origin context plist captured when the current draft buffer was created.")

(defvar-local drafts--default-action nil
  "Optional default dispatch action symbol remembered for this draft buffer.")

(defvar-local drafts--auto-save-timer nil
  "Buffer-local idle timer used to auto-save the current draft buffer.")

(defvar drafts--dispatch-draft nil
  "Target draft plist used by the active `drafts-dispatch-menu' transient.")

(defvar drafts--dispatch-prefix-arg nil
  "Prefix argument captured when `drafts-dispatch' opened the transient menu.")

(defface drafts-after-tag
  '((t :inherit shadow))
  "Face for lifecycle tags shown in the dispatch palette."
  :group 'drafts)

(defface drafts-annotation
  '((t :inherit completions-annotations))
  "Face for draft metadata annotations in completion lists."
  :group 'drafts)

(defun drafts--normalized-extension ()
  "Return `drafts-file-extension' with a leading dot."
  (let ((ext (string-trim (or drafts-file-extension ".md"))))
    (cond
     ((string-empty-p ext) ".md")
     ((string-prefix-p "." ext) ext)
     (t (concat "." ext)))))

(defun drafts-directory-path ()
  "Return the expanded directory path for `drafts-directory'."
  (file-name-as-directory (expand-file-name drafts-directory)))

(defun drafts-archive-directory-path ()
  "Return the expanded directory path for archived drafts."
  (file-name-as-directory
   (expand-file-name (or drafts-archive-directory
                         (expand-file-name ".archived" (drafts-directory-path))))))

(defun drafts--ensure-directory (dir)
  "Ensure directory DIR exists, creating parents as needed."
  (unless (file-directory-p dir)
    (make-directory dir t))
  dir)

(defun drafts--file-in-dir-p (file dir)
  "Return non-nil when FILE resides inside directory DIR."
  (when (and file dir)
    (let* ((true-dir (file-name-as-directory
                      (if (file-exists-p dir)
                          (file-truename dir)
                        (expand-file-name dir))))
           (parent (file-name-directory (expand-file-name file)))
           (true-file (if (and parent (file-exists-p parent))
                          (expand-file-name (file-name-nondirectory file)
                                            (file-truename parent))
                        (expand-file-name file))))
      (string-prefix-p true-dir true-file))))

(defun drafts-file-p (file)
  "Return non-nil when FILE is an active draft inside `drafts-directory'."
  (and (stringp file)
       (drafts--file-in-dir-p file (drafts-directory-path))
       (not (drafts--file-in-dir-p file (drafts-archive-directory-path)))))

(defun drafts--unique-file-path (&optional time)
  "Return an unused draft file path inside `drafts-directory' for TIME."
  (let* ((dir (drafts-directory-path))
         (ext (drafts--normalized-extension))
         (stamp (format-time-string "%Y%m%d-%H%M%S" time))
         (candidate (expand-file-name (concat stamp ext) dir))
         (counter 2))
    (while (or (file-exists-p candidate)
               (find-buffer-visiting candidate))
      (setq candidate (expand-file-name (format "%s-%d%s" stamp counter ext) dir)
            counter (1+ counter)))
    candidate))

(defun drafts-default-context ()
  "Capture default origin context from the current buffer."
  (list :directory default-directory
        :buffer (buffer-name)))

(defun drafts-capture-context ()
  "Collect origin context by running `drafts-context-functions'."
  (let (result)
    (dolist (fn drafts-context-functions)
      (let ((plist (funcall fn)))
        (while plist
          (setq result (plist-put result (car plist) (cadr plist))
                plist (cddr plist)))))
    result))

(defun drafts-extract-title (text)
  "Extract the display title from TEXT.
Uses the first non-blank line with leading Markdown or Org heading markers
stripped, returning the empty string when TEXT is blank."
  (let ((lines (split-string (or text "") "\n"))
        title)
    (while (and lines (not title))
      (let ((line (string-trim (pop lines))))
        (unless (string-empty-p line)
          (setq title (string-trim
                       (replace-regexp-in-string "\\`[#*]+[ \t]+" "" line))))))
    (or title "")))

(defun drafts-extract-body (text)
  "Extract the body of TEXT following its first non-blank line."
  (let ((lines (split-string (or text "") "\n")))
    (while (and lines (string-blank-p (car lines)))
      (pop lines))
    (when lines
      (pop lines))
    (while (and lines (string-blank-p (car lines)))
      (pop lines))
    (string-trim-right (string-join lines "\n"))))

(defun drafts-make-draft (text &rest props)
  "Construct a draft plist from TEXT and optional keyword PROPS.
Supported keywords in PROPS include `:file', `:buffer', `:context',
`:title', and `:body'."
  (let* ((clean (string-trim-right (or text "")))
         (title (or (plist-get props :title) (drafts-extract-title clean)))
         (body (or (plist-get props :body) (drafts-extract-body clean))))
    (list :text clean
          :title title
          :body body
          :file (plist-get props :file)
          :buffer (plist-get props :buffer)
          :context (plist-get props :context))))

(defun drafts-text (draft)
  "Return the full text of DRAFT."
  (plist-get draft :text))

(defun drafts-title (draft)
  "Return the derived title of DRAFT."
  (plist-get draft :title))

(defun drafts-body (draft)
  "Return the body of DRAFT after its title line."
  (plist-get draft :body))

(defun drafts-file (draft)
  "Return the backing file path of DRAFT, or nil if ephemeral."
  (plist-get draft :file))

(defun drafts-buffer (draft)
  "Return the buffer associated with DRAFT, or nil."
  (plist-get draft :buffer))

(defun drafts-context (draft)
  "Return the captured origin context plist of DRAFT."
  (plist-get draft :context))

(defun drafts-from-file (file)
  "Construct a draft plist by reading FILE or its live buffer."
  (let* ((expanded (expand-file-name file))
         (buffer (find-buffer-visiting expanded))
         (text (if (buffer-live-p buffer)
                   (with-current-buffer buffer
                     (buffer-substring-no-properties (point-min) (point-max)))
                 (with-temp-buffer
                   (insert-file-contents expanded)
                   (buffer-string))))
         (context (when (buffer-live-p buffer)
                    (buffer-local-value 'drafts--context buffer))))
    (drafts-make-draft text
                       :file expanded
                       :buffer buffer
                       :context context)))

(defun drafts-current-draft ()
  "Construct a draft plist from the active region or current buffer."
  (let* ((use-region (use-region-p))
         (text (if use-region
                   (buffer-substring-no-properties (region-beginning) (region-end))
                 (buffer-substring-no-properties (point-min) (point-max))))
         (file (and (not use-region)
                    buffer-file-name
                    (drafts-file-p buffer-file-name)
                    (expand-file-name buffer-file-name)))
         (context (or drafts--context (drafts-capture-context))))
    (drafts-make-draft text
                       :file file
                       :buffer (and file (current-buffer))
                       :context context)))

(defun drafts--buffer-blank-p (&optional buffer)
  "Return non-nil when BUFFER contains only whitespace."
  (with-current-buffer (or buffer (current-buffer))
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (skip-chars-forward " \t\n\r")
        (eobp)))))

(defun drafts--cancel-auto-save-timer ()
  "Cancel any pending buffer-local auto-save timer."
  (when (timerp drafts--auto-save-timer)
    (cancel-timer drafts--auto-save-timer))
  (setq drafts--auto-save-timer nil))

(defun drafts--save-buffer-silently (&optional buffer)
  "Save draft BUFFER silently when it has non-blank changes."
  (when (buffer-live-p (or buffer (current-buffer)))
    (with-current-buffer (or buffer (current-buffer))
      (drafts--cancel-auto-save-timer)
      (when (and (bound-and-true-p drafts-mode)
                 buffer-file-name
                 (buffer-modified-p))
        (if (and (drafts--buffer-blank-p)
                 (not (file-exists-p buffer-file-name)))
            (set-buffer-modified-p nil)
          (drafts--ensure-directory (file-name-directory buffer-file-name))
          (let ((inhibit-message t)
                (save-silently t)
                (require-final-newline nil))
            (basic-save-buffer)))))))

(defun drafts--schedule-auto-save (&rest _)
  "Schedule an idle auto-save for the current draft buffer."
  (when (and (bound-and-true-p drafts-mode) buffer-file-name)
    (drafts--cancel-auto-save-timer)
    (let ((buf (current-buffer)))
      (setq drafts--auto-save-timer
            (run-with-idle-timer drafts-auto-save-delay nil
                                 #'drafts--save-buffer-silently buf)))))

(defun drafts--on-kill-buffer ()
  "Persist or clean up the current draft buffer before it is killed."
  (drafts--cancel-auto-save-timer)
  (when (and (bound-and-true-p drafts-mode) buffer-file-name)
    (if (drafts--buffer-blank-p)
        (progn
          (when (file-exists-p buffer-file-name)
            (delete-file buffer-file-name))
          (set-buffer-modified-p nil))
      (drafts--save-buffer-silently (current-buffer)))))

(defun drafts--save-all-drafts (&rest _)
  "Save all modified draft buffers silently."
  (dolist (buf (buffer-list))
    (when (and (buffer-live-p buf)
               (buffer-local-value 'drafts-mode buf)
               (buffer-modified-p buf))
      (drafts--save-buffer-silently buf))))

(defun drafts--save-inactive-drafts (&rest _)
  "Save modified draft buffers that are not the current buffer."
  (let ((current (current-buffer)))
    (dolist (buf (buffer-list))
      (when (and (not (eq buf current))
                 (buffer-live-p buf)
                 (buffer-local-value 'drafts-mode buf)
                 (buffer-modified-p buf))
        (drafts--save-buffer-silently buf)))))

(defvar-keymap drafts-mode-map
  :doc "Keymap active in `drafts-mode' buffers."
  "C-c C-c" #'drafts-dispatch
  "C-c C-a" #'drafts-archive
  "C-c C-k" #'drafts-archive)

;;;###autoload
(define-minor-mode drafts-mode
  "Minor mode for auto-saved draft buffers."
  :lighter " Draft"
  :keymap drafts-mode-map
  (if drafts-mode
      (progn
        (add-hook 'after-change-functions #'drafts--schedule-auto-save nil t)
        (add-hook 'kill-buffer-hook #'drafts--on-kill-buffer nil t)
        (add-hook 'kill-emacs-hook #'drafts--save-all-drafts)
        (add-hook 'window-buffer-change-functions #'drafts--save-inactive-drafts)
        (add-hook 'window-selection-change-functions #'drafts--save-inactive-drafts))
    (drafts--cancel-auto-save-timer)
    (remove-hook 'after-change-functions #'drafts--schedule-auto-save t)
    (remove-hook 'kill-buffer-hook #'drafts--on-kill-buffer t)))

(defun drafts--maybe-enable-mode ()
  "Enable `drafts-mode' when visiting a file inside `drafts-directory'."
  (when (and buffer-file-name (drafts-file-p buffer-file-name))
    (drafts-mode 1)))

(add-hook 'find-file-hook #'drafts--maybe-enable-mode)

(defun drafts--write-new-file (text)
  "Write TEXT to a newly created draft file and return its path."
  (drafts--ensure-directory (drafts-directory-path))
  (let ((file (drafts--unique-file-path)))
    (with-temp-file file
      (insert text))
    file))

(defun drafts--setup-major-mode ()
  "Ensure the current draft buffer uses an appropriate major mode."
  (cond
   (drafts-major-mode
    (funcall drafts-major-mode))
   ((eq major-mode 'fundamental-mode)
    (text-mode))))

;;;###autoload
(defun drafts-new (&optional initial-text action)
  "Create and switch to a new auto-saved draft buffer.
Optional INITIAL-TEXT pre-fills the buffer.  Optional ACTION is remembered
as the buffer-local default dispatch action."
  (interactive)
  (let* ((context (drafts-capture-context))
         (file (drafts--unique-file-path))
         (buffer (find-file-noselect file)))
    (with-current-buffer buffer
      (drafts--setup-major-mode)
      (drafts-mode 1)
      (setq drafts--context context
            drafts--default-action action)
      (when (and initial-text (not (string-empty-p initial-text)))
        (insert initial-text)
        (goto-char (point-max))))
    (switch-to-buffer buffer)
    buffer))

(defun drafts-quick--promote ()
  "Promote the active `drafts-quick' minibuffer text into a draft buffer."
  (interactive)
  (throw 'drafts-quick
         (cons 'promote (minibuffer-contents-no-properties))))

(defun drafts-quick--dispatch ()
  "Dispatch the active `drafts-quick' minibuffer text through the palette."
  (interactive)
  (throw 'drafts-quick
         (cons 'dispatch (minibuffer-contents-no-properties))))

(defun drafts-quick--quit ()
  "Exit `drafts-quick' while preserving minibuffer text for quit handling."
  (interactive)
  (throw 'drafts-quick
         (cons 'quit (minibuffer-contents-no-properties))))

(defvar-keymap drafts-quick-minibuffer-map
  :parent minibuffer-local-map
  :doc "Keymap used during `drafts-quick' echo-area capture."
  "M-RET" #'drafts-quick--promote
  "C-c C-e" #'drafts-quick--promote
  "C-c C-c" #'drafts-quick--dispatch
  "<remap> <abort-recursive-edit>" #'drafts-quick--quit
  "<remap> <minibuffer-keyboard-quit>" #'drafts-quick--quit
  "<remap> <keyboard-quit>" #'drafts-quick--quit
  "C-g" #'drafts-quick--quit)

(defun drafts--save-on-quit-p (action)
  "Return non-nil when quitting `drafts-quick' with ACTION should save."
  (pcase drafts-quick-save-on-quit
    ('t t)
    ('targeted (not (null action)))
    (_ nil)))

;;;###autoload
(defun drafts-quick (&optional action)
  "Capture a draft from the echo area.
Pressing RET saves the text to a new draft file, or runs ACTION when
supplied.  With a prefix argument and no ACTION, open `drafts-new'
directly.  Use \\<drafts-quick-minibuffer-map>\\[drafts-quick--promote] to promote the text into `drafts-new',
or \\[drafts-quick--dispatch] to open the dispatch palette directly."
  (interactive)
  (if (and current-prefix-arg (null action))
      (drafts-new)
    (let* ((context (drafts-capture-context))
           (prompt (if action
                       (format "Draft (%s): "
                               (or (plist-get (drafts-get-action action) :label)
                                   action))
                     "Draft: "))
           (outcome (catch 'drafts-quick
                      (cons 'submit
                            (read-from-minibuffer prompt nil
                                                  drafts-quick-minibuffer-map))))
           (kind (car outcome))
           (text (or (cdr outcome) "")))
      (pcase kind
        ('promote
         (drafts-new text action))
        ('dispatch
         (if (string-blank-p text)
             (user-error "Draft is empty")
           (drafts-dispatch-draft
            (drafts-make-draft text :context context))))
        ('quit
         (if (and (drafts--save-on-quit-p action)
                  (not (string-blank-p text)))
             (let ((file (drafts--write-new-file text)))
               (message "Draft saved")
               file)
           (signal 'quit nil)))
        ('submit
         (unless (string-blank-p text)
           (if action
               (drafts-run-action action
                                  (drafts-make-draft text :context context))
             (let ((file (drafts--write-new-file text)))
               (message "Draft saved")
               file))))))))

(defun drafts-get-action (id)
  "Return the action plist registered under symbol ID, or nil."
  (cdr (assq id drafts-actions)))

(defun drafts-register-action (id &rest props)
  "Register or replace dispatch action ID with keyword PROPS.
PROPS must include `:label', `:key', and `:fn'.  Optional keywords are
`:group' (default \"Actions\") and `:after' (`keep', `archive', `delete',
or `manual'; default `keep')."
  (let ((label (plist-get props :label))
        (key (plist-get props :key))
        (fn (plist-get props :fn))
        (group (or (plist-get props :group) "Actions"))
        (after (or (plist-get props :after) 'keep)))
    (unless (symbolp id)
      (error "Action ID must be a symbol: %S" id))
    (unless (and (stringp label) (not (string-empty-p label)))
      (error "Action %S requires a non-empty :label string" id))
    (unless (and (stringp key) (not (string-empty-p key)))
      (error "Action %S requires a non-empty :key string" id))
    (unless (functionp fn)
      (error "Action %S requires a function :fn" id))
    (unless (memq after '(keep archive delete manual))
      (error "Action %S has invalid :after value: %S" id after))
    (let* ((spec (list :label label :key key :group group :after after :fn fn))
           (existing (assq id drafts-actions)))
      (if existing
          (setcdr existing spec)
        (setq drafts-actions (append drafts-actions (list (cons id spec)))))
      (cons id spec))))

;;;###autoload
(defmacro drafts-define-action (id &rest props)
  "Define dispatch action ID with keyword PROPS.
See `drafts-register-action' for supported keywords."
  (declare (indent 1))
  `(drafts-register-action ',id ,@props))

(defun drafts-remove-action (id)
  "Remove dispatch action ID from `drafts-actions'."
  (setq drafts-actions (assq-delete-all id drafts-actions)))

(defun drafts-action-copy (draft)
  "Copy the text of DRAFT to the kill ring."
  (kill-new (drafts-text draft))
  (message "Copied draft"))

(defun drafts--kill-draft-buffer (file &optional buffer)
  "Kill draft BUFFER or any live buffer visiting FILE without prompting."
  (let ((target (or (and (buffer-live-p buffer) buffer)
                    (and file (find-buffer-visiting file)))))
    (when (buffer-live-p target)
      (with-current-buffer target
        (drafts--cancel-auto-save-timer)
        (let ((kill-buffer-hook (remq #'drafts--on-kill-buffer kill-buffer-hook)))
          (set-buffer-modified-p nil)
          (kill-buffer target))))))

(defun drafts-archive-file (file &optional buffer)
  "Archive draft FILE, saving and killing BUFFER if live.
Moves FILE into `drafts-archive-directory' and returns its new path."
  (let* ((expanded (expand-file-name file))
         (archive-dir (drafts--ensure-directory (drafts-archive-directory-path)))
         (name (file-name-nondirectory expanded))
         (base (file-name-sans-extension name))
         (ext (or (file-name-extension name t) ""))
         (dest (expand-file-name name archive-dir))
         (counter 2))
    (when (and (buffer-live-p buffer) (buffer-modified-p buffer))
      (drafts--save-buffer-silently buffer))
    (while (file-exists-p dest)
      (setq dest (expand-file-name (format "%s-%d%s" base counter ext) archive-dir)
            counter (1+ counter)))
    (drafts--kill-draft-buffer expanded buffer)
    (when (file-exists-p expanded)
      (rename-file expanded dest))
    dest))

(defun drafts-delete-file (file &optional buffer)
  "Delete draft FILE and kill BUFFER if live."
  (let ((expanded (expand-file-name file)))
    (drafts--kill-draft-buffer expanded buffer)
    (when (file-exists-p expanded)
      (delete-file expanded))))

(defun drafts-finish (draft after)
  "Apply post-action lifecycle AFTER to DRAFT.
AFTER may be `keep', `archive', `delete', or `manual'."
  (let ((file (drafts-file draft))
        (buffer (drafts-buffer draft)))
    (when file
      (pcase after
        ('archive (drafts-archive-file file buffer))
        ('delete (drafts-delete-file file buffer))
        ((or 'keep 'manual 'nil) nil)
        (_ (error "Invalid draft lifecycle action: %S" after))))))

;;;###autoload
(defun drafts-archive ()
  "Archive the current draft buffer."
  (interactive)
  (unless (and buffer-file-name (drafts-file-p buffer-file-name))
    (user-error "Current buffer is not an active draft"))
  (let ((dest (drafts-archive-file buffer-file-name (current-buffer))))
    (message "Archived draft to %s" (abbreviate-file-name dest))
    dest))

;;;###autoload
(defun drafts-delete ()
  "Delete the current draft buffer and its backing file."
  (interactive)
  (unless (and buffer-file-name (drafts-file-p buffer-file-name))
    (user-error "Current buffer is not an active draft"))
  (drafts-delete-file buffer-file-name (current-buffer))
  (message "Deleted draft"))

(defun drafts-run-action (id draft)
  "Run registered action ID against DRAFT and apply its `:after' rule."
  (let ((spec (drafts-get-action id)))
    (unless spec
      (user-error "Unknown draft action: %s" id))
    (let ((result (funcall (plist-get spec :fn) draft))
          (after (plist-get spec :after)))
      (unless (memq after '(keep manual nil))
        (drafts-finish draft after))
      result)))

(defun drafts--format-action-label (spec)
  "Format the transient description string for action SPEC."
  (let ((label (plist-get spec :label))
        (after (plist-get spec :after)))
    (if (memq after '(archive delete))
        (concat label " "
                (propertize (format "[%s]" after) 'face 'drafts-after-tag))
      label)))

(defun drafts--grouped-actions ()
  "Return registered actions grouped by `:group' in registration order."
  (let (groups)
    (dolist (entry drafts-actions)
      (let* ((spec (cdr entry))
             (group (or (plist-get spec :group) "Actions"))
             (bucket (assoc group groups)))
        (if bucket
            (setcdr bucket (append (cdr bucket) (list entry)))
          (setq groups (append groups (list (list group entry)))))))
    groups))

(defun drafts--make-transient-command (id)
  "Return an interactive command that runs action ID from the dispatch menu."
  (lambda ()
    (interactive)
    (let ((draft drafts--dispatch-draft)
          (current-prefix-arg (or current-prefix-arg drafts--dispatch-prefix-arg)))
      (unless draft
        (user-error "No draft selected for dispatch"))
      (drafts-run-action id draft))))

(defun drafts--transient-columns (_)
  "Build transient column specifications from `drafts-actions'."
  (transient-parse-suffixes
   'drafts-dispatch-menu
   (mapcar
    (lambda (group)
      (apply #'vector
             (car group)
             (mapcar
              (lambda (entry)
                (let ((id (car entry))
                      (spec (cdr entry)))
                  (list (plist-get spec :key)
                        (drafts--format-action-label spec)
                        (drafts--make-transient-command id))))
              (cdr group))))
    (drafts--grouped-actions))))

(transient-define-prefix drafts-dispatch-menu ()
  "Transient dispatch palette populated from `drafts-actions'."
  [:class transient-columns
   :setup-children drafts--transient-columns])

(defun drafts-dispatch-draft (draft &optional action)
  "Dispatch DRAFT through ACTION, or open `drafts-dispatch-menu'."
  (unless drafts-actions
    (user-error "No draft actions registered"))
  (if action
      (drafts-run-action action draft)
    (setq drafts--dispatch-draft draft
          drafts--dispatch-prefix-arg current-prefix-arg)
    (drafts-dispatch-menu)))

;;;###autoload
(defun drafts-dispatch (&optional action)
  "Dispatch the current draft through ACTION or the transient palette."
  (interactive)
  (let ((draft (drafts-current-draft)))
    (when (string-blank-p (drafts-text draft))
      (user-error "Draft is empty"))
    (drafts-dispatch-draft draft action)))

(defun drafts--hidden-or-backup-p (name)
  "Return non-nil when file NAME is hidden, a lock file, or a backup."
  (or (string-prefix-p "." name)
      (string-prefix-p "#" name)
      (string-suffix-p "~" name)))

(defun drafts-files ()
  "Return active draft files in `drafts-directory', newest first."
  (let ((dir (drafts-directory-path)))
    (when (file-directory-p dir)
      (let* ((entries (directory-files-and-attributes dir t nil t))
             (files (seq-filter
                     (lambda (entry)
                       (let ((path (car entry))
                             (attrs (cdr entry)))
                         (and (not (file-attribute-type attrs))
                              (not (drafts--hidden-or-backup-p
                                    (file-name-nondirectory path))))))
                     entries)))
        (mapcar #'car
                (sort files
                      (lambda (a b)
                        (time-less-p
                         (file-attribute-modification-time (cdr b))
                         (file-attribute-modification-time (cdr a))))))))))

(defun drafts-file-title (file)
  "Return a display title for draft FILE."
  (let* ((buffer (find-buffer-visiting file))
         (snippet (if (buffer-live-p buffer)
                      (with-current-buffer buffer
                        (buffer-substring-no-properties
                         (point-min) (min (point-max) (+ (point-min) 1024))))
                    (with-temp-buffer
                      (insert-file-contents file nil 0 1024)
                      (buffer-string))))
         (title (drafts-extract-title snippet)))
    (if (string-empty-p title)
        (file-name-base file)
      title)))

(defun drafts--format-age (time)
  "Return a compact human-readable age string for TIME."
  (let ((seconds (max 0 (floor (float-time (time-subtract nil time))))))
    (cond
     ((< seconds 60) "now")
     ((< seconds 3600) (format "%dm" (/ seconds 60)))
     ((< seconds 86400) (format "%dh" (/ seconds 3600)))
     ((< seconds 604800) (format "%dd" (/ seconds 86400)))
     (t (format-time-string "%Y-%m-%d" time)))))

(defun drafts-annotate-file (file)
  "Return a completion annotation string for draft FILE."
  (when-let* ((attrs (file-attributes file)))
    (let ((age (drafts--format-age (file-attribute-modification-time attrs)))
          (name (file-name-nondirectory file)))
      (propertize (format "  %s  %s" age name) 'face 'drafts-annotation))))

(defun drafts-annotate-candidate (candidate)
  "Return a completion annotation string for draft CANDIDATE."
  (when-let* ((file (get-text-property 0 'drafts-file candidate)))
    (drafts-annotate-file file)))

(defun drafts-candidate-pairs ()
  "Return (LABEL . FILE) pairs for active drafts, newest first."
  (let* ((files (drafts-files))
         (counts (make-hash-table :test 'equal))
         (pairs (mapcar (lambda (file)
                          (let ((title (drafts-file-title file)))
                            (puthash title (1+ (gethash title counts 0)) counts)
                            (cons file title)))
                        files)))
    (mapcar (lambda (pair)
              (let* ((file (car pair))
                     (title (cdr pair))
                     (label (if (> (gethash title counts 0) 1)
                                (format "%s (%s)" title (file-name-base file))
                              title)))
                (cons label file)))
            pairs)))

(defun drafts-candidates ()
  "Return draft labels with their paths in the `drafts-file' text property."
  (mapcar (pcase-lambda (`(,label . ,file)) (propertize label 'drafts-file file))
          (drafts-candidate-pairs)))

(defun drafts-candidate-file (candidate)
  "Return the file path associated with completion CANDIDATE."
  (or (get-text-property 0 'drafts-file candidate)
      (let ((match (seq-find (lambda (c) (string= c candidate))
                             (drafts-candidates))))
        (and match (get-text-property 0 'drafts-file match)))))

(defun drafts-find-default ()
  "Select and open a draft using `completing-read'."
  (let ((candidates (drafts-candidates)))
    (unless candidates
      (user-error "No drafts in %s" (abbreviate-file-name (drafts-directory-path))))
    (let* ((table (lambda (string pred action)
                    (if (eq action 'metadata)
                        `(metadata
                          (category . draft)
                          (display-sort-function . identity)
                          (annotation-function . ,#'drafts-annotate-candidate))
                      (complete-with-action action candidates string pred))))
           (choice (completing-read "Draft: " table nil t))
           (file (drafts-candidate-file choice)))
      (when file
        (find-file file)))))

;;;###autoload
(defun drafts-find ()
  "Select and open an active draft."
  (interactive)
  (funcall drafts-find-function))

;;;###autoload
(defun drafts-search ()
  "Search across files in `drafts-directory'."
  (interactive)
  (let ((dir (drafts-directory-path)))
    (unless (file-directory-p dir)
      (user-error "No drafts directory at %s" (abbreviate-file-name dir)))
    (if (fboundp 'consult-ripgrep)
        (consult-ripgrep dir)
      (let ((default-directory dir))
        (call-interactively #'rgrep)))))

(provide 'drafts)

;;; drafts.el ends here
