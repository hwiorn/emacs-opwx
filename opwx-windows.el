;;; opwx-windows.el --- Windows backend for emacs-opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee

;; Author: Tim Lee <hwiorn@gmail.com>
;; Keywords: files, processes, tools

;;; Commentary:

;; Windows backend for `emacs-opwx'.
;; Uses asynchronous PowerShell registry inspection returning JSON for
;; non-blocking application discovery, `w32-shell-execute' for default
;; opening, and safe argv launching for specific applications.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'opwx-core)
(require 'opwx-backend)

(declare-function w32-shell-execute "w32fns.c")

(defcustom opwx-windows-terminal "wt.exe"
  "Preferred terminal executable on Windows (e.g. \"wt.exe\", \"pwsh.exe\", \"cmd.exe\")."
  :type 'string
  :group 'opwx)

(defcustom opwx-windows-powershell-executable "powershell.exe"
  "PowerShell executable used for async registry application discovery."
  :type 'string
  :group 'opwx)

;;; Command parsing & expansion

(defun opwx-windows--split-command (cmd-str)
  "Split Windows command template CMD-STR into argv tokens.
Respects double-quoted segments."
  (let ((i 0)
        (len (length cmd-str))
        (tokens nil)
        (buf nil)
        (in-quote nil))
    (while (< i len)
      (let ((ch (aref cmd-str i)))
        (cond
         ((eql ch ?\")
          (setq in-quote (not in-quote)))
         ((and (not in-quote) (memq ch '(?\s ?\t)))
          (when buf
            (push (apply #'string (nreverse buf)) tokens)
            (setq buf nil)))
         (t (push ch buf))))
      (setq i (1+ i)))
    (when buf
      (push (apply #'string (nreverse buf)) tokens))
    (nreverse tokens)))

(defun opwx-windows-expand-command (argv files)
  "Expand Windows `%1' / `%L' / `%*' placeholders in ARGV with FILES."
  (let ((result nil)
        (used nil)
        (first-file (car files)))
    (dolist (tok argv)
      (cond
       ((member tok '("%1" "%L" "%l" "%V" "%v"))
        (setq used t)
        (when first-file (push first-file result)))
       ((equal tok "%*")
        (setq used t)
        (dolist (f files) (push f result)))
       (t (push tok result))))
    (setq result (nreverse result))
    (if (or used (null files))
        result
      (append result files))))

;;; Registry JSON parser & PowerShell script

(defun opwx-windows-parse-registry-json (json-text)
  "Parse PowerShell JSON-TEXT into a list of `opwx-app' structs."
  (let ((trimmed (string-trim (or json-text ""))))
    (when (not (string-empty-p trimmed))
      (condition-case err
          (let* ((parsed (json-parse-string trimmed :object-type 'alist :array-type 'list))
                 (entries (if (and (listp parsed) (consp (car parsed)) (symbolp (caar parsed)))
                              (list parsed)
                            parsed))
                 (apps nil))
            (dolist (entry entries)
              (let* ((id (alist-get 'Id entry))
                     (name (alist-get 'Name entry))
                     (cmd (alist-get 'Command entry))
                     (path (alist-get 'Path entry))
                     (types (alist-get 'Types entry)))
                (when (and name cmd (not (string-empty-p cmd)))
                  (push (opwx-app-create
                         :id (or id (concat "win:" (downcase name)))
                         :name name
                         :command (opwx-windows--split-command cmd)
                         :path path
                         :types (or types '(".*"))
                         :source :windows)
                        apps))))
            (nreverse apps))
        (error
         (opwx-log "Failed parsing Windows JSON: %S" err)
         nil)))))

(defconst opwx-windows--discovery-ps1
  "$ErrorActionPreference = 'SilentlyContinue'
$apps = @{}
function Add-App($id, $name, $cmd, $path, $ext) {
  if (-not $cmd) { return }
  if (-not $apps.ContainsKey($id)) {
    $apps[$id] = [PSCustomObject]@{ Id=$id; Name=$name; Command=$cmd; Path=$path; Types=[System.Collections.Generic.HashSet[string]]::new() }
  }
  if ($ext) { [void]$apps[$id].Types.Add($ext.ToLower()) }
}
Get-ChildItem 'Registry::HKEY_CLASSES_ROOT\\Applications' | ForEach-Object {
  $exe = $_.PSChildName
  $cmd = (Get-ItemProperty -Path \"$($_.PSPath)\\shell\\open\\command\" -Name '(default)').'(default)'
  if ($cmd) {
    $id = 'win:' + $exe.ToLower()
    $name = [System.IO.Path]::GetFileNameWithoutExtension($exe)
    Add-App $id $name $cmd $exe $null
    $st = \"$($_.PSPath)\\SupportedTypes\"
    if (Test-Path $st) {
      (Get-Item $st).Property | ForEach-Object { Add-App $id $name $cmd $exe $_ }
    }
  }
}
$out = $apps.Values | ForEach-Object {
  [PSCustomObject]@{ Id=$_.Id; Name=$_.Name; Command=$_.Command; Path=$_.Path; Types=@($_.Types) }
}
$out | ConvertTo-Json -Compress -Depth 4"
  "Self-contained PowerShell script returning installed Windows apps as JSON.")

(defun opwx-windows-discover-async (callback)
  "Asynchronously discover Windows registered applications via PowerShell."
  (let ((ps (or (executable-find opwx-windows-powershell-executable)
                (executable-find "pwsh.exe"))))
    (if ps
        (opwx-run-process-async
         "windows-registry"
         (list ps "-NoProfile" "-NonInteractive" "-Command" opwx-windows--discovery-ps1)
         (lambda (status output)
           (if (eql status 0)
               (funcall callback (opwx-windows-parse-registry-json output))
             (opwx-log "PowerShell discovery exited %s" status)
             (funcall callback nil))))
      (run-at-time 0 nil callback nil))))

;;; File type detection & launchers

(defun opwx-windows-file-types (file)
  "Return extension type key for FILE on Windows."
  (let ((ext (opwx-file-extension-key file)))
    (when ext (list ext))))

(defun opwx-windows-open-default (files)
  "Open FILES with Windows default association."
  (dolist (f files)
    (let ((native (convert-standard-filename (expand-file-name f))))
      (if (fboundp 'w32-shell-execute)
          (w32-shell-execute "open" native)
        (opwx-launch-detached (list "cmd.exe" "/c" "start" "" native))))))

(defun opwx-windows-open-with-app (app files)
  "Open FILES using Windows APP asynchronously.
Fans out one launch per file when APP uses `%1'/`%L'."
  (let ((batches (if (and (> (length files) 1)
                          (opwx-command-single-file-p (opwx-app-command app)))
                     (mapcar #'list files)
                   (list files))))
    (dolist (batch batches)
      (let* ((native-files (mapcar (lambda (f) (convert-standard-filename (expand-file-name f)))
                                   batch))
             (argv (opwx-windows-expand-command (opwx-app-command app) native-files)))
        (if (opwx-app-terminal app)
            (opwx-windows-open-terminal-command argv)
          (opwx-launch-detached argv (opwx-target-directory batch)))))))

(defun opwx-windows-open-directory (dir)
  "Open DIR in Windows Explorer."
  (let ((native (convert-standard-filename (expand-file-name dir))))
    (opwx-launch-detached (list "explorer.exe" native))))

(defun opwx-windows-open-terminal (dir)
  "Open DIR in `opwx-windows-terminal' (falling back to `cmd.exe')."
  (let ((native (convert-standard-filename (expand-file-name dir)))
        (term (or (executable-find opwx-windows-terminal)
                  (executable-find "pwsh.exe")
                  (executable-find "powershell.exe")
                  "cmd.exe")))
    (if (string-match-p "wt\\(\\.exe\\)?\\'" term)
        (opwx-launch-detached (list term "-d" native))
      (opwx-launch-detached (list term) dir))))

(defun opwx-windows-open-terminal-command (command-argv)
  "Run COMMAND-ARGV inside a Windows terminal emulator."
  (let ((term (or (executable-find opwx-windows-terminal) "cmd.exe")))
    (if (string-match-p "wt\\(\\.exe\\)?\\'" term)
        (opwx-launch-detached (cons term command-argv))
      (opwx-launch-detached (append (list "cmd.exe" "/k") command-argv)))))

(defun opwx-windows-set-os-default (_app file _type-keys &optional callback)
  "Open Windows Default Apps settings / OpenWith UI for FILE.
Modern Windows 10/11 protects UserChoice hashes against direct registry edits."
  (let ((msg "opwx: Opening Windows Default Apps settings (use `opwx-set-default' for instant Emacs defaults)"))
    (message "%s" msg)
    (if (fboundp 'w32-shell-execute)
        (w32-shell-execute "open" "ms-settings:defaultapps")
      (opwx-launch-detached (list "rundll32.exe" "shell32.dll,OpenAs_RunDLL"
                                  (convert-standard-filename (expand-file-name file)))))
    (when callback (funcall callback t msg))))

(opwx-backend-register
 :windows
 (list :discover-async #'opwx-windows-discover-async
       :file-types #'opwx-windows-file-types
       :open-default #'opwx-windows-open-default
       :open-with-app #'opwx-windows-open-with-app
       :open-directory #'opwx-windows-open-directory
       :open-terminal #'opwx-windows-open-terminal
       :open-terminal-command #'opwx-windows-open-terminal-command
       :set-os-default #'opwx-windows-set-os-default))

(provide 'opwx-windows)
;;; opwx-windows.el ends here
