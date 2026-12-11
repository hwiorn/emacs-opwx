;;; opwx-ui.el --- Completing-read and tabulated-list UI for emacs-opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee

;; Author: Tim Lee <hwiorn@gmail.com>
;; Keywords: files, processes, tools

;;; Commentary:

;; Provides both a fast `completing-read' candidate picker (default) and a
;; full-featured `*opwx-apps*' `tabulated-list-mode' buffer with rich context
;; actions: open, set/unset opwx default, set OS default, add/edit/delete
;; custom apps, jump to app path or target directory, copy command/path,
;; filter, and non-blocking async cache refresh.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tabulated-list)
(require 'opwx-core)
(require 'opwx-icon)
(require 'opwx-tramp)
(require 'opwx-backend)

(declare-function dired-jump "dired-x")
(declare-function dired-goto-file "dired")
(declare-function opwx-linux-docker-profile-to-app "opwx-linux")
(declare-function evil-set-initial-state "evil")
(declare-function evil-define-key* "evil")

(defvar evil-local-mode)
(defvar evil-state)
(defvar evil-normal-state-entry-hook)
(defvar evil-motion-state-entry-hook)
(defvar evil-emacs-state-entry-hook)

(defcustom opwx-ui-style 'completing-read
  "Default UI style for `opwx-open-with'.
Either `completing-read' (minibuffer, Vertico/Ivy/Helm compatible) or
`tabulated-list' (opens `*opwx-apps*' interactive buffer)."
  :type '(choice (const :tag "Completing-read (minibuffer)" completing-read)
                 (const :tag "Tabulated list buffer (*opwx-apps*)" tabulated-list))
  :group 'opwx)

(defcustom opwx-apps-evil-initial-state 'normal
  "Initial Evil state used in `*opwx-apps*' when `evil' is active.
Set to `emacs' to always use standard Emacs keybindings even with Evil."
  :type '(choice (const :tag "Normal state (Vim keys)" normal)
                 (const :tag "Motion state (Vim motion keys)" motion)
                 (const :tag "Emacs state (Emacs keys)" emacs))
  :group 'opwx)

(defconst opwx-apps-buffer-name "*opwx-apps*"
  "Name of the tabulated-list application selector buffer.")

(defvar-local opwx-apps--targets nil
  "Target file list associated with the current `*opwx-apps*' buffer.")

(defvar-local opwx-apps--filter nil
  "Active regexp/substring filter in `*opwx-apps*', or nil.")

(defvar-local opwx-apps--redraw-timer nil
  "Debounce timer used to repaint `*opwx-apps*' when async icons arrive.")

;;; Helpers

(defun opwx-ui--tier-mark (tier)
  "Return single-char marker string for candidate TIER."
  (pcase tier
    (:default "D")
    (:recommended "*")
    (:builtin "-")
    (_ " ")))

(defun opwx-ui--tier-group (tier)
  "Return human-readable group title for candidate TIER."
  (pcase tier
    (:default "Default")
    (:recommended "Recommended")
    (:builtin "Actions")
    (_ "All Applications")))

(defun opwx-ui--source-label (source)
  "Return human-friendly category label for `opwx-app' SOURCE keyword."
  (pcase source
    ((or :macos :linux-desktop :windows) "Apps")
    (:linux-flatpak "Flatpak")
    (:linux-appimage "AppImage")
    (:linux-docker "Docker")
    (:emacs "Emacs")
    (:custom "Custom")
    (:builtin "Action")
    (_ (format "%s" source))))

(defun opwx-ui--app-display-command (app)
  "Return compact display string for APP's path or command."
  (or (opwx-app-path app)
      (mapconcat (lambda (x) (if (stringp x) x (format "%S" x)))
                 (opwx-app-command app) " ")))

(defun opwx-ui--read-type-key (file)
  "Interactively choose which type key of FILE to bind as default."
  (let* ((keys (opwx-backend-file-types file))
         (choices (mapcar (lambda (k)
                            (cons (format "%s: %s" (substring (symbol-name (car k)) 1) (cadr k)) k))
                          keys)))
    (cond
     ((null choices)
      (let ((ext (read-string "File extension (without dot, e.g. pdf): ")))
        (list :ext (downcase (string-remove-prefix "." (string-trim ext))))))
     ((= (length choices) 1)
      (cdar choices))
     (t
      (let ((picked (completing-read "Bind default for type: " choices nil t nil nil (caar choices))))
        (cdr (assoc picked choices)))))))

;;; Completing-read UI

(defun opwx-ui-completing-read (files &optional prompt)
  "Select an `opwx-app' for FILES using `completing-read' with group annotations."
  (let* ((targets (opwx-resolve-targets files))
         (first (car targets))
         (ranked (opwx-backend-rank-candidates targets))
         (table (make-hash-table :test #'equal))
         (candidates nil))
    (dolist (item ranked)
      (let* ((app (plist-get item :app))
             (base (opwx-app-name app))
             (label (cond
                     ((not (gethash base table)) base)
                     ((not (gethash (format "%s [%s]" base (opwx-ui--source-label (opwx-app-source app))) table))
                      (format "%s [%s]" base (opwx-ui--source-label (opwx-app-source app))))
                     (t (format "%s [%s]" base (opwx-app-id app))))))
        (puthash label item table)
        (push label candidates)))
    (setq candidates (nreverse candidates))
    (let* ((completion-table
            (lambda (str pred action)
              (if (eq action 'metadata)
                  `(metadata
                    (category . opwx-app)
                    (group-function
                     . ,(lambda (cand transform)
                          (if transform
                              cand
                            (opwx-ui--tier-group (plist-get (gethash cand table) :tier)))))
                    (affixation-function
                     . ,(lambda (cands)
                          (mapcar
                           (lambda (cand)
                             (if-let* ((it (gethash cand table))
                                       (a (plist-get it :app)))
                                 (list cand
                                       (opwx-icon-prefix a)
                                       (format "  [%s] %s"
                                               (opwx-ui--source-label (opwx-app-source a))
                                               (opwx-ui--app-display-command a)))
                               (list cand "" "")))
                           cands)))
                    (annotation-function
                     . ,(lambda (cand)
                          (when-let* ((it (gethash cand table))
                                      (a (plist-get it :app)))
                            (format "  [%s] %s"
                                    (opwx-ui--source-label (opwx-app-source a))
                                    (opwx-ui--app-display-command a))))))
                (complete-with-action action candidates str pred))))
           (picked (completing-read
                    (or prompt (format "Open %s with: " (file-name-nondirectory first)))
                    completion-table nil t)))
      (plist-get (gethash picked table) :app))))

;;; Tabulated-list UI (*opwx-apps*)

(defvar opwx-apps-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map (kbd "RET") #'opwx-apps-open-at-point)
    (define-key map (kbd "o") #'opwx-apps-open-at-point)
    (define-key map (kbd "d") #'opwx-apps-set-default-at-point)
    (define-key map (kbd "D") #'opwx-apps-set-os-default-at-point)
    (define-key map (kbd "u") #'opwx-apps-unset-default)
    (define-key map (kbd "a") #'opwx-apps-add-custom)
    (define-key map (kbd "A") #'opwx-apps-add-docker)
    (define-key map (kbd "E") #'opwx-apps-add-emacs)
    (define-key map (kbd "e") #'opwx-apps-edit-at-point)
    (define-key map (kbd "k") #'opwx-apps-delete-at-point)
    (define-key map (kbd "x") #'opwx-apps-delete-at-point)
    (define-key map (kbd "j") #'opwx-apps-jump-to-app)
    (define-key map (kbd "f") #'opwx-apps-jump-to-app)
    (define-key map (kbd "J") #'opwx-apps-jump-to-target)
    (define-key map (kbd "w") #'opwx-apps-copy-at-point)
    (define-key map (kbd "t") #'opwx-apps-open-terminal)
    (define-key map (kbd "F") #'opwx-apps-open-directory)
    (define-key map (kbd "T") #'opwx-apps-trash-targets)
    (define-key map (kbd "U") #'opwx-trash-undo)
    (define-key map (kbd "/") #'opwx-apps-filter)
    (define-key map (kbd "c") #'opwx-apps-clear-filter)
    (define-key map (kbd "S") #'opwx-tramp-sync-back)
    (define-key map (kbd "g") #'opwx-apps-refresh)
    (define-key map (kbd "q") #'quit-window)
    map)
  "Keymap for `opwx-apps-mode'.")

(defun opwx-ui--evil-active-p ()
  "Return non-nil when Evil is active in the current buffer outside Emacs state."
  (and (bound-and-true-p evil-local-mode)
       (not (eq (bound-and-true-p evil-state) 'emacs))))

(defun opwx-apps--header-line ()
  "Build the header line for `*opwx-apps*' matching Evil vs Emacs keybindings."
  (let* ((first (car opwx-apps--targets))
         (target-label
          (cond
           ((null first) "")
           ((> (length opwx-apps--targets) 1)
            (format "%d files (%s...)"
                    (length opwx-apps--targets)
                    (file-name-nondirectory first)))
           (t (file-name-nondirectory first))))
         (filter-label
          (if (and opwx-apps--filter (not (string-empty-p opwx-apps--filter)))
              (format " (filter: %s)" opwx-apps--filter)
            ""))
         (hints
          (if (opwx-ui--evil-active-p)
              "[RET:open d:def D:OS-def a:add e:edit x:del gf:jump y:copy f:filter S:sync gr:refresh]"
            "[RET:open d:def D:OS-def a:add e:edit k:del j:jump w:copy /:filter S:sync g:refresh]")))
    (format " opwx%s: %s%s%s  %s"
            (if (and opwx-apps--targets (opwx-tramp-remote-p opwx-apps--targets))
                " [TRAMP]"
              "")
            target-label filter-label
            (if opwx--refresh-in-progress " (refreshing...)" "")
            hints)))

(defun opwx-apps--update-header-line ()
  "Refresh `header-line-format' in `*opwx-apps*' (e.g. after Evil state switch)."
  (when (derived-mode-p 'opwx-apps-mode)
    (setq header-line-format (opwx-apps--header-line))
    (force-mode-line-update)))

(defun opwx-apps-setup-evil ()
  "Configure Evil-idiomatic keybindings for `opwx-apps-mode'.
Preserves `j', `k', `gg', `G', and `/' for Vim navigation/search."
  (when (fboundp 'evil-set-initial-state)
    (evil-set-initial-state 'opwx-apps-mode opwx-apps-evil-initial-state))
  (when (fboundp 'evil-define-key*)
    (evil-define-key*
     '(normal motion) opwx-apps-mode-map
     (kbd "RET") #'opwx-apps-open-at-point
     "o" #'opwx-apps-open-at-point
     "d" #'opwx-apps-set-default-at-point
     "D" #'opwx-apps-set-os-default-at-point
     "u" #'opwx-apps-unset-default
     "a" #'opwx-apps-add-custom
     "A" #'opwx-apps-add-docker
     "E" #'opwx-apps-add-emacs
     "e" #'opwx-apps-edit-at-point
     "x" #'opwx-apps-delete-at-point
     "X" #'opwx-apps-delete-at-point
     "gf" #'opwx-apps-jump-to-app
     "go" #'opwx-apps-jump-to-app
     "gd" #'opwx-apps-jump-to-target
     "gJ" #'opwx-apps-jump-to-target
     "y" #'opwx-apps-copy-at-point
     "Y" #'opwx-apps-copy-at-point
     "t" #'opwx-apps-open-terminal
     "F" #'opwx-apps-open-directory
     "T" #'opwx-apps-trash-targets
     "U" #'opwx-trash-undo
     "f" #'opwx-apps-filter
     "c" #'opwx-apps-clear-filter
     "S" #'opwx-tramp-sync-back
     "gr" #'opwx-apps-refresh
     "q" #'quit-window
     "ZQ" #'quit-window)))

(with-eval-after-load 'evil
  (opwx-apps-setup-evil))

(define-derived-mode opwx-apps-mode tabulated-list-mode "OPWX-Apps"
  "Major mode for selecting and managing external applications in `emacs-opwx'.

\\{opwx-apps-mode-map}"
  (setq tabulated-list-format
        [("M" 2 nil)
         ("Apps" 36 t)
         ("Command / Path" 0 nil)])
  (setq tabulated-list-padding 1)
  (tabulated-list-init-header)
  (add-hook 'evil-normal-state-entry-hook #'opwx-apps--update-header-line nil t)
  (add-hook 'evil-motion-state-entry-hook #'opwx-apps--update-header-line nil t)
  (add-hook 'evil-emacs-state-entry-hook #'opwx-apps--update-header-line nil t))

(defun opwx-apps--app-at-point ()
  "Return the `opwx-app' struct at point in `*opwx-apps*', or signal error."
  (let ((app (tabulated-list-get-id)))
    (unless (opwx-app-p app)
      (user-error "opwx: No application at point"))
    app))

(defun opwx-apps--schedule-redraw (buf)
  "Schedule a debounced repaint of `*opwx-apps*' BUF after icon extraction."
  (when (buffer-live-p buf)
    (with-current-buffer buf
      (unless (timerp opwx-apps--redraw-timer)
        (setq opwx-apps--redraw-timer
              (run-with-idle-timer
               0.15 nil
               (lambda (b)
                 (when (buffer-live-p b)
                   (with-current-buffer b
                     (setq opwx-apps--redraw-timer nil)
                     (opwx-apps--populate))))
               buf))))))

(defun opwx-apps--populate ()
  "Rebuild `tabulated-list-entries' for the current `*opwx-apps*' buffer."
  (when opwx-apps--targets
    (let* ((buf (current-buffer))
           (ranked (opwx-backend-rank-candidates opwx-apps--targets))
           (filter opwx-apps--filter)
           (on-icon (lambda (png) (when png (opwx-apps--schedule-redraw buf))))
           (entries nil))
      (dolist (item ranked)
        (let* ((tier (plist-get item :tier))
               (app (plist-get item :app))
               (mark (opwx-ui--tier-mark tier))
               (src (opwx-ui--source-label (opwx-app-source app)))
               (name (opwx-app-name app))
               (cmd (opwx-ui--app-display-command app)))
          (when (or (null filter)
                    (string-empty-p filter)
                    (string-match-p filter name)
                    (string-match-p filter src)
                    (string-match-p filter cmd))
            (let* ((badge (unless (memq (opwx-app-source app)
                                        '(:macos :linux-desktop :windows :builtin))
                            (format " [%s]" src)))
                   (display-name (concat (opwx-icon-prefix app on-icon) name (or badge ""))))
              (push (list app (vector mark display-name cmd)) entries)))))
      (setq tabulated-list-entries (nreverse entries))
      (setq header-line-format (opwx-apps--header-line))
      (tabulated-list-print t))))

(defun opwx-apps-show (files)
  "Display `*opwx-apps*' buffer for FILES and return the buffer."
  (let ((targets (opwx-resolve-targets files))
        (buf (get-buffer-create opwx-apps-buffer-name)))
    (opwx-backend-ensure-ready
     (lambda (_apps)
       (when (buffer-live-p buf)
         (with-current-buffer buf
           (opwx-apps--populate)))))
    (with-current-buffer buf
      (opwx-apps-mode)
      (setq opwx-apps--targets targets
            opwx-apps--filter nil)
      (opwx-apps--populate))
    (pop-to-buffer buf)
    buf))

;;; Context actions inside *opwx-apps*

(defun opwx-apps-open-at-point ()
  "Open target files using the application at point."
  (interactive)
  (let ((app (opwx-apps--app-at-point))
        (targets opwx-apps--targets))
    (opwx-backend-open-with app targets)
    (message "opwx: Launched %s" (opwx-app-name app))))

(defun opwx-apps-set-default-at-point ()
  "Set the application at point as the persistent `opwx' default for target type."
  (interactive)
  (let ((app (opwx-apps--app-at-point)))
    (when (eq (opwx-app-source app) :builtin)
      (user-error "opwx: Built-in actions cannot be set as a file-type default"))
    (let ((type-key (opwx-ui--read-type-key (car opwx-apps--targets))))
      (opwx-config-set-default type-key app)
      (opwx-apps--populate)
      (message "opwx: Default for %S set to %s" type-key (opwx-app-name app)))))

(defun opwx-apps-set-os-default-at-point ()
  "Set the application at point as the OS default handler asynchronously."
  (interactive)
  (let ((app (opwx-apps--app-at-point)))
    (when (eq (opwx-app-source app) :builtin)
      (user-error "opwx: Built-in actions cannot be set as OS default"))
    (let* ((file (car opwx-apps--targets))
           (type-keys (opwx-backend-file-types file)))
      (opwx-backend-call :set-os-default app file type-keys nil))))

(defun opwx-apps-unset-default ()
  "Remove the persistent `opwx' default for the target file type."
  (interactive)
  (let ((type-key (opwx-ui--read-type-key (car opwx-apps--targets))))
    (opwx-config-unset-default type-key)
    (opwx-apps--populate)
    (message "opwx: Removed default for %S" type-key)))

(defun opwx-apps-add-custom ()
  "Interactively add a new custom application entry."
  (interactive)
  (let* ((name (string-trim (read-string "App name: ")))
         (cmd-str (string-trim (read-string "Command (e.g. zathura %F or /path/to/app): ")))
         (_ (when (string-empty-p name) (user-error "opwx: App name cannot be empty")))
         (_ (when (string-empty-p cmd-str) (user-error "opwx: Command cannot be empty")))
         (types-str (read-string "Supported types (comma-separated, e.g. .pdf,application/pdf or .*): " ".*"))
         (path (read-string "App path (optional, for jump): " ""))
         (terminal (y-or-n-p "Run inside external terminal? "))
         (argv (split-string-and-unquote cmd-str))
         (types (split-string types-str "," t "[ \t]+"))
         (app (opwx-app-create
               :name name
               :command argv
               :path (unless (string-empty-p (string-trim path)) (string-trim path))
               :types (or types '(".*"))
               :source :custom
               :terminal terminal)))
    (opwx-config-upsert-custom-app app)
    (when (derived-mode-p 'opwx-apps-mode)
      (opwx-apps--populate))
    (message "opwx: Added custom app `%s'" (opwx-app-name app))))

(defun opwx-apps-add-emacs ()
  "Interactively add an Emacs internal mode or function handler."
  (interactive)
  (let* ((name (string-trim (read-string "Emacs handler name (e.g. Emacs PDF View): ")))
         (_ (when (string-empty-p name) (user-error "opwx: Name cannot be empty")))
         (kind (completing-read "Handler kind: " '("major-mode" "function") nil t nil nil "major-mode"))
         (sym-name (string-trim
                    (completing-read
                     (if (equal kind "major-mode")
                         "Major mode (e.g. pdf-view-mode, doc-view-mode, hexl-mode): "
                       "Function (e.g. eww-open-file, find-file-literally): ")
                     obarray #'fboundp nil)))
         (_ (when (string-empty-p sym-name) (user-error "opwx: Symbol cannot be empty")))
         (sym (intern sym-name))
         (types-str (read-string "Supported types (comma-separated, e.g. .pdf or .*): " ".*"))
         (types (or (split-string types-str "," t "[ \t]+") '(".*")))
         (cmd (if (equal kind "major-mode") (list :emacs-mode sym) (list :emacs-fn sym)))
         (app (opwx-app-create
               :id (format "emacs:%s" (downcase (replace-regexp-in-string
                                                 "[^a-zA-Z0-9._-]+" "-" name)))
               :name name
               :command cmd
               :path (format "Emacs %s: %s" (if (equal kind "major-mode") "mode" "fn") sym)
               :types types
               :source :emacs)))
    (opwx-config-upsert-custom-app app)
    (when (derived-mode-p 'opwx-apps-mode)
      (opwx-apps--populate))
    (message "opwx: Added Emacs handler `%s'" (opwx-app-name app))))

(defun opwx-apps-add-docker ()
  "Interactively add a Docker application entry."
  (interactive)
  (let* ((name (string-trim (read-string "Docker app display name: ")))
         (image (string-trim (read-string "Docker image (e.g. linuxserver/libreoffice:latest): ")))
         (_ (when (string-empty-p name) (user-error "opwx: App name cannot be empty")))
         (_ (when (string-empty-p image) (user-error "opwx: Docker image cannot be empty")))
         (mount (read-string "Container mount directory: " "/work"))
         (types-str (read-string "Supported types (comma-separated, e.g. .docx,.xlsx): " ".*"))
         (cmd-str (read-string "Inner container command (optional): " ""))
         (gui (y-or-n-p "Forward X11 DISPLAY for GUI? "))
         (profile (list :name name
                        :image image
                        :mount (string-trim mount)
                        :types (or (split-string types-str "," t "[ \t]+") '(".*"))
                        :command (unless (string-empty-p (string-trim cmd-str))
                                   (split-string-and-unquote cmd-str))
                        :gui gui))
         (app (opwx-app-create
               :id (format "docker:%s" (downcase (replace-regexp-in-string
                                                  "[^a-zA-Z0-9._-]+" "-" name)))
               :name name
               :command (list :docker profile)
               :path image
               :types (plist-get profile :types)
               :source :linux-docker)))
    (opwx-config-upsert-custom-app app)
    (when (derived-mode-p 'opwx-apps-mode)
      (opwx-apps--populate))
    (message "opwx: Added Docker app `%s'" (opwx-app-name app))))

(defun opwx-apps-edit-at-point ()
  "Edit the application entry at point (saves as custom override)."
  (interactive)
  (let ((app (opwx-apps--app-at-point)))
    (when (eq (opwx-app-source app) :builtin)
      (user-error "opwx: Built-in actions cannot be edited"))
    (let* ((name (string-trim (read-string "App name: " (opwx-app-name app))))
           (_ (when (string-empty-p name) (user-error "opwx: App name cannot be empty")))
           (cmd-default (if (eq (car (opwx-app-command app)) :docker)
                            ""
                          (combine-and-quote-strings (opwx-app-command app))))
           (cmd-str (read-string "Command: " cmd-default))
           (types-str (read-string "Supported types (comma-separated): "
                                   (mapconcat #'identity (opwx-app-types app) ",")))
           (path (read-string "Path: " (or (opwx-app-path app) "")))
           (terminal (y-or-n-p "Run inside external terminal? "))
           (new-path (unless (string-empty-p (string-trim path)) (string-trim path)))
           (new-types (or (split-string types-str "," t "[ \t]+") '(".*")))
           (new-command
            (if (eq (car (opwx-app-command app)) :docker)
                (let ((prof (copy-sequence (cadr (opwx-app-command app)))))
                  (setq prof (plist-put prof :name (string-trim name)))
                  (when new-path (setq prof (plist-put prof :image new-path)))
                  (setq prof (plist-put prof :types new-types))
                  (unless (string-empty-p (string-trim cmd-str))
                    (setq prof (plist-put prof :command (split-string-and-unquote cmd-str))))
                  (list :docker prof))
              (if (string-empty-p (string-trim cmd-str))
                  (opwx-app-command app)
                (split-string-and-unquote cmd-str))))
           (updated (opwx-app-create
                     :id (opwx-app-id app)
                     :name (string-trim name)
                     :command new-command
                     :path new-path
                     :types new-types
                     :source (if (eq (opwx-app-source app) :linux-docker) :linux-docker :custom)
                     :terminal terminal
                     :desktop-file (opwx-app-desktop-file app)
                     :bundle-id (opwx-app-bundle-id app)
                     :icon (opwx-app-icon app))))
      (opwx-config-upsert-custom-app updated)
      (opwx-apps--populate)
      (message "opwx: Updated `%s'" (opwx-app-name updated)))))

(defun opwx-apps-delete-at-point ()
  "Delete the custom application entry at point."
  (interactive)
  (let ((app (opwx-apps--app-at-point)))
    (unless (cl-find (opwx-app-id app) opwx--custom-apps
                     :key #'opwx-app-id :test #'equal)
      (user-error "opwx: Only custom/edited entries can be deleted"))
    (when (yes-or-no-p (format "Delete custom entry `%s'? " (opwx-app-name app)))
      (opwx-config-delete-custom-app (opwx-app-id app))
      (opwx-apps--populate)
      (message "opwx: Deleted `%s'" (opwx-app-name app)))))

(defun opwx-apps-jump-to-app ()
  "Jump to the app's `.desktop' file or parent directory in Dired."
  (interactive)
  (let* ((app (opwx-apps--app-at-point))
         (path (or (opwx-app-path app)
                   (let ((exe (car (opwx-app-command app))))
                     (and (stringp exe) (executable-find exe))))))
    (cond
     ((and path (file-regular-p path) (string-suffix-p ".desktop" path t))
      (find-file path))
     ((and path (file-exists-p path))
      (let ((dir (file-name-directory (directory-file-name path))))
        (dired dir)
        (when (fboundp 'dired-goto-file)
          (dired-goto-file (directory-file-name path)))))
     (t
      (user-error "opwx: No local filesystem path for `%s'" (opwx-app-name app))))))

(defun opwx-apps-jump-to-target ()
  "Jump to the target file's directory in Dired."
  (interactive)
  (let* ((first (car opwx-apps--targets))
         (dir (opwx-target-directory opwx-apps--targets)))
    (dired dir)
    (when (and first (file-exists-p first) (fboundp 'dired-goto-file))
      (dired-goto-file first))))

(defun opwx-apps-copy-at-point ()
  "Copy the application's path or command to the kill ring."
  (interactive)
  (let* ((app (opwx-apps--app-at-point))
         (text (opwx-ui--app-display-command app)))
    (kill-new text)
    (message "opwx: Copied `%s'" text)))

(defun opwx-apps-open-terminal ()
  "Open the target directory in an external terminal."
  (interactive)
  (opwx-backend-call :open-terminal (opwx-target-directory opwx-apps--targets)))

(defun opwx-apps-open-directory ()
  "Open the target directory in the OS file manager."
  (interactive)
  (opwx-backend-call :open-directory (opwx-target-directory opwx-apps--targets)))

(defun opwx-apps-trash-targets ()
  "Move the target file(s) associated with `*opwx-apps*' to Trash."
  (interactive)
  (when (and opwx-apps--targets
             (> (or (opwx-move-to-trash opwx-apps--targets) 0) 0))
    (quit-window)))

(defun opwx-apps-filter (pattern)
  "Filter displayed applications in `*opwx-apps*' by regexp PATTERN."
  (interactive (list (read-string "Filter apps (regexp): " opwx-apps--filter)))
  (setq opwx-apps--filter (if (string-empty-p pattern) nil pattern))
  (opwx-apps--populate))

(defun opwx-apps-clear-filter ()
  "Clear active filter in `*opwx-apps*'."
  (interactive)
  (setq opwx-apps--filter nil)
  (opwx-apps--populate))

(defun opwx-apps-refresh ()
  "Refresh OS application cache asynchronously and update `*opwx-apps*'."
  (interactive)
  (let ((buf (current-buffer)))
    (message "opwx: Refreshing applications in background...")
    (opwx-backend-refresh-async
     (lambda (apps)
       (when (buffer-live-p buf)
         (with-current-buffer buf
           (opwx-apps--populate)))
       (message "opwx: Refreshed %d applications" (length apps))))))

(provide 'opwx-ui)
;;; opwx-ui.el ends here
