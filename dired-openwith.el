;;http://ergoemacs.org/emacs/emacs_dired_open_file_in_ext_apps.html

(defvar dired-openwith/association-list '())
(defvar dired-openwith/all-support-association-list '())
(defvar dired-openwith/initialized nil)

(defconst dired-openwith/apps-buffer-name "*apps*")
(defconst dired-openwith/apps-mode-name "Apps")
(defconst dired-openwith/directory-in-terminal-string "[directory in terminal]")
(defconst dired-openwith/directory-in-desktop-string "[directory in desktop]")
(defconst dired-openwith/default-program-string "[default program]")

(require 'dired)
(require 'dired-openwith-osx)
(require 'dired-openwith-lin)
;; (require 'dired-openwith-win)
(require 'tabulated-list)

(defun dired-openwith/initialize ()
  (cond
   ((string-equal system-type "windows-nt") (dired-openwith-win/initialize))
   ((string-equal system-type "darwin") (dired-openwith-osx/initialize))
   ((string-equal system-type "gnu/linux") (dired-openwith-lin/initialize))))

(defun dired-openwith/make-possible-list (filename)
  (cond
   ((string-equal system-type "windows-nt") (dired-openwith-win/make-possible-list filename))
   ((string-equal system-type "darwin") (dired-openwith-osx/make-possible-list filename))
   ((string-equal system-type "gnu/linux") (dired-openwith-lin/make-possible-list filename))))

(defun dired-openwith/directory-in-terminal (filename)
  (interactive)
  (cond
   ((string-equal system-type "windows-nt")
    (dired-openwith-win/directory-in-terminal filename))
   ((string-equal system-type "darwin")
    (dired-openwith-osx/directory-in-terminal filename))
   ((string-equal system-type "gnu/linux")
    (dired-openwith-lin/directory-in-terminal filename))))

(defun dired-openwith/directory-in-desktop (filename)
  (interactive)
  (cond
   ((string-equal system-type "windows-nt")
    (dired-openwith-win/directory-in-desktop filename))
   ((string-equal system-type "darwin")
    (dired-openwith-osx/directory-in-desktop filename))
   ((string-equal system-type "gnu/linux")
    (dired-openwith-lin/directory-in-desktop filename))))

(defun dired-openwith/default-program-in-desktop (fname)
  (interactive)
  (let ((filename fname)) ;;dired-openwith/file))
    (cond
     ((string-equal system-type "windows-nt")
      (dired-openwith-win/default-program-in-desktop filename))
     ((string-equal system-type "darwin")
      (dired-openwith-osx/default-program-in-desktop filename))
     ((string-equal system-type "gnu/linux")
      (dired-openwith-lin/default-program-in-desktop filename)))))

(defun dired-openwith/specific-program-in-desktop (list-entry filename)
  (interactive)
    (cond
     ((string-equal system-type "windows-nt")
      (dired-openwith-win/specific-program-in-desktop list-entry filename))
     ((string-equal system-type "darwin")
      (dired-openwith-osx/specific-program-in-desktop list-entry filename))
     ((string-equal system-type "gnu/linux")
      (dired-openwith-lin/specific-program-in-desktop list-entry filename))))

(defun dired-openwith-apps/name-predicate (A B)
  (string< (elt (cadr A) 1)
           (elt (cadr B) 1)))

(defun dired-openwith-apps/type-predicate (A B)
  (if (string= (elt (cadr A) 0)
               (elt (cadr B) 0))
      (dired-openwith-apps/name-predicate A B)
    (not (string< (elt (cadr A) 0)
                  (elt (cadr B) 0)))))

(defun dired-openwith-apps/path-predicate (A B)
  (string< (elt (cadr A) 2)
           (elt (cadr B) 2)))

(defvar dired-openwith-apps/mode-map
  (let ((map (make-sparse-keymap))
        (menu-map (make-sparse-keymap dired-openwith/apps-mode-name)))
    (set-keymap-parent map tabulated-list-mode-map)
    (define-key map "\C-m" 'dired-openwith-apps/open)
    (define-key map "G" 'dired-openwith/refresh)
    map))

(define-derived-mode dired-openwith-apps/mode tabulated-list-mode "Recomended Apps"
  "list
\\<dired-openwith-apps-mode-map>
\\{dired-openwith-apps-mode-map}"
  (setq tabulated-list-format
        '[("*" 1 dired-openwith-apps/type-predicate)
          ("App" 30 dired-openwith-apps/name-predicate)
          ("Path" 30 dired-openwith-apps/path-predicate)])
  (setq tabulated-list-padding 2)
  (setq tabulated-list-sort-key (cons "*" nil))
  (tabulated-list-init-header))

(defun dired-openwith-apps/print-info (filename)
  (with-current-buffer (get-buffer-create dired-openwith/apps-buffer-name)
    (delete-region (point-min) (point-max))
    (dired-openwith-apps/mode)
    (set (make-local-variable 'dired-openwith/file)  filename)
    (setq tabulated-list-entries ())
    (let ((nthx 0)
          (assoc-list (dired-openwith/make-possible-list dired-openwith/file)))
      (dolist (list-entry assoc-list)
        (add-to-list 'tabulated-list-entries
                     (list nthx
                           `["*"
                             ,(cadr list-entry)
                             ,(caddr list-entry)]))
        (incf nthx))
      (add-to-list 'tabulated-list-entries
                   (list nthx
                         `["-"
                           ,dired-openwith/default-program-string
                           ,dired-openwith/file]))
      (incf nthx)

      (add-to-list 'tabulated-list-entries
                   (list nthx
                         `["-"
                           ,dired-openwith/directory-in-terminal-string
                           ,(file-name-directory dired-openwith/file)]))
      (incf nthx)

      (add-to-list 'tabulated-list-entries
                   (list nthx
                         `["-"
                           ,dired-openwith/directory-in-desktop-string
                           ,(file-name-directory dired-openwith/file)]))
      (incf nthx)

      ;;TODO: remove duplicated item.
      (dolist (list-entry dired-openwith/all-support-association-list)
        (when (not (find-if (lambda (e) (equal (caddr list-entry)
                                              (caddr e))) assoc-list))
          (add-to-list 'tabulated-list-entries
                       (list nthx
                             `[" "
                               ,(cadr list-entry)
                               ,(caddr list-entry)]))
          (incf nthx)))
      )
    (tabulated-list-print)))

(defun dired-openwith/refresh ()
  (interactive)
  (setq dired-openwith/initialized nil)
  (dired-openwith/apps dired-openwith/file))

(defun dired-openwith/apps (&optional fname)
  (interactive)
  (let ((buf (get-buffer-create dired-openwith/apps-buffer-name))
        (filename (or fname (car (dired-get-marked-files)))))
    (switch-to-buffer-other-window buf)
    (with-current-buffer buf
      (fundamental-mode)
      (setq buffer-read-only nil)
      (save-excursion
        (delete-region (point-min) (point-max))
        (insert-string "initializing ...")))
    (unless dired-openwith/initialized
        (let ((result (dired-openwith/initialize)))
          (setq
           dired-openwith/association-list
           (remove-if
            (lambda (elt) (equal (car elt) ".*")) result)
           dired-openwith/all-support-association-list
           (mapcar 'cdr
                   (remove-if-not
                    (lambda (elt) (equal (car elt) ".*")) result))
           dired-openwith/initialized t)))
    (dired-openwith-apps/print-info filename)))

(defun dired-openwith-apps/open ()
  (interactive)
  (let* ((item (cadr (assoc (tabulated-list-get-id) tabulated-list-entries)))
         (type (elt item 0))
         (name (elt item 1))
         (path (elt item 2))
         (fname (expand-file-name dired-openwith/file)))
    (cond
     ((and (equal type "-")
           (equal name dired-openwith/directory-in-desktop-string))
      (dired-openwith/directory-in-desktop fname))
     ((and (equal type "-")
           (equal name dired-openwith/directory-in-terminal-string))
      (dired-openwith/directory-in-terminal fname))
     ((and (equal type "-")
           (equal name dired-openwith/default-program-string))
      (dired-openwith/default-program-in-desktop fname))
     (t
      (dired-openwith/specific-program-in-desktop item fname))
     )))

(define-key dired-mode-map (kbd "E") 'dired-openwith/apps)
(define-key dired-mode-map (kbd "e")
  '(lambda ()
     (interactive)
     (dired-openwith/default-program-in-desktop
      (car (dired-get-marked-files)))))

(defun dired-openwith/debug-item-info ()
  (interactive)
  (let ((item (cadr (assoc (tabulated-list-get-id) tabulated-list-entries))))
    (message "item: %s" item)
  ))


;;TODO: autoload
;; windows, linux different delimiter
(setenv "PATH" (concat (getenv "PATH") ":" (concat (file-name-directory load-file-name) "/opener")))
(setq exec-path (append exec-path (concat (file-name-directory load-file-name) "/opener")))

(provide 'dired-openwith)
