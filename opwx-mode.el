;;; opwx-mode.el --- Automatic find-file external opening mode for opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee

;; Author: Tim Lee <hwiorn@gmail.com>
;; Keywords: files, processes, tools

;;; Commentary:

;; Provides `opwx-mode', a global minor mode modeled after `openwith' that
;; intercepts `find-file' for matching files (via `opwx-associations' or
;; persistent `opwx' defaults) and opens them asynchronously with the
;; configured external application instead of loading binary data into Emacs.

;;; Code:

(require 'cl-lib)
(require 'opwx-core)
(require 'opwx-tramp)
(require 'opwx-backend)

(defcustom opwx-associations nil
  "Alist of `(REGEXP ACTION)' rules used by `opwx-mode' on `find-file'.
ACTION can be:
  - `:default' (use `opwx-backend-open-default')
  - An `opwx-app' struct
  - A command argv list like `(\"mpv\" \"%F\")'
  - A command string like \"vlc\"."
  :type '(repeat (list regexp sexp))
  :group 'opwx)

(defcustom opwx-mode-use-opwx-defaults t
  "When non-nil, `opwx-mode' also intercepts files with `opwx' defaults."
  :type 'boolean
  :group 'opwx)

(defcustom opwx-confirm-invocation nil
  "When non-nil, confirm before launching an external app from `find-file'."
  :type 'boolean
  :group 'opwx)

(defvar opwx-mode)

(defun opwx-mode-match-file (file)
  "Return matched action (`opwx-app', argv list, or `:default') for FILE."
  (when (and (stringp file)
             (or (not (file-remote-p file)) opwx-tramp-enable-in-find-file)
             (not (file-directory-p file)))
    (or
     (cl-loop for (regexp action) in opwx-associations
              when (string-match-p regexp file)
              return action)
     (when opwx-mode-use-opwx-defaults
       (opwx-config-load)
       (let ((ext-key (opwx-file-extension-key file)))
         (or (and ext-key (opwx-config-get-default ext-key))
             (when (cl-some (lambda (pair)
                              (memq (car (car pair)) '(:mime :uti)))
                            opwx--defaults)
               (opwx-config-find-default (opwx-backend-file-types file)))))))))

(defun opwx--invoke-mode-action (action file)
  "Execute matched `opwx-mode' ACTION for FILE asynchronously."
  (cond
   ((eq action :default)
    (opwx-backend-open-default (list file)))
   ((opwx-app-p action)
    (opwx-backend-open-with action (list file)))
   ((stringp action)
    (opwx-backend-open-with
     (opwx-app-create :id (concat "assoc:" action)
                      :name action
                      :command (list action "%F")
                      :source :custom)
     (list file)))
   ((and (listp action) (stringp (car action)))
    (opwx-backend-open-with
     (opwx-app-create :id (concat "assoc:" (car action))
                      :name (car action)
                      :command action
                      :source :custom)
     (list file)))
   (t
    (opwx-backend-open-default (list file)))))

(defun opwx-file-handler (operation &rest args)
  "File name handler for `opwx-mode' intercepting `insert-file-contents'."
  (let ((inhibit-file-name-handlers
         (cons 'opwx-file-handler
               (and (eq inhibit-file-name-operation operation)
                    inhibit-file-name-handlers)))
        (inhibit-file-name-operation operation))
    (if (and opwx-mode
             (not opwx--inhibit-find-file)
             (eq operation 'insert-file-contents)
             (consp args)
             (stringp (car args))
             ;; `visit' (2nd arg) is non-nil only when visiting via find-file
             (nth 1 args))
        (let* ((file (expand-file-name (car args)))
               (action (and (file-exists-p file)
                            (opwx-mode-match-file file))))
          (cond
           ;; Emacs-internal default/handler: let Emacs visit normally, then apply mode/fn
           ((and action (opwx-app-emacs-p action))
            (let* ((cmd (opwx-app-command action))
                   (mode (when (eq (car cmd) :emacs-mode) (cadr cmd)))
                   (fn (when (eq (car cmd) :emacs-fn) (cadr cmd)))
                   (res (apply operation args)))
              (when (or mode fn)
                (run-at-time 0 nil #'opwx-open-in-emacs (list file) mode fn))
              res))
           ((and action
                 (or (not opwx-confirm-invocation)
                     (y-or-n-p (format "Open %s externally? " (file-name-nondirectory file)))))
            (opwx--invoke-mode-action action file)
            (when (buffer-live-p (current-buffer))
              (kill-buffer (current-buffer)))
            (error "Opened %s in external program" (file-name-nondirectory file)))
           (t (apply operation args))))
      (apply operation args))))

;;;###autoload
(define-minor-mode opwx-mode
  "Automatically open matching files with external programs on `find-file'."
  :global t
  :lighter " OPWX"
  :group 'opwx
  (if opwx-mode
      (progn
        (put 'opwx-file-handler 'safe-magic t)
        (put 'opwx-file-handler 'operations '(insert-file-contents))
        (add-to-list 'file-name-handler-alist '("" . opwx-file-handler)))
    (setq file-name-handler-alist
          (rassq-delete-all 'opwx-file-handler file-name-handler-alist))))

;;;###autoload
(defun opwx-find-file-in-emacs (filename)
  "Open FILENAME directly inside Emacs, bypassing `opwx-mode'."
  (interactive "FFind file in Emacs (bypass opwx): ")
  (let ((opwx--inhibit-find-file t))
    (find-file filename)))

(provide 'opwx-mode)
;;; opwx-mode.el ends here
