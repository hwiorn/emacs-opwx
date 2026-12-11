;;; opwx-linux.el --- Linux backend (XDG, Flatpak, AppImage, Docker) for opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee

;; Author: Tim Lee <hwiorn@gmail.com>
;; Keywords: files, processes, tools

;;; Commentary:

;; Pure Emacs Lisp Linux backend for `emacs-opwx'.
;; Supports:
;; - Freedesktop XDG `.desktop' files (KDE, GNOME/Nautilus, XFCE, etc.)
;; - Flatpak exported desktop entries & `flatpak run'
;; - Executable `*.AppImage' discovery
;; - Docker application profiles with automatic host directory bind-mounting
;; - Async `xdg-mime default' OS default program assignment

;;; Code:

(require 'cl-lib)
(require 'seq)
(require 'subr-x)
(require 'url-util)
(require 'opwx-core)
(require 'opwx-backend)

(defcustom opwx-linux-terminal nil
  "Preferred terminal executable on Linux (nil auto-detects).
Examples: \"konsole\", \"gnome-terminal\", \"kitty\", \"alacritty\", \"wezterm\"."
  :type '(choice (const :tag "Auto-detect" nil) string)
  :group 'opwx)

(defcustom opwx-linux-desktop-directories
  '("~/.local/share/applications"
    "/usr/local/share/applications"
    "/usr/share/applications"
    "~/.local/share/flatpak/exports/share/applications"
    "/var/lib/flatpak/exports/share/applications"
    "/var/lib/snapd/desktop/applications")
  "Directories scanned for `.desktop' files (including Flatpak/Snap exports)."
  :type '(repeat directory)
  :group 'opwx)

