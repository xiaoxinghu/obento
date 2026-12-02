;;; -*- lexical-binding: t; -*-

;; Portal's views: WebKit and AppKit on macOS, Ghostty terminals on Linux (pgtk)
(use-package portal
  :local "~/workspace/.repos/github.com/xiaoxinghu/portal"
  :vc (:url "https://github.com/xiaoxinghu/portal" :rev :newest)
  ;; Load after the frame: portal-web loads url and browse-url.
  :defer 1
	:custom
	(portal-terminal-theme '("Catppuccin Latte" . "Catppuccin Mocha"))
	(portal-input-double-escape 0.3)
	(portal-terminal-emacs-keys '("M-x" "M-SPC"))
	:config
	;; A view's buffer is in normal state while Emacs has the keyboard, so SPC
	;; leads there; i enters the app, as insert state.
	(with-eval-after-load 'portal-input
	  (evil-define-key 'normal portal-input-mode-map "i" #'portal-input-focus))
	;; Each kind of view gets its own icon, lit while the view has the keyboard.
	(with-eval-after-load 'nerd-icons
	  (dolist (icon '((portal-terminal-mode nerd-icons-devicon "nf-dev-terminal")
	                  (portal-web-mode nerd-icons-mdicon "nf-md-web")
	                  (portal-excalidraw-mode nerd-icons-mdicon "nf-md-draw")))
	    (add-to-list 'nerd-icons-mode-icon-alist
	                 (append icon '(:face portal-mode-line-focus)))))
  (with-eval-after-load 'portal-terminal-consult
    (consult-customize
     portal-terminal-consult-source
     portal-terminal-consult-project-source
     :preview-key 'any))
  ;; Portal binds the sidebar's keys in normal state itself.  Treemacs marks
  ;; its side window slot 0 on the left, the sidebar's default, so the sidebar
  ;; would replace it there: slot 1 puts it under Treemacs.
  (add-to-list 'display-buffer-alist
               '("\\`\\*Portal terminals\\*\\'" display-buffer-in-side-window
                 (side . left) (slot . 1)))
  ;; Group the terminal sidebar by agent state: Waiting, Idle, Working
  ;; (folded by default), and Local (for non-Rex terminals, which have no
  ;; status protocol), noting each Rex block's session on its row.
  (with-eval-after-load 'portal-terminal-sidebar
    (defun my/portal-sidebar--waiting-key (buffer)
      "Return (RANK . TIME) for ordering waiting terminal BUFFER.
Blocked comes first, then unseen error and done, then seen error and
done; ties break by oldest report first."
      (let* ((status (plist-get (portal-terminal-metadata buffer) :status))
             (state (plist-get status :state))
             (seen (plist-get status :seen))
             (rank (pcase state
                     ('blocked 0)
                     ('error (if seen 3 1))
                     ('done (if seen 4 2))
                     (_ 5))))
        (cons rank (or (plist-get status :time) 0))))

    (defun my/portal-sidebar--heading (label buffers &rest extra)
      "Return a sidebar heading plist for LABEL with BUFFERS and EXTRA properties."
      (append (list :label (propertize label 'face
                                       (if buffers
                                           'portal-terminal-sidebar-session
                                         'portal-terminal-sidebar-empty-session)))
              extra))

    (defun my/portal-sidebar-entries ()
      "Return terminals grouped by state: Waiting, Idle, Working (folded), and Local."
      (when-let* ((buffers (portal-terminal-sidebar-buffers
                            (portal-terminal-sidebar-default-entries))))
        (let (waiting idle working local)
          (dolist (buffer buffers)
            (let ((status (plist-get (portal-terminal-metadata buffer) :status)))
              (cond
               ((not (portal-rex-session-label buffer)) (push buffer local))
               ((plist-get status :waiting) (push buffer waiting))
               ((eq (plist-get status :state) 'working) (push buffer working))
               (t (push buffer idle)))))
          (setq waiting (sort (nreverse waiting)
                              :key #'my/portal-sidebar--waiting-key
                              :lessp (lambda (a b)
                                       (or (< (car a) (car b))
                                           (and (= (car a) (car b)) (< (cdr a) (cdr b))))))
                idle (nreverse idle)
                working (nreverse working)
                local (nreverse local))
          (append
           (list `(waiting ,(my/portal-sidebar--heading "Waiting" waiting) ,@waiting)
                 `(idle    ,(my/portal-sidebar--heading "Idle" idle)       ,@idle)
                 `(working ,(my/portal-sidebar--heading "Working" working :folded t) ,@working))
           (when local
             (list `(local ,(my/portal-sidebar--heading "Local" local) ,@local)))))))

    (defun my/portal-sidebar-row (buffer)
      "Portal's default row for BUFFER, noting its Rex session at the right."
      (let* ((row (portal-terminal-sidebar-default-row buffer))
             (session (portal-rex-session-label buffer)))
        (if session
            (plist-put row :note (propertize session 'face 'portal-terminal-sidebar-program))
          row)))

    (defun my/portal-sidebar-new ()
      "Start a terminal from the sidebar, preferring Rex unless on `local'."
      (interactive nil portal-terminal-sidebar-mode)
      (let ((entry (portal-terminal-sidebar-entry-at-point)))
        (if (or (eq entry 'local)
                (and (bufferp entry) (not (portal-rex-session-label entry)))
                (not (portal-rex-connections))
                (and (bufferp entry) (portal-rex-session-label entry)))
            (portal-terminal-sidebar-new)
          (when-let* ((window (get-mru-window nil nil t)))
            (select-window window))
          (call-interactively #'portal-rex-new-terminal))))

    (keymap-set portal-terminal-sidebar-mode-map "c" #'my/portal-sidebar-new)
    (with-eval-after-load 'evil
      (evil-define-key 'normal portal-terminal-sidebar-mode-map "c" #'my/portal-sidebar-new))

    (setq portal-terminal-sidebar-entries-function #'my/portal-sidebar-entries
          portal-terminal-sidebar-row-function #'my/portal-sidebar-row)
    (portal-terminal-sidebar-refresh))
  ;; A terminal, in a picker or as the sidebar's row, gets Portal's Embark actions.
  (with-eval-after-load 'embark
    (portal-terminal-embark-mode 1))
  ;; v reviews a terminal's branch, as d v does in magit.
  (defun my/portal-terminal-embark-review (name)
    "Review the branch checked out where the terminal named NAME is."
    (let ((default-directory (file-name-as-directory
                              (portal-terminal-embark--directory name))))
      (diff-review)))
  (with-eval-after-load 'portal-terminal-embark
    (keymap-set portal-terminal-embark-map "v" #'my/portal-terminal-embark-review))
  (defhydra hydra-portal (:color blue :hint nil)
    "Portal"
    ("RET" my/terminal "go to terminal")
    ("T" portal-terminal-toggle "toggle quick terminal")
    ("p" portal-terminal-choose-project "project terminal")
    ("t" portal-terminal-choose "all terminals")
    ("n" portal-rex-new-terminal "new Rex terminal")
    ("N" portal-terminal-new "new local terminal")
    ("r" portal-terminal-rename "rename terminal")
    ("z" portal-terminal-zoom "zoom terminal")
    ("s" portal-terminal-sidebar "toggle sidebar")
    ("S" portal-terminal-sidebar-select "select sidebar")
    ("d" diff-review "review diff")
    ("i" flow-implement "implement task in herdr")
    ("m" portal-render-markdown "markdown preview")
    ("h" portal-render-html "html preview")
    ("e" portal-excalidraw "excalidraw")
    ("u" portal-open-url "open URL")
    ("q" nil "quit"))

  (defun my/terminal ()
    "Start the first terminal, jump to the only one, or choose among several.
From inside the only terminal, choose too, so a new one is a key away."
    (interactive)
    (let ((buffers (portal-terminal-buffers)))
      (cond ((null buffers)
             (if (and (fboundp 'portal-rex-connections) (portal-rex-connections))
                 (call-interactively #'portal-rex-new-terminal)
               (portal-terminal-new)))
            ((and (null (cdr buffers)) (not (eq (car buffers) (current-buffer))))
             (portal-terminal-select (car buffers)))
            (t (portal-terminal-choose)))))

  ;; Return focus to Emacs before using the leader.
  (evil-define-key 'normal 'global
    (kbd "<leader> RET") #'my/terminal
    (kbd "<leader> \\") #'portal-terminal-sidebar
    (kbd "<leader> |") #'portal-terminal-sidebar-select
    (kbd "<leader> P") #'hydra-portal/body))

(provide 'use-portal)
