;;; test-helper.el --- Test helper for emacs-opwx -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Tim Lee
;; Author: Tim Lee <hwiorn@gmail.com>

;;; Commentary:
;; Adds project root to `load-path' and provides temporary directory fixtures.

;;; Code:

(require 'ert)

(defvar opwx-test-root
  (file-name-directory
   (directory-file-name
    (file-name-directory (or load-file-name buffer-file-name))))
  "Root directory of the emacs-opwx repository.")

(add-to-list 'load-path opwx-test-root)

(defmacro opwx-test-with-temp-dir (var &rest body)
  "Create a temporary directory bound to VAR, run BODY, then delete it."
  (declare (indent 1) (debug t))
  `(let ((,var (make-temp-file "opwx-test-" t)))
     (unwind-protect
         (progn ,@body)
       (when (file-exists-p ,var)
         (delete-directory ,var t)))))

(provide 'test-helper)
;;; test-helper.el ends here
