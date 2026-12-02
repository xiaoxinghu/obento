;;; drafts-test.el --- Tests for drafts.el -*- lexical-binding: t; -*-

;;; Commentary:

;; ERT test suite documenting expected behavior and edge cases of `drafts.el'.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'drafts)
(require 'drafts-consult)
(require 'drafts-embark)

(defmacro drafts-test-with-temp-dir (&rest body)
  "Run BODY with an isolated `drafts-directory' and restored state."
  (declare (indent 0))
  `(let* ((temp-dir (make-temp-file "drafts-test-" t))
          (drafts-directory temp-dir)
          (drafts-archive-directory nil)
          (drafts-file-extension ".md")
          (drafts-major-mode nil)
          (drafts-auto-save-delay 0.05)
          (drafts-quick-save-on-quit 'targeted)
          (drafts-context-functions (list #'drafts-default-context))
          (drafts-actions (copy-tree drafts-actions))
          (created-buffers nil))
     (unwind-protect
         (progn ,@body)
       (dolist (buf (buffer-list))
         (when (and (buffer-live-p buf)
                    (buffer-file-name buf)
                    (drafts--file-in-dir-p (buffer-file-name buf) temp-dir))
           (push buf created-buffers)))
       (dolist (buf created-buffers)
         (when (buffer-live-p buf)
           (with-current-buffer buf
             (drafts--cancel-auto-save-timer)
             (let ((kill-buffer-hook nil))
               (set-buffer-modified-p nil)
               (kill-buffer buf)))))
       (when (file-directory-p temp-dir)
         (delete-directory temp-dir t)))))

(ert-deftest drafts-extension-normalizes-with-or-without-leading-dot ()
  (let ((drafts-file-extension ".org"))
    (should (equal (drafts--normalized-extension) ".org")))
  (let ((drafts-file-extension "txt"))
    (should (equal (drafts--normalized-extension) ".txt")))
  (let ((drafts-file-extension "  "))
    (should (equal (drafts--normalized-extension) ".md"))))

(ert-deftest drafts-title-and-body-strip-heading-markers-and-blank-lines ()
  (let ((draft (drafts-make-draft "\n\n## Ship drafts.el\n\nFirst line.\nSecond line.\n")))
    (should (equal (drafts-title draft) "Ship drafts.el"))
    (should (equal (drafts-body draft) "First line.\nSecond line.")))
  (let ((org-draft (drafts-make-draft "*** Org heading\n\nBody text")))
    (should (equal (drafts-title org-draft) "Org heading"))
    (should (equal (drafts-body org-draft) "Body text")))
  (let ((single-line (drafts-make-draft "Just one line")))
    (should (equal (drafts-title single-line) "Just one line"))
    (should (equal (drafts-body single-line) ""))))

(ert-deftest drafts-new-stays-off-disk-until-content-is-saved-and-avoids-collisions ()
  (drafts-test-with-temp-dir
    (let* ((buf1 (drafts-new))
           (file1 (buffer-file-name buf1))
           (buf2 (drafts-new "Prefilled text")))
      (should (buffer-local-value 'drafts-mode buf1))
      (should (drafts-file-p file1))
      (should-not (file-exists-p file1))
      (should-not (equal file1 (buffer-file-name buf2)))
      (with-current-buffer buf2
        (should (equal (buffer-string) "Prefilled text"))
        (should (= (point) (point-max)))))))

(ert-deftest drafts-new-respects-custom-extension-and-major-mode ()
  (drafts-test-with-temp-dir
    (let* ((drafts-file-extension "org")
           (drafts-major-mode #'text-mode)
           (buf (drafts-new "Note")))
      (should (string-suffix-p ".org" (buffer-file-name buf)))
      (should (eq (buffer-local-value 'major-mode buf) 'text-mode)))))

(ert-deftest drafts-auto-saves-on-kill-and-deletes-empty-drafts ()
  (drafts-test-with-temp-dir
    (let* ((blank-buf (drafts-new))
           (blank-file (buffer-file-name blank-buf)))
      (kill-buffer blank-buf)
      (should-not (file-exists-p blank-file)))
    (let* ((buf (drafts-new))
           (file (buffer-file-name buf)))
      (with-current-buffer buf
        (insert "Remember to ship"))
      (kill-buffer buf)
      (should (file-exists-p file))
      (with-temp-buffer
        (insert-file-contents file)
        (should (equal (buffer-string) "Remember to ship")))
      (let ((reopened (find-file-noselect file)))
        (should (buffer-local-value 'drafts-mode reopened))
        (with-current-buffer reopened
          (erase-buffer)
          (insert "   \n"))
        (kill-buffer reopened)
        (should-not (file-exists-p file))))))

(ert-deftest drafts-saves-modified-draft-when-switching-away ()
  (drafts-test-with-temp-dir
    (let* ((buf (drafts-new))
           (file (buffer-file-name buf))
           (other (generate-new-buffer "*other*")))
      (unwind-protect
          (progn
            (with-current-buffer buf
              (insert "Saved on leave"))
            (with-current-buffer other
              (drafts--save-inactive-drafts))
            (should (file-exists-p file))
            (should-not (buffer-modified-p buf)))
        (kill-buffer other)))))

(ert-deftest drafts-new-captures-origin-context-from-invoking-buffer ()
  (drafts-test-with-temp-dir
    (let* ((origin-dir (make-temp-file "drafts-origin-" t))
           (origin-buf (generate-new-buffer "origin.el"))
           (drafts-context-functions
            (list #'drafts-default-context
                  (lambda () (list :custom-tag 'from-hook)))))
      (unwind-protect
          (let ((draft-buf (with-current-buffer origin-buf
                             (setq-local default-directory
                                         (file-name-as-directory origin-dir))
                             (drafts-new "Idea"))))
            (with-current-buffer draft-buf
              (let ((ctx (drafts-context (drafts-current-draft))))
                (should (equal (plist-get ctx :directory)
                               (file-name-as-directory origin-dir)))
                (should (equal (plist-get ctx :buffer) "origin.el"))
                (should (eq (plist-get ctx :custom-tag) 'from-hook)))))
        (kill-buffer origin-buf)
        (delete-directory origin-dir t)))))

(ert-deftest drafts-define-action-replaces-existing-entry-idempotently ()
  (drafts-test-with-temp-dir
    (drafts-define-action sample
      :label "First"
      :key "s"
      :group "Custom"
      :after 'keep
      :fn #'ignore)
    (drafts-define-action sample
      :label "Updated"
      :key "S"
      :group "Custom"
      :after 'archive
      :fn #'ignore)
    (should (= (length (seq-filter (lambda (e) (eq (car e) 'sample))
                                   drafts-actions))
               1))
    (should (equal (plist-get (drafts-get-action 'sample) :label) "Updated"))
    (should (equal (plist-get (drafts-get-action 'sample) :key) "S"))
    (should (eq (plist-get (drafts-get-action 'sample) :after) 'archive))))

(ert-deftest drafts-copy-action-copies-text-and-keeps-file ()
  (drafts-test-with-temp-dir
    (let* ((kill-ring nil)
           (buf (drafts-new "Copy me please"))
           (file (buffer-file-name buf)))
      (with-current-buffer buf
        (drafts--save-buffer-silently buf)
        (drafts-dispatch 'copy))
      (should (equal (car kill-ring) "Copy me please"))
      (should (file-exists-p file))
      (should (buffer-live-p buf)))))

(ert-deftest drafts-lifecycle-keys-archive-and-delete ()
  (should (eq (lookup-key drafts-mode-map (kbd "C-c C-k")) #'drafts-delete))
  (should (eq (lookup-key drafts-mode-map (kbd "C-c C-a")) #'drafts-archive)))

(ert-deftest drafts-archive-preserves-content-in-hidden-folder-outside-active-list ()
  (drafts-test-with-temp-dir
    (let* ((buf (drafts-new "Keep this text"))
           (file (buffer-file-name buf))
           (expected (expand-file-name
                      (concat ".archived/" (file-name-nondirectory file))
                      drafts-directory)))
      (with-current-buffer buf
        (should (equal (drafts-archive) expected)))
      (should-not (buffer-live-p buf))
      (should-not (file-exists-p file))
      (should (equal (drafts-text (drafts-from-file expected)) "Keep this text"))
      (should-not (drafts-file-p expected))
      (should-not (drafts-files))
      (should-not (drafts-candidates)))))

(ert-deftest drafts-archive-honors-custom-directory ()
  (drafts-test-with-temp-dir
    (let* ((drafts-archive-directory (expand-file-name "saved" drafts-directory))
           (file (drafts--write-new-file "Custom archive"))
           (dest (drafts-archive-file file)))
      (should (equal (file-name-directory dest)
                     (file-name-as-directory drafts-archive-directory)))
      (should (file-exists-p dest))
      (should-not (drafts-file-p dest))
      (should-not (drafts-files)))))

(ert-deftest drafts-action-lifecycle-archives-deletes-and-preserves-on-error ()
  (drafts-test-with-temp-dir
    (let (received)
      (drafts-define-action send-archive
        :label "Send and archive"
        :key "a"
        :after 'archive
        :fn (lambda (d) (setq received (drafts-text d))))
      (drafts-define-action send-delete
        :label "Send and delete"
        :key "d"
        :after 'delete
        :fn #'ignore)
      (drafts-define-action send-fail
        :label "Failing send"
        :key "f"
        :after 'delete
        :fn (lambda (_) (user-error "Aborted")))
      (drafts-define-action send-manual
        :label "Manual lifecycle"
        :key "m"
        :after 'manual
        :fn (lambda (d) (setq received d)))

      (let* ((buf1 (drafts-new "Archive target"))
             (file1 (buffer-file-name buf1)))
        (with-current-buffer buf1
          (drafts--save-buffer-silently buf1)
          (drafts-dispatch 'send-archive))
        (should (equal received "Archive target"))
        (should-not (file-exists-p file1))
        (should-not (buffer-live-p buf1))
        (should (file-exists-p
                 (expand-file-name (file-name-nondirectory file1)
                                   (drafts-archive-directory-path)))))

      (let* ((buf2 (drafts-new "Delete target"))
             (file2 (buffer-file-name buf2)))
        (with-current-buffer buf2
          (drafts--save-buffer-silently buf2)
          (drafts-dispatch 'send-delete))
        (should-not (file-exists-p file2))
        (should-not (buffer-live-p buf2)))

      (let* ((buf3 (drafts-new "Keep on failure"))
             (file3 (buffer-file-name buf3)))
        (with-current-buffer buf3
          (drafts--save-buffer-silently buf3)
          (should-error (drafts-dispatch 'send-fail) :type 'user-error))
        (should (file-exists-p file3))
        (should (buffer-live-p buf3)))

      (let* ((buf4 (drafts-new "Finish manually"))
             (file4 (buffer-file-name buf4)))
        (with-current-buffer buf4
          (drafts--save-buffer-silently buf4)
          (drafts-dispatch 'send-manual))
        (should (file-exists-p file4))
        (drafts-finish received 'archive)
        (should-not (file-exists-p file4))
        (should-not (buffer-live-p buf4))))))

(ert-deftest drafts-dispatch-transient-groups-actions-and-forwards-prefix-arg ()
  (drafts-test-with-temp-dir
    (let (captured-arg captured-text)
      (drafts-define-action rex
        :label "Send to Rex"
        :key "r"
        :group "Agents"
        :after 'archive
        :fn (lambda (d)
              (setq captured-arg current-prefix-arg
                    captured-text (drafts-text d))))
      (let ((columns (drafts--transient-columns nil)))
        (should (= (length columns) 2)))
      (let* ((buf (drafts-new "Prompt body"))
             (draft (with-current-buffer buf
                      (drafts--save-buffer-silently buf)
                      (drafts-current-draft)))
             (drafts--dispatch-draft draft)
             (drafts--dispatch-prefix-arg '(4))
             (cmd (drafts--make-transient-command 'rex)))
        (funcall cmd)
        (should (equal captured-arg '(4)))
        (should (equal captured-text "Prompt body"))))))

(ert-deftest drafts-dispatch-on-active-region-keeps-backing-file ()
  (drafts-test-with-temp-dir
    (let (captured)
      (drafts-define-action consume
        :label "Consume"
        :key "x"
        :after 'delete
        :fn (lambda (d) (setq captured (drafts-text d))))
      (let* ((buf (drafts-new "Hello world"))
             (file (buffer-file-name buf)))
        (with-current-buffer buf
          (drafts--save-buffer-silently buf)
          (transient-mark-mode 1)
          (set-mark (point-min))
          (goto-char (+ (point-min) 5))
          (drafts-dispatch 'consume))
        (should (equal captured "Hello"))
        (should (file-exists-p file))))))

(ert-deftest drafts-quick-saves-promotes-dispatches-and-handles-quit ()
  (drafts-test-with-temp-dir
    (cl-letf (((symbol-function 'read-from-minibuffer)
               (lambda (&rest _) "Quick note")))
      (let ((file (drafts-quick)))
        (should (file-exists-p file))
        (with-temp-buffer
          (insert-file-contents file)
          (should (equal (buffer-string) "Quick note")))))

    (let (dispatched-text)
      (drafts-define-action fire
        :label "Fire"
        :key "f"
        :fn (lambda (d) (setq dispatched-text (drafts-text d))))
      (cl-letf (((symbol-function 'read-from-minibuffer)
                 (lambda (&rest _) "Direct shot")))
        (drafts-quick 'fire)
        (should (equal dispatched-text "Direct shot"))))

    (cl-letf (((symbol-function 'read-from-minibuffer)
               (lambda (&rest _)
                 (throw 'drafts-quick (cons 'promote "Grow into buffer")))))
      (let ((buf (drafts-quick)))
        (should (buffer-live-p buf))
        (should (equal (with-current-buffer buf (buffer-string))
                       "Grow into buffer"))))

    (let (palette-draft)
      (cl-letf (((symbol-function 'read-from-minibuffer)
                 (lambda (&rest _)
                   (throw 'drafts-quick (cons 'dispatch "Pick destination"))))
                ((symbol-function 'drafts-dispatch-draft)
                 (lambda (d &optional _) (setq palette-draft d))))
        (drafts-quick)
        (should (equal (drafts-text palette-draft) "Pick destination"))))

    (cl-letf (((symbol-function 'read-from-minibuffer)
               (lambda (&rest _)
                 (throw 'drafts-quick (cons 'quit "Discarded on plain quit")))))
      (let ((before (length (drafts-files))))
        (should (eq (condition-case nil
                        (progn (drafts-quick) nil)
                      (quit 'quitted))
                    'quitted))
        (should (= (length (drafts-files)) before))))

    (cl-letf (((symbol-function 'read-from-minibuffer)
               (lambda (&rest _)
                 (throw 'drafts-quick (cons 'quit "Saved on targeted quit")))))
      (let ((file (drafts-quick 'copy)))
        (should (file-exists-p file))
        (with-temp-buffer
          (insert-file-contents file)
          (should (equal (buffer-string) "Saved on targeted quit")))))

    (let ((current-prefix-arg '(4)))
      (cl-letf (((symbol-function 'read-from-minibuffer)
                 (lambda (&rest _)
                   (ert-fail "Prefix arg should open drafts-new without minibuffer"))))
        (let ((buf (drafts-quick)))
          (should (buffer-live-p buf))
          (should (buffer-local-value 'drafts-mode buf)))))))

(ert-deftest drafts-files-and-candidates-sort-newest-first-and-disambiguate ()
  (drafts-test-with-temp-dir
    (let ((old (expand-file-name "20260101-100000.md" drafts-directory))
          (mid (expand-file-name "20260102-100000.org" drafts-directory))
          (new (expand-file-name "20260103-100000.txt" drafts-directory))
          (hidden (expand-file-name ".hidden.md" drafts-directory))
          (backup (expand-file-name "20260101-100000.md~" drafts-directory))
          (archive-dir (drafts-archive-directory-path)))
      (make-directory archive-dir t)
      (with-temp-file old (insert "Same title\nolder"))
      (with-temp-file mid (insert "# Same title\nmiddle"))
      (with-temp-file new (insert "Newest draft"))
      (with-temp-file hidden (insert "Ignore hidden"))
      (with-temp-file backup (insert "Ignore backup"))
      (with-temp-file (expand-file-name "archived.md" archive-dir)
        (insert "Ignore archive"))
      (set-file-times old (encode-time 0 0 10 1 1 2026))
      (set-file-times mid (encode-time 0 0 10 2 1 2026))
      (set-file-times new (encode-time 0 0 10 3 1 2026))
      (should (equal (drafts-files) (list new mid old)))
      (should (equal (funcall (plist-get drafts-consult-source :items))
                     `(("Newest draft" . ,new)
                       ("Same title (20260102-100000)" . ,mid)
                       ("Same title (20260101-100000)" . ,old))))
      (let ((cands (drafts-candidates)))
        (should (equal (mapcar #'substring-no-properties cands)
                       '("Newest draft"
                         "Same title (20260102-100000)"
                         "Same title (20260101-100000)")))
        (should (equal (drafts-candidate-file (nth 0 cands)) new))
        (should (equal (drafts-candidate-file (nth 1 cands)) mid))
        (should (equal (drafts-candidate-file (nth 2 cands)) old))
        (should (equal (drafts-embark--transform 'draft (nth 0 cands))
                       (cons 'draft new)))))))

(ert-deftest drafts-consult-embark-dispatch-gets-file-not-label ()
  (skip-unless (and (require 'consult nil t) (require 'embark nil t)))
  (drafts-test-with-temp-dir
    (let ((file (expand-file-name "20261202.md" drafts-directory))
          (source drafts-consult-source)
          drafts--dispatch-draft drafts--dispatch-prefix-arg)
      (with-temp-file file (insert "Sidebar keys\nMore bindings"))
      (let* ((items (funcall (plist-get source :items)))
             (row (car (consult--multi-format 0 source items)))
             (target (embark--refine-multi-category 'multi-category row)))
        (should (equal target (cons 'draft file)))
        (should (string-suffix-p "20261202.md"
                                 (funcall (plist-get source :annotate) (cdr target))))
        (cl-letf (((symbol-function 'drafts-dispatch-menu) #'ignore))
          (funcall (keymap-lookup drafts-embark-map "x") (cdr target)))
        (should (equal (drafts-file drafts--dispatch-draft) file))
        (should (equal (drafts-body drafts--dispatch-draft) "More bindings"))))))

(provide 'drafts-test)

;;; drafts-test.el ends here
