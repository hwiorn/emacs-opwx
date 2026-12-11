;;; opwx-core.el --- Core data model, caching, defaults, and launcher for opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee

;; Author: Tim Lee <hwiorn@gmail.com>
;; Keywords: files, processes, tools

;;; Commentary:

;; Core data structures, universal target resolution, persistent disk cache
;; and user default/custom-app configuration, non-blocking async execution,
;; and safe detached process launching for `emacs-opwx'.

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(declare-function dired-get-marked-files "dired")
(declare-function dired-get-filename "dired")

(defgroup opwx nil
  "Open files with external applications across macOS, Linux, and Windows."
  :group 'files
  :prefix "opwx-")

(defcustom opwx-cache-file
  (locate-user-emacs-file "opwx/cache.eld")
  "File path used to persist discovered OS applications."
  :type 'file
  :group 'opwx)

(defcustom opwx-config-file
  (locate-user-emacs-file "opwx/config.eld")
  "File path used to persist user defaults and custom applications."
  :type 'file
  :group 'opwx)

(defcustom opwx-cache-ttl 86400
  "Time-to-live in seconds before background cache refresh is triggered."
  :type 'integer
  :group 'opwx)

(defcustom opwx-debug nil
  "When non-nil, log diagnostic messages to `*opwx-log*'."
  :type 'boolean
  :group 'opwx)

(defconst opwx-cache-schema-version 1
  "Schema version for `opwx-cache-file'.")

(defconst opwx-config-schema-version 1
  "Schema version for `opwx-config-file'.")

(cl-defstruct (opwx-app (:constructor opwx-app-create))
  "Descriptor for an external application or built-in action."
  (id nil :type (or null string))
  (name "" :type string)
  (command nil :type list)
  (path nil :type (or null string))
  (types nil :type list)
  (source :custom :type symbol)
  (terminal nil :type boolean)
  (desktop-file nil :type (or null string))
  (bundle-id nil :type (or null string))
  (icon nil :type (or null string)))

(defvar opwx--apps nil
  "List of discovered OS `opwx-app' structs.")

(defvar opwx--cache-timestamp nil
  "Float epoch timestamp when `opwx--apps' was last populated.")

(defvar opwx--defaults nil
  "Alist mapping type keys like `(:ext \"pdf\")' to `opwx-app' structs.")

(defvar opwx--custom-apps nil
  "List of user-defined or edited `opwx-app' structs.")

(defvar opwx--config-loaded nil
  "Non-nil once `opwx-config-file' has been loaded in this session.")

(defvar opwx--refresh-in-progress nil
  "Non-nil while an asynchronous discovery process is running.")

(defvar opwx--refresh-hooks nil
  "Functions called with zero arguments when async discovery completes.")

