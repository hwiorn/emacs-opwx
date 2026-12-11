;;; opwx-icon.el --- Async application icon thumbnails and caching for opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee

;; Author: Tim Lee <hwiorn@gmail.com>
;; Keywords: files, processes, tools, multimedia

;;; Commentary:

;; Extracts, resizes, caches (disk PNG + in-memory image cache), and renders
;; application thumbnail icons for both `completing-read' and `*opwx-apps*'
;; (`tabulated-list-mode') without freezing Emacs.
;;
;; Platform extractors (all non-blocking / bounded concurrency):
;; - macOS: `/usr/bin/sips' converting `.app/Contents/Resources/*.icns' to PNG
;; - Linux: XDG icon theme (`hicolor', Flatpak exports, `/usr/share/pixmaps')
;; - Windows: PowerShell `System.Drawing.Icon::ExtractAssociatedIcon' to PNG

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'opwx-core)

(defcustom opwx-show-icons t
  "When non-nil, display application thumbnail icons in `opwx' UIs."
  :type 'boolean
  :group 'opwx)

(defcustom opwx-icon-size 16
  "Pixel height and width of cached application thumbnail PNGs."
  :type 'integer
  :group 'opwx)

(defcustom opwx-icon-cache-dir
  (locate-user-emacs-file "opwx/icons/")
  "Directory used to persist resized application thumbnail PNGs."
  :type 'directory
  :group 'opwx)

(defcustom opwx-icon-max-concurrent 4
  "Maximum number of concurrent async icon extraction processes."
  :type 'integer
  :group 'opwx)

(defcustom opwx-icon-linux-search-dirs
  '("~/.local/share/icons"
    "/usr/local/share/icons"
    "/usr/share/icons"
    "~/.local/share/flatpak/exports/share/icons"
    "/var/lib/flatpak/exports/share/icons"
    "/usr/share/pixmaps")
  "Directories searched when resolving Linux `.desktop' `Icon=' theme names."
  :type '(repeat directory)
  :group 'opwx)

(defvar opwx-icon--image-cache (make-hash-table :test #'equal)
  "In-memory cache mapping app id strings to Emacs image descriptors.")

(defvar opwx-icon--pending (make-hash-table :test #'equal)
  "Map of app id -> list of callbacks awaiting async icon extraction.")

(defvar opwx-icon--failed (make-hash-table :test #'equal)
  "Set of app ids whose icon extraction failed in this session.")

(defvar opwx-icon--queue nil
  "FIFO queue of `(APP . CACHE-PNG)' pairs waiting for a worker slot.")

(defvar opwx-icon--active-workers 0
  "Number of currently running async icon extraction processes.")

;;; Cache paths & inspection

(defun opwx-icon--key (app)
  "Return stable cache key string for `opwx-app' APP."
  (or (opwx-app-id app)
      (opwx-app-path app)
      (opwx-app-name app)))

(defun opwx-icon-cache-path (app)
  "Return the disk PNG cache path for `opwx-app' APP."
  (let ((hash (substring (sha1 (format "%s:%d" (opwx-icon--key app) opwx-icon-size)) 0 16)))
    (expand-file-name (concat hash ".png") opwx-icon-cache-dir)))

(defun opwx-icon-cached-p (app)
  "Return non-nil if a cached PNG thumbnail exists on disk for APP."
  (let ((path (opwx-icon-cache-path app)))
    (and (file-exists-p path)
         (> (or (file-attribute-size (file-attributes path)) 0) 0))))

;;;###autoload
(defun opwx-icon-clear-cache ()
  "Clear both in-memory and disk thumbnail caches for `emacs-opwx'."
  (interactive)
  (clrhash opwx-icon--image-cache)
  (clrhash opwx-icon--failed)
  (when (fboundp 'clear-image-cache)
    (ignore-errors (clear-image-cache t)))
  (when (and opwx-icon-cache-dir (file-directory-p opwx-icon-cache-dir))
    (dolist (f (directory-files opwx-icon-cache-dir t "\\.png\\'" t))
      (ignore-errors (delete-file f))))
  (when (called-interactively-p 'any)
    (message "opwx: Cleared icon thumbnail cache")))

;;; Platform icon locators

(defun opwx-icon-macos-find-icns (app-path)
  "Locate the primary `.icns' file inside macOS `.app' bundle APP-PATH."
  (when (and app-path (file-directory-p app-path))
    (let* ((res-dir (expand-file-name "Contents/Resources" app-path))
           (plist (expand-file-name "Contents/Info.plist" app-path))
           (icon-name nil))
      (when (file-readable-p plist)
        (condition-case nil
            (with-temp-buffer
              (insert-file-contents plist)
              (when (re-search-forward
                     "<key>CFBundleIconFile</key>[ \t\r\n]*<string>\\([^<]+\\)</string>"
                     nil t)
                (setq icon-name (match-string 1))))
          (error nil))
        (when (and (null icon-name) (executable-find "plutil"))
          (let ((out (string-trim
                      (with-output-to-string
                        (call-process "plutil" nil standard-output nil
                                      "-extract" "CFBundleIconFile" "raw" plist)))))
            (when (and (not (string-empty-p out))
                       (not (string-match-p "No value at that key" out)))
              (setq icon-name out)))))
      (or (when (and icon-name (file-directory-p res-dir))
            (let* ((with-ext (if (string-suffix-p ".icns" icon-name t)
                                 icon-name
                               (concat icon-name ".icns")))
                   (cand (expand-file-name with-ext res-dir)))
              (when (file-readable-p cand) cand)))
          (when (file-directory-p res-dir)
            (car (directory-files res-dir t "\\.icns\\'" t)))))))

(defun opwx-icon-linux-resolve (icon-spec)
  "Resolve Linux `.desktop' ICON-SPEC to an existing image file path, or nil."
  (when (and (stringp icon-spec) (not (string-empty-p icon-spec)))
    (cond
     ((and (file-name-absolute-p icon-spec) (file-readable-p icon-spec))
      icon-spec)
     (t
      (let ((sizes '("hicolor/48x48/apps" "hicolor/32x32/apps" "hicolor/64x64/apps"
                     "hicolor/128x128/apps" "hicolor/24x24/apps" "hicolor/scalable/apps" ""))
            (exts '(".png" ".svg" ".xpm" "")))
        (cl-block found
          (dolist (root opwx-icon-linux-search-dirs)
            (let ((exp-root (expand-file-name root)))
              (when (file-directory-p exp-root)
                (dolist (sub sizes)
                  (let ((dir (if (string-empty-p sub) exp-root
                               (expand-file-name sub exp-root))))
                    (when (file-directory-p dir)
                      (dolist (ext exts)
                        (let ((cand (expand-file-name (concat icon-spec ext) dir)))
                          (when (file-readable-p cand)
                            (cl-return-from found cand))))))))))
          nil))))))

;;; Bounded async extraction queue

(defun opwx-icon--finish (id cache-png ok)
  "Complete pending callbacks for app ID with CACHE-PNG if OK."
  (let ((cbs (gethash id opwx-icon--pending)))
    (remhash id opwx-icon--pending)
    (unless ok
      (puthash id t opwx-icon--failed))
    (dolist (cb (nreverse cbs))
      (ignore-errors (funcall cb (when ok cache-png))))))

(defun opwx-icon--pump-queue ()
  "Start queued icon extractions up to `opwx-icon-max-concurrent'."
  (while (and opwx-icon--queue
              (< opwx-icon--active-workers opwx-icon-max-concurrent))
    (let* ((item (pop opwx-icon--queue))
           (app (car item))
           (cache-png (cdr item))
           (id (opwx-icon--key app)))
      (setq opwx-icon--active-workers (1+ opwx-icon--active-workers))
      (opwx-icon--extract-one
       app cache-png
       (lambda (ok)
         (setq opwx-icon--active-workers (max 0 (1- opwx-icon--active-workers)))
         (opwx-icon--finish id cache-png ok)
         (opwx-icon--pump-queue))))))

(defun opwx-icon--extract-one (app cache-png done-fn)
  "Extract thumbnail for APP into CACHE-PNG asynchronously, then call DONE-FN."
  (let ((dir (file-name-directory cache-png)))
    (when (and dir (not (file-directory-p dir)))
      (make-directory dir t)))
  (pcase (opwx-app-source app)
    (:macos
     (let ((icns (opwx-icon-macos-find-icns (opwx-app-path app)))
           (sips (executable-find "sips")))
       (if (and icns sips)
           (opwx-run-process-async
            "icon-sips"
            (list sips "-s" "format" "png"
                  "-z" (number-to-string opwx-icon-size) (number-to-string opwx-icon-size)
                  icns "--out" cache-png)
            (lambda (status _out)
              (funcall done-fn (and (eql status 0) (file-exists-p cache-png)))))
         (funcall done-fn nil))))
    ((or :linux-desktop :linux-flatpak)
     (let ((src (opwx-icon-linux-resolve (opwx-app-icon app))))
       (cond
        ((and src (string-suffix-p ".png" src t))
         (condition-case nil
             (progn
               (copy-file src cache-png t)
               (funcall done-fn t))
           (error (funcall done-fn nil))))
        ((and src (string-suffix-p ".svg" src t) (executable-find "rsvg-convert"))
         (opwx-run-process-async
          "icon-rsvg"
          (list (executable-find "rsvg-convert")
                "-w" (number-to-string opwx-icon-size)
                "-h" (number-to-string opwx-icon-size)
                "-o" cache-png src)
          (lambda (status _out)
            (funcall done-fn (and (eql status 0) (file-exists-p cache-png))))))
        ((and src (executable-find "convert"))
         (opwx-run-process-async
          "icon-convert"
          (list (executable-find "convert") "-background" "none"
                "-resize" (format "%dx%d" opwx-icon-size opwx-icon-size)
                src cache-png)
          (lambda (status _out)
            (funcall done-fn (and (eql status 0) (file-exists-p cache-png))))))
        (t (funcall done-fn nil)))))
    (:windows
     (let ((exe (opwx-app-path app))
           (ps (or (executable-find "powershell.exe") (executable-find "pwsh.exe"))))
       (if (and exe ps (file-exists-p exe))
           (let ((script (format
                          "Add-Type -AssemblyName System.Drawing; [System.Drawing.Icon]::ExtractAssociatedIcon('%s').ToBitmap().Save('%s')"
                          (replace-regexp-in-string "'" "''" exe)
                          (replace-regexp-in-string "'" "''" cache-png))))
             (opwx-run-process-async
              "icon-win"
              (list ps "-NoProfile" "-NonInteractive" "-Command" script)
              (lambda (status _out)
                (funcall done-fn (and (eql status 0) (file-exists-p cache-png))))))
         (funcall done-fn nil))))
    (_ (funcall done-fn nil))))

(defun opwx-icon-ensure-async (app &optional callback)
  "Ensure a cached PNG thumbnail exists for APP asynchronously.
CALLBACK, if non-nil, is called with the PNG path (or nil if unavailable)."
  (let ((id (opwx-icon--key app))
        (cache-png (opwx-icon-cache-path app)))
    (cond
     ((opwx-icon-cached-p app)
      (when callback (funcall callback cache-png)))
     ((gethash id opwx-icon--failed)
      (when callback (funcall callback nil)))
     ((gethash id opwx-icon--pending)
      (when callback
        (puthash id (cons callback (gethash id opwx-icon--pending))
                 opwx-icon--pending)))
     (t
      (puthash id (when callback (list callback)) opwx-icon--pending)
      (setq opwx-icon--queue (nconc opwx-icon--queue (list (cons app cache-png))))
      (opwx-icon--pump-queue)))))

;;; Rendering

(defun opwx-icon--fallback-glyph (app)
  "Return compact text fallback glyph for APP when image is unavailable."
  (pcase (opwx-app-source app)
    (:builtin "» ")
    (:emacs "λ ")
    (:linux-docker "◈ ")
    (:linux-flatpak "▣ ")
    (:linux-appimage "◧ ")
    (:custom "★ ")
    (_ "• ")))

(defun opwx-icon-get-image (app &optional on-ready)
  "Return cached Emacs image descriptor for APP if available in GUI Emacs.
If not yet cached on disk, schedule async extraction and invoke ON-READY."
  (when (and opwx-show-icons
             (display-graphic-p)
             (fboundp 'image-type-available-p)
             (image-type-available-p 'png)
             (not (memq (opwx-app-source app) '(:builtin :emacs))))
    (let* ((id (format "%s:%d" (opwx-icon--key app) opwx-icon-size))
           (cached (gethash id opwx-icon--image-cache)))
      (or cached
          (if (opwx-icon-cached-p app)
              (let ((img (create-image (opwx-icon-cache-path app) 'png nil
                                       :width opwx-icon-size
                                       :height opwx-icon-size
                                       :ascent 'center)))
                (puthash id img opwx-icon--image-cache)
                img)
            (opwx-icon-ensure-async app on-ready)
            nil)))))

(defun opwx-icon-prefix (app &optional on-ready)
  "Return a displayable icon prefix string for APP (GUI PNG or text fallback).
Optional ON-READY callback runs if an async thumbnail extraction finishes."
  (if (not opwx-show-icons)
      ""
    (let ((img (opwx-icon-get-image app on-ready)))
      (if img
          (concat (propertize " " 'display img) " ")
        (opwx-icon--fallback-glyph app)))))

(provide 'opwx-icon)
;;; opwx-icon.el ends here