(defcustom opwx-linux-appimage-directories
  '("~/Applications" "~/.local/bin" "~/AppImages")
  "Directories scanned for executable `*.AppImage' files."
  :type '(repeat directory)
  :group 'opwx)

(defcustom opwx-linux-docker-executable "docker"
  "Docker (or Podman-compatible) CLI executable."
  :type 'string
  :group 'opwx)

(defcustom opwx-linux-docker-apps nil
  "List of Docker application profile plists.
Each plist supports:
  :id         Optional unique string id
  :name       Display name (string, required)
  :image      Docker image name (string, required)
  :mount      Container mount point for host file directory (default \"/work\")
  :types      List of extensions or MIME types (default `(\".*\")')
  :extra-args Extra arguments passed to `docker run' (list of strings)
  :command    Optional command/args inside the container (list of strings)
  :gui        When non-nil, forward DISPLAY / X11 socket."
  :type '(repeat plist)
  :group 'opwx)

;;; Tokenizing & Freedesktop Exec field-code expansion

(defun opwx-linux--split-exec (exec-string)
  "Split Freedesktop Exec EXEC-STRING into argv tokens respecting quotes."
  (let ((i 0)
        (len (length exec-string))
        (tokens nil)
        (buf nil)
        (quote-char nil))
    (while (< i len)
      (let ((ch (aref exec-string i)))
        (cond
         (quote-char
          (cond
           ((and (eql ch ?\\) (< (1+ i) len))
            (setq i (1+ i))
            (push (aref exec-string i) buf))
           ((eql ch quote-char)
            (setq quote-char nil))
           (t (push ch buf))))
         ((memq ch '(?\" ?\'))
          (setq quote-char ch))
         ((and (eql ch ?\\) (< (1+ i) len))
          (setq i (1+ i))
          (push (aref exec-string i) buf))
         ((memq ch '(?\s ?\t))
          (when buf
            (push (apply #'string (nreverse buf)) tokens)
            (setq buf nil)))
         (t (push ch buf))))
      (setq i (1+ i)))
    (when buf
      (push (apply #'string (nreverse buf)) tokens))
    (nreverse tokens)))

(defun opwx-linux--file-to-uri (file)
  "Convert local path FILE into a RFC-3986 `file://' URI."
  (concat "file://" (url-hexify-string (expand-file-name file)
                                       url-path-allowed-chars)))

(defun opwx-linux-expand-exec (argv files &optional app-name desktop-path)
  "Expand Freedesktop field codes in ARGV for FILES.
Handles %f, %F, %u, %U, %c, %k, %%, and strips deprecated %i/%d/%D/%n/%N/%v/%m.
If no file placeholder appears in ARGV, append FILES at the end."
  (let ((result nil)
        (used-files nil)
        (first-file (car files)))
    (dolist (tok argv)
      (cond
       ((equal tok "%f")
        (setq used-files t)
        (when first-file (push first-file result)))
       ((equal tok "%F")
        (setq used-files t)
        (dolist (f files) (push f result)))
       ((equal tok "%u")
        (setq used-files t)
        (when first-file (push (opwx-linux--file-to-uri first-file) result)))
       ((equal tok "%U")
        (setq used-files t)
        (dolist (f files) (push (opwx-linux--file-to-uri f) result)))
       ((equal tok "%c")
        (when app-name (push app-name result)))
       ((equal tok "%k")
        (when desktop-path (push desktop-path result)))
       ((member tok '("%i" "%d" "%D" "%n" "%N" "%v" "%m"))
        nil)
       ((string-match-p "%%" tok)
        (push (replace-regexp-in-string "%%" "%" tok t t) result))
       (t
        (push tok result))))
    (setq result (nreverse result))
    (if (or used-files (null files))
        result
      (append result files))))

;;; Pure Elisp .desktop parser

(defun opwx-linux-parse-desktop-string (content &optional file-path)
  "Parse Freedesktop `.desktop' CONTENT from FILE-PATH into an `opwx-app' or nil."
  (let ((in-entry nil)
        (type nil)
        (name nil)
        (exec-str nil)
        (icon nil)
        (mimes nil)
        (terminal nil)
        (no-display nil)
        (hidden nil)
        (flatpak-id nil))
    (dolist (raw-line (split-string (or content "") "\n"))
      (let ((line (string-trim raw-line)))
        (cond
         ((or (string-empty-p line) (string-prefix-p "#" line))
          nil)
         ((string-match "^\\[\\(.+\\)\\]$" line)
          (setq in-entry (equal (match-string 1 line) "Desktop Entry")))
         (in-entry
          (when (string-match "^\\([^=]+\\)=\\(.*\\)$" line)
            (let ((k (string-trim (match-string 1 line)))
                  (v (string-trim (match-string 2 line))))
              (pcase k
                ("Type" (setq type v))
                ("Name" (unless name (setq name v)))
                ("Exec" (setq exec-str v))
                ("Icon" (unless icon (setq icon v)))
                ("MimeType"
                 (setq mimes (split-string v ";" t "[ \t]+")))
                ("Terminal" (setq terminal (equal (downcase v) "true")))
                ("NoDisplay" (setq no-display (equal (downcase v) "true")))
                ("Hidden" (setq hidden (equal (downcase v) "true")))
                ("X-Flatpak" (setq flatpak-id v)))))))))
    (when (and (or (null type) (equal type "Application"))
               name exec-str
               (not no-display)
               (not hidden))
      (let* ((argv (opwx-linux--split-exec exec-str))
             (is-flatpak (or flatpak-id
                             (and file-path (string-match-p "/flatpak/exports/" file-path))
                             (and (car argv)
                                  (equal (file-name-nondirectory (car argv)) "flatpak"))))
             (desktop-base (and file-path (file-name-nondirectory file-path)))
             (id (cond
                  (flatpak-id (concat "flatpak:" flatpak-id))
                  (desktop-base (concat (if is-flatpak "flatpak:" "desktop:") desktop-base))
                  (t (concat "desktop:" (downcase name))))))
        (opwx-app-create
         :id id
         :name name
         :command argv
         :path file-path
         :types (or mimes '(".*"))
         :source (if is-flatpak :linux-flatpak :linux-desktop)
         :terminal terminal
         :desktop-file desktop-base
         :icon icon)))))

(defun opwx-linux-parse-desktop-file (file)
  "Read and parse `.desktop' FILE into an `opwx-app' struct or nil."
  (when (file-readable-p file)
    (condition-case err
        (with-temp-buffer
          (insert-file-contents file)
          (opwx-linux-parse-desktop-string (buffer-string) file))
      (error
       (opwx-log "Failed parsing %s: %S" file err)
       nil))))

(defun opwx-linux--effective-desktop-dirs ()
  "Return deduplicated `.desktop' directories including XDG_DATA_HOME/DIRS."
  (let ((dirs (copy-sequence opwx-linux-desktop-directories))
        (xdg-home (getenv "XDG_DATA_HOME"))
        (xdg-dirs (getenv "XDG_DATA_DIRS")))
    (when (and xdg-home (not (string-empty-p xdg-home)))
      (push (expand-file-name "applications" xdg-home) dirs))
    (when (and xdg-dirs (not (string-empty-p xdg-dirs)))
      (dolist (d (split-string xdg-dirs path-separator t))
        (setq dirs (append dirs (list (expand-file-name "applications" d))))))
    (delete-dups (mapcar #'expand-file-name dirs))))

(defun opwx-linux-discover-desktop-apps ()
  "Discover XDG `.desktop' and Flatpak exported applications in pure Elisp."
  (let ((seen (make-hash-table :test #'equal))
        (apps nil))
    (dolist (expanded (opwx-linux--effective-desktop-dirs))
      (when (file-directory-p expanded)
        (dolist (file (directory-files expanded t "\\.desktop\\'" t))
          (let ((base (file-name-nondirectory file)))
            (unless (gethash base seen)
              (when-let* ((app (opwx-linux-parse-desktop-file file)))
                (puthash base t seen)
                (push app apps)))))))
    (nreverse apps)))

;;; AppImage discovery

(defun opwx-linux-discover-appimages ()
  "Discover executable `*.AppImage' files in `opwx-linux-appimage-directories'."
  (let ((apps nil))
    (dolist (dir opwx-linux-appimage-directories)
      (let ((expanded (expand-file-name dir)))
        (when (file-directory-p expanded)
          (dolist (file (directory-files expanded t "\\.[Aa]pp[Ii]mage\\'" t))
            (when (and (file-regular-p file) (file-executable-p file))
              (let ((name (file-name-sans-extension (file-name-nondirectory file))))
                (push (opwx-app-create
                       :id (concat "appimage:" file)
                       :name name
                       :command (list file "%F")
                       :path file
                       :types '(".*")
                       :source :linux-appimage)
                      apps)))))))
    (nreverse apps)))

;;; Docker integration

(defun opwx-linux-docker-profile-to-app (profile)
  "Convert a Docker PROFILE plist from `opwx-linux-docker-apps' to an `opwx-app'."
  (let* ((name (plist-get profile :name))
         (image (plist-get profile :image))
         (id (or (plist-get profile :id)
                 (format "docker:%s" (downcase (replace-regexp-in-string
                                                "[^a-zA-Z0-9._-]+" "-" (or name image))))))
         (types (or (plist-get profile :types) '(".*"))))
    (opwx-app-create
     :id id
     :name (or name image)
     :command (list :docker profile)
     :path image
     :types types
     :source :linux-docker)))

(defun opwx-linux-discover-docker-apps ()
  "Return `opwx-app' entries for configured `opwx-linux-docker-apps'."
  (mapcar #'opwx-linux-docker-profile-to-app opwx-linux-docker-apps))

(defun opwx-linux-build-docker-argv (app files)
  "Build `docker run' argv for Docker APP mounting the directory of FILES."
  (let* ((profile (cadr (opwx-app-command app)))
         (image (plist-get profile :image))
         (mount (or (plist-get profile :mount) "/work"))
         (extra (plist-get profile :extra-args))
         (inner-cmd (plist-get profile :command))
         (gui (plist-get profile :gui))
         (targets (mapcar #'expand-file-name files))
         (host-dir (directory-file-name
                    (if (file-directory-p (car targets))
                        (car targets)
                      (file-name-directory (car targets)))))
         (mapped-files (mapcar (lambda (f)
                                 (if (file-directory-p f)
                                     mount
                                   (concat (file-name-as-directory mount)
                                           (file-name-nondirectory f))))
                               targets))
         (argv (list opwx-linux-docker-executable "run" "--rm"
                     "-v" (format "%s:%s" host-dir mount)
                     "-w" mount)))
    (when gui
      (let ((display (getenv "DISPLAY")))
        (when display
          (setq argv (append argv (list "-e" (concat "DISPLAY=" display)
                                        "-v" "/tmp/.X11-unix:/tmp/.X11-unix"))))))
    (when extra
      (setq argv (append argv extra)))
    (setq argv (append argv (list image)))
    (when inner-cmd
      (setq argv (append argv inner-cmd)))
    (append argv mapped-files)))

;;; Async discovery (XDG + Flatpak + AppImage + Docker)

(defun opwx-linux-discover-async (callback)
  "Discover Linux applications asynchronously (never freezing Emacs)."
  (let ((base-apps (append (opwx-linux-discover-desktop-apps)
                           (opwx-linux-discover-appimages)
                           (opwx-linux-discover-docker-apps))))
    (if (executable-find "flatpak")
        (opwx-run-process-async
         "linux-flatpak"
         '("flatpak" "list" "--app" "--columns=application,name")
         (lambda (status output)
           (let ((existing-ids (make-hash-table :test #'equal))
                 (extra nil))
             (dolist (a base-apps) (puthash (opwx-app-id a) t existing-ids))
             (when (eql status 0)
               (dolist (line (split-string output "\n" t))
                 (let* ((parts (split-string line "\t" t))
                        (app-id (car parts))
                        (app-name (or (cadr parts) app-id))
                        (full-id (concat "flatpak:" app-id)))
                   (when (and app-id (not (gethash full-id existing-ids)))
                     (puthash full-id t existing-ids)
                     (push (opwx-app-create
                            :id full-id
                            :name (format "%s (Flatpak)" app-name)
                            :command (list "flatpak" "run" app-id "%F")
                            :path app-id
                            :types '(".*")
                            :source :linux-flatpak)
                           extra)))))
             (funcall callback (append base-apps (nreverse extra))))))
      ;; Defer via zero-delay timer so contract stays consistently asynchronous
      (run-at-time 0 nil callback base-apps))))

;;; File type detection

(defun opwx-linux-file-types (file)
  "Detect MIME type and extension keys for FILE on Linux."
  (let ((keys nil)
        (ext (opwx-file-extension-key file)))
    (when ext (push ext keys))
    (cond
     ((and (file-exists-p file) (executable-find "xdg-mime"))
      (let ((mime (string-trim
                   (with-output-to-string
                     (call-process "xdg-mime" nil standard-output nil
                                   "query" "filetype" file)))))
        (when (and (not (string-empty-p mime)) (string-match-p "/" mime))
          (push (list :mime mime) keys))))
     ((and (file-exists-p file) (executable-find "file"))
      (let ((mime (string-trim
                   (with-output-to-string
                     (call-process "file" nil standard-output nil
                                   "--mime-type" "-b" file)))))
        (when (and (not (string-empty-p mime)) (string-match-p "/" mime))
          (push (list :mime mime) keys)))))
    (nreverse keys)))

;;; Terminal & Launchers

(defun opwx-linux--detect-terminal ()
  "Return the preferred or first available Linux terminal executable."
  (or opwx-linux-terminal
      (cl-find-if #'executable-find
                  '("x-terminal-emulator" "konsole" "gnome-terminal"
                    "kitty" "alacritty" "wezterm" "foot" "xfce4-terminal" "xterm"))))

(defun opwx-linux-open-default (files)
  "Open FILES with `xdg-open' asynchronously."
  (dolist (f files)
    (opwx-launch-detached (list "xdg-open" f) (opwx-target-directory (list f)))))

(defun opwx-linux-terminal-exec-argv (term command-argv)
  "Wrap COMMAND-ARGV so Linux terminal TERM executes it interactively."
  (let ((base (file-name-nondirectory term)))
    (cond
     ((member base '("gnome-terminal" "mate-terminal"))
      (append (list term "--") command-argv))
     ((equal base "wezterm")
      (append (list term "start" "--") command-argv))
     ((equal base "kitty")
      (cons term command-argv))
     (t
      (append (list term "-e") command-argv)))))

(defun opwx-linux-open-terminal-command (command-argv)
  "Launch COMMAND-ARGV inside the detected Linux terminal emulator."
  (let ((term (opwx-linux--detect-terminal)))
    (unless term (user-error "opwx: No terminal emulator found"))
    (opwx-launch-detached (opwx-linux-terminal-exec-argv term command-argv))))

(defun opwx-linux-open-with-app (app files)
  "Open FILES using Linux APP (Desktop, Flatpak, AppImage, Docker, or Custom).
Fans out per file when APP uses a single-file placeholder (`%f'/`%u')."
  (let ((batches (if (and (> (length files) 1)
                          (opwx-command-single-file-p (opwx-app-command app)))
                     (mapcar #'list files)
                   (list files))))
    (dolist (batch batches)
      (let* ((dir (opwx-target-directory batch))
             (argv (if (and (eq (opwx-app-source app) :linux-docker)
                            (eq (car (opwx-app-command app)) :docker))
                       (opwx-linux-build-docker-argv app batch)
                     (opwx-linux-expand-exec
                      (opwx-app-command app) batch
                      (opwx-app-name app) (opwx-app-path app)))))
        (if (opwx-app-terminal app)
            (let ((term (opwx-linux--detect-terminal)))
              (unless term (user-error "opwx: No terminal emulator found"))
              (opwx-launch-detached (opwx-linux-terminal-exec-argv term argv) dir))
          (opwx-launch-detached argv dir))))))

(defun opwx-linux-open-directory (dir)
  "Open DIR in the desktop file manager (Nautilus, Dolphin, etc.) via `xdg-open'."
  (opwx-launch-detached (list "xdg-open" dir) dir))

(defun opwx-linux-open-terminal (dir)
  "Open DIR in the detected Linux terminal."
  (let ((term (opwx-linux--detect-terminal)))
    (unless term (user-error "opwx: No terminal emulator found"))
    (opwx-launch-detached (list term) dir)))

;;; OS Default Program

(defun opwx-linux-set-os-default (app _file type-keys &optional callback)
  "Set APP as the XDG default handler for MIME type in TYPE-KEYS via `xdg-mime'."
  (let ((xdg-mime (executable-find "xdg-mime"))
        (desktop (opwx-app-desktop-file app))
        (mime (cadr (assq :mime type-keys))))
    (cond
     ((null xdg-mime)
      (let ((msg "opwx: `xdg-mime' not found on PATH"))
        (message "%s" msg)
        (when callback (funcall callback nil msg))))
     ((null desktop)
      (let ((msg (format "opwx: App `%s' has no associated .desktop file" (opwx-app-name app))))
        (message "%s" msg)
        (when callback (funcall callback nil msg))))
     ((null mime)
      (let ((msg "opwx: Cannot determine MIME type for target file"))
        (message "%s" msg)
        (when callback (funcall callback nil msg))))
     (t
      (opwx-run-process-async
       "linux-xdg-mime"
       (list xdg-mime "default" desktop mime)
       (lambda (status output)
         (if (eql status 0)
             (progn
               (message "opwx: XDG default for %s set to %s" mime desktop)
               (when callback (funcall callback t output)))
           (message "opwx: xdg-mime failed (%s): %s" status (string-trim output))
           (when callback (funcall callback nil output)))))))))

(opwx-backend-register
 :linux
 (list :discover-async #'opwx-linux-discover-async
       :file-types #'opwx-linux-file-types
       :open-default #'opwx-linux-open-default
       :open-with-app #'opwx-linux-open-with-app
       :open-directory #'opwx-linux-open-directory
       :open-terminal #'opwx-linux-open-terminal
       :open-terminal-command #'opwx-linux-open-terminal-command
       :set-os-default #'opwx-linux-set-os-default))

(provide 'opwx-linux)
;;; opwx-linux.el ends here