(defun opwx-log (fmt &rest args)
  "Write formatted diagnostic message FMT with ARGS when `opwx-debug' is non-nil."
  (when opwx-debug
    (with-current-buffer (get-buffer-create "*opwx-log*")
      (goto-char (point-max))
      (insert (format-time-string "[%H:%M:%S] ")
              (apply #'format fmt args)
              "\n"))))

;;; Serialization helpers

(defun opwx--app-to-plist (app)
  "Serialize `opwx-app' APP into a readable plist."
  (list :id (opwx-app-id app)
        :name (opwx-app-name app)
        :command (opwx-app-command app)
        :path (opwx-app-path app)
        :types (opwx-app-types app)
        :source (opwx-app-source app)
        :terminal (opwx-app-terminal app)
        :desktop-file (opwx-app-desktop-file app)
        :bundle-id (opwx-app-bundle-id app)
        :icon (opwx-app-icon app)))

(defun opwx--plist-to-app (plist)
  "Deserialize PLIST into an `opwx-app' struct."
  (opwx-app-create
   :id (plist-get plist :id)
   :name (or (plist-get plist :name) "")
   :command (plist-get plist :command)
   :path (plist-get plist :path)
   :types (plist-get plist :types)
   :source (or (plist-get plist :source) :custom)
   :terminal (plist-get plist :terminal)
   :desktop-file (plist-get plist :desktop-file)
   :bundle-id (plist-get plist :bundle-id)
   :icon (plist-get plist :icon)))

(defun opwx--write-eld (file data)
  "Atomically write Lisp DATA to FILE."
  (let ((dir (file-name-directory file)))
    (when (and dir (not (file-directory-p dir)))
      (make-directory dir t)))
  (let ((tmp (concat file ".tmp")))
    (with-temp-file tmp
      (let ((print-length nil)
            (print-level nil))
        (prin1 data (current-buffer))
        (insert "\n")))
    (rename-file tmp file t)))

(defun opwx--read-eld (file)
  "Read Lisp data from FILE, or return nil if missing or unreadable."
  (when (and file (file-readable-p file))
    (condition-case err
        (with-temp-buffer
          (insert-file-contents file)
          (goto-char (point-min))
          (read (current-buffer)))
      (error
       (opwx-log "Failed to read %s: %S" file err)
       nil))))

;;; Cache persistence

(defun opwx-cache-save ()
  "Persist `opwx--apps' and timestamp to `opwx-cache-file'."
  (setq opwx--cache-timestamp (float-time))
  (opwx--write-eld
   opwx-cache-file
   (list :version opwx-cache-schema-version
         :timestamp opwx--cache-timestamp
         :system-type system-type
         :apps (mapcar #'opwx--app-to-plist opwx--apps))))

(defun opwx-cache-load ()
  "Load discovered apps from `opwx-cache-file'.
Return non-nil if a valid cache was loaded."
  (let ((data (opwx--read-eld opwx-cache-file)))
    (when (and (listp data)
               (eql (plist-get data :version) opwx-cache-schema-version)
               (eq (plist-get data :system-type) system-type))
      (setq opwx--cache-timestamp (plist-get data :timestamp)
            opwx--apps (mapcar #'opwx--plist-to-app (plist-get data :apps)))
      t)))

(defun opwx-cache-stale-p ()
  "Return non-nil if the in-memory cache is missing or older than `opwx-cache-ttl'."
  (or (null opwx--cache-timestamp)
      (null opwx--apps)
      (> (- (float-time) opwx--cache-timestamp) opwx-cache-ttl)))

;;; Config persistence (user defaults + custom apps)

(defun opwx-config-save ()
  "Persist `opwx--defaults' and `opwx--custom-apps' to `opwx-config-file'."
  (opwx--write-eld
   opwx-config-file
   (list :version opwx-config-schema-version
         :defaults (mapcar (lambda (pair)
                             (cons (car pair) (opwx--app-to-plist (cdr pair))))
                           opwx--defaults)
         :custom-apps (mapcar #'opwx--app-to-plist opwx--custom-apps))))

(defun opwx-config-load (&optional force)
  "Load user defaults and custom apps from `opwx-config-file'.
When FORCE is non-nil, reload even if already loaded."
  (when (or force (not opwx--config-loaded))
    (let ((data (opwx--read-eld opwx-config-file)))
      (when (and (listp data)
                 (eql (plist-get data :version) opwx-config-schema-version))
        (setq opwx--defaults
              (mapcar (lambda (pair)
                        (cons (car pair) (opwx--plist-to-app (cdr pair))))
                      (plist-get data :defaults))
              opwx--custom-apps
              (mapcar #'opwx--plist-to-app (plist-get data :custom-apps)))))
    (setq opwx--config-loaded t)))

(defun opwx-config-get-default (type-key)
  "Return the persistent default `opwx-app' for TYPE-KEY, or nil."
  (cdr (assoc type-key opwx--defaults)))

(defun opwx-config-find-default (type-keys)
  "Return the first persistent default `opwx-app' matching any key in TYPE-KEYS."
  (cl-loop for key in type-keys
           for hit = (opwx-config-get-default key)
           when hit return hit))

(defun opwx-config-set-default (type-key app)
  "Set APP as the persistent `opwx' default for TYPE-KEY and save config."
  (setq opwx--defaults
        (cons (cons type-key app)
              (cl-remove type-key opwx--defaults :key #'car :test #'equal)))
  (opwx-config-save)
  app)

(defun opwx-config-unset-default (type-key)
  "Remove persistent `opwx' default for TYPE-KEY and save config."
  (setq opwx--defaults
        (cl-remove type-key opwx--defaults :key #'car :test #'equal))
  (opwx-config-save))

(defun opwx-config-upsert-custom-app (app)
  "Insert or replace custom APP by id, sync matching defaults, and save config."
  (let ((id (or (opwx-app-id app)
                (format "custom:%s" (downcase (replace-regexp-in-string
                                               "[^a-zA-Z0-9._-]+" "-"
                                               (opwx-app-name app)))))))
    (setf (opwx-app-id app) id)
    (setq opwx--custom-apps
          (cons app (cl-remove id opwx--custom-apps
                               :key #'opwx-app-id :test #'equal)))
    ;; Keep any persistent defaults pointing to the same app id in sync
    (setq opwx--defaults
          (mapcar (lambda (pair)
                    (if (equal (opwx-app-id (cdr pair)) id)
                        (cons (car pair) app)
                      pair))
                  opwx--defaults))
    (opwx-config-save)
    app))

(defun opwx-config-delete-custom-app (app-id)
  "Delete custom app with APP-ID and save config."
  (setq opwx--custom-apps
        (cl-remove app-id opwx--custom-apps :key #'opwx-app-id :test #'equal))
  (opwx-config-save))

(defun opwx-all-apps ()
  "Return merged list of custom apps (taking precedence by id) and discovered apps."
  (let ((custom-ids (mapcar #'opwx-app-id opwx--custom-apps)))
    (append opwx--custom-apps
            (cl-remove-if (lambda (app)
                            (member (opwx-app-id app) custom-ids))
                          opwx--apps))))

;;; Matching

(defun opwx--normalize-type-token (token)
  "Normalize type string TOKEN for case-insensitive comparison."
  (downcase (string-trim (or token ""))))

(defun opwx-app-matches-p (app type-key)
  "Return non-nil if APP supports TYPE-KEY.
TYPE-KEY is a pair such as `(:ext \"pdf\")' or `(:mime \"application/pdf\")'."
  (let* ((kind (car type-key))
         (val (opwx--normalize-type-token (cadr type-key)))
         (dot-ext (when (eq kind :ext)
                    (if (string-prefix-p "." val) val (concat "." val))))
         (bare-ext (when (eq kind :ext)
                     (string-remove-prefix "." val))))
    (cl-some
     (lambda (raw)
       (let ((tok (opwx--normalize-type-token raw)))
         (cond
          ((member tok '("*" ".*" "*/*" "public.item" "public.data" "public.content")) t)
          ((eq kind :ext)
           (or (equal tok dot-ext)
               (equal tok bare-ext)))
          ((or (eq kind :mime) (eq kind :uti))
           (or (equal tok val)
               (and (string-suffix-p "/*" tok)
                    (string-prefix-p (substring tok 0 (1- (length tok))) val))))
          (t (equal tok val)))))
     (opwx-app-types app))))

(defun opwx-app-matches-any-p (app type-keys)
  "Return non-nil if APP matches any specific (non-wildcard) key in TYPE-KEYS."
  (cl-some
   (lambda (raw)
     (let ((tok (opwx--normalize-type-token raw)))
       (and (not (member tok '("*" ".*" "*/*" "public.item" "public.data" "public.content")))
            (cl-some (lambda (tk)
                       (let* ((kind (car tk))
                              (val (opwx--normalize-type-token (cadr tk)))
                              (dot-ext (when (eq kind :ext)
                                         (if (string-prefix-p "." val) val (concat "." val))))
                              (bare-ext (when (eq kind :ext)
                                          (string-remove-prefix "." val))))
                         (cond
                          ((eq kind :ext) (or (equal tok dot-ext) (equal tok bare-ext)))
                          ((or (eq kind :mime) (eq kind :uti))
                           (or (equal tok val)
                               (and (string-suffix-p "/*" tok)
                                    (string-prefix-p (substring tok 0 (1- (length tok))) val))))
                          (t (equal tok val)))))
                     type-keys))))
   (opwx-app-types app)))

;;; Universal target resolution

(defun opwx-resolve-targets (&optional files)
  "Resolve target file path(s) as a non-empty list of expanded file names.
When FILES is a string, wrap it in a list.  When FILES is a list of strings,
expand each.  When FILES is nil, inspect the current buffer:
1. Dired buffer -> marked files or file at point.
2. Regular file buffer -> `buffer-file-name'.
3. Filename at point if it exists on disk.
4. Fallback -> `default-directory'."
  (cond
   ((stringp files) (list (expand-file-name files)))
   ((and (listp files) (consp files))
    (mapcar #'expand-file-name files))
   ((derived-mode-p 'dired-mode)
    (let ((marked (and (fboundp 'dired-get-marked-files)
                       (dired-get-marked-files nil nil nil nil t))))
      (cond
       ((and (consp marked) (not (eq (car marked) t)))
        (mapcar #'expand-file-name marked))
       ((and (consp marked) (eq (car marked) t))
        (list (expand-file-name (cadr marked))))
       ((fboundp 'dired-get-filename)
        (list (expand-file-name (or (dired-get-filename nil t) default-directory))))
       (t (list (expand-file-name default-directory))))))
   (buffer-file-name
    (list (expand-file-name buffer-file-name)))
   (t
    (let ((at-point (thing-at-point 'filename t)))
      (if (and at-point (file-exists-p (expand-file-name at-point)))
          (list (expand-file-name at-point))
        (list (expand-file-name default-directory)))))))

(defun opwx-target-directory (files)
  "Return the directory containing the first path in FILES."
  (let ((first (car (opwx-resolve-targets files))))
    (cond
     ((file-remote-p first)
      (if (directory-name-p first)
          first
        (or (file-name-directory first) first)))
     ((file-directory-p first)
      (file-name-as-directory first))
     (t
      (file-name-directory first)))))

(defun opwx-file-extension-key (file)
  "Return `(:ext EXT)' key for FILE if it has an extension, else nil."
  (let ((ext (file-name-extension file)))
    (when (and ext (not (string-empty-p ext)))
      (list :ext (downcase ext)))))

;;; Async & detached process helpers

(defun opwx-run-process-async (name command callback &optional default-dir)
  "Run COMMAND (argv list) asynchronously without freezing Emacs.
NAME is the process name.  CALLBACK is called with `(EXIT-STATUS STDOUT-STRING)'
when the process finishes.  Optional DEFAULT-DIR sets `default-directory'."
  (let* ((buf (generate-new-buffer (format " *opwx-async-%s*" name)))
         (default-directory (or default-dir default-directory)))
    (opwx-log "Async start [%s]: %S" name command)
    (make-process
     :name (format "opwx-%s" name)
     :buffer buf
     :command command
     :connection-type 'pipe
     :noquery t
     :sentinel
     (lambda (proc _event)
       (when (memq (process-status proc) '(exit signal))
         (let ((status (process-exit-status proc))
               (output (when (buffer-live-p buf)
                         (with-current-buffer buf
                           (buffer-string)))))
           (when (buffer-live-p buf)
             (kill-buffer buf))
           (opwx-log "Async done [%s] status=%s bytes=%d"
                     name status (length (or output "")))
           (when callback
             (funcall callback status (or output "")))))))))

(defun opwx-expand-command-argv (argv files)
  "Expand `%f' / `%F' / `%u' / `%U' placeholders in ARGV for FILES.
If no placeholder appears, append FILES to ARGV."
  (let ((result nil)
        (used nil)
        (first (car files)))
    (dolist (tok argv)
      (cond
       ((member tok '("%f" "%u"))
        (setq used t)
        (when first (push first result)))
       ((member tok '("%F" "%U"))
        (setq used t)
        (dolist (f files) (push f result)))
       ((member tok '("%i" "%c" "%k" "%d" "%D" "%n" "%N" "%v" "%m"))
        nil)
       (t (push tok result))))
    (setq result (nreverse result))
    (if (or used (null files))
        result
      (append result files))))

(defun opwx-launch-detached (command &optional working-dir)
  "Launch external COMMAND (argv list) asynchronously and detached from Emacs.
Never uses shell string interpolation.  WORKING-DIR sets `default-directory'.
Returns the created process object."
  (unless (and (listp command) (stringp (car command)))
    (user-error "opwx: Invalid command argv: %S" command))
  (let* ((default-directory (or (and working-dir (file-directory-p working-dir) working-dir)
                                default-directory))
         (argv (if (and (eq system-type 'gnu/linux)
                        (executable-find "setsid"))
                   (cons "setsid" (cons "-f" command))
                 command))
         (process-connection-type nil))
    (opwx-log "Launch detached: %S (dir=%s)" argv default-directory)
    (make-process
     :name (format "opwx-launch-%s" (file-name-nondirectory (car command)))
     :buffer nil
     :command argv
     :connection-type 'pipe
     :noquery t)))

(provide 'opwx-core)
;;; opwx-core.el ends here
