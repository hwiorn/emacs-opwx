;;tt
;;HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\ Explorer\FileExts<

;;HKEY_CURRENT_USER\SOFTWARE\RegisteredApplications
;;HKEY_LOCAL_MACHINE\SOFTWARE\RegisteredApplications
;;BandiZip -> SOFTWARE\Bandizip\Capabilities


;; CLASS_ROOT
;; FileExt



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

;; ProgPath
(setq ppx "Bandizip.7z")
(let*  ((prog-path (concat "HKEY_CLASSES_ROOT\\" ppx))
        (prog-data (cdr (assoc prog-path (w32reg-read prog-path))))
        (prog-name (elt (assoc "(Default)" prog-data) 2))
        (open-path (concat prog-path "\\shell\\open\\command"))
        (open-data (cdr (assoc open-path (w32reg-read open-path))))
        (open-name (elt (assoc "(Default)" open-data) 2)))
  open-name)

;;App Pth
;; (w32reg-read "HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\App Paths")
(setq xxx "write.exe")
(elt (assoc "(Default)" (cdr (car (w32reg-read (concat "HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\App Paths\\" xxx))))) 2)



;;Registered Application Associations
(dolist (sw (cdr (car (w32reg-read "HKLM\\SOFTWARE\\RegisteredApplications"))))
  ;;  (message "%s" sw)
  (message "%s" (w32reg-read (concat "HKLM\\" (elt sw 2) "\\FileAssociations")))
  )

(setq zzz "Bandizip.z")
(replace-regexp-in-string "\n" ""
                          (substring (shell-command-to-string (concat "ftype " zzz))
                                     (length (concat zzz "="))))


;;Supported types
(dolist (app (w32reg-read "HKEY_CLASSES_ROOT\\Applications"))
  (let ((supported (w32reg-read (concat (car app) "\\SupportedTypes"))))
    (when supported
      (message "types %s" supported))
    ))

;;extension and Perceived type
(dolist (app (w32reg-read "HKEY_CLASSES_ROOT\\SystemFileAssociations"))
  (dolist (type (w32reg-read (concat (car app) "\\OpenWithList")))
    (message "types %s" (car type))
    ))
