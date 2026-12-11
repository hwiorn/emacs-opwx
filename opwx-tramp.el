;;; opwx-tramp.el --- TRAMP remote file support for emacs-opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee

;; Author: Tim Lee <hwiorn@gmail.com>
;; Keywords: files, processes, tools, comm

;;; Commentary:

;; Enables `emacs-opwx' to open TRAMP remote files and directories seamlessly.
;; Supports three strategies via `opwx-tramp-strategy':
;; - `:local-copy' (default): mirrors remote files into a local temp cache,
;;   launches the chosen local application, and tracks sessions for automatic
;;   (`file-notify') or manual (`opwx-tramp-sync-back') upload back to remote.
;; - `:remote-exec': runs the external command directly on the remote host
;;   using TRAMP-aware `start-file-process'.
;; - `:ask': prompts for `:local-copy' or `:remote-exec' per invocation.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'tramp)
(require 'filenotify)
(require 'opwx-core)

(defcustom opwx-tramp-strategy :local-copy
  "Strategy used when opening TRAMP remote files with `emacs-opwx'.
- `:local-copy': copy remote file locally, open locally, and allow sync-back.
- `:remote-exec': execute command on the remote host via TRAMP.
- `:ask': prompt each time a remote file is opened."
  :type '(choice (const :tag "Copy locally and sync back" :local-copy)
                 (const :tag "Execute on remote host" :remote-exec)
                 (const :tag "Ask each time" :ask))
  :group 'opwx)

(defcustom opwx-tramp-cache-dir
  (expand-file-name "opwx-tramp" temporary-file-directory)
  "Local temporary directory where TRAMP remote files are mirrored."
  :type 'directory
  :group 'opwx)

(defcustom opwx-tramp-auto-sync t
  "When non-nil, watch local TRAMP mirrors and auto-upload changes back."
  :type 'boolean
  :group 'opwx)

(defcustom opwx-tramp-enable-in-find-file t
  "When non-nil, `opwx-mode' also intercepts matching TRAMP remote files."
  :type 'boolean
  :group 'opwx)

(defvar opwx-tramp--sessions nil
  "Alist of active TRAMP mirror sessions: `(REMOTE . PLIST)'.
PLIST holds `:local', `:watch', and `:mtime'.")

(defun opwx-tramp-remote-p (files)
  "Return non-nil if any path in FILES is a TRAMP remote path."
  (cl-some #'file-remote-p files))

(defun opwx-tramp-resolve-strategy ()
  "Return effective TRAMP strategy (`:local-copy' or `:remote-exec')."
  (if (eq opwx-tramp-strategy :ask)
      (if (equal (completing-read "Open remote file via: "
                                  '("local-copy" "remote-exec") nil t nil nil "local-copy")
                 "remote-exec")
          :remote-exec
        :local-copy)
    opwx-tramp-strategy))

(defun opwx-tramp--mirror-path (remote-file)
  "Compute deterministic local mirror path for REMOTE-FILE."
  (let* ((hash (substring (sha1 remote-file) 0 12))
         (dir (expand-file-name hash opwx-tramp-cache-dir))
         (base (file-name-nondirectory remote-file)))
    (unless (file-directory-p dir)
      (make-directory dir t))
    (expand-file-name base dir)))

(defun opwx-tramp--remove-watch (session)
  "Cancel any `file-notify' watch stored in SESSION plist."
  (when-let* ((watch (plist-get session :watch)))
    (ignore-errors (file-notify-rm-watch watch))))

(defun opwx-tramp--sync-one (remote local)
  "Copy modified LOCAL mirror back to REMOTE TRAMP path."
  (when (and (file-exists-p local) (not (file-directory-p local)))
    (copy-file local remote t t)
    (opwx-log "TRAMP synced %s -> %s" local remote)
    t))

(defun opwx-tramp-prepare-local-copy (remote-file)
  "Download REMOTE-FILE to local mirror cache and register a sync session.
Returns the local mirror path."
  (let* ((local (opwx-tramp--mirror-path remote-file))
         (existing (assoc remote-file opwx-tramp--sessions)))
    (when existing
      (opwx-tramp--remove-watch (cdr existing)))
    (copy-file remote-file local t t)
    (let ((watch
           (when (and opwx-tramp-auto-sync (fboundp 'file-notify-add-watch))
             (ignore-errors
               (file-notify-add-watch
                local '(change)
                (lambda (event)
                  (when (memq (nth 1 event) '(changed created renamed))
                    (condition-case err
                        (progn
                          (opwx-tramp--sync-one remote-file local)
                          (message "opwx: Synced changes back to %s" remote-file))
                      (error
                       (opwx-log "TRAMP auto-sync failed: %S" err))))))))))
      (setq opwx-tramp--sessions
            (cons (cons remote-file
                        (list :local local
                              :watch watch
                              :mtime (file-attribute-modification-time
                                      (file-attributes local))))
                  (cl-remove remote-file opwx-tramp--sessions
                             :key #'car :test #'equal)))
      local)))

(defun opwx-tramp-prepare-local-copies (files)
  "Mirror any remote files in FILES locally, returning a local-only path list."
  (mapcar (lambda (f)
            (if (file-remote-p f)
                (opwx-tramp-prepare-local-copy f)
              f))
          files))

;;;###autoload
(defun opwx-tramp-sync-back (&optional remote-file)
  "Upload local mirror edits back to TRAMP remote path(s).
If REMOTE-FILE is specified, sync only that session; otherwise sync all."
  (interactive)
  (let ((count 0)
        (targets (if remote-file
                     (let ((hit (assoc remote-file opwx-tramp--sessions)))
                       (when hit (list hit)))
                   opwx-tramp--sessions)))
    (dolist (entry targets)
      (let ((remote (car entry))
            (local (plist-get (cdr entry) :local)))
        (when (opwx-tramp--sync-one remote local)
          (setq count (1+ count)))))
    (when (called-interactively-p 'any)
      (message "opwx: Synced %d TRAMP file(s) back to remote" count))
    count))

;;;###autoload
(defun opwx-tramp-cleanup ()
  "Stop all TRAMP watches and remove local mirrored files."
  (interactive)
  (dolist (entry opwx-tramp--sessions)
    (opwx-tramp--remove-watch (cdr entry))
    (let ((local (plist-get (cdr entry) :local)))
      (when (and local (file-exists-p local))
        (ignore-errors (delete-file local)))))
  (setq opwx-tramp--sessions nil)
  (when (and opwx-tramp-cache-dir (file-directory-p opwx-tramp-cache-dir))
    (ignore-errors (delete-directory opwx-tramp-cache-dir t)))
  (when (called-interactively-p 'any)
    (message "opwx: Cleaned up TRAMP local mirrors")))

;;; Remote execution & SSH terminal

(defun opwx-tramp--expand-remote-argv (argv local-names)
  "Expand `%f' / `%F' / `%u' / `%U' placeholders in ARGV using LOCAL-NAMES."
  (let ((result nil)
        (used nil)
        (first (car local-names)))
    (dolist (tok argv)
      (cond
       ((member tok '("%f" "%u"))
        (setq used t)
        (when first (push first result)))
       ((member tok '("%F" "%U"))
        (setq used t)
        (dolist (f local-names) (push f result)))
       ((member tok '("%i" "%c" "%k" "%d" "%D" "%n" "%N" "%v" "%m"))
        nil)
       (t (push tok result))))
    (setq result (nreverse result))
    (if (or used (null local-names))
        result
      (append result local-names))))

(defun opwx-tramp-open-remote-exec (app files)
  "Launch APP directly on the remote host for TRAMP FILES via `start-file-process'."
  (let* ((first (car files))
         (default-directory (opwx-target-directory (list first)))
         (local-names (mapcar (lambda (f)
                                (or (file-remote-p f 'localname) f))
                              files))
         (expanded (opwx-tramp--expand-remote-argv
                    (or (opwx-app-command app) '("xdg-open"))
                    local-names))
         (exe (car expanded))
         (args (cdr expanded)))
    (opwx-log "TRAMP remote-exec in %s: %s %S" default-directory exe args)
    (apply #'start-file-process
           (format "opwx-remote-%s" (file-name-nondirectory exe))
           nil exe args)))

(defun opwx-tramp-ssh-command (remote-dir)
  "Build a shell argv list for TRAMP REMOTE-DIR (SSH or Docker/Podman).
Returns nil if REMOTE-DIR uses an unsupported TRAMP method."
  (when (file-remote-p remote-dir)
    (let* ((vec (tramp-dissect-file-name remote-dir))
           (method (tramp-file-name-method vec))
           (user (tramp-file-name-user vec))
           (host (tramp-file-name-host vec))
           (port (tramp-file-name-port vec))
           (localname (or (tramp-file-name-localname vec) "~"))
           (remote-cmd (format "cd %s && exec ${SHELL:-sh} -l"
                               (shell-quote-argument localname))))
      (cond
       ((member method '("ssh" "sshx" "scp" "scpx" "rsync" "sftp"))
        (let ((dest (if (and user (not (string-empty-p user)))
                        (format "%s@%s" user host)
                      host))
              (argv (list "ssh" "-t")))
          (when (and port (not (string-empty-p port)))
            (setq argv (append argv (list "-p" port))))
          (append argv (list dest remote-cmd))))
       ((member method '("docker" "podman"))
        (list method "exec" "-it" host "sh" "-c" remote-cmd))
       (t nil)))))

(defcustom opwx-tramp-cleanup-on-exit t
  "When non-nil, clean up local TRAMP mirror cache when Emacs exits."
  :type 'boolean
  :group 'opwx)

(defun opwx-tramp--maybe-cleanup-on-exit ()
  "Run `opwx-tramp-cleanup' on Emacs exit when `opwx-tramp-cleanup-on-exit' is set."
  (when opwx-tramp-cleanup-on-exit
    (opwx-tramp-cleanup)))

(add-hook 'kill-emacs-hook #'opwx-tramp--maybe-cleanup-on-exit)

(provide 'opwx-tramp)
;;; opwx-tramp.el ends here
