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

(defcustom opwx-confirm-trash t
  "When non-nil, ask for confirmation before moving files to Trash."
  :type 'boolean
  :group 'opwx)

(defcustom opwx-docker-executable "docker"
  "Docker or Podman CLI executable used for running scripts in containers."
  :type 'string
  :group 'opwx)

(defcustom opwx-custom-apps nil
  "Declarative list of custom external commands and Emacs internal handlers.
Each element is a plist supporting:
  :id       Optional unique string id
  :name     Display name (string, required)
  :types    List of extensions/MIMEs/UTIs (default `(\".*\")')
  :command  External command argv list, e.g. `(\"zathura\" \"%F\")'
  :mode     Emacs major mode symbol to invoke inside Emacs, e.g. `pdf-view-mode'
  :fn       Emacs function symbol or lambda taking FILE, e.g. `eww-open-file'
  :path     Optional path for jump action
  :terminal Non-nil to run external command inside an external terminal."
  :type '(repeat plist)
  :group 'opwx)

(defvar opwx--inhibit-find-file nil
  "Dynamically bound to non-nil to bypass `opwx-mode' interception.")

(defcustom opwx-docker-script-runners
  '(("py"   :image "python:3-slim"   :command ("python3"))
    ("js"   :image "node:lts-alpine" :command ("node"))
    ("mjs"  :image "node:lts-alpine" :command ("node"))
    ("ts"   :image "oven/bun:alpine" :command ("bun" "run"))
    ("rb"   :image "ruby:3-slim"     :command ("ruby"))
    ("sh"   :image "alpine:latest"   :command ("sh"))
    ("bash" :image "bash:latest"     :command ("bash"))
    ("go"   :image "golang:alpine"   :command ("go" "run"))
    ("pl"   :image "perl:slim"       :command ("perl"))
    ("php"  :image "php:cli-alpine"  :command ("php")))
  "Alist mapping script file extensions to Docker runner plists."
  :type '(repeat (cons string plist))
  :group 'opwx)

(defvar opwx--trash-history nil
  "Stack of trashed file batches for `opwx-trash-undo'.
Each entry is a list of `(:orig ORIG-PATH :trashed TRASH-PATH :info INFO-PATH)'.")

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

(defun opwx--custom-plist-to-app (plist)
  "Convert a declarative `opwx-custom-apps' PLIST into an `opwx-app' struct."
  (let* ((name (or (plist-get plist :name) "Custom"))
         (mode (plist-get plist :mode))
         (fn (plist-get plist :fn))
         (cmd (plist-get plist :command))
         (is-emacs (or mode fn))
         (slug (downcase (replace-regexp-in-string "[^a-zA-Z0-9._-]+" "-" name)))
         (id (or (plist-get plist :id)
                 (format "%s:%s" (if is-emacs "emacs" "custom") slug)))
         (command (cond
                   (mode (list :emacs-mode mode))
                   (fn (list :emacs-fn fn))
                   ((stringp cmd) (split-string-and-unquote cmd))
                   (t cmd))))
    (opwx-app-create
     :id id
     :name name
     :command command
     :path (or (plist-get plist :path)
               (cond (mode (format "Emacs mode: %s" mode))
                     (fn (format "Emacs fn: %s" (if (symbolp fn) fn "<lambda>")))))
     :types (or (plist-get plist :types) '(".*"))
     :source (if is-emacs :emacs :custom)
     :terminal (and (plist-get plist :terminal) t))))

(defun opwx-app-emacs-p (app)
  "Return non-nil if `opwx-app' APP opens files inside Emacs itself."
  (and (opwx-app-p app)
       (or (eq (opwx-app-source app) :emacs)
           (memq (car (opwx-app-command app))
                 '(:builtin-emacs :emacs-mode :emacs-fn)))))

(defun opwx-open-in-emacs (files &optional mode fn)
  "Open FILES directly inside Emacs, bypassing `opwx-mode'.
When FN is non-nil, call `(funcall FN file)' for each file.
Otherwise open with `find-file' and, if MODE is non-nil, activate MODE."
  (let ((targets (opwx-resolve-targets files))
        (opwx--inhibit-find-file t))
    (dolist (f targets)
      (cond
       (fn
        (unless (functionp fn)
          (user-error "opwx: Emacs handler function `%S' is not callable" fn))
        (funcall fn f))
       (t
        (find-file f)
        (when mode
          (unless (fboundp mode)
            (user-error "opwx: Emacs mode `%S' is not available" mode))
          (funcall mode)))))))

(defun opwx-all-apps ()
  "Return merged list of interactive custom apps, `opwx-custom-apps', and OS apps."
  (let* ((decl (mapcar #'opwx--custom-plist-to-app opwx-custom-apps))
         (seen (make-hash-table :test #'equal))
         (result nil))
    (dolist (list-src (list opwx--custom-apps decl opwx--apps))
      (dolist (app list-src)
        (let ((id (opwx-app-id app)))
          (unless (and id (gethash id seen))
            (when id (puthash id t seen))
            (push app result)))))
    (nreverse result)))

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

(defun opwx-command-single-file-p (argv)
  "Return non-nil if ARGV uses a single-file placeholder (`%f'/`%u'/`%1').
Returns nil when multi-file placeholders (`%F'/`%U'/`%*') are present."
  (and (listp argv)
       (not (cl-some (lambda (tok) (member tok '("%F" "%U" "%*"))) argv))
       (cl-some (lambda (tok) (member tok '("%f" "%u" "%1" "%L" "%l" "%V" "%v"))) argv)))

(defun opwx--trash-files-dir ()
  "Return the local OS Trash files directory used for undo tracking, or nil."
  (cond
   ((and (bound-and-true-p trash-directory) (file-directory-p trash-directory))
    (expand-file-name trash-directory))
   ((eq system-type 'darwin)
    (let ((d (expand-file-name "~/.Trash")))
      (when (file-directory-p d) d)))
   ((eq system-type 'gnu/linux)
    (let* ((xdg (or (getenv "XDG_DATA_HOME") (expand-file-name "~/.local/share")))
           (d (expand-file-name "Trash/files" xdg)))
      (when (file-directory-p d) d)))
   (t nil)))

(defun opwx--safe-directory-files (dir)
  "List entries in DIR, returning nil gracefully on permission errors (macOS TCC)."
  (when (and dir (file-directory-p dir))
    (condition-case nil
        (directory-files dir nil nil t)
      (file-error nil))))

(defun opwx--locate-trashed-file (orig-path trash-dir before-entries)
  "Locate the trashed path in TRASH-DIR corresponding to ORIG-PATH."
  (when-let* ((after (opwx--safe-directory-files trash-dir)))
    (let* ((base (file-name-nondirectory (directory-file-name orig-path)))
           (added (cl-set-difference after (or before-entries '()) :test #'equal))
           (direct (expand-file-name base trash-dir)))
      (cond
       ((= (length added) 1)
        (expand-file-name (car added) trash-dir))
       ((cl-find-if (lambda (name) (string-prefix-p (file-name-sans-extension base) name)) added)
        (expand-file-name
         (cl-find-if (lambda (name) (string-prefix-p (file-name-sans-extension base) name)) added)
         trash-dir))
       ((file-exists-p direct) direct)
       (t nil)))))

(defun opwx-move-to-trash (files)
  "Move local FILES (one or more paths) to the OS Trash / Recycle Bin.
Records each moved file in `opwx--trash-history' so `opwx-trash-undo' can
restore them.  Prompts when `opwx-confirm-trash' is non-nil."
  (let* ((targets (opwx-resolve-targets files))
         (count (length targets))
         (label (if (> count 1)
                    (format "%d files (%s, ...)" count (file-name-nondirectory (car targets)))
                  (file-name-nondirectory (car targets)))))
    (when (or (not opwx-confirm-trash)
              (yes-or-no-p (format "Move %s to Trash? " label)))
      (let ((moved 0)
            (batch nil)
            (trash-dir (opwx--trash-files-dir)))
        (dolist (f targets)
          (cond
           ((file-remote-p f)
            (user-error "opwx: Moving remote TRAMP file `%s' to local Trash is not supported" f))
           ((not (file-exists-p f))
            (opwx-log "Trash skipped missing file: %s" f))
           (t
            (let ((before (opwx--safe-directory-files trash-dir)))
              (move-file-to-trash f)
              (let* ((trashed (opwx--locate-trashed-file f trash-dir before))
                     (info (when (and trashed (eq system-type 'gnu/linux))
                             (let* ((xdg (or (getenv "XDG_DATA_HOME")
                                             (expand-file-name "~/.local/share")))
                                    (cand (expand-file-name
                                           (concat (file-name-nondirectory trashed) ".trashinfo")
                                           (expand-file-name "Trash/info" xdg))))
                               (when (file-exists-p cand) cand)))))
                (push (list :orig f :trashed trashed :info info) batch))
              (setq moved (1+ moved))))))
        (when batch
          (push (nreverse batch) opwx--trash-history))
        (message "opwx: Moved %d file(s) to Trash (undo with `opwx-trash-undo')" moved)
        moved))))

(defun opwx-trash-undo ()
  "Restore the most recently trashed file batch from `opwx--trash-history'."
  (interactive)
  (unless opwx--trash-history
    (user-error "opwx: No trashed files in undo history"))
  (let ((batch (pop opwx--trash-history))
        (restored 0))
    (dolist (entry batch)
      (let ((orig (plist-get entry :orig))
            (trashed (plist-get entry :trashed))
            (info (plist-get entry :info)))
        (cond
         ((or (null trashed) (not (file-exists-p trashed)))
          (message "opwx: Cannot restore `%s' (not found in Trash)" orig))
         ((and (file-exists-p orig)
               (not (yes-or-no-p (format "Overwrite existing `%s'? " orig))))
          nil)
         (t
          (let ((parent (file-name-directory (directory-file-name orig))))
            (when (and parent (not (file-directory-p parent)))
              (make-directory parent t)))
          (rename-file trashed orig t)
          (when (and info (file-exists-p info))
            (ignore-errors (delete-file info)))
          (setq restored (1+ restored))))))
    (message "opwx: Restored %d file(s) from Trash" restored)
    restored))

;;; Script execution in Docker

(defun opwx-docker-script-runner-for (file)
  "Return Docker runner plist for script FILE based on extension, or nil."
  (let ((ext (file-name-extension file)))
    (when ext
      (cdr (assoc (downcase ext) opwx-docker-script-runners)))))

(defun opwx-docker-build-script-argv (file &optional image command)
  "Build `docker run' argv to execute script FILE inside a container."
  (let* ((expanded (expand-file-name file))
         (runner (opwx-docker-script-runner-for expanded))
         (img (or image (plist-get runner :image)
                  (user-error "opwx: No Docker runner configured for `%s'"
                              (file-name-nondirectory expanded))))
         (cmd (or command (plist-get runner :command)))
         (host-dir (directory-file-name (file-name-directory expanded)))
         (script-in-container (concat "/work/" (file-name-nondirectory expanded))))
    (append (list opwx-docker-executable "run" "--rm"
                  "-v" (format "%s:/work" host-dir)
                  "-w" "/work"
                  img)
            cmd
            (list script-in-container))))

(defun opwx-docker-run-script (files &optional image command)
  "Execute script FILES inside Docker asynchronously, showing output buffer."
  (let* ((targets (opwx-resolve-targets files))
         (buf (get-buffer-create "*opwx-docker*")))
    (with-current-buffer buf
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert (format "=== opwx Docker Script Runner (%s) ===\n"
                        (format-time-string "%H:%M:%S")))))
    (display-buffer buf)
    (dolist (f targets)
      (let ((argv (opwx-docker-build-script-argv f image command)))
        (with-current-buffer buf
          (goto-char (point-max))
          (insert (format "$ %s\n" (mapconcat #'shell-quote-argument argv " "))))
        (make-process
         :name (format "opwx-docker-%s" (file-name-nondirectory f))
         :buffer buf
         :command argv
         :connection-type 'pipe
         :noquery t
         :sentinel
         (lambda (proc event)
           (when (memq (process-status proc) '(exit signal))
             (when (buffer-live-p buf)
               (with-current-buffer buf
                 (goto-char (point-max))
                 (insert (format "\n[Finished: %s]\n" (string-trim event))))))))))))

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
  "Launch external COMMAND (argv list) detached with `/dev/null' stdio.
Never uses shell string interpolation.  WORKING-DIR sets `default-directory'.
Uses `call-process' with destination `0' (fire-and-forget) plus `setsid' on
Linux so child GUI apps leave zero open pipes, zero entries in `process-list',
zero zombie processes, and survive Emacs exit."
  (unless (and (listp command) (stringp (car command)))
    (user-error "opwx: Invalid command argv: %S" command))
  (let* ((default-directory (or (and working-dir (file-directory-p working-dir) working-dir)
                                default-directory))
         (argv (if (and (eq system-type 'gnu/linux)
                        (executable-find "setsid"))
                   (cons "setsid" command)
                 command)))
    (opwx-log "Launch detached: %S (dir=%s)" argv default-directory)
    (apply #'call-process (car argv) nil 0 nil (cdr argv))))

(provide 'opwx-core)
;;; opwx-core.el ends here
