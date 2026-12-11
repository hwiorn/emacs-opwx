;;; opwx-dired.el --- Optional Dired keybindings for emacs-opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee

;; Author: Tim Lee <hwiorn@gmail.com>
;; Keywords: files, processes, tools

;;; Commentary:

;; Optional opt-in Dired minor mode (`opwx-dired-mode') providing convenient
;; keybindings without modifying global `dired-mode-map' at load time.

;;; Code:

(require 'opwx-core)

(declare-function opwx-open "opwx")
(declare-function opwx-open-with "opwx")
(declare-function opwx-apps "opwx")
(declare-function opwx-open-directory "opwx")
(declare-function opwx-open-terminal "opwx")
(declare-function opwx-trash "opwx")
(declare-function opwx-trash-undo "opwx-core")
(declare-function opwx-run-in-docker "opwx")

(defvar opwx-dired-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "E") #'opwx-open-with)
    (define-key map (kbd "C-c o o") #'opwx-open)
    (define-key map (kbd "C-c o a") #'opwx-apps)
    (define-key map (kbd "C-c o d") #'opwx-open-directory)
    (define-key map (kbd "C-c o t") #'opwx-open-terminal)
    (define-key map (kbd "C-c o x") #'opwx-trash)
    (define-key map (kbd "C-c o u") #'opwx-trash-undo)
    (define-key map (kbd "C-c o r") #'opwx-run-in-docker)
    map)
  "Keymap for `opwx-dired-mode'.")

;;;###autoload
(define-minor-mode opwx-dired-mode
  "Minor mode enabling `emacs-opwx' keybindings in Dired buffers."
  :lighter " OPWX-Dired"
  :keymap opwx-dired-mode-map
  :group 'opwx)

(provide 'opwx-dired)
;;; opwx-dired.el ends here
