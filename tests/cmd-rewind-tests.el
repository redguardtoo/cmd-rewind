;;; cmd-rewind-tests.el ---  unit tests for cmd-rewind -*- coding: utf-8 -*-

;; Author: Chen Bin

;;; License:

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation; either version 3, or (at your option)
;; any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program; if not, write to the Free Software
;; Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.

;;; Commentary:
;;; Code:

(require 'ert)
(require 'cmd-rewind)

(defun cmd-rewind-test-command ()
  "Test commands that call `completing-read' once."
  (interactive)
  (completing-read "Choose: " '("apple" "banana" "cherry")))

(defun cmd-rewind-test-require-match-command ()
  "Test command that completes and exits the minibuffer with require-match."
  (interactive)
  (completing-read "Choose: " '("apple" "banana" "cherry") nil t))

(ert-deftest cmd-rewind-test-record-initial-input ()
  (let ((cmd-rewind-last-session nil)
        (cmd-rewind-excluded-commands nil)
        (cmd-rewind-debug t))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _args) "banana")))
      (let ((current-minibuffer-command 'cmd-rewind-test-command))
        (apply #'cmd-rewind-around-completing-read
               (lambda (&rest _args) "banana")
               '("Choose: " ("apple" "banana" "cherry") nil nil "ban"))))
    (message "Recorded session: %S" cmd-rewind-last-session)
    (should (equal
             (plist-get cmd-rewind-last-session :completing-read-input)
             "ban"))))

(ert-deftest cmd-rewind-test-record-input-before-exit-command ()
  (let ((cmd-rewind-last-session nil)
        (cmd-rewind-excluded-commands '("^execute-extended-command$"))
        (cmd-rewind-command-start-directory nil))
    (unwind-protect
        (progn
          (cmd-rewind-mode 1)
          ;; `minibuffer-complete-and-exit' both completes "app" to "apple"
          ;; and exits the minibuffer in one command.
          (execute-kbd-macro
           (kbd "M-x cmd-rewind-test-require-match-command RET app RET"))
          (should (eq (plist-get cmd-rewind-last-session :command)
                      'cmd-rewind-test-require-match-command))
          (should (equal
                   (plist-get cmd-rewind-last-session :completing-read-input)
                   "app"))
          (should (equal
                   (nth 1 (plist-get cmd-rewind-last-session
                                     :completing-read-args))
                   '("apple" "banana" "cherry"))))
      (cmd-rewind-mode -1))))

(ert-deftest cmd-rewind-test-resume-captures-edited-input ()
  (let ((cmd-rewind-last-session nil)
        (cmd-rewind-excluded-commands '("^execute-extended-command$"))
        (cmd-rewind-command-start-directory nil))
    (unwind-protect
        (progn
          (cmd-rewind-mode 1)
          (execute-kbd-macro
           (kbd "M-x cmd-rewind-test-command RET banana RET"))
          (should (equal
                   (plist-get cmd-rewind-last-session :completing-read-input)
                   "banana"))
          ;; Replay the session, replace the restored input, and exit.
          (execute-kbd-macro
           (kbd "M-x cmd-rewind-resume RET C-a C-k cherry RET"))
          (should (eq (plist-get cmd-rewind-last-session :command)
                      'cmd-rewind-test-command))
          (should (equal
                   (plist-get cmd-rewind-last-session :completing-read-input)
                   "cherry")))
      (cmd-rewind-mode -1))))

(ert-run-tests-batch-and-exit)
;;; cmd-rewind-tests.el ends here
