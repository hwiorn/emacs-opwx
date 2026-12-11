;;; opwx.el --- Open files with external applications across OSes -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee

;; Author: Tim Lee <hwiorn@gmail.com>
;; Version: 2.0.0
;; Package-Requires: ((emacs "28.1"))
;; Keywords: files, processes, tools
;; URL: https://github.com/hwiorn/emacs-opwx

;;; Commentary:

;; `emacs-opwx' (openwith-x) lets you open files and directories from any
;; Emacs buffer (Dired, regular file buffers, or paths at point) using
;; external applications across macOS, Linux (XDG Desktop, Flatpak, AppImage,
;; Docker), and Windows.
;;
;; Key features:
;; - Non-blocking async application discovery with persistent disk caching
;; - Fast `completing-read' selector + full-featured `*opwx-apps*' buffer
;; - Hybrid default program management (`opwx' persistent defaults + OS defaults)
;; - Automatic `find-file' interception via `opwx-mode'
;; - Optional Dired integration via `opwx-dired-mode'

;;; Code:

(require 'opwx-core)
(require 'opwx-icon)
(require 'opwx-tramp)
(require 'opwx-backend)
(require 'opwx-macos)
(require 'opwx-linux)
(require 'opwx-windows)
(require 'opwx-ui)
(require 'opwx-mode)
(require 'opwx-dired)

;;;###autoload
(defun opwx-open (&optional files)
  "Open FILES with the persistent `opwx' default or OS default program.
When FILES is nil, resolve target automatically from the current buffer."
  (interactive)
  (opwx-backend-ensure-ready)
  (let ((targets (opwx-resolve-targets files)))
    (opwx-backend-open-default targets)
    (message "opwx: Opening %s"
             (if (> (length targets) 1)
                 (format "%d files" (length targets))
               (file-name-nondirectory (car targets))))))

;;;###autoload
(defun opwx-open-with (&optional files)
  "Choose an external application to open FILES.
Uses `opwx-ui-style' (`completing-read' by default, or `tabulated-list')."
  (interactive)
  (opwx-backend-ensure-ready)
  (let ((targets (opwx-resolve-targets files)))
    (if (eq opwx-ui-style 'tabulated-list)
        (opwx-apps-show targets)
      (when-let* ((app (opwx-ui-completing-read targets)))
        (opwx-backend-open-with app targets)
        (message "opwx: Launched %s" (opwx-app-name app))))))

;;;###autoload
(defun opwx-apps (&optional files)
  "Open the interactive `*opwx-apps*' tabulated-list buffer for FILES."
  (interactive)
  (opwx-apps-show (opwx-resolve-targets files)))

;;;###autoload
(defun opwx-open-with-command (command &optional files)
  "Open FILES using an arbitrary external COMMAND string."
  (interactive (list (read-shell-command "Open with command: ")))
  (let* ((targets (opwx-resolve-targets files))
         (argv (split-string-and-unquote (string-trim (or command ""))))
         (_ (unless argv (user-error "opwx: Command cannot be empty")))
         (app (opwx-app-create
               :id (concat "adhoc:" (car argv))
               :name (car argv)
               :command argv
               :source :custom)))
    (opwx-backend-open-with app targets)
    (message "opwx: Launched %s" (car argv))))

;;;###autoload
(defun opwx-set-default (&optional files)
  "Choose an application and set it as the persistent `opwx' default for FILES."
  (interactive)
  (opwx-backend-ensure-ready)
  (let* ((targets (opwx-resolve-targets files))
         (first (car targets))
         (app (opwx-ui-completing-read targets (format "Set opwx default for %s: "
                                                       (file-name-nondirectory first)))))
    (when (and app (not (eq (opwx-app-source app) :builtin)))
      (let ((type-key (opwx-ui--read-type-key first)))
        (opwx-config-set-default type-key app)
        (message "opwx: Persistent default for %S set to %s" type-key (opwx-app-name app))))))

;;;###autoload
(defun opwx-unset-default (&optional files)
  "Remove the persistent `opwx' default for the file type of FILES."
  (interactive)
  (opwx-config-load)
  (let* ((targets (opwx-resolve-targets files))
         (type-key (opwx-ui--read-type-key (car targets))))
    (opwx-config-unset-default type-key)
    (message "opwx: Removed persistent default for %S" type-key)))

;;;###autoload
(defun opwx-set-os-default (&optional files)
  "Choose an application and set it as the OS default handler asynchronously."
  (interactive)
  (opwx-backend-ensure-ready)
  (let* ((targets (opwx-resolve-targets files))
         (first (car targets))
         (app (opwx-ui-completing-read targets (format "Set OS default for %s: "
                                                       (file-name-nondirectory first)))))
    (when (and app (not (eq (opwx-app-source app) :builtin)))
      (opwx-backend-call :set-os-default app first (opwx-backend-file-types first) nil))))

;;;###autoload
(defun opwx-open-directory (&optional files)
  "Open the directory of FILES in the OS file manager."
  (interactive)
  (opwx-backend-call :open-directory (opwx-target-directory files)))

;;;###autoload
(defun opwx-open-terminal (&optional files)
  "Open the directory of FILES in an external terminal."
  (interactive)
  (opwx-backend-call :open-terminal (opwx-target-directory files)))

;;;###autoload
(defun opwx-trash (&optional files)
  "Move target FILES (single or multiple) to the OS Trash / Recycle Bin."
  (interactive)
  (opwx-move-to-trash files))

;;;###autoload
(defun opwx-run-in-docker (&optional files)
  "Run script FILES inside a matching Docker container asynchronously."
  (interactive)
  (opwx-docker-run-script files))

;;;###autoload
(defun opwx-refresh-cache ()
  "Refresh the OS application cache asynchronously in the background."
  (interactive)
  (message "opwx: Refreshing application cache in background...")
  (opwx-backend-refresh-async
   (lambda (apps)
     (message "opwx: Cached %d applications" (length apps)))))

(provide 'opwx)
;;; opwx.el ends here
