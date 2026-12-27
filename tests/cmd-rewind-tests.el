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

(defun cmd-rewind-test-two-calls-command ()
  "Test command that calls `completing-read' twice."
  (interactive)
  (completing-read "First: " '("alpha" "beta"))
  (completing-read "Second: " '("gamma" "delta")))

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
        (cmd-rewind-excluded-commands '("^execute-extended-command$"
                                        "^cmd-rewind-resume$"))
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

(ert-deftest cmd-rewind-test-capture-input-reuses-unchanged-tick ()
  (let* ((session (list :command 'cmd-rewind-test-command
                        :completing-read-input "old"
                        :completing-read-input-captured-p t))
         (cmd-rewind-last-session session)
         (capture-count 0))
    (cl-letf (((symbol-function 'minibufferp)
               (lambda (&optional _buffer) t))
              ((symbol-function 'minibuffer-contents-no-properties)
               (lambda (&rest _args)
                 (setq capture-count (1+ capture-count))
                 "captured")))
      (with-temp-buffer
        (setq-local cmd-rewind--last-input-tick nil)
        (cmd-rewind-capture-input-before-command session)
        (should (= capture-count 1))
        (should (equal (plist-get session :completing-read-input)
                       "captured"))

        ;; The minibuffer text did not change, so do not copy it again.
        (cmd-rewind-capture-input-before-command session)
        (should (= capture-count 1))

        ;; A text change must be captured.
        (insert "x")
        (cmd-rewind-capture-input-before-command session)
        (should (= capture-count 2))))))

(ert-deftest cmd-rewind-test-resume-replays-while-resume-command-excluded ()
  (let* ((saved-args '("Saved: " ("one" "two") nil nil "one"))
         (session (list :command 'cmd-rewind-test-command
                        :completing-read-args saved-args
                        :directory default-directory
                        :prefix nil
                        :completing-read-input "one"))
         (cmd-rewind-last-session session)
         (cmd-rewind-excluded-commands '("^cmd-rewind-resume$"))
         (cmd-rewind-replay-session session)
         (cmd-rewind-completing-read-replaying-p nil)
         (current-minibuffer-command 'cmd-rewind-resume)
         (called-args nil))
    (cmd-rewind-around-completing-read
     (lambda (&rest args)
       (setq called-args args)
       "selected")
     "Choose: " '("apple" "banana" "cherry") nil nil nil)

    (should (equal called-args saved-args))
    (should cmd-rewind-completing-read-replaying-p)))

(ert-deftest cmd-rewind-test-replay-only-once ()
  (let* ((session (list :command 'cmd-rewind-test-two-calls-command
                        :completing-read-args
                        '("Saved: " ("one" "two") nil t "one")
                        :directory default-directory
                        :prefix nil
                        :completing-read-input "one"))
         (cmd-rewind-last-session session)
         (cmd-rewind-excluded-commands nil)
         (cmd-rewind-replay-session session)
         (cmd-rewind-completing-read-replaying-p nil)
         (current-minibuffer-command 'cmd-rewind-test-two-calls-command)
         (calls nil)
         (orig (lambda (&rest args)
                 (push args calls)
                 "selected")))
    ;; First call replays the saved arguments.
    (cmd-rewind-around-completing-read
     orig "First: " '("alpha" "beta") nil t "alpha")
    (should (equal (car calls)
                   '("Saved: " ("one" "two") nil t "one")))
    (should cmd-rewind-completing-read-replaying-p)

    ;; Second call runs normally instead of replaying the saved call again.
    (cmd-rewind-around-completing-read
     orig "Second: " '("gamma" "delta") nil t nil)
    (should (equal (car calls)
                   '("Second: " ("gamma" "delta") nil t nil)))
    (should (eq (plist-get cmd-rewind-last-session :command)
                'cmd-rewind-test-two-calls-command))))

(ert-deftest cmd-rewind-test-excluded-command-not-replayed ()
  (let* ((session (list :command 'cmd-rewind-test-command
                        :completing-read-args
                        '("Saved: " ("one" "two") nil nil "one")
                        :directory default-directory
                        :prefix nil
                        :completing-read-input "one"))
         (cmd-rewind-last-session session)
         (cmd-rewind-excluded-commands '("^cmd-rewind-test-command$"))
         (cmd-rewind-replay-session session)
         (cmd-rewind-completing-read-replaying-p nil)
         (current-minibuffer-command 'cmd-rewind-test-command)
         (called-args nil))
    (cmd-rewind-around-completing-read
     (lambda (&rest args)
       (setq called-args args)
       "banana")
     "Choose: " '("apple" "banana" "cherry") nil nil "ban")

    ;; An excluded command runs normally instead of using saved arguments.
    (should (equal called-args
                   '("Choose: " ("apple" "banana" "cherry") nil nil "ban")))
    ;; Nothing was recorded or replayed.
    (should (eq cmd-rewind-last-session session))
    (should (equal (plist-get cmd-rewind-last-session :completing-read-input)
                   "one"))))

(ert-deftest cmd-rewind-test-excluded-command-cache-invalidates ()
  (let ((cmd-rewind-excluded-commands '("^foo$"))
        (cmd-rewind--excluded-command-cache (make-hash-table :test 'eq))
        (cmd-rewind--excluded-commands-snapshot nil))
    (should (cmd-rewind-excluded-command-p 'foo))
    (should-not (cmd-rewind-excluded-command-p 'bar))

    (setq cmd-rewind-excluded-commands '("^bar$"))
    (should-not (cmd-rewind-excluded-command-p 'foo))
    (should (cmd-rewind-excluded-command-p 'bar))))

(ert-deftest cmd-rewind-test-default-session-name-truncates-input ()
  (let ((session (list :command 'cmd-rewind-test-command
                       :completing-read-input (make-string 100 ?a))))
    (should (equal (cmd-rewind-default-session-name session)
                   (concat "cmd-rewind-test-command-"
                           (make-string 60 ?a))))))

(ert-deftest cmd-rewind-test-save-delays-serialization-until-confirmed ()
  (let* ((tmpdir (make-temp-file "cmd-rewind-save-" t))
         (session (list :command 'cmd-rewind-test-command
                        :completing-read-args
                        '("Choose: " ("apple" "banana" "cherry") nil nil "one")
                        :directory default-directory
                        :prefix nil
                        :completing-read-input "one"))
         (cmd-rewind-last-session session)
         (cmd-rewind-session-directory tmpdir)
         (confirmed nil)
         (serialized nil))
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name "test-session.sexp" tmpdir)
            (insert "(old)\n"))
          (let ((native-comp-enable-subr-trampolines nil))
            (cl-letf (((symbol-function 'read-string)
                       (lambda (&rest _args) "test-session"))
                      ((symbol-function 'yes-or-no-p)
                       (lambda (&rest _args)
                         (setq confirmed t)
                         nil))
                      ((symbol-function 'cmd-rewind-serialize-session)
                       (lambda (_session)
                         (setq serialized t)
                         "serialized")))
              (should-error (cmd-rewind-save-session) :type 'user-error)
              (should confirmed)
              (should-not serialized))))
      (delete-directory tmpdir t))))

(ert-deftest cmd-rewind-test-save-rejects-invalid-session ()
  (let ((cmd-rewind-last-session
         (list :command (make-symbol "not-a-command")
               :completing-read-args '("Choose: " ("apple"))
               :directory default-directory
               :completing-read-input "")))
    (should-error (cmd-rewind-save-session) :type 'user-error)))

(ert-deftest cmd-rewind-test-load-rejects-invalid-session ()
  (let* ((file (make-temp-file "cmd-rewind-invalid-" nil ".sexp"))
         (session (list :command 'cmd-rewind-test-command
                        :completing-read-args
                        '("Choose: " ("apple" "banana" "cherry") nil nil "one")
                        :directory default-directory
                        :prefix nil
                        :completing-read-input "one"))
         (cmd-rewind-last-session session))
    (unwind-protect
        (progn
          (with-temp-file file
            (insert "(1 2 3)\n"))
          (should-error (cmd-rewind-load-session file) :type 'user-error)
          (should (eq cmd-rewind-last-session session))
          (with-temp-file file
            (insert
             (prin1-to-string
              (list :command (make-symbol "not-a-command")
                    :completing-read-args '("Choose: " ("apple"))
                    :directory default-directory
                    :completing-read-input ""))
             "\n"))
          (should-error (cmd-rewind-load-session file) :type 'user-error)
          (should (eq cmd-rewind-last-session session))
          (should-not (cmd-rewind-valid-session-p
                       (list :command (make-symbol "not-a-command")
                             :completing-read-args
                             '("Choose: " ("apple" "banana" "cherry"))
                             :directory default-directory
                             :completing-read-input ""))))
      (delete-file file))))

(ert-deftest cmd-rewind-test-load-valid-session ()
  (let* ((session (list :command 'cmd-rewind-test-command
                        :completing-read-args
                        '("Choose: " ("apple" "banana" "cherry") nil nil "one")
                        :directory default-directory
                        :prefix nil
                        :completing-read-input "one"))
         (file (make-temp-file "cmd-rewind-valid-" nil ".sexp"))
         (cmd-rewind-last-session nil))
    (unwind-protect
        (progn
          (with-temp-file file
            (insert (prin1-to-string session) "\n"))
          (should (equal (cmd-rewind-load-session file) session))
          (should (equal cmd-rewind-last-session session)))
      (delete-file file))))

(ert-deftest cmd-rewind-test-load-prompt-rejects-directories ()
  (let* ((tmpdir (make-temp-file "cmd-rewind-prompt-" t))
         (session-file (expand-file-name "session.sexp" tmpdir))
         (other-file (expand-file-name "session.txt" tmpdir))
         (session (list :command 'cmd-rewind-test-command
                        :completing-read-args
                        '("Choose: " ("apple" "banana" "cherry") nil nil "one")
                        :directory default-directory
                        :prefix nil
                        :completing-read-input "one"))
         (captured-predicate nil))
    (unwind-protect
        (progn
          (with-temp-file session-file
            (insert (prin1-to-string session) "\n"))
          (with-temp-file other-file
            (insert "not a session\n"))
          (let ((cmd-rewind-session-directory tmpdir)
                (cmd-rewind-last-session nil))
            (cl-letf (((symbol-function 'read-file-name)
                       (lambda (_prompt _directory _default _mustmatch
                                        _initial predicate)
                         (setq captured-predicate predicate)
                         session-file)))
              (should (equal (cmd-rewind-load-session) session))
              (should captured-predicate)
              (should-not (funcall captured-predicate tmpdir))
              (should-not (funcall captured-predicate other-file))
              (should (funcall captured-predicate session-file)))))
      (delete-directory tmpdir t))))

(ert-deftest cmd-rewind-test-resume-falls-back-to-current-directory ()
  (let* ((tmpdir (make-temp-file "cmd-rewind-" t))
         (missing-directory (expand-file-name "missing" tmpdir))
         (session (list :command 'cmd-rewind-test-command
                        :completing-read-args
                        '("Choose: " ("apple" "banana" "cherry") nil nil "one")
                        :directory missing-directory
                        :prefix nil
                        :completing-read-input "one"))
         (cmd-rewind-last-session session)
         (expected-directory default-directory)
         (seen-directory nil))
    (unwind-protect
        (progn
          (cl-letf (((symbol-function 'call-interactively)
                     (lambda (&rest _args)
                       (setq seen-directory default-directory))))
            (cmd-rewind-resume))
          (should (equal seen-directory expected-directory)))
      (delete-directory tmpdir t))))

(ert-run-tests-batch-and-exit)
;;; cmd-rewind-tests.el ends here
