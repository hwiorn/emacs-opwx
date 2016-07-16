
(require 'cl)

(defvar dired-openwith-lin/terminal-name "x-terminal-emulator")
(defvar dired-openwith-lin/filter-list '())

(defun dired-openwith-lin/opener (arguments)
  (cond
   ((and (executable-find "perl")
         (string-empty-p (shell-command-string "perl -MPOSIX -e 1")))
    (call-process-shell-command (concat "opener.pl " arguments)))
   (t )) ;;use nohup
  )

;; TODO: No Opener Executable Found -> start-process
;; TODO: terminal program
;; https://cgit.freedesktop.org/xdg/xdg-utils/tree/scripts/xdg-terminal.in
(defun dired-openwith-lin/directory-in-terminal (name)
  (let ((process-connection-type nil))
    ;; support xterm, gnome-terminal.wrapper problem(x-terminal-emulator)
    (dired-openwith-lin/opener (format "'cd \"%s\"; %s'"
                                       (file-name-directory (expand-file-name name))
                                       dired-openwith-lin/terminal-name))))

(defun dired-openwith-lin/directory-in-desktop (name)
  (dired-openwith-lin/opener (format "xdg-open \"%s\""
                                     (file-name-directory (expand-file-name name)))))

(defun dired-openwith-lin/default-program-in-desktop (name)
  (dired-openwith-lin/opener (format "xdg-open \"%s\""
                           (expand-file-name name))))

(defun dired-openwith-lin/possible-programs-in-desktop (name)
  (dired-openwith-lin/opener (format "xdg-open \"%s\""
                                     (expand-file-name name))))

;; https://cgit.freedesktop.org/xdg/xdg-utils/tree/scripts/xdg-open.in
;; specific program background
(defun dired-openwith-lin/specific-program-in-desktop (list-entry name)
  (let ((process-connection-type nil)
        (path (elt list-entry 2)))
    (start-process "" nil path name)))

(defun dired-openwith-lin/get-applist ()
  (let (xdata ())
    ;;(add-to-list 'xdata '("text/plain" "" "Gedit" "gedit"))
    (dolist (xx (split-string (shell-command-to-string "list-desktop.pl") "\n"))
      ;; mime, name, subname, version, exec
      (if (string-match "\\(.+\\),\\(.+\\),\\(.*\\),\\(.*\\),\\(.+\\)" xx)
          (add-to-list 'xdata `(,(match-string 1 xx)
                                ""
                                ,(format "%s %s %s"
                                         (match-string 2 xx)
                                         (match-string 3 xx)
                                         (match-string 4 xx))
                                ,(match-string 5 xx)))))
    xdata))

(defun dired-openwith-lin/initialize ()
  (let ((applist (dired-openwith-lin/get-applist)))
    (dolist (item dired-openwith-lin/filter-list)
      (setq applist (remove* item applist :test 'equal :key 'cadr)))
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
       (data-mime-type (replace-regexp-in-string
                        "\\(.+\\)[\n\r]*" "\\1"
                        (shell-command-to-string
                         (format "xdg-mime query filetype \"%s\""
                                 file-name)))))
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
