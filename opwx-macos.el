;;; opwx-macos.el --- macOS backend for emacs-opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee

;; Author: Tim Lee <hwiorn@gmail.com>
;; Keywords: files, processes, tools

;;; Commentary:

;; macOS LaunchServices (`lsregister'), Spotlight (`mdls'), `open', and
;; `duti' backend for `emacs-opwx'.  All heavy discovery and OS-default
;; operations run asynchronously via `opwx-run-process-async'.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'opwx-core)
(require 'opwx-backend)

(defcustom opwx-macos-terminal "Terminal"
  "macOS terminal application name or path used for opening directories."
  :type 'string
  :group 'opwx)

(defcustom opwx-macos-lsregister-path
  "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
  "Absolute path to the macOS `lsregister' binary."
  :type 'string
  :group 'opwx)

(defcustom opwx-macos-ignored-identifiers
  '("com.apple.system-library" "com.apple.coretypes")
  "Bundle identifiers excluded from discovered macOS applications."
  :type '(repeat string)
  :group 'opwx)

(defcustom opwx-macos-duti-executable "duti"
  "Executable name or path for `duti' used to change macOS default apps."
  :type 'string
  :group 'opwx)

;;; LaunchServices parser

(defun opwx-macos--split-bindings (raw)
  "Split an lsregister bindings line RAW into normalized type tokens."
  (let ((items (split-string (or raw "") "," t "[ \t\r\n]+"))
        (result nil))
    (dolist (item items)
      (let ((tok (string-trim item)))
        (unless (or (string-empty-p tok)
                    ;; Skip 4-char OSType codes like 'PDF '
                    (and (string-prefix-p "'" tok) (string-suffix-p "'" tok)))
          (push tok result))))
    (nreverse result)))

(defun opwx-macos-parse-lsregister (dump-text)
  "Parse `lsregister -dump' output DUMP-TEXT into a list of `opwx-app' structs.
Supports both legacy inline claim blocks and modern macOS separated
`claim id:' blocks referencing their parent via `bundle:'."
  (let ((blocks (split-string (or dump-text "") "^--------------------------------------------------------------------------------\n" t))
        (by-id (make-hash-table :test #'equal))
        (by-bundle-ref (make-hash-table :test #'equal))
        (pending-claims nil)
        (apps nil))
    (dolist (block blocks)
      (let (bundle-ref claim-bundle-ref path name identifier (types nil))
        (dolist (line (split-string block "\n" t))
          (cond
           ((and (null bundle-ref)
                 (string-match "^[ \t]*bundle id:[ \t]+\\(.+\\)$" line))
            (setq bundle-ref (string-trim (match-string 1 line))))
           ((and (null claim-bundle-ref)
                 (string-match "^[ \t]*bundle:[ \t]+\\(.+\\)$" line))
            (setq claim-bundle-ref (string-trim (match-string 1 line))))
           ((and (null path)
                 (string-match "^[ \t]*path:[ \t]+\\(.+?\\)\\(?:[ \t]+(0x[0-9a-fA-F]+)\\)?[ \t]*$" line))
            (setq path (string-trim (match-string 1 line))))
           ((and (null name)
                 (string-match "^[ \t]*name:[ \t]+\\(.+\\)$" line))
            (setq name (string-trim (match-string 1 line))))
           ((and (null identifier)
                 (string-match "^[ \t]*identifier:[ \t]+\\([^ \t(]+\\)" line))
            (setq identifier (string-trim (match-string 1 line))))
           ((string-match "^[ \t]*bindings:[ \t]+\\(.+\\)$" line)
            (setq types (nconc types (opwx-macos--split-bindings (match-string 1 line)))))))
        (cond
         ;; Bundle block
         ((and path name
               (string-suffix-p ".app" path t)
               (not (member identifier opwx-macos-ignored-identifiers)))
          (let* ((id (or identifier path))
                 (existing (gethash id by-id))
                 (dedup-types (delete-dups types))
                 (app (if existing
                          (progn
                            (setf (opwx-app-types existing)
                                  (delete-dups (append (opwx-app-types existing) dedup-types)))
                            existing)
                        (let ((created (opwx-app-create
                                        :id id
                                        :name name
                                        :command (list path)
                                        :path path
                                        :types dedup-types
                                        :source :macos
                                        :bundle-id identifier)))
                          (puthash id created by-id)
                          (push created apps)
                          created))))
            (when bundle-ref
              (puthash bundle-ref app by-bundle-ref))))
         ;; Separated claim block (modern macOS)
         ((and claim-bundle-ref types)
          (push (cons claim-bundle-ref types) pending-claims)))))
    ;; Attach separated claims to their parent bundle apps
    (dolist (claim pending-claims)
      (when-let* ((app (gethash (car claim) by-bundle-ref)))
        (setf (opwx-app-types app)
              (delete-dups (append (opwx-app-types app) (cdr claim))))))
    (nreverse apps)))

(defun opwx-macos-discover-async (callback)
  "Asynchronously discover macOS applications via `lsregister -dump'.
Invoke CALLBACK with the resulting list of `opwx-app' structs."
  (if (file-executable-p opwx-macos-lsregister-path)
      (opwx-run-process-async
       "macos-lsregister"
       (list opwx-macos-lsregister-path "-dump")
       (lambda (status output)
         (if (eql status 0)
             (funcall callback (opwx-macos-parse-lsregister output))
           (opwx-log "lsregister exited with status %s" status)
           (funcall callback nil))))
    (funcall callback nil)))

;;; File type detection

(defun opwx-macos-file-types (file)
  "Detect UTI, UTI tree, MIME type, and extension keys for FILE on macOS."
  (let ((keys nil)
        (ext (opwx-file-extension-key file)))
    (when ext (push ext keys))
    (when (and (file-exists-p file) (executable-find "mdls"))
      (let ((uti (string-trim
                  (with-output-to-string
                    (call-process "mdls" nil standard-output nil
                                  "-name" "kMDItemContentType" "-raw" file)))))
        (when (and (not (string-empty-p uti))
                   (not (equal uti "(null)")))
          (push (list :uti uti) keys)))
      (let ((tree (with-output-to-string
                    (call-process "mdls" nil standard-output nil
                                  "-name" "kMDItemContentTypeTree" file))))
        (dolist (line (split-string tree "\n" t))
          (when (string-match "\"\\([^\"]+\\)\"" line)
            (let ((parent (match-string 1 line)))
              (unless (member (list :uti parent) keys)
                (push (list :uti parent) keys)))))))
    (when (and (file-exists-p file) (executable-find "file"))
      (let ((mime (string-trim
                   (with-output-to-string
                     (call-process "file" nil standard-output nil
                                   "--mime-type" "-b" file)))))
        (when (and (not (string-empty-p mime))
                   (string-match-p "/" mime))
          (push (list :mime mime) keys))))
    (nreverse keys)))

;;; Launchers

(defun opwx-macos-build-open-argv (app files)
  "Build safe argv list to open FILES with APP on macOS."
  (let ((target (or (opwx-app-path app)
                    (car (opwx-app-command app))
                    (opwx-app-name app))))
    (if (and (eq (opwx-app-source app) :custom)
             (opwx-app-command app)
             (not (string-suffix-p ".app" (car (opwx-app-command app)) t)))
        (opwx-expand-command-argv (opwx-app-command app) files)
      (append (list "open" "-a" target "--") files))))

(defun opwx-macos-open-default (files)
  "Open FILES with macOS default handler asynchronously."
  (opwx-launch-detached (append (list "open" "--") files)))

(defun opwx-macos-open-with-app (app files)
  "Open FILES with APP on macOS asynchronously.
Fans out one launch per file when custom APP uses `%f'/`%u'."
  (let ((batches (if (and (> (length files) 1)
                          (eq (opwx-app-source app) :custom)
                          (opwx-command-single-file-p (opwx-app-command app)))
                     (mapcar #'list files)
                   (list files))))
    (dolist (batch batches)
      (let ((argv (opwx-macos-build-open-argv app batch)))
        (if (opwx-app-terminal app)
            (opwx-macos-open-terminal-command argv)
          (opwx-launch-detached argv))))))

(defun opwx-macos-open-directory (dir)
  "Open DIR in macOS Finder."
  (opwx-launch-detached (list "open" "--" dir)))

(defun opwx-macos-open-terminal (dir)
  "Open DIR in `opwx-macos-terminal'."
  (opwx-launch-detached (list "open" "-a" opwx-macos-terminal "--" dir)))

(defun opwx-macos-open-terminal-command (command-argv)
  "Run COMMAND-ARGV inside macOS Terminal via `osascript'."
  (let* ((shell-cmd (mapconcat #'shell-quote-argument command-argv " "))
         (escaped (replace-regexp-in-string
                   "\"" "\\\\\""
                   (replace-regexp-in-string "\\\\" "\\\\\\\\" shell-cmd)))
         (script (format "tell application %S\nactivate\ndo script \"%s\"\nend tell"
                         opwx-macos-terminal escaped)))
    (opwx-launch-detached (list "osascript" "-e" script))))

;;; OS Default Program

(defun opwx-macos-set-os-default (app file type-keys &optional callback)
  "Set APP as the macOS default handler for FILE/TYPE-KEYS using `duti'."
  (let* ((duti (executable-find opwx-macos-duti-executable))
         (bundle-id (opwx-app-bundle-id app))
         (uti (cadr (assq :uti type-keys)))
         (ext (cadr (assq :ext type-keys)))
         (target-type (or uti (and ext (concat "." ext)))))
    (cond
     ((null duti)
      (let ((msg "opwx: Install `duti' (e.g. `brew install duti') to change macOS system defaults"))
        (message "%s" msg)
        (when callback (funcall callback nil msg))))
     ((null bundle-id)
      (let ((msg (format "opwx: App `%s' has no macOS bundle identifier" (opwx-app-name app))))
        (message "%s" msg)
        (when callback (funcall callback nil msg))))
     ((null target-type)
      (let ((msg (format "opwx: Cannot determine UTI or extension for `%s'" file)))
        (message "%s" msg)
        (when callback (funcall callback nil msg))))
     (t
      (opwx-run-process-async
       "macos-duti"
       (list duti "-s" bundle-id target-type "all")
       (lambda (status output)
         (if (eql status 0)
             (progn
               (message "opwx: macOS default for %s set to %s" target-type (opwx-app-name app))
               (when callback (funcall callback t output)))
           (message "opwx: duti failed (%s): %s" status (string-trim output))
           (when callback (funcall callback nil output)))))))))

(opwx-backend-register
 :macos
 (list :discover-async #'opwx-macos-discover-async
       :file-types #'opwx-macos-file-types
       :open-default #'opwx-macos-open-default
       :open-with-app #'opwx-macos-open-with-app
       :open-directory #'opwx-macos-open-directory
       :open-terminal #'opwx-macos-open-terminal
       :open-terminal-command #'opwx-macos-open-terminal-command
       :set-os-default #'opwx-macos-set-os-default))

(provide 'opwx-macos)
;;; opwx-macos.el ends here
