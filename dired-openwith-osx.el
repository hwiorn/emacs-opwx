;; https://github.com/tmtxt/.emacs.d/blob/master/config/tmtxt-dired.el

(require 'cl)
(require 'subr-x)

(defvar dired-openwith-osx/terminal-name "Terminal")
(defvar dired-openwith-osx/filter-list '("com.apple.system-library"
                                         "com.apple.coretypes"))

(defun dired-openwith-osx/directory-in-terminal (name)
  (shell-command (format "open -a '%s' '%s'"
                         dired-openwith-osx/terminal-name
                         (file-name-directory (expand-file-name name)))))

(defun dired-openwith-osx/directory-in-desktop (name)
  (shell-command (format "open '%s'"
                         (file-name-directory (expand-file-name name)))))

(defun dired-openwith-osx/default-program-in-desktop (name)
  (shell-command (format "open '%s'"
                         (expand-file-name name))))

(defun dired-openwith-osx/possible-programs-in-desktop (name)
  (shell-command (format "open '%s'"
                         (expand-file-name name))))

(defun dired-openwith-osx/specific-program-in-desktop (list-entry name)
  (let ((path (elt list-entry 2)))
    (shell-command (format "open -a '%s' '%s'" path name))))

(defun dired-openwith-osx/get-applist ()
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

(defun dired-openwith-osx/initialize ()
  (let ((applist (dired-openwith-osx/get-applist)))
    (dolist (item dired-openwith-osx/filter-list)
      (setq applist (remove* item applist :test 'equal :key 'cadr)))
    (setq applist (remove-if-not '(lambda (elt) (file-exists-p (cadddr elt)))
                                 applist))
    applist))
;;data:  (".ui" "com.trolltech.Designer\
;; " "Designer-qt5" "/usr/local/Cellar/qt5/5.6.1/libexec/Designer-qt5.app") ("conf\
;; igurator:" "com.apple.configurator.ui" "Apple Configurator 2" "/Applications/Ap\
;; ple Configurator 2.app") ("com.apple.configurator.certificate" "com.apple.confi\
;; gurator.ui" "Apple Configurator 2" "/Applications/Apple Configurator 2.app")

(defun dired-openwith-osx/make-possible-list (name)
  (let*
      ((file-name (expand-file-name name))
       (file-ext (file-name-extension file-name))
       (data-content-type (replace-regexp-in-string
                           "kMDItemContentType[ \t]*=[ \t]*\"\\(.+\\)\"[\n\r]*" "\\1"
                           (shell-command-to-string
                            (format "mdls -name kMDItemContentType \"%s\""
                                    file-name))))
       (data-mime-type (replace-regexp-in-string
                        (format "%s:[ \t]*\\(.+\\)[\n\r]*" file-name) "\\1"
                        (shell-command-to-string
                         (format "file -mime \"%s\""
                                 file-name)))))
    (remove-duplicates
     (append
      (unless (file-directory-p file-name)
          (mapcar 'cdr
                  (remove-if-not
                   (lambda (elt) (equal (car elt) (concat "." file-ext))) dired-openwith/association-list)))
      (mapcar 'cdr
              (remove-if-not
               (lambda (elt) (equal (car elt) data-content-type)) dired-openwith/association-list))
      (mapcar 'cdr
              (remove-if-not
               (lambda (elt) (equal (car elt) data-mime-type)) dired-openwith/association-list))
      )
     :test #'equal)))
;;;; data
;; (dired-openwith/make-possible-list "~/")
;; (("jp.co.pfu.ScanSnap.SearchablePDFConverter" "SearchablePDFConverter" "/Applic\
;; ations/ScanSnap/SearchablePDFConverter.app") ("djhan.EdgeView" "EdgeView" "/opt\
;; /homebrew-cask/Caskroom/edgeview/0.9997/EdgeView.app") ("com.apple.finder" "Fin\
;; der" "/System/Library/CoreServices/Finder.app") ("djhan.EdgeView" "EdgeView" "/\
;; Applications/EdgeView.app") ("com.apple.Preview" "Preview" "/Applications/Previ\
;; ew.app"))

(provide 'dired-openwith-osx)
