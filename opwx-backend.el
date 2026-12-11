;;; opwx-backend.el --- Backend dispatch and candidate ranking for opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee

;; Author: Tim Lee <hwiorn@gmail.com>
;; Keywords: files, processes, tools

;;; Commentary:

;; Platform backend registry, async discovery orchestration, candidate
;; ranking, and hybrid default resolution for `emacs-opwx'.

;;; Code:

(require 'cl-lib)
(require 'opwx-core)
(require 'opwx-tramp)

(defvar opwx--backends nil
  "Alist mapping backend symbols (`macos', `linux', `windows', etc.) to plists.")

(defvar opwx-backend-override nil
  "When non-nil, force `opwx-backend-current' to return this backend key.")

(defun opwx-backend-register (key spec)
  "Register backend KEY with handler plist SPEC.
SPEC keys:
  :discover-async  (fn callback) -> calls callback with list of `opwx-app'
  :discover-sync   (fn) -> list of `opwx-app'
  :file-types      (fn file) -> list of type keys
  :open-default    (fn files) -> launch OS default opener
  :open-with-app   (fn app files) -> launch APP with FILES
  :open-directory  (fn dir) -> open DIR in OS file manager
  :open-terminal   (fn dir) -> open DIR in OS terminal
  :set-os-default  (fn app file type-keys cb) -> async OS default assignment"
  (setq opwx--backends
        (cons (cons key spec)
              (cl-remove key opwx--backends :key #'car))))

(defun opwx-backend-current ()
  "Return the active backend key for the current operating system."
  (or opwx-backend-override
      (pcase system-type
        ('darwin :macos)
        ('gnu/linux :linux)
        ((or 'windows-nt 'cygwin 'ms-dos) :windows)
        (_ :linux))))

(defun opwx-backend-get (&optional key)
  "Return the backend spec plist for KEY (defaults to `opwx-backend-current')."
  (let* ((k (or key (opwx-backend-current)))
         (spec (cdr (assq k opwx--backends))))
    (unless spec
      (error "opwx: No backend registered for %S" k))
    spec))

(defun opwx-backend-call (method &rest args)
  "Invoke backend METHOD with ARGS on the active backend."
  (let* ((spec (opwx-backend-get))
         (fn (plist-get spec method)))
    (unless (functionp fn)
      (error "opwx: Backend %S does not implement %S" (opwx-backend-current) method))
    (apply fn args)))

;;; Async discovery & cache lifecycle

(defun opwx-backend-refresh-async (&optional callback)
  "Discover OS applications asynchronously and persist cache.
CALLBACK, if non-nil, is called with the discovered app list."
  (when callback
    (push callback opwx--refresh-hooks))
  (unless opwx--refresh-in-progress
    (setq opwx--refresh-in-progress t)
    (let ((finish
           (lambda (apps)
             (setq opwx--refresh-in-progress nil)
             (when (listp apps)
               (setq opwx--apps apps)
               (opwx-cache-save))
             (let ((hooks (nreverse opwx--refresh-hooks)))
               (setq opwx--refresh-hooks nil)
               (dolist (fn hooks)
                 (ignore-errors (funcall fn opwx--apps)))))))
      (condition-case err
          (opwx-backend-call :discover-async finish)
        (error
         (setq opwx--refresh-in-progress nil)
         (opwx-log "Async discovery failed: %S" err)
         (funcall finish opwx--apps))))))

(defun opwx-backend-ensure-ready (&optional on-refresh)
  "Load persistent config and disk cache; refresh asynchronously if stale.
ON-REFRESH, if non-nil, is called if a background refresh finishes."
  (opwx-config-load)
  (unless opwx--apps
    (opwx-cache-load))
  (when (opwx-cache-stale-p)
    (opwx-backend-refresh-async on-refresh)))

;;; Built-in virtual actions

(defun opwx-backend-builtin-apps ()
  "Return the list of built-in action `opwx-app' entries."
  (list
   (opwx-app-create
    :id "builtin:default"
    :name "[Default Program]"
    :command '(:builtin-default)
    :path "OS / opwx default"
    :types '(".*")
    :source :builtin)
   (opwx-app-create
    :id "builtin:emacs"
    :name "[Open in Emacs]"
    :command '(:builtin-emacs)
    :path "Emacs buffer (bypass opwx-mode)"
    :types '(".*")
    :source :builtin)
   (opwx-app-create
    :id "builtin:directory"
    :name "[Open Directory in File Manager]"
    :command '(:builtin-directory)
    :path "File Manager"
    :types '(".*")
    :source :builtin)
   (opwx-app-create
    :id "builtin:terminal"
    :name "[Open Directory in Terminal]"
    :command '(:builtin-terminal)
    :path "External Terminal"
    :types '(".*")
    :source :builtin)
   (opwx-app-create
    :id "builtin:trash"
    :name "[Move to Trash]"
    :command '(:builtin-trash)
    :path "OS Trash / Recycle Bin"
    :types '(".*")
    :source :builtin)
   (opwx-app-create
    :id "builtin:docker-script"
    :name "[Run Script in Docker]"
    :command '(:builtin-docker-script)
    :path "Docker container runner"
    :types '(".*")
    :source :builtin)))

;;; Candidate ranking & file type query

(defun opwx-backend-file-types (file)
  "Return type keys for FILE, combining backend detection and file extension.
For TRAMP remote paths, avoid invoking local OS tools and use extension only."
  (let* ((ext-key (opwx-file-extension-key file))
         (backend-keys (if (file-remote-p file)
                           nil
                         (condition-case err
                             (opwx-backend-call :file-types file)
                           (error
                            (opwx-log "file-types error: %S" err)
                            nil))))
         (combined (if (and ext-key (not (member ext-key backend-keys)))
                       (cons ext-key backend-keys)
                     backend-keys)))
    combined))

(defun opwx-backend-rank-candidates (file-or-files)
  "Return ranked candidate plists for FILE-OR-FILES (single path or list).
Each element is `(:tier TIER :app APP)' where TIER is one of:
  :default      (user's persistent opwx default for this file type)
  :recommended  (apps matching the file's extension/MIME/UTI)
  :builtin      (default program, open directory, open terminal, move to trash)
  :all          (all remaining discovered and custom apps)."
  (let* ((files (if (listp file-or-files) file-or-files (list file-or-files)))
         (type-keys (delete-dups (cl-mapcan #'opwx-backend-file-types files)))
         (default-app (opwx-config-find-default type-keys))
         (default-id (and default-app (opwx-app-id default-app)))
         (all (opwx-all-apps))
         (recommended nil)
         (rest nil))
    (dolist (app all)
      (unless (and default-id (equal (opwx-app-id app) default-id))
        (if (and type-keys (opwx-app-matches-any-p app type-keys))
            (push app recommended)
          (push app rest))))
    (setq recommended (sort recommended
                            (lambda (a b)
                              (string-lessp (opwx-app-name a) (opwx-app-name b))))
          rest (sort rest
                     (lambda (a b)
                       (string-lessp (opwx-app-name a) (opwx-app-name b)))))
    (append
     (when default-app
       (list (list :tier :default :app default-app)))
     (mapcar (lambda (a) (list :tier :recommended :app a)) recommended)
     (mapcar (lambda (a) (list :tier :builtin :app a)) (opwx-backend-builtin-apps))
     (mapcar (lambda (a) (list :tier :all :app a)) rest))))

;;; Dispatch execution

(defun opwx-backend-open-with (app files)
  "Open FILES using `opwx-app' APP (including built-in actions and TRAMP paths)."
  (let ((targets (opwx-resolve-targets files)))
    (pcase (car (opwx-app-command app))
      (:builtin-default
       (opwx-backend-open-default targets))
      (:builtin-emacs
       (opwx-open-in-emacs targets))
      (:emacs-mode
       (opwx-open-in-emacs targets (cadr (opwx-app-command app)) nil))
      (:emacs-fn
       (opwx-open-in-emacs targets nil (cadr (opwx-app-command app))))
      (:builtin-directory
       (let ((dir (opwx-target-directory targets)))
         (if (file-remote-p dir)
             (let ((ssh-argv (opwx-tramp-ssh-command dir)))
               (if ssh-argv
                   (opwx-backend-call :open-terminal-command ssh-argv)
                 (user-error "opwx: Cannot open remote directory %s in local file manager" dir)))
           (opwx-backend-call :open-directory dir))))
      (:builtin-terminal
       (let ((dir (opwx-target-directory targets)))
         (if (file-remote-p dir)
             (let ((ssh-argv (opwx-tramp-ssh-command dir)))
               (if ssh-argv
                   (opwx-backend-call :open-terminal-command ssh-argv)
                 (user-error "opwx: Cannot construct SSH command for %s" dir)))
           (opwx-backend-call :open-terminal dir))))
      (:builtin-trash
       (opwx-move-to-trash targets))
      (:builtin-docker-script
       (opwx-docker-run-script targets))
      (_
       (if (opwx-tramp-remote-p targets)
           (pcase (opwx-tramp-resolve-strategy)
             (:remote-exec
              (opwx-tramp-open-remote-exec app targets))
             (_
              (let ((local-files (opwx-tramp-prepare-local-copies targets)))
                (opwx-backend-call :open-with-app app local-files))))
         (opwx-backend-call :open-with-app app targets))))))

(defun opwx-backend-open-default (files)
  "Open FILES using `opwx' persistent default if configured, else OS default.
For multi-file selections with mixed file types, groups files by their resolved
default application.  Supports TRAMP remote paths via `opwx-tramp-strategy'."
  (opwx-config-load)
  (let ((targets (opwx-resolve-targets files))
        (groups nil)
        (os-files nil))
    (dolist (f targets)
      (let* ((type-keys (opwx-backend-file-types f))
             (override (opwx-config-find-default type-keys)))
        (if override
            (let* ((id (opwx-app-id override))
                   (entry (assoc id groups)))
              (if entry
                  (setcdr (cdr entry) (append (cddr entry) (list f)))
                (setq groups (append groups (list (cons id (cons override (list f))))))))
          (setq os-files (append os-files (list f))))))
    (dolist (g groups)
      (opwx-backend-open-with (cadr g) (cddr g)))
    (when os-files
      (if (opwx-tramp-remote-p os-files)
          (pcase (opwx-tramp-resolve-strategy)
            (:remote-exec
             (opwx-tramp-open-remote-exec
              (opwx-app-create :id "remote:xdg-open" :name "xdg-open"
                               :command '("xdg-open") :source :custom)
              os-files))
            (_
             (let ((local-files (opwx-tramp-prepare-local-copies os-files)))
               (opwx-backend-call :open-default local-files))))
        (opwx-backend-call :open-default os-files)))))

(provide 'opwx-backend)
;;; opwx-backend.el ends here
