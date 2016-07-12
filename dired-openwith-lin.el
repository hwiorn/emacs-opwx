
(require 'cl)

(defvar dired-openwith-lin/terminal-name "Terminal")
(defvar dired-openwith-lin/filter-list '("com.apple.system-library"
                                         "com.apple.coretypes"))

;; TODO: terminal program
;; https://cgit.freedesktop.org/xdg/xdg-utils/tree/scripts/xdg-terminal.in
(defun dired-openwith-lin/directory-in-terminal (name)
  (shell-command (format "x-terminal-emulator" ;;TODO: working directory
                         ;;dired-openwith-lin/terminal-name
                         (file-name-directory (expand-file-name name)))))

(defun dired-openwith-lin/directory-in-desktop (name)
  (shell-command (format "xdg-open '%s'"
                         (file-name-directory (expand-file-name name)))))

(defun dired-openwith-lin/default-program-in-desktop (name)
  (shell-command (format "xdg-open '%s'"
                         (expand-file-name name))))

(defun dired-openwith-lin/possible-programs-in-desktop (name)
  (shell-command (format "xdg-open '%s'"
                         (expand-file-name name))))

;; https://cgit.freedesktop.org/xdg/xdg-utils/tree/scripts/xdg-open.in
;; specific program background
(defun dired-openwith-lin/specific-program-in-desktop (list-entry name)
  (let ((path (elt list-entry 2)))
    (shell-command (format "open -a '%s' '%s'" path name))))

(defun dired-openwith-lin/get-applist ()
  (let ((state 'empty)
        (bid "")
        (name "")
        (path "")
        (xdata ()))
    (dolist (xx (split-string (shell-command-to-string "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister -dump") "\n"))
      (setq xx (replace-regexp-in-string "^[ \t]+" "" xx))
      (cond
       ((string-prefix-p "--------" xx)
        (setq state 'block))
       ((and (eq state 'block)
             (string-prefix-p "Container" xx))
        (setq name ""
              path ""
              bid "")
        (setq state 'in-container))
       ((and (eq state 'block)
             (string-prefix-p "claim" xx))
        (setq state 'in-claim))
       ((and (eq state 'block)
             (string-prefix-p "type" xx))
        (setq state 'in-type))
       ((and (eq state 'in-container)
             (string-match "identifier:[ \t]+\\([^ \t]+\\)" xx))
        (setq bid (match-string 1 xx)))
       ((and (eq state 'in-container)
             (string-match "name:[ \t]+\\([^ \t].*\\)" xx))
        (setq name (match-string 1 xx)))
       ((and (eq state 'in-container)
             (string-match "path:[ \t]+\\([^ \t].*\\)" xx))
        (setq path (match-string 1 xx)))
       ((and (eq state 'in-type)
             (string-match "uti:[ \t]+\\(.*\\)" xx))
        (if (string-empty-p name)
            (setq name (replace-regexp-in-string ".*/\\([^/]+\\)\.app" "\\1" path)))
        (unless (string-empty-p bid)
            (add-to-list 'xdata (list (match-string 1 xx) bid name path))))
       ((and (eq state 'in-claim)
             (string-match "bindings:[ \t]+\\(.*\\)" xx))
        (if (string-empty-p name)
            (setq name (replace-regexp-in-string ".*/\\([^/]+\\)\.app" "\\1" path)))
        (if (not (string-empty-p bid))
            (add-to-list 'xdata
                         (car
                          (mapcar
                           (lambda (ext) `(,ext ,bid ,name ,path))
                           (split-string
                            (replace-regexp-in-string "[ \t]" "" (match-string 1 xx)) ","))
                          ))))))
    xdata))

(defun dired-openwith-lin/initialize ()
  (let ((applist (dired-openwith-lin/get-applist)))
    (dolist (item dired-openwith-lin/filter-list)
      (setq applist (remove* item applist :test 'equal :key 'cadr)))
    (setq applist (remove-if-not '(lambda (elt) (file-exists-p (cadddr elt)))
                                 applist))
    applist))

(defun dired-openwith-lin/make-possible-list (name)
  (let*
      ((file-name (expand-file-name name))
       (file-ext (file-name-extension file-name))
       ;; (data-content-type (replace-regexp-in-string
       ;;                     "kMDItemContentType[ \t]*=[ \t]*\"\\(.+\\)\"[\n\r]*" "\\1"
       ;;                     (shell-command-to-string
       ;;                      (format "mdls -name kMDItemContentType \"%s\""
       ;;                              file-name))))
       (data-mime-type (shell-command-to-string
                         (format "xdg-mime query filetype \"%s\""
                                 file-name))))
    (remove-duplicates
     (append
      (unless (file-directory-p file-name)
          (mapcar 'cdr
                  (remove-if-not
                   (lambda (elt) (equal (car elt) (concat "." file-ext))) dired-openwith/association-list)))
      ;; (mapcar 'cdr
      ;;         (remove-if-not
      ;;          (lambda (elt) (equal (car elt) data-content-type)) dired-openwith/association-list))
      (mapcar 'cdr
              (remove-if-not
               (lambda (elt) (equal (car elt) data-mime-type)) dired-openwith/association-list))
      )
     :test #'equal)))

(provide 'dired-openwith-lin)
