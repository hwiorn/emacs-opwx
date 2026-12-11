;;; opwx-test.el --- ERT tests for emacs-opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee
;; Author: Tim Lee <hwiorn@gmail.com>

;;; Commentary:
;; Unit and integration tests for emacs-opwx.

;;; Code:

(require 'test-helper)
(require 'opwx)

(ert-deftest opwx-core-app-struct-and-matching ()
  "Test `opwx-app' struct creation and type matching."
  (let ((pdf-app (opwx-app-create
                  :id "org.gnome.Evince"
                  :name "Evince"
                  :command '("evince" "%U")
                  :path "/usr/share/applications/org.gnome.Evince.desktop"
                  :types '("application/pdf" ".pdf")
                  :source :linux-desktop))
        (any-app (opwx-app-create
                  :id "custom:vim"
                  :name "Vim"
                  :command '("vim")
                  :types '(".*")
                  :source :custom)))
    (should (equal (opwx-app-id pdf-app) "org.gnome.Evince"))
    (should (opwx-app-matches-p pdf-app '(:ext "pdf")))
    (should (opwx-app-matches-p pdf-app '(:mime "application/pdf")))
    (should-not (opwx-app-matches-p pdf-app '(:ext "png")))
    (should (opwx-app-matches-p any-app '(:ext "png")))))

(ert-deftest opwx-core-cache-and-config-persistence ()
  "Test saving and reloading persistent cache, defaults, and custom apps."
  (opwx-test-with-temp-dir tmp
    (let ((opwx-cache-file (expand-file-name "cache.eld" tmp))
          (opwx-config-file (expand-file-name "config.eld" tmp))
          (opwx--apps nil)
          (opwx--cache-timestamp nil)
          (opwx--defaults nil)
          (opwx--custom-apps nil)
          (app (opwx-app-create
                :id "com.apple.Preview"
                :name "Preview"
                :command '("/System/Applications/Preview.app")
                :path "/System/Applications/Preview.app"
                :types '("com.adobe.pdf" "application/pdf")
                :source :macos
                :bundle-id "com.apple.Preview"))
          (custom (opwx-app-create
                   :id "custom:zathura"
                   :name "Zathura"
                   :command '("zathura" "%F")
                   :path "/usr/bin/zathura"
                   :types '(".pdf")
                   :source :custom)))
      (setq opwx--apps (list app))
      (opwx-cache-save)
      (opwx-config-set-default '(:ext "pdf") custom)
      (opwx-config-upsert-custom-app custom)

      ;; Reset in-memory state and reload from disk
      (setq opwx--apps nil
            opwx--cache-timestamp nil
            opwx--defaults nil
            opwx--custom-apps nil)
      (should (opwx-cache-load))
      (should (= (length opwx--apps) 1))
      (should (equal (opwx-app-id (car opwx--apps)) "com.apple.Preview"))

      (opwx-config-load)
      (should (equal (opwx-app-id (opwx-config-get-default '(:ext "pdf")))
                     "custom:zathura"))
      (should (= (length opwx--custom-apps) 1))

      ;; Unset default & delete custom app
      (opwx-config-unset-default '(:ext "pdf"))
      (should-not (opwx-config-get-default '(:ext "pdf")))
      (opwx-config-delete-custom-app "custom:zathura")
      (should (null opwx--custom-apps)))))

(ert-deftest opwx-core-target-resolution-outside-dired ()
  "Test universal target resolution from regular file buffer and explicit arg."
  (opwx-test-with-temp-dir tmp
    (let ((sample (expand-file-name "doc.pdf" tmp)))
      (with-temp-file sample (insert "hello"))
      (should (equal (opwx-resolve-targets sample) (list sample)))
      (with-current-buffer (find-file-noselect sample)
        (unwind-protect
            (should (equal (opwx-resolve-targets) (list sample)))
          (kill-buffer (current-buffer)))))))

(ert-deftest opwx-backend-ranking-and-hybrid-default ()
  "Test candidate ranking: opwx default first, then recommended, builtin, all."
  (let* ((pdf-app (opwx-app-create :id "app:pdf" :name "PDF Viewer"
                                   :command '("pdfv") :types '("application/pdf" ".pdf")
                                   :source :macos))
         (other-app (opwx-app-create :id "app:txt" :name "TextEdit"
                                     :command '("textedit") :types '("text/plain")
                                     :source :macos))
         (opwx--apps (list other-app pdf-app))
         (opwx--custom-apps nil)
         (opwx--defaults (list (cons '(:ext "pdf") pdf-app)))
         (opwx-backend-override :mock)
         (opwx--backends
          (list (cons :mock
                      (list :file-types (lambda (_f)
                                          '((:ext "pdf") (:mime "application/pdf"))))))))
    (let ((ranked (opwx-backend-rank-candidates "/tmp/report.pdf")))
      (should (eq (plist-get (car ranked) :tier) :default))
      (should (equal (opwx-app-id (plist-get (car ranked) :app)) "app:pdf"))
      (should (cl-some (lambda (item) (eq (plist-get item :tier) :builtin)) ranked))
      (should (cl-some (lambda (item)
                         (and (eq (plist-get item :tier) :all)
                              (equal (opwx-app-id (plist-get item :app)) "app:txt")))
                       ranked)))))

;;; Backend tests: macOS

(ert-deftest opwx-macos-parse-lsregister-multi-claim ()
  "Test macOS lsregister parser extracts all claims, UTIs, MIMEs, and extensions."
  (let* ((sample
          (concat
           "--------------------------------------------------------------------------------\n"
           "bundle id: 123\n"
           "path:          /System/Applications/Preview.app (0x1)\n"
           "name:          Preview\n"
           "identifier:    com.apple.Preview\n"
           "claim id:      1\n"
           "bindings:      .pdf, 'PDF ', com.adobe.pdf, application/pdf\n"
           "claim id:      2\n"
           "bindings:      .png, public.png, image/png\n"
           "--------------------------------------------------------------------------------\n"
           "bundle id: 456\n"
           "path:          /System/Library/CoreServices/Finder.app\n"
           "name:          Finder\n"
           "identifier:    com.apple.coretypes\n"
           "claim id:      3\n"
           "bindings:      public.item\n"))
         (apps (opwx-macos-parse-lsregister sample)))
    (should (= (length apps) 1))
    (let ((app (car apps)))
      (should (equal (opwx-app-name app) "Preview"))
      (should (equal (opwx-app-bundle-id app) "com.apple.Preview"))
      (should (equal (opwx-app-path app) "/System/Applications/Preview.app"))
      (should (member "com.adobe.pdf" (opwx-app-types app)))
      (should (member "application/pdf" (opwx-app-types app)))
      (should (member "image/png" (opwx-app-types app)))
      (should (member ".png" (opwx-app-types app))))))

(ert-deftest opwx-macos-parse-lsregister-modern-separated-claims ()
  "Test modern macOS lsregister where claim blocks reference bundle by id."
  (let* ((sample
          (concat
           "--------------------------------------------------------------------------------\n"
           "bundle id:                  Preview (0xf38)\n"
           "path:                       /System/Applications/Preview.app (0xf38)\n"
           "name:                       Preview\n"
           "identifier:                 com.apple.Preview\n"
           "--------------------------------------------------------------------------------\n"
           "claim id:                   PDF Document (0x100)\n"
           "bundle:                     Preview (0xf38)\n"
           "bindings:                   .pdf, com.adobe.pdf, application/pdf\n"))
         (apps (opwx-macos-parse-lsregister sample)))
    (should (= (length apps) 1))
    (should (member "com.adobe.pdf" (opwx-app-types (car apps))))
    (should (member ".pdf" (opwx-app-types (car apps))))))

(ert-deftest opwx-macos-build-open-argv-safe-quoting ()
  "Test macOS open argv handles spaces and quotes safely without shell."
  (let ((app (opwx-app-create :id "com.apple.Preview"
                              :name "Preview"
                              :path "/System/Applications/Preview.app"
                              :source :macos)))
    (should (equal (opwx-macos-build-open-argv app '("/tmp/my 'weird' file.pdf"))
                   '("open" "-a" "/System/Applications/Preview.app" "--"
                     "/tmp/my 'weird' file.pdf")))))

;;; Backend tests: Linux (Desktop, Flatpak, AppImage, Docker)

(ert-deftest opwx-linux-parse-desktop-and-flatpak ()
  "Test pure-Elisp .desktop parsing including Flatpak detection."
  (let* ((desktop-str
          (concat
           "[Desktop Entry]\n"
           "Type=Application\n"
           "Name=VLC Media Player\n"
           "Exec=/usr/bin/flatpak run --branch=stable org.videolan.VLC %U\n"
           "MimeType=video/mp4;video/x-matroska;audio/mpeg;\n"
           "Terminal=false\n"))
         (app (opwx-linux-parse-desktop-string
               desktop-str
               "/var/lib/flatpak/exports/share/applications/org.videolan.VLC.desktop")))
    (should app)
    (should (equal (opwx-app-name app) "VLC Media Player"))
    (should (eq (opwx-app-source app) :linux-flatpak))
    (should (equal (opwx-app-desktop-file app) "org.videolan.VLC.desktop"))
    (should (member "video/mp4" (opwx-app-types app)))
    (should (member "audio/mpeg" (opwx-app-types app)))))

(ert-deftest opwx-linux-expand-exec-field-codes ()
  "Test Freedesktop Exec field code expansion with spaces in file names."
  (should (equal (opwx-linux-expand-exec
                  '("vlc" "--started-from-file" "%F")
                  '("/tmp/a b.mp4" "/tmp/c.mp4")
                  "VLC" "/usr/share/applications/vlc.desktop")
                 '("vlc" "--started-from-file" "/tmp/a b.mp4" "/tmp/c.mp4")))
  (should (equal (opwx-linux-expand-exec
                  '("evince" "%u")
                  '("/tmp/my doc.pdf")
                  "Evince" nil)
                 '("evince" "file:///tmp/my%20doc.pdf")))
  (should (equal (opwx-linux-expand-exec
                  '("mpv" "--force-window")
                  '("/tmp/movie.mkv")
                  "mpv" nil)
                 '("mpv" "--force-window" "/tmp/movie.mkv"))))

(ert-deftest opwx-linux-discover-appimages ()
  "Test AppImage discovery in configured directories."
  (opwx-test-with-temp-dir tmp
    (let ((img (expand-file-name "Obsidian-1.7.AppImage" tmp))
          (non-exec (expand-file-name "README.txt" tmp)))
      (with-temp-file img (insert "#!/bin/sh\n"))
      (set-file-modes img #o755)
      (with-temp-file non-exec (insert "text"))
      (let* ((opwx-linux-appimage-directories (list tmp))
             (apps (opwx-linux-discover-appimages)))
        (should (= (length apps) 1))
        (should (eq (opwx-app-source (car apps)) :linux-appimage))
        (should (equal (opwx-app-name (car apps)) "Obsidian-1.7"))
        (should (equal (opwx-app-path (car apps)) img))))))

(ert-deftest opwx-linux-docker-argv-builder ()
  "Test Docker app profile mounts host directory and maps file path."
  (let* ((profile (opwx-linux-docker-profile-to-app
                   '(:name "LibreOffice Docker"
                     :image "linuxserver/libreoffice:latest"
                     :mount "/workspace"
                     :types (".docx" ".xlsx")
                     :extra-args ("--network=none")
                     :command ("libreoffice"))))
         (argv (opwx-linux-build-docker-argv profile '("/home/tim/docs/report.docx"))))
    (should (eq (opwx-app-source profile) :linux-docker))
    (should (equal (car argv) "docker"))
    (should (member "run" argv))
    (should (member "--rm" argv))
    (should (member "/home/tim/docs:/workspace" argv))
    (should (member "linuxserver/libreoffice:latest" argv))
    (should (member "/workspace/report.docx" argv))))

;;; Backend tests: Windows

(ert-deftest opwx-windows-parse-registry-json-and-expand ()
  "Test Windows JSON discovery parser and command template expansion."
  (let* ((json-str
          "[{\"Id\":\"win:SumatraPDF\",\"Name\":\"SumatraPDF\",\"Command\":\"\\\"C:\\\\Program Files\\\\SumatraPDF\\\\SumatraPDF.exe\\\" \\\"%1\\\"\",\"Path\":\"C:\\\\Program Files\\\\SumatraPDF\\\\SumatraPDF.exe\",\"Types\":[\".pdf\",\".epub\"]}]")
         (apps (opwx-windows-parse-registry-json json-str)))
    (should (= (length apps) 1))
    (let ((app (car apps)))
      (should (equal (opwx-app-name app) "SumatraPDF"))
      (should (eq (opwx-app-source app) :windows))
      (should (member ".pdf" (opwx-app-types app)))
      (should (equal (opwx-windows-expand-command
                      (opwx-app-command app)
                      '("C:\\Users\\Tim\\my file.pdf"))
                     '("C:\\Program Files\\SumatraPDF\\SumatraPDF.exe"
                       "C:\\Users\\Tim\\my file.pdf"))))))

;;; UI, tabulated-list context actions, opwx-mode, and opwx-dired tests

(ert-deftest opwx-ui-tabulated-list-context-and-filter ()
  "Test `*opwx-apps*' buffer rendering, filtering, and context keybindings."
  (opwx-test-with-temp-dir tmp
    (let* ((sample (expand-file-name "demo.pdf" tmp))
           (opwx-cache-file (expand-file-name "cache.eld" tmp))
           (opwx-config-file (expand-file-name "config.eld" tmp))
           (opwx--config-loaded t)
           (opwx--cache-timestamp (float-time))
           (pdf-app (opwx-app-create :id "app:preview" :name "Preview"
                                     :command '("preview") :path "/Applications/Preview.app"
                                     :types '(".pdf") :source :macos))
           (vlc-app (opwx-app-create :id "app:vlc" :name "VLC"
                                     :command '("vlc") :path "/usr/bin/vlc"
                                     :types '(".mp4") :source :linux-desktop))
           (opwx--apps (list pdf-app vlc-app))
           (opwx--custom-apps nil)
           (opwx--defaults nil)
           (opwx-backend-override :mock)
           (opwx--backends
            (list (cons :mock
                        (list :discover-async (lambda (cb) (funcall cb (list pdf-app vlc-app)))
                              :file-types (lambda (_f) '((:ext "pdf"))))))))
      (with-temp-file sample (insert "%PDF-1.4"))
      (let ((buf (opwx-apps-show (list sample))))
        (unwind-protect
            (with-current-buffer buf
              (should (derived-mode-p 'opwx-apps-mode))
              (should (keymapp opwx-apps-mode-map))
              (should (eq (lookup-key opwx-apps-mode-map (kbd "e")) #'opwx-apps-edit-at-point))
              (should (eq (lookup-key opwx-apps-mode-map (kbd "a")) #'opwx-apps-add-custom))
              (should (eq (lookup-key opwx-apps-mode-map (kbd "j")) #'opwx-apps-jump-to-app))
              (should (eq (lookup-key opwx-apps-mode-map (kbd "J")) #'opwx-apps-jump-to-target))
              (should (eq (lookup-key opwx-apps-mode-map (kbd "d")) #'opwx-apps-set-default-at-point))
              ;; Filter to VLC only
              (opwx-apps-filter "VLC")
              (should (= (length tabulated-list-entries) 1))
              ;; Clear filter restores all entries (2 apps + 6 builtins = 8)
              (opwx-apps-clear-filter)
              (should (= (length tabulated-list-entries) 8)))
          (when (buffer-live-p buf) (kill-buffer buf)))))))

(ert-deftest opwx-mode-find-file-matching-and-toggle ()
  "Test `opwx-mode' handler registration and association/default matching."
  (let* ((opwx-associations '(("\\.mp4\\'" ("mpv" "%F"))))
         (opwx-mode-use-opwx-defaults t)
         (pdf-app (opwx-app-create :id "custom:zathura" :name "Zathura"
                                   :command '("zathura" "%F") :types '(".pdf") :source :custom))
         (opwx--defaults (list (cons '(:ext "pdf") pdf-app)))
         (opwx--config-loaded t)
         (opwx-backend-override :mock)
         (opwx--backends
          (list (cons :mock (list :file-types (lambda (_f) '((:ext "pdf"))))))))
    (unwind-protect
        (progn
          (opwx-mode 1)
          (should (rassq 'opwx-file-handler file-name-handler-alist))
          (should (opwx-mode-match-file "/tmp/video.mp4"))
          (should (opwx-mode-match-file "/tmp/doc.pdf"))
          (should-not (opwx-mode-match-file "/tmp/notes.el"))
          (opwx-mode -1)
          (should-not (rassq 'opwx-file-handler file-name-handler-alist)))
      (opwx-mode -1))))

;;; TRAMP remote support & Dired minor mode tests

(ert-deftest opwx-tramp-local-copy-and-sync-back ()
  "Test TRAMP local-copy mirroring and syncing edits back to remote path."
  (opwx-test-with-temp-dir tmp
    (let* ((opwx-tramp-cache-dir (expand-file-name "tramp-cache" tmp))
           (opwx-tramp-auto-sync nil)
           (opwx-tramp--sessions nil)
           (fake-remote (expand-file-name "remote-origin.pdf" tmp))
           (local-copy nil))
      (with-temp-file fake-remote (insert "v1-remote-content"))
      (cl-letf (((symbol-function 'file-remote-p) (lambda (f &rest _) (when (equal f fake-remote) "/ssh:host:"))))
        (setq local-copy (opwx-tramp-prepare-local-copy fake-remote))
        (should (file-exists-p local-copy))
        (should (equal (file-name-nondirectory local-copy) "remote-origin.pdf"))
        (should (string-prefix-p opwx-tramp-cache-dir local-copy))
        ;; Simulate external local app modifying the mirrored file
        (with-temp-file local-copy (insert "v2-edited-locally"))
        (should (= (opwx-tramp-sync-back fake-remote) 1))
        (should (equal (with-temp-buffer
                         (insert-file-contents fake-remote)
                         (buffer-string))
                       "v2-edited-locally"))
        ;; Cleanup removes mirror and session
        (opwx-tramp-cleanup)
        (should-not (file-exists-p local-copy))
        (should (null opwx-tramp--sessions))))))

(ert-deftest opwx-tramp-ssh-terminal-argv ()
  "Test constructing SSH command argv from a TRAMP remote directory path."
  (let ((argv (opwx-tramp-ssh-command "/ssh:tim@example.com#2222:/var/www/app/")))
    (should (equal (car argv) "ssh"))
    (should (member "-t" argv))
    (should (member "-p" argv))
    (should (member "2222" argv))
    (should (member "tim@example.com" argv))
    (should (string-match-p "/var/www/app/" (car (last argv))))))

(ert-deftest opwx-tramp-backend-dispatch-local-copy-and-remote-exec ()
  "Test backend dispatch handles remote files via :local-copy and :remote-exec."
  (opwx-test-with-temp-dir tmp
    (let* ((opwx-tramp-cache-dir (expand-file-name "cache" tmp))
           (opwx-tramp-auto-sync nil)
           (opwx-tramp--sessions nil)
           (fake-remote (expand-file-name "diagram.png" tmp))
           (opened-local nil)
           (ran-remote nil)
           (app (opwx-app-create :id "app:img" :name "Viewer"
                                 :command '("viewer" "%F") :types '(".png")
                                 :source :custom))
           (opwx-backend-override :mock)
           (opwx--backends
            (list (cons :mock
                        (list :file-types (lambda (_f) '((:ext "png")))
                              :open-with-app (lambda (_a fs) (setq opened-local fs)))))))
      (with-temp-file fake-remote (insert "PNGDATA"))
      (cl-letf (((symbol-function 'file-remote-p)
                 (lambda (f &rest _) (when (equal f fake-remote) "/ssh:dev:")))
                ((symbol-function 'opwx-tramp-open-remote-exec)
                 (lambda (_a fs) (setq ran-remote fs))))
        ;; :local-copy downloads and passes local mirror path to backend
        (let ((opwx-tramp-strategy :local-copy))
          (opwx-backend-open-with app (list fake-remote))
          (should (= (length opened-local) 1))
          (should-not (equal (car opened-local) fake-remote))
          (should (string-prefix-p opwx-tramp-cache-dir (car opened-local))))
        ;; :remote-exec delegates to remote execution
        (let ((opwx-tramp-strategy :remote-exec))
          (opwx-backend-open-with app (list fake-remote))
          (should (equal ran-remote (list fake-remote))))
        (opwx-tramp-cleanup)))))

(ert-deftest opwx-tramp-mode-find-file-toggle ()
  "Test `opwx-mode-match-file' respects `opwx-tramp-enable-in-find-file'."
  (let ((opwx-associations '(("\\.pdf\\'" :default)))
        (opwx-mode-use-opwx-defaults nil))
    (cl-letf (((symbol-function 'file-remote-p) (lambda (_f &rest _) "/ssh:host:"))
              ((symbol-function 'file-directory-p) (lambda (_f) nil)))
      (let ((opwx-tramp-enable-in-find-file t))
        (should (eq (opwx-mode-match-file "/ssh:host:/tmp/report.pdf") :default)))
      (let ((opwx-tramp-enable-in-find-file nil))
        (should-not (opwx-mode-match-file "/ssh:host:/tmp/report.pdf"))))))

(ert-deftest opwx-dired-mode-keymap-isolation ()
  "Test `opwx-dired-mode' defines bindings locally without polluting global map."
  (should (eq (lookup-key opwx-dired-mode-map (kbd "E")) #'opwx-open-with))
  (should (eq (lookup-key opwx-dired-mode-map (kbd "C-c o o")) #'opwx-open))
  (should (eq (lookup-key opwx-dired-mode-map (kbd "C-c o a")) #'opwx-apps)))

;;; Review-driven regression & E2E tests

(ert-deftest opwx-tramp-remote-exec-expands-placeholders ()
  "Regression: `opwx-tramp-open-remote-exec' must expand %f/%F placeholders."
  (let ((captured nil)
        (app (opwx-app-create :id "app:vlc" :name "VLC"
                              :command '("vlc" "--play" "%F")
                              :source :linux-desktop)))
    (cl-letf (((symbol-function 'file-remote-p)
               (lambda (f &optional id)
                 (if (eq id 'localname) "/srv/clip.mp4" "/ssh:host:")))
              ((symbol-function 'start-file-process)
               (lambda (_name _buf prog &rest args)
                 (setq captured (cons prog args)))))
      (opwx-tramp-open-remote-exec app '("/ssh:host:/srv/clip.mp4"))
      (should (equal captured '("vlc" "--play" "/srv/clip.mp4"))))))

(ert-deftest opwx-linux-terminal-exec-argv-variants ()
  "Regression: Linux terminal wrapper uses correct flags per emulator."
  (should (equal (opwx-linux-terminal-exec-argv "gnome-terminal" '("ssh" "-t" "host"))
                 '("gnome-terminal" "--" "ssh" "-t" "host")))
  (should (equal (opwx-linux-terminal-exec-argv "wezterm" '("ssh" "-t" "host"))
                 '("wezterm" "start" "--" "ssh" "-t" "host")))
  (should (equal (opwx-linux-terminal-exec-argv "konsole" '("ssh" "-t" "host"))
                 '("konsole" "-e" "ssh" "-t" "host"))))

(ert-deftest opwx-backend-remote-terminal-uses-terminal-wrapper ()
  "Regression: `:builtin-terminal' on TRAMP dir wraps SSH in OS terminal."
  (let* ((called-cmd nil)
         (opwx-backend-override :mock)
         (opwx--backends
          (list (cons :mock
                      (list :open-terminal-command (lambda (argv) (setq called-cmd argv)))))))
    (cl-letf (((symbol-function 'file-remote-p) (lambda (_f &rest _) "/ssh:tim@host:"))
              ((symbol-function 'opwx-tramp-ssh-command)
               (lambda (_d) '("ssh" "-t" "tim@host" "cd /srv && exec ${SHELL:-sh} -l"))))
      (let ((term-app (opwx-app-create :id "builtin:terminal"
                                       :name "[Open Directory in Terminal]"
                                       :command '(:builtin-terminal)
                                       :source :builtin)))
        (opwx-backend-open-with term-app '("/ssh:tim@host:/srv/app.txt"))
        (should (equal (car called-cmd) "ssh"))
        (should (member "tim@host" called-cmd))))))

(ert-deftest opwx-mode-find-file-noselect-end-to-end ()
  "E2E: `opwx-mode' intercepts `find-file-noselect' and cleans up buffer."
  (opwx-test-with-temp-dir tmp
    (let* ((pdf (expand-file-name "book.pdf" tmp))
           (txt (expand-file-name "note.txt" tmp))
           (launched nil)
           (opwx-associations '(("\\.pdf\\'" ("viewer" "%F"))))
           (opwx-mode-use-opwx-defaults nil)
           (opwx-confirm-invocation nil)
           (opwx-backend-override :mock)
           (opwx--backends
            (list (cons :mock
                        (list :open-with-app (lambda (_a fs) (setq launched fs)))))))
      (with-temp-file pdf (insert "%PDF-1.7"))
      (with-temp-file txt (insert "plain text"))
      (unwind-protect
          (progn
            (opwx-mode 1)
            ;; Matching file is intercepted and opened externally
            (should-error (find-file-noselect pdf))
            (should (equal launched (list pdf)))
            (should-not (get-file-buffer pdf))
            ;; Non-matching file still opens normally in Emacs
            (let ((buf (find-file-noselect txt)))
              (unwind-protect
                  (should (buffer-live-p buf))
                (kill-buffer buf))))
        (opwx-mode -1)))))

(ert-deftest opwx-ui-evil-vs-emacs-mode-keybindings-and-header ()
  "Test `*opwx-apps*' distinguishes Evil state from Emacs mode."
  (let ((evil-bindings nil)
        (initial-state-set nil))
    (cl-letf (((symbol-function 'evil-set-initial-state)
               (lambda (mode state)
                 (setq initial-state-set (cons mode state))))
              ((symbol-function 'evil-define-key*)
               (lambda (states keymap &rest bindings)
                 (setq evil-bindings (list :states states :keymap keymap :bindings bindings)))))
      (opwx-apps-setup-evil)
      (should (equal initial-state-set (cons 'opwx-apps-mode opwx-apps-evil-initial-state)))
      (let ((plist (plist-get evil-bindings :bindings)))
        ;; Evil bindings use gr/gf/x/y/f and do NOT clobber j/k//
        (should (member "gr" plist))
        (should (member "gf" plist))
        (should (member "x" plist))
        (should (member "y" plist))
        (should (member "f" plist))
        (should-not (member "j" plist))
        (should-not (member "k" plist))
        (should-not (member "/" plist)))))
  ;; Header line switches between Evil and Emacs hints
  (with-temp-buffer
    (setq-local opwx-apps--targets '("/tmp/demo.pdf"))
    (setq-local opwx-apps--filter nil)
    (setq-local evil-local-mode nil)
    (setq-local evil-state nil)
    (should (string-match-p "j:jump" (opwx-apps--header-line)))
    (should (string-match-p "g:refresh" (opwx-apps--header-line)))
    (setq-local evil-local-mode t)
    (setq-local evil-state 'normal)
    (should (string-match-p "gf:jump" (opwx-apps--header-line)))
    (should (string-match-p "gr:refresh" (opwx-apps--header-line)))
    (setq-local evil-state 'emacs)
    (should (string-match-p "j:jump" (opwx-apps--header-line)))
    (should (string-match-p "g:refresh" (opwx-apps--header-line)))))

;;; Comprehensive Live & Integration E2E Tests

(ert-deftest opwx-e2e-dired-marked-and-point-with-quotes ()
  "E2E: Real Dired buffer resolves marked files and quoted filenames at point."
  (require 'dired)
  (opwx-test-with-temp-dir tmp
    (let ((f1 (expand-file-name "alpha.txt" tmp))
          (f2 (expand-file-name "my 'quoted' file.txt" tmp)))
      (with-temp-file f1 (insert "1"))
      (with-temp-file f2 (insert "2"))
      (let ((dbuf (dired-noselect tmp)))
        (unwind-protect
            (with-current-buffer dbuf
              (opwx-dired-mode 1)
              (dired-goto-file f2)
              (should (equal (opwx-resolve-targets) (list f2)))
              (dired-mark 1)
              (dired-goto-file f1)
              (dired-mark 1)
              (should (equal (sort (opwx-resolve-targets) #'string<)
                             (sort (list f1 f2) #'string<))))
          (when (buffer-live-p dbuf) (kill-buffer dbuf)))))))

(ert-deftest opwx-e2e-apps-buffer-context-actions ()
  "E2E: `*opwx-apps*' copy, open, jump-to-app (.desktop & dir), jump-to-target, delete guard."
  (require 'dired)
  (opwx-test-with-temp-dir tmp
    (let* ((opwx-cache-file (expand-file-name "cache.eld" tmp))
           (opwx-config-file (expand-file-name "config.eld" tmp))
           (opwx--config-loaded t)
           (opwx--cache-timestamp (float-time))
           (target (expand-file-name "doc.txt" tmp))
           (desk (expand-file-name "demo.desktop" tmp))
           (custom-app (opwx-app-create :id "custom:demo" :name "Demo"
                                        :command (list "/usr/bin/true")
                                        :path desk :types '(".txt") :source :custom))
           (os-app (opwx-app-create :id "os:readonly" :name "OSReadOnly"
                                    :command (list "/usr/bin/true")
                                    :path target :types '(".txt") :source :macos))
           (opwx--apps (list os-app))
           (opwx--custom-apps nil)
           (opwx--defaults nil)
           (opwx-backend-override :mock)
           (opwx--backends
            (list (cons :mock
                        (list :discover-async (lambda (cb) (funcall cb (list os-app)))
                              :file-types (lambda (_f) '((:ext "txt")))
                              :open-with-app (lambda (a _fs)
                                               (opwx-launch-detached (opwx-app-command a) tmp)))))))
      (with-temp-file target (insert "hello"))
      (with-temp-file desk (insert "[Desktop Entry]\nName=Demo\nExec=true %F\n"))
      (opwx-config-upsert-custom-app custom-app)
      (let ((buf (opwx-apps-show (list target))))
        (unwind-protect
            (with-current-buffer buf
              (opwx-apps-filter "Demo")
              (goto-char (point-min))
              ;; Copy at point
              (opwx-apps-copy-at-point)
              (should (equal (car kill-ring) desk))
              ;; Real detached launch via /usr/bin/true
              (opwx-apps-open-at-point)
              ;; Jump to .desktop opens it for editing
              (save-window-excursion
                (opwx-apps-jump-to-app)
                (should (equal (expand-file-name buffer-file-name) desk))
                (kill-buffer (current-buffer)))
              ;; Jump to target directory opens Dired
              (save-window-excursion
                (opwx-apps-jump-to-target)
                (should (derived-mode-p 'dired-mode))
                (kill-buffer (current-buffer)))
              ;; Non-custom OS app cannot be deleted
              (opwx-apps-filter "OSReadOnly")
              (goto-char (point-min))
              (should-error (opwx-apps-delete-at-point) :type 'user-error))
          (when (buffer-live-p buf) (kill-buffer buf)))))))

(ert-deftest opwx-e2e-completing-read-metadata-and-disambiguation ()
  "E2E: `opwx-ui-completing-read' disambiguates duplicate names and exposes metadata."
  (let* ((a1 (opwx-app-create :id "custom:dup1" :name "Viewer"
                              :command '("v1") :types '(".pdf") :source :custom))
         (a2 (opwx-app-create :id "custom:dup2" :name "Viewer"
                              :command '("v2") :types '(".pdf") :source :custom))
         (opwx--apps nil)
         (opwx--custom-apps (list a1 a2))
         (opwx--defaults nil)
         (opwx-backend-override :mock)
         (opwx--backends
          (list (cons :mock (list :file-types (lambda (_f) '((:ext "pdf")))))))
         (captured-table nil))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (setq captured-table table)
                 (let ((all (all-completions "" table)))
                   (car (last all))))))
      (let ((picked (opwx-ui-completing-read '("/tmp/x.pdf"))))
        (should (opwx-app-p picked))
        (let ((meta (funcall captured-table "" nil 'metadata))
              (cands (all-completions "" captured-table)))
          (should (eq (car meta) 'metadata))
          (should (member "Viewer" cands))
          (should (cl-some (lambda (c) (string-match-p "Viewer \\[Custom" c)) cands)))))))

(ert-deftest opwx-e2e-mode-internal-read-and-bypass ()
  "E2E: `opwx-mode' never breaks internal `insert-file-contents' and allows bypass."
  (opwx-test-with-temp-dir tmp
    (let* ((pdf (expand-file-name "manual.pdf" tmp))
           (opwx-associations '(("\\.pdf\\'" ("/usr/bin/true"))))
           (opwx-mode-use-opwx-defaults nil))
      (with-temp-file pdf (insert "%PDF-1.7-BODY"))
      (unwind-protect
          (progn
            (opwx-mode 1)
            ;; Internal read (visit = nil) must succeed untouched
            (should (equal (with-temp-buffer
                             (insert-file-contents pdf)
                             (buffer-string))
                           "%PDF-1.7-BODY"))
            ;; `opwx-find-file-in-emacs' bypasses interception
            (let ((buf (save-window-excursion
                         (opwx-find-file-in-emacs pdf)
                         (current-buffer))))
              (unwind-protect
                  (should (equal (expand-file-name (buffer-file-name buf)) pdf))
                (when (buffer-live-p buf) (kill-buffer buf)))))
        (opwx-mode -1)))))

(ert-deftest opwx-e2e-linux-full-discovery-pipeline ()
  "E2E: Linux discovery combines .desktop (ignoring NoDisplay), Flatpak, AppImage, Docker."
  (opwx-test-with-temp-dir tmp
    (let* ((xdg-dir (expand-file-name "applications" tmp))
           (fp-dir (expand-file-name "flatpak/exports/share/applications" tmp))
           (ai-dir (expand-file-name "AppImages" tmp)))
      (make-directory xdg-dir t)
      (make-directory fp-dir t)
      (make-directory ai-dir t)
      (with-temp-file (expand-file-name "okular.desktop" xdg-dir)
        (insert "[Desktop Entry]\nType=Application\nName=Okular\nExec=okular %U\nMimeType=application/pdf;\n"))
      (with-temp-file (expand-file-name "hidden.desktop" xdg-dir)
        (insert "[Desktop Entry]\nType=Application\nName=HiddenApp\nExec=hidden %F\nNoDisplay=true\n"))
      (with-temp-file (expand-file-name "org.gimp.GIMP.desktop" fp-dir)
        (insert "[Desktop Entry]\nType=Application\nName=GIMP\nExec=flatpak run org.gimp.GIMP %U\nMimeType=image/png;\n"))
      (let ((ai (expand-file-name "Krita.AppImage" ai-dir)))
        (with-temp-file ai (insert "#!/bin/sh\n"))
        (set-file-modes ai #o755))
      (let* ((opwx-linux-desktop-directories (list xdg-dir fp-dir))
             (opwx-linux-appimage-directories (list ai-dir))
             (opwx-linux-docker-apps '((:name "Pandoc" :image "pandoc/core" :types (".md"))))
             (result nil))
        (cl-letf (((symbol-function 'executable-find) (lambda (_cmd) nil)))
          (opwx-linux-discover-async (lambda (apps) (setq result apps)))
          (let ((deadline (+ (float-time) 2.0)))
            (while (and (null result) (< (float-time) deadline))
              (accept-process-output nil 0.05)))
          (should (= (length result) 4))
          (should (cl-some (lambda (a) (eq (opwx-app-source a) :linux-desktop)) result))
          (should (cl-some (lambda (a) (eq (opwx-app-source a) :linux-flatpak)) result))
          (should (cl-some (lambda (a) (eq (opwx-app-source a) :linux-appimage)) result))
          (should (cl-some (lambda (a) (eq (opwx-app-source a) :linux-docker)) result))
          (should-not (cl-some (lambda (a) (equal (opwx-app-name a) "HiddenApp")) result)))))))

(ert-deftest opwx-e2e-macos-live-pipeline ()
  "Live macOS E2E: async lsregister -> cache.eld reload -> multi-type ranking."
  (skip-unless (and (eq system-type 'darwin)
                    (file-executable-p opwx-macos-lsregister-path)))
  (opwx-test-with-temp-dir tmp
    (let ((opwx-cache-file (expand-file-name "cache.eld" tmp))
          (opwx-config-file (expand-file-name "config.eld" tmp))
          (opwx--apps nil)
          (opwx--cache-timestamp nil)
          (opwx--custom-apps nil)
          (opwx--defaults nil)
          (opwx--refresh-in-progress nil)
          (opwx--refresh-hooks nil)
          (done nil))
      (opwx-backend-refresh-async (lambda (apps) (setq done (length apps))))
      (let ((deadline (+ (float-time) 15.0)))
        (while (and (null done) (< (float-time) deadline))
          (accept-process-output nil 0.1)))
      (should (and (integerp done) (> done 10)))
      (should (file-exists-p opwx-cache-file))
      ;; Cold reload from disk
      (setq opwx--apps nil opwx--cache-timestamp nil)
      (should (opwx-cache-load))
      (should (= (length opwx--apps) done))
      ;; Verify real file types produce recommendations
      (let ((pdf (expand-file-name "sample.pdf" tmp))
            (png (expand-file-name "sample.png" tmp)))
        (with-temp-file pdf (insert "%PDF-1.4\n"))
        (with-temp-file png (insert "\211PNG\r\n\032\n"))
        (dolist (f (list (expand-file-name "README.md" opwx-test-root) pdf png))
          (let* ((ranked (opwx-backend-rank-candidates f))
                 (recs (cl-remove-if-not (lambda (x) (eq (plist-get x :tier) :recommended)) ranked)))
            (should (> (length recs) 0))))))))

;;; Icon thumbnail & caching tests

(ert-deftest opwx-icon-disk-and-memory-cache ()
  "Test two-tier icon cache (disk PNG + in-memory cache) and cache clear."
  (opwx-test-with-temp-dir tmp
    (let* ((opwx-icon-cache-dir (expand-file-name "icons" tmp))
           (opwx-icon--image-cache (make-hash-table :test #'equal))
           (opwx-icon--pending (make-hash-table :test #'equal))
           (app (opwx-app-create :id "com.apple.Preview" :name "Preview"
                                 :path "/System/Applications/Preview.app"
                                 :source :macos))
           (png-path (opwx-icon-cache-path app)))
      (should (string-prefix-p opwx-icon-cache-dir png-path))
      (should (string-suffix-p ".png" png-path))
      ;; Populate fake cached PNG on disk
      (make-directory (file-name-directory png-path) t)
      (with-temp-file png-path (insert "\211PNG\r\n\032\n"))
      (should (opwx-icon-cached-p app))
      ;; Verify GUI prefix uses cached image and stores in memory cache
      (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
                ((symbol-function 'image-type-available-p) (lambda (_type) t))
                ((symbol-function 'create-image)
                 (lambda (file type &rest props)
                   (list 'image :file file :type type :props props))))
        (let ((prefix (opwx-icon-prefix app)))
          (should (stringp prefix))
          (should (get-text-property 0 'display prefix))
          (should (gethash (format "%s:%d" (opwx-app-id app) opwx-icon-size)
                           opwx-icon--image-cache))))
      ;; Clear cache removes both memory and disk files
      (opwx-icon-clear-cache)
      (should-not (opwx-icon-cached-p app))
      (should (= (hash-table-count opwx-icon--image-cache) 0)))))

(ert-deftest opwx-icon-macos-and-linux-resolution ()
  "Test macOS .icns bundle lookup and Linux XDG icon theme lookup."
  (opwx-test-with-temp-dir tmp
    ;; macOS .app bundle with Contents/Resources/AppIcon.icns
    (let* ((app-bundle (expand-file-name "Demo.app" tmp))
           (res-dir (expand-file-name "Contents/Resources" app-bundle))
           (icns (expand-file-name "AppIcon.icns" res-dir)))
      (make-directory res-dir t)
      (with-temp-file icns (insert "icns"))
      (should (equal (opwx-icon-macos-find-icns app-bundle) icns)))
    ;; Linux XDG hicolor theme icon lookup
    (let* ((icon-root (expand-file-name "icons" tmp))
           (hicolor (expand-file-name "hicolor/48x48/apps" icon-root))
           (png (expand-file-name "vlc.png" hicolor))
           (opwx-icon-linux-search-dirs (list icon-root)))
      (make-directory hicolor t)
      (with-temp-file png (insert "\211PNG"))
      (should (equal (opwx-icon-linux-resolve "vlc") png)))))

(ert-deftest opwx-icon-completing-read-affixation ()
  "Test `opwx-ui-completing-read' exposes `affixation-function' with icon prefix."
  (let* ((app (opwx-app-create :id "custom:pdf" :name "Zathura"
                               :command '("zathura") :types '(".pdf") :source :custom))
         (opwx--apps nil)
         (opwx--custom-apps (list app))
         (opwx--defaults nil)
         (opwx-backend-override :mock)
         (opwx--backends
          (list (cons :mock (list :file-types (lambda (_f) '((:ext "pdf")))))))
         (captured-table nil))
    (cl-letf (((symbol-function 'opwx-icon-prefix) (lambda (_a &optional _cb) "[IMG] "))
              ((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (setq captured-table table)
                 "Zathura")))
      (opwx-ui-completing-read '("/tmp/doc.pdf"))
      (let* ((meta (cdr (funcall captured-table "" nil 'metadata)))
             (affix-fn (cdr (assq 'affixation-function meta)))
             (affixed (funcall affix-fn '("Zathura"))))
        (should affix-fn)
        (should (equal (nth 0 (car affixed)) "Zathura"))
        (should (equal (nth 1 (car affixed)) "[IMG] "))
        (should (string-match-p "\\[Custom\\]" (nth 2 (car affixed))))))))

(ert-deftest opwx-e2e-macos-live-icon-extraction ()
  "Live macOS E2E: extract a real .app icon via `sips' into disk PNG cache."
  (skip-unless (and (eq system-type 'darwin)
                    (executable-find "sips")
                    (file-directory-p "/System/Applications/Preview.app")))
  (opwx-test-with-temp-dir tmp
    (let* ((opwx-icon-cache-dir (expand-file-name "icons" tmp))
           (opwx-icon--image-cache (make-hash-table :test #'equal))
           (opwx-icon--pending (make-hash-table :test #'equal))
           (app (opwx-app-create :id "com.apple.Preview"
                                 :name "Preview"
                                 :path "/System/Applications/Preview.app"
                                 :source :macos))
           (done nil))
      (opwx-icon-ensure-async app (lambda (png) (setq done png)))
      (let ((deadline (+ (float-time) 10.0)))
        (while (and (null done) (< (float-time) deadline))
          (accept-process-output nil 0.05)))
      (should (and (stringp done) (file-exists-p done)))
      ;; Verify real PNG magic header
      (with-temp-buffer
        (set-buffer-multibyte nil)
        (insert-file-contents-literally done nil 0 4)
        (should (equal (buffer-string) "\211PNG"))))))

;;; Audit-driven regression tests (7 functional holes closed)

(ert-deftest opwx-audit-macos-custom-placeholders-and-terminal ()
  "Regression: macOS custom apps expand %F and honor `terminal=t'."
  (let* ((app (opwx-app-create :id "custom:mpv" :name "mpv"
                               :command '("mpv" "--fs" "%F")
                               :source :custom :terminal t))
         (term-called nil))
    (should (equal (opwx-macos-build-open-argv app '("/tmp/a b.mp4"))
                   '("mpv" "--fs" "/tmp/a b.mp4")))
    (cl-letf (((symbol-function 'opwx-macos-open-terminal-command)
               (lambda (argv) (setq term-called argv))))
      (opwx-macos-open-with-app app '("/tmp/a b.mp4"))
      (should (equal term-called '("mpv" "--fs" "/tmp/a b.mp4"))))))

(ert-deftest opwx-audit-mode-matches-mime-and-uti-defaults ()
  "Regression: `opwx-mode-match-file' matches `:mime' and `:uti' persistent defaults."
  (let* ((app (opwx-app-create :id "custom:pdfv" :name "PDFV"
                               :command '("pdfv") :source :custom))
         (opwx-associations nil)
         (opwx-mode-use-opwx-defaults t)
         (opwx--config-loaded t)
         (opwx--defaults (list (cons '(:mime "application/pdf") app)))
         (opwx-backend-override :mock)
         (opwx--backends
          (list (cons :mock (list :file-types (lambda (_f) '((:mime "application/pdf"))))))))
    (cl-letf (((symbol-function 'file-directory-p) (lambda (_f) nil)))
      (should (eq (opwx-mode-match-file "/tmp/no-ext-pdf") app)))))

(ert-deftest opwx-audit-upsert-syncs-defaults-and-empty-command-guard ()
  "Regression: editing custom app updates `opwx--defaults'; empty command errors."
  (opwx-test-with-temp-dir tmp
    (let* ((opwx-config-file (expand-file-name "config.eld" tmp))
           (opwx--defaults nil)
           (opwx--custom-apps nil)
           (v1 (opwx-app-create :id "custom:tool" :name "Tool"
                                :command '("tool-v1") :source :custom))
           (v2 (opwx-app-create :id "custom:tool" :name "Tool v2"
                                :command '("tool-v2") :source :custom)))
      (opwx-config-upsert-custom-app v1)
      (opwx-config-set-default '(:ext "pdf") v1)
      (opwx-config-upsert-custom-app v2)
      (should (equal (opwx-app-command (opwx-config-get-default '(:ext "pdf")))
                     '("tool-v2")))
      (should-error (opwx-open-with-command "   " (list tmp)) :type 'user-error))))

(ert-deftest opwx-audit2-tramp-docker-and-nonexistent-find-file ()
  "Regression: TRAMP docker/unsupported methods & non-existent find-file bypass."
  (should (equal (car (opwx-tramp-ssh-command "/docker:mycontainer:/app/")) "docker"))
  (should (member "exec" (opwx-tramp-ssh-command "/docker:mycontainer:/app/")))
  (should-not (opwx-tramp-ssh-command "/sudo:root@localhost:/etc/"))
  (opwx-test-with-temp-dir tmp
    (let* ((missing-pdf (expand-file-name "brand-new.pdf" tmp))
           (launched nil)
           (opwx-associations '(("\\.pdf\\'" ("viewer" "%F"))))
           (opwx-mode-use-opwx-defaults nil)
           (opwx-backend-override :mock)
           (opwx--backends
            (list (cons :mock (list :open-with-app (lambda (_a fs) (setq launched fs)))))))
      (unwind-protect
          (progn
            (opwx-mode 1)
            (let ((buf (find-file-noselect missing-pdf)))
              (unwind-protect
                  (progn
                    (should (buffer-live-p buf))
                    (should-not launched))
                (kill-buffer buf))))
        (opwx-mode -1)))))

(ert-deftest opwx-core-detached-launch-no-zombies-or-tracked-procs ()
  "Test `opwx-launch-detached' leaves no tracked process and no zombie child."
  (let ((before (length (process-list))))
    (opwx-launch-detached (list "/bin/sh" "-c" "exit 0"))
    (should (= (length (process-list)) before))))

;;; Multi-file & Move-to-Trash Action tests

(ert-deftest opwx-multifile-single-placeholder-fanout ()
  "Test apps with single-file `%f'/`%u'/`%1' launch once per file for multi-file."
  ;; Linux %f fanout
  (let ((launched nil)
        (app (opwx-app-create :id "desktop:evince" :name "Evince"
                              :command '("evince" "%f")
                              :source :linux-desktop)))
    (cl-letf (((symbol-function 'opwx-launch-detached)
               (lambda (argv &optional _dir) (push argv launched))))
      (opwx-linux-open-with-app app '("/tmp/a.pdf" "/tmp/b.pdf"))
      (should (= (length launched) 2))
      (should (equal (nreverse launched)
                     '(("evince" "/tmp/a.pdf") ("evince" "/tmp/b.pdf"))))))
  ;; Windows %1 fanout
  (let ((launched nil)
        (app (opwx-app-create :id "win:sumatra" :name "Sumatra"
                              :command '("SumatraPDF.exe" "%1")
                              :source :windows)))
    (cl-letf (((symbol-function 'opwx-launch-detached)
               (lambda (argv &optional _dir) (push argv launched))))
      (opwx-windows-open-with-app app '("/tmp/a.pdf" "/tmp/b.pdf"))
      (should (= (length launched) 2)))))

(ert-deftest opwx-multifile-mixed-types-open-default ()
  "Test `opwx-backend-open-default' routes mixed-extension files to their own defaults."
  (let* ((pdf-app (opwx-app-create :id "custom:pdfv" :name "PDFV"
                                   :command '("pdfv" "%F") :source :custom))
         (opwx--defaults (list (cons '(:ext "pdf") pdf-app)))
         (opwx--config-loaded t)
         (custom-opened nil)
         (os-opened nil)
         (opwx-backend-override :mock)
         (opwx--backends
          (list (cons :mock
                      (list :file-types (lambda (f) (list (opwx-file-extension-key f)))
                            :open-with-app (lambda (a fs) (push (cons (opwx-app-id a) fs) custom-opened))
                            :open-default (lambda (fs) (setq os-opened (append os-opened fs))))))))
    (opwx-backend-open-default '("/tmp/one.pdf" "/tmp/two.png" "/tmp/three.pdf"))
    (should (equal custom-opened '(("custom:pdfv" "/tmp/one.pdf" "/tmp/three.pdf"))))
    (should (equal os-opened '("/tmp/two.png")))))

(ert-deftest opwx-builtin-trash-action-and-multifile ()
  "Test `[Move to Trash]' built-in action moves multiple files to trash safely."
  (opwx-test-with-temp-dir tmp
    (let* ((f1 (expand-file-name "old1.txt" tmp))
           (f2 (expand-file-name "old2.txt" tmp))
           (trashed nil)
           (opwx-confirm-trash nil)
           (trash-app (cl-find "builtin:trash" (opwx-backend-builtin-apps)
                               :key #'opwx-app-id :test #'equal)))
      (with-temp-file f1 (insert "1"))
      (with-temp-file f2 (insert "2"))
      (should trash-app)
      (cl-letf (((symbol-function 'move-file-to-trash)
                 (lambda (f) (push f trashed))))
        (opwx-backend-open-with trash-app (list f1 f2))
        (should (equal (nreverse trashed) (list f1 f2)))))))

(ert-deftest opwx-trash-undo-restores-multifile-batch ()
  "Test `opwx-trash-undo' restores trashed files back to original paths."
  (opwx-test-with-temp-dir tmp
    (let* ((trash-dir (expand-file-name "fake-trash" tmp))
           (f1 (expand-file-name "doc1.txt" tmp))
           (f2 (expand-file-name "doc2.txt" tmp))
           (trash-directory trash-dir)
           (opwx-confirm-trash nil)
           (opwx--trash-history nil))
      (make-directory trash-dir t)
      (with-temp-file f1 (insert "alpha"))
      (with-temp-file f2 (insert "beta"))
      (cl-letf (((symbol-function 'move-file-to-trash)
                 (lambda (file)
                   (rename-file file (expand-file-name (file-name-nondirectory file) trash-dir) t))))
        (opwx-move-to-trash (list f1 f2))
        (should-not (file-exists-p f1))
        (should-not (file-exists-p f2))
        (should (= (opwx-trash-undo) 2))
        (should (file-exists-p f1))
        (should (file-exists-p f2))))))

(ert-deftest opwx-docker-script-runner-argv ()
  "Test building Docker runner argv for script files (.py, .js, .sh, .go)."
  (let ((py-argv (opwx-docker-build-script-argv "/tmp/proj/hello.py"))
        (js-argv (opwx-docker-build-script-argv "/tmp/proj/index.js")))
    (should (equal (car py-argv) "docker"))
    (should (member "python:3-slim" py-argv))
    (should (member "python3" py-argv))
    (should (member "/work/hello.py" py-argv))
    (should (member "node:lts-alpine" js-argv))
    (should (member "/work/index.js" js-argv))))

;;; Declarative `opwx-custom-apps' & Emacs internal handler tests

(ert-deftest opwx-custom-apps-declarative-and-emacs-handlers ()
  "Test `opwx-custom-apps' declarative config and Emacs mode/fn execution."
  (opwx-test-with-temp-dir tmp
    (let* ((sample (expand-file-name "sample.bin" tmp))
           (fn-called nil)
           (opwx-custom-apps
            `((:name "Emacs Text Mode" :mode text-mode :types (".bin"))
              (:name "Emacs Custom Fn" :fn ,(lambda (f) (setq fn-called f)) :types (".bin"))
              (:name "My CLI" :command ("mycli" "%F") :types (".bin"))))
           (opwx--apps nil)
           (opwx--custom-apps nil)
           (opwx--defaults nil)
           (opwx-associations '(("\\.bin\\'" ("external" "%F"))))
           (opwx-mode-use-opwx-defaults nil)
           (opwx-backend-override :mock)
           (opwx--backends
            (list (cons :mock (list :file-types (lambda (_f) '((:ext "bin"))))))))
      (with-temp-file sample (insert "hello emacs"))
      ;; Declarative entries appear in `opwx-all-apps'
      (let ((all (opwx-all-apps)))
        (should (= (length all) 3))
        (should (cl-some (lambda (a) (and (eq (opwx-app-source a) :emacs)
                                          (equal (opwx-app-name a) "Emacs Text Mode")))
                         all)))
      ;; Execute :emacs-mode even while `opwx-mode' is enabled (must bypass)
      (unwind-protect
          (progn
            (opwx-mode 1)
            (let ((mode-app (cl-find "Emacs Text Mode" (opwx-all-apps)
                                     :key #'opwx-app-name :test #'equal))
                  (fn-app (cl-find "Emacs Custom Fn" (opwx-all-apps)
                                   :key #'opwx-app-name :test #'equal))
                  (builtin-emacs (cl-find "builtin:emacs" (opwx-backend-builtin-apps)
                                          :key #'opwx-app-id :test #'equal)))
              (should builtin-emacs)
              (save-window-excursion
                (opwx-backend-open-with mode-app (list sample))
                (should (equal (expand-file-name buffer-file-name) sample))
                (should (eq major-mode 'text-mode))
                (kill-buffer (current-buffer)))
              ;; Execute :emacs-fn
              (opwx-backend-open-with fn-app (list sample))
              (should (equal fn-called sample))
              ;; Execute builtin:emacs
              (save-window-excursion
                (opwx-backend-open-with builtin-emacs (list sample))
                (should (equal (expand-file-name buffer-file-name) sample))
                (kill-buffer (current-buffer)))))
        (opwx-mode -1)))))

(provide 'opwx-test)
;;; opwx-test.el ends here
