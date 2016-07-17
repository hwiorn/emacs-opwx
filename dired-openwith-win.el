
;;TODO: /reg:32, /reg:64
(defun w32reg-read (key-name)
  (let* ((reg.exe (concat "chcp 437>NUL&" (getenv "windir") "\\system32\\reg.exe"))
     (values ())
     (result ())
     (keyname ())
     (seperator "    ")
     (key (cond
           ((string-prefix-p "HKCR" key-name) (replace-regexp-in-string "^HKCR" "HKEY_CLASSES_ROOT" key-name))
           ((string-prefix-p "HKCU" key-name) (replace-regexp-in-string "^HKCU" "HKEY_CURRENT_USER" key-name))
           ((string-prefix-p "HKLM" key-name) (replace-regexp-in-string "^HKLM" "HKEY_LOCAL_MACHINE" key-name))
           ((string-prefix-p "HKU" key-name) (replace-regexp-in-string "^HKU" "HKEY_USERS" key-name))
           ((string-prefix-p "HKCC" key-name) (replace-regexp-in-string "^HKCC" "HKEY_CURRENT_CONFIG" key-name))
           (t key-name)))
     (output (split-string (shell-command-to-string
                (concat reg.exe " query " "\"" key "\" /reg:64")) "\n")))
    (when (and output
           (not (string-prefix-p "ERROR:" (car output))))
      (dolist (item output)
    (cond
     ((string-prefix-p key item)
      (when keyname
        (add-to-list 'result (append (list keyname) values)))
      (setq keyname item values ()))
     ((string-prefix-p seperator item)
      (add-to-list 'values
               (split-string (substring item (length seperator)) seperator)))
     (t
      (when keyname
          (add-to-list 'result (append (list keyname) values)))
      (setq keyname () values ()))))
      result)))

;; FileExts
(setq ext "3g2")
(let* ((file-exts "HKEY_CURRENT_USER\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\FileExts")
       (ext-path (concat file-exts "\\" "." ext))
       (items (w32reg-read ext-path))
       (open-with-list-path (concat ext-path "\\OpenWithList"))
       (open-with-progids-path (concat ext-path "\\OpenWithProgids"))
       (open-with-list (car (w32reg-read open-with-list-path)))
       (open-with-progids (car (w32reg-read open-with-progids-path)))
       )
  (dolist (progid-item (cdr open-with-progids))
    (message "progid: %s" (elt progid-item 0)))
  (dolist (list-item (cdr open-with-list))
    (message "list: %s" (elt list-item 2))))

;; (defun reg-get-prog-path (progid)
;;   (let*  ((prog-path (concat "HKEY_CLASSES_ROOT\\" progid))
;; 	  (prog-data (cdr (assoc prog-path (w32reg-read prog-path))))
;; 	  (prog-name (elt (assoc "(Default)" prog-data) 2))
;; 	  (open-path (concat prog-path "\\shell\\open\\command"))
;; 	  (open-data (cdr (assoc open-path (w32reg-read open-path))))
;; 	  (open-name (elt (assoc "(Default)" open-data) 2)))
;;     ;;TODO: shell/open/command -> DelegateExecute
;;     open-name))
;; 이름이같은게 있으면 뒤에 1이 붙는듯
;; ex: (reg-get-prog-path "Acrobat.acrobatsecuritysettings.1")
;; ex: (reg-get-prog-path "VLC.3g2")

;; (defun reg-get-app-path (xxx)
;;   (let ((local (elt (assoc "(Default)" (cdr (car (w32reg-read (concat "HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\App Paths\\" xxx))))) 2))
;; 	(sysopen (elt (assoc "(Default)" (cdr (car (w32reg-read (concat "HKEY_LOCAL_MACHINE\\SOFTWARE\\Classes\\Applications\\" xxx "\\shell\\open\\command"))))) 2))
;; 	(sysedit (elt (assoc "(Default)" (cdr (car (w32reg-read (concat "HKEY_LOCAL_MACHINE\\SOFTWARE\\Classes\\Applications\\" xxx "\\shell\\edit\\command"))))) 2)))
;;     (if local local (if sysopen sysopen (if sysedit sysedit xxx)))))
;; ex: (reg-get-app-path "PotPlayer.exe")
;; ex: (reg-get-app-path "notepad.exe")
;; ex: (reg-get-app-path "wordpad.exe")

;; (defun reg-list-assoc-apps ()
;;   (let ((hklm_appcaps (cdr (car (w32reg-read "HKLM\\SOFTWARE\\RegisteredApplications"))))
;; 	(hkcu_appcaps (cdr (car (w32reg-read "HKCU\\SOFTWARE\\RegisteredApplications"))))
;; 	(cap "")
;; 	(assoc ()))
;;     (dolist (sw hklm_appcaps)
;;       (setq cap (w32reg-read (concat "HKLM\\" (elt sw 2) "\\FileAssociations")))
;;       (dolist (ext (cdar cap))
;; 	(add-to-list 'assoc (list (elt ext 0) (elt ext 2)))))
;;     (dolist (sw hkcu_appcaps)
;;       (setq cap (w32reg-read (concat "HKCU\\" (elt sw 2) "\\FileAssociations")))
;;       (dolist (ext (cdar cap))
;; 	(add-to-list 'assoc (list (elt ext 0) (elt ext 2)))))
;;     assoc))
;; ex: (reg-list-assoc-apps)
;; -> ((".htm" "IE.AssocFile.HTM") (".html" "IE.AssocFile.HTM") (".mht" "IE.AssocFile.MHT") (".mhtml" "IE.AssocFile.MHT") (".partial" "IE.AssocFile.PARTIAL") (".svg" "IE.AssocFile.SVG") (".url" "IE.AssocFile.URL") (".website" "IE.AssocFile.WEBSITE") (".xht" "IE.AssocFile.XHT") (".xhtml" "IE.AssocFile.XHT") (".bmp" "PBrush") (".dib" "PBrush") ...)
;; ex: (reg-get-prog-path "IE.AssocFile.XHT")

;; Supported types of Installed Program
;; (defun reg-list-supported-type-of-apps ()
;;   (let ((apps (w32reg-read "HKEY_CLASSES_ROOT\\Applications"))
;; 	(assoc ()))
;;   (dolist (app apps)
;;     (dolist (type (cdar (w32reg-read (concat (car app) "\\SupportedTypes"))))
;; 	(add-to-list 'assoc (list (car type) (car app)))))
;;   assoc))
;; ex: (reg-list-supported-type-of-apps)
;; -> (("(Default)" "HKEY_CLASSES_ROOT\\Applications\\licensemanagershellext.exe") (".bmp" "HKEY_CLASSES_ROOT\\Applications\\mspaint.exe") (".dib" "HKEY_CLASSES_ROOT\\Applications\\mspaint.exe") (".emf" "HKEY_CLASSES_ROOT\\Applications\\mspaint.exe") (".gif" "HKEY_CLASSES_ROOT\\Applications\\mspaint.exe") (".ico" "HKEY_CLASSES_ROOT\\Applications\\mspaint.exe") (".jfif" "HKEY_CLASSES_ROOT\\Applications\\mspaint.exe") (".jpe" "HKEY_CLASSES_ROOT\\Applications\\mspaint.exe") (".jpeg" "HKEY_CLASSES_ROOT\\Applications\\mspaint.exe") (".jpg" "HKEY_CLASSES_ROOT\\Applications\\mspaint.exe") (".png" "HKEY_CLASSES_ROOT\\Applications\\mspaint.exe") (".rle" "HKEY_CLASSES_ROOT\\Applications\\mspaint.exe") ...)

;;NotGood: extension and Perceived type
;; (defun reg-list-system-perceived-apps ()
;;   (let ((assoc ()))
;;     ;;TODO: shellex\\ContextMenuHandler
;;     ;;TODO: shellex\\CLSID
;;     (dolist (app (w32reg-read "HKEY_CLASSES_ROOT\\SystemFileAssociations"))
;;       (dolist (type (w32reg-read (concat (car app) "\\OpenWithList")))
;; 	(add-to-list 'assoc (car type))))
;;     assoc))
;; ex: (reg-list-system-perceived-apps)
;; -> ("HKEY_CLASSES_ROOT\\SystemFileAssociations\\.tif\\OpenWithList\\PhotoViewer.dll" "HKEY_CLASSES_ROOT\\SystemFileAssociations\\.tiff\\OpenWithList\\PhotoViewer.dll" "HKEY_CLASSES_ROOT\\SystemFileAssociations\\image\\OpenWithList\\MSPaint.exe" "HKEY_CLASSES_ROOT\\SystemFileAssociations\\text\\OpenWithList\\Notepad.exe" "HKEY_CLASSES_ROOT\\SystemFileAssociations\\text\\OpenWithList\\WordPad.exe")

;; default program list - assoc, ftype
(defun ftype-assoc (ext)
      (let ((assoc (shell-command-to-string (concat "assoc ." ext))))
	(if (string-match "\\(.+\\)=\\(.+\\)" assoc)
	    (match-string 2 assoc))))

(defun ftype-program (related)
        (let ((assoc (shell-command-to-string (concat "ftype " related))))
	(if (string-match (concat related "=\\(.+\\)") assoc)
	    (match-string 1 assoc))))

;;ex: (ftype-program (ftype-assoc "txt"))
;; %0 or %1 are replaced with the file name that you want to open.
;; %* is replaced with all of the parameters.
;; %~ n is replaced with all of the remaining parameters, starting with the nth parameter, where n can be any number from 2 to 9.
;; %2 is replaced with the first parameter, %3 with the second, and so on.
