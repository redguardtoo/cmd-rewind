;;; cmd-rewind.el --- Resume the last completing-read session     -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Chen Bin

;; Author: Chen Bin <chb_sh@hotmail.com>
;; Package-Version: 1.0.2
;; Package-Requires: ((emacs "29.1"))
;; Keywords: convenience, tools
;; URL: https://github.com/redguardtoo/cmd-rewind

;; SPDX-License-Identifier: GPL-3.0-or-later

;; This program is free software: you can redistribute it and/or
;; modify it under the terms of the GNU General Public License as published
;; by the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;; This file is NOT part of GNU Emacs.

;;; Commentary:

;; A completion-front-end-independent approximation of `ivy-resume' for
;; named interactive commands which use the built-in `completing-read'.
;;
;; The package records the arguments passed to `completing-read', the input
;; visible when the minibuffer exits, and the command/buffer context.
;; Calling `cmd-rewind-resume' re-runs that command and replays the saved
;; `completing-read' call with the saved arguments and last input.
;; Calling `cmd-rewind-clear' to clear the last recorded session.
;;
;; Each command must call `completing-read' only once.  Add commands that call it
;; multiple times to `cmd-rewind-excluded-commands'.
;;
;; Sessions can also be saved to and loaded from files:
;;   - `cmd-rewind-save-session' saves the current session to a file.
;;   - `cmd-rewind-load-session' loads a previously saved session from a file.
;;
;; Session files are stored in `cmd-rewind-session-directory', which defaults
;; to a "~/.emacs.d/cmd-rewind-sessions/".
;; The save and load commands allow sessions to be reused across Emacs
;; restarts, provided the saved arguments and completion data remain usable.
;;
;; Anonymous interactive functions are not recorded or replayed.
;;
;; If you use Ivy/Counsel/Swiper, use `ivy-resume' instead.
;; If you use Vertico (e.g., together with Consult), use `vertico-repeat'.
;; `cmd-rewind' targets the built-in `completing-read' with no
;; completion front-end (or front-ends that do not provide their own
;; resume command).
;;
;; Note for command developers:
;; When `cmd-rewind-replay-session' is non-nil, `cmd-rewind' will replay the
;; saved `completing-read' call using its original arguments.
;; If the command performs expensive work solely to prepare the collection,
;; you may skip that work during replay, provided the saved collection remains
;; valid.
;;
;; `cmd-rewind-replay-session' is like,
;;   (list :command command
;;         :completing-read-args arguments
;;         :directory directory
;;         :prefix command-prefix
;;         :completing-read-input user-input)
;;
;; So get collection of original `completing-read' is,
;;   (setq collection (nth 1 (plist-get cmd-rewind-replay-session
;;                                      :completing-read-args)))
;;
;; An advanced example for command developer (Note: `lexical-binding'
;; should not be nil),
;;
;;   (defun my-completion-table (candidates)
;;     "Create a completion table CANDIDATES."
;;     (lambda (string pred action)
;;        (cond
;;         ((eq action 'metadata)
;;          `(metadata (category . my-command)))
;;         ((eq action 'original-candidates)
;;          candidates)
;;         (t
;;          (complete-with-action action candidates string pred)))))
;;
;;   (defun my-computing ()
;;     "Do some computing here."
;;     '(("Apple" . "My apple") ("Peach" . "My peach")))
;;
;;   (defun my-command ()
;;     "My command."
;;     (interactive)
;;     (let* ((replay-session (and (boundp 'cmd-rewind-replay-session)
;;                                 cmd-rewind-replay-session))
;;            (candidates
;;             (cond
;;              (replay-session
;;               ;; `my-command' is started by `cmd-rewind-resume'
;;               ;; Avoid execution of `my-computing' here, use cached data
;;               ;; Note COLLECTION is second parameters of `completing-read'
;;               ;; See `my-completion-table' for details
;;               (funcall (nth 1 (plist-get replay-session
;;                                          :completing-read-args))
;;                        nil
;;                        nil
;;                        'original-candidates))
;;              (t
;;               (my-computing))))
;;            (selected (completing-read "Select fruit: "
;;                                       (my-completion-table candidates))))
;;       (message "Selected fruit: %s" (cdr (assoc selected candidates)))))

;;; Code:
(require 'cl-lib)
(require 'subr-x)

(defgroup cmd-rewind nil
  "Resume the last `completing-read' session."
  :group 'minibuffer
  :prefix "cmd-rewind-")

(defcustom cmd-rewind-session-directory
  (expand-file-name "cmd-rewind-sessions/" user-emacs-directory)
  "Directory where cmd-rewind sessions are stored."
  :type 'directory
  :group 'cmd-rewind)

(defcustom cmd-rewind-excluded-commands
  '("^cmd-rewind-resume$"
    "^cmd-rewind-save-session$"
    "^cmd-rewind-load-session$"
    "^.*-buffer$"
    "^describe-.*$"
    "^apropos.*$"
    "^bookmark-.*$"
    "recentf"
    "^execute-extended-command$"
    "^helpful-.*$"
    "imenu"
    "^find-function$"
    "^find-variable$")
  "Regular expressions matching excluded command names."
  :group 'cmd-rewind
  :type '(repeat string))

(defvar cmd-rewind-debug nil
  "Non-nil enables debug messages.")

(defvar cmd-rewind-last-session nil
  "Plist describing the most recently recorded `completing-read' call.")

(defvar cmd-rewind-replay-session nil
  "Dynamically bound session being replayed, or nil.")

(defvar cmd-rewind-completing-read-replaying-p nil
  "Non-nil while replaying or after replaying the saved `completing-read' call.")

(defvar cmd-rewind-command-start-directory nil
  "Directory before the current interactive command started.")

(defvar-local cmd-rewind--last-input-tick nil
  "Buffer modification tick of the last captured minibuffer input.")

(defvar cmd-rewind--excluded-command-cache (make-hash-table :test 'eq)
  "Cache of command symbols to exclusion results.")

(defvar cmd-rewind--excluded-commands-snapshot nil
  "Snapshot of `cmd-rewind-excluded-commands' used by the cache.")

(defun cmd-rewind-current-session-p (session)
  "Return non-nil if SESSION is the current recorded session."
  (eq session cmd-rewind-last-session))

(defun cmd-rewind-capture-command-directory ()
  "Capture `default-directory' before an interactive command."
  (unless (minibufferp)
    (setq cmd-rewind-command-start-directory default-directory)))

(defun cmd-rewind-capture-input-before-command (session)
  "Capture minibuffer input before each command and save it into SESSION."
  (when (and (minibufferp)
             (cmd-rewind-current-session-p session))
    (let ((tick (buffer-chars-modified-tick)))
      ;; Capture before the command runs so the saved input is the state
      ;; before completion/selection commands (e.g. pressing RET) change it.
      ;; Commands that do not modify the minibuffer can reuse the last capture.
      (unless (and (plist-get session :completing-read-input-captured-p)
                   (eq tick cmd-rewind--last-input-tick))
        (setq cmd-rewind-last-session
              (plist-put cmd-rewind-last-session
                         :completing-read-input
                         (minibuffer-contents-no-properties)))
        (setq cmd-rewind-last-session
              (plist-put cmd-rewind-last-session
                         :completing-read-input-captured-p
                         t))
        (setq cmd-rewind--last-input-tick tick)))))

(defun cmd-rewind-capture-input-before-exit-minibuffer (session)
  "Capture minibuffer input on exit and save it into SESSION."
  (when (and (not (plist-get session :completing-read-input-captured-p))
             (cmd-rewind-current-session-p session))
    ;; Fallback if `cmd-rewind-capture-input-before-command' did not run.
    ;; Otherwise keep the pre-exit state so replaying restores the input
    ;; before the exit command (e.g. completion or selection) changed it.
    (setq session
          (plist-put session
                     :completing-read-input
                     (minibuffer-contents-no-properties)))
    (setq session
          (plist-put session
                     :completing-read-input-captured-p
                     t))
    (setq cmd-rewind-last-session session)))

(defun cmd-rewind-setup-minibuffer (session)
  "Set up hooks to capture minibuffer input for SESSION."
  (setq-local cmd-rewind--last-input-tick nil)
  (add-hook 'pre-command-hook
            (apply-partially
             #'cmd-rewind-capture-input-before-command session)
            nil t)
  (add-hook 'minibuffer-exit-hook
            (apply-partially
             #'cmd-rewind-capture-input-before-exit-minibuffer session)
            nil t))

(defun cmd-rewind-read (orig args session)
  "Call ORIG with ARGS while capturing minibuffer input in SESSION.
Capture also runs during replay so edited input updates SESSION."
  (minibuffer-with-setup-hook
      (apply-partially #'cmd-rewind-setup-minibuffer session)
    (apply orig args)))

(defun cmd-rewind-excluded-command-p (command)
  "Return non-nil if named COMMAND matches an excluded command pattern."
  (and (symbolp command)
       (progn
         (unless (equal cmd-rewind-excluded-commands
                        cmd-rewind--excluded-commands-snapshot)
           (clrhash cmd-rewind--excluded-command-cache)
           (setq cmd-rewind--excluded-commands-snapshot
                 (copy-sequence cmd-rewind-excluded-commands)))
          (let ((cached (gethash command
                                 cmd-rewind--excluded-command-cache
                                 :missing)))
            (cond
             ((not (eq cached :missing))
              cached)
             (t
              (let ((excluded
                     (let ((case-fold-search nil)
                           (name (symbol-name command)))
                       (cl-some (lambda (pattern)
                                  (string-match-p pattern name))
                                cmd-rewind-excluded-commands))))
                (puthash command excluded
                         cmd-rewind--excluded-command-cache)
                excluded)))))))

(defun cmd-rewind-around-completing-read (orig &rest args)
  "Record `completing-read' or replay a saved session.
ORIG is the original function and ARGS are its arguments."

  ;; `this-command' changes to `exit-minibuffer' when `read-string'
  ;; is called.  So we use `current-minibuffer-command' instead
  (let* ((command current-minibuffer-command)
         session
         saved-completing-read-args
         completing-read-initial-input
         rlt)
    (when cmd-rewind-debug
      (message "cmd-rewind-around-completing-read: command=%S" command))
    (cond
     ;; Anonymous&Non-interactive commands never participate in recording
     ((or (not (symbolp command))
          (not (commandp command)))
      (when cmd-rewind-debug
        (message "Ignoring command: %S" command))
      (setq rlt (apply orig args)))

     ;; Replay the saved call once per resumed command invocation.  During
     ;; resume `current-minibuffer-command' is `cmd-rewind-resume', which is
     ;; itself excluded, so check the saved target command instead.
     ((and cmd-rewind-replay-session
           (not cmd-rewind-completing-read-replaying-p)
           (not (cmd-rewind-excluded-command-p
                 (plist-get cmd-rewind-replay-session :command)))
           (or (eq command 'cmd-rewind-resume)
               (not (cmd-rewind-excluded-command-p command))))
      (setq session cmd-rewind-replay-session)
      (setq saved-completing-read-args
            (copy-sequence
             (plist-get session :completing-read-args)))
      (setq completing-read-initial-input
            (or (plist-get session :completing-read-input) ""))

      ;; INITIAL-INPUT is argument 5 (zero-based index 4).
      (while (< (length saved-completing-read-args) 5)
        (setq saved-completing-read-args
              (append saved-completing-read-args (list nil))))
      (setf (nth 4 saved-completing-read-args)
            completing-read-initial-input)

      (when cmd-rewind-debug
        (message "Replaying saved arguments: %S"
                 saved-completing-read-args))

      ;; Mark the saved call as consumed for the rest of this command
      ;; invocation, so later or nested calls run normally.
      (setq cmd-rewind-completing-read-replaying-p t)
      (setq rlt (cmd-rewind-read orig saved-completing-read-args session)))

     ;; Excluded commands are never recorded or replayed.
     ((cmd-rewind-excluded-command-p command)
      (when cmd-rewind-debug
        (message "Ignoring excluded command: %S" command))
      (setq rlt (apply orig args)))

     ;; Do not record nested calls during replay, or later calls after the
     ;; saved call has been replayed.
     ((and cmd-rewind-replay-session
           cmd-rewind-completing-read-replaying-p)
      (when cmd-rewind-debug
        (message "Not recording command: %S" command))
      (setq rlt (apply orig args)))

     ;; Record a new session.
     (t
      (when cmd-rewind-debug
        (message "Recording session for command: %S" command))
      (setq cmd-rewind-last-session
            (list :command command
                  ;; Saved completion collections are retained by reference and
                  ;; may change after recording.
                  :completing-read-args (copy-sequence args)
                  :directory (or cmd-rewind-command-start-directory
                                 default-directory)
                  :prefix current-prefix-arg
                  :completing-read-input (or (nth 4 args) "")
                  :completing-read-input-captured-p nil))
      (setq rlt (cmd-rewind-read orig
                                 args
                                 cmd-rewind-last-session))))
    rlt))

;;;###autoload
(defun cmd-rewind-clear ()
  "Clear the last recorded `completing-read' session."
  (interactive)
  (setq cmd-rewind-last-session nil))

(defun cmd-rewind-valid-session-p (session)
  "Return non-nil when SESSION is a structurally valid session."
  (and (proper-list-p session)
       (zerop (mod (length session) 2))
       (plist-member session :command)
       (plist-member session :completing-read-args)
       (plist-member session :directory)
       (plist-member session :completing-read-input)
       (let ((command (plist-get session :command))
             (args (plist-get session :completing-read-args))
             (directory (plist-get session :directory))
             (input (plist-get session :completing-read-input)))
         (and (symbolp command)
              command
              (proper-list-p args)
              (>= (length args) 2)
              (stringp (car args))
              (stringp directory)
              (stringp input)))))

;;;###autoload
(defun cmd-rewind-resume ()
  "Resume the last recorded `completing-read' session."
  (interactive)
  (let ((session cmd-rewind-last-session))
    (unless session
      (user-error "No saved completing-read session"))
    (unless (cmd-rewind-valid-session-p session)
      (user-error "Saved completing-read session is invalid"))
    (let* ((command (plist-get session :command))
           (saved-directory (plist-get session :directory))
           (default-directory
            (cond
             ((file-directory-p saved-directory)
              saved-directory)
             (t
              default-directory))))
      (unless (and (symbolp command) (commandp command))
        (user-error "Saved command is not a named interactive command: %S"
                    command))
      (let ((cmd-rewind-replay-session session)
            (cmd-rewind-completing-read-replaying-p nil)
            (current-prefix-arg (plist-get session :prefix)))
        (condition-case err
            (call-interactively command)
          (error
           (message "cmd-rewind-resume failed: %s" (error-message-string err))
           (signal (car err) (cdr err))))))))

;;;###autoload
(define-minor-mode cmd-rewind-mode
  "Globally record `completing-read' sessions for `cmd-rewind'."
  :global t
  :group 'cmd-rewind
  (cond
   (cmd-rewind-mode
    (advice-add 'completing-read :around #'cmd-rewind-around-completing-read)
    (add-hook 'pre-command-hook #'cmd-rewind-capture-command-directory))
   (t
    (advice-remove 'completing-read #'cmd-rewind-around-completing-read)
    (remove-hook 'pre-command-hook #'cmd-rewind-capture-command-directory))))

(defun cmd-rewind-sanitize-session-name (name)
  "Convert NAME into a safe filename component."
  (let ((name (replace-regexp-in-string
               "[^[:alnum:]_-]+" "-" name)))
    (setq name (replace-regexp-in-string "\\`[-_]+" "" name))
    (setq name (replace-regexp-in-string "[-_]+\\'" "" name))
    (cond
     ((string-empty-p name)
      "session")
     (t
      name))))


(defun cmd-rewind-default-session-name (session)
  "Generate a default filename stem from SESSION."
  (cmd-rewind-sanitize-session-name
   (format "%s-%s"
           (let ((command (plist-get session :command)))
             (cond
              ((symbolp command)
               (symbol-name command))
              (t
               "session")))
           (truncate-string-to-width
            (or (plist-get session :completing-read-input) "")
            60))))

(defun cmd-rewind-read-session-file (file)
  "Read a session plist from FILE."
  (with-temp-buffer
    (insert-file-contents file)
    (goto-char (point-min))
    (let* ((read-circle t)
           (session (read (current-buffer))))
      ;; The file must contain exactly one Lisp object.
      (skip-chars-forward " \t\r\n")
      (unless (eobp)
        (error "Unexpected trailing content in %s" file))
      session)))


(defun cmd-rewind-serialize-session (session)
  "Serialize SESSION and verify that it can be read back."
  (let* ((print-length nil)
         (print-level nil)
         (print-circle t)
         (serialized (prin1-to-string session)))
    (with-temp-buffer
      (insert serialized)
      (goto-char (point-min))
      (let* ((read-circle t)
             (copy (read (current-buffer))))
        (skip-chars-forward " \t\r\n")
        (unless (eobp)
          (error "Unexpected trailing content after serialization"))
        (unless (equal copy session)
          (error "Session did not survive serialization unchanged"))))
    serialized))


;;;###autoload
(defun cmd-rewind-save-session ()
  "Save `cmd-rewind-last-session' to a named file."
  (interactive)

  (unless cmd-rewind-last-session
    (user-error "No recorded cmd-rewind session"))

  (let* ((session cmd-rewind-last-session)
         (default-name (cmd-rewind-default-session-name session))
         (input-name (read-string
                      (format "Save session as (default %s): " default-name)
                      nil nil default-name))
         (name (cmd-rewind-sanitize-session-name
                (cond
                 ((string-empty-p input-name)
                  default-name)
                 (t
                  input-name))))
         (directory (expand-file-name cmd-rewind-session-directory))
         (file (expand-file-name (concat name ".sexp") directory)))

    ;; make sure directory exist
    (make-directory directory t)

    (when (file-exists-p file)
      (unless (yes-or-no-p (format "File %s exists.  Overwrite? " file))
        (user-error "Save cancelled")))

    (unless (file-writable-p directory)
      (user-error "Directory is not writable: %s" directory))

    (when (and (file-exists-p file)
               (not (file-writable-p file)))
      (user-error "File is not writable: %s" file))

    (let ((serialized
           (condition-case err
               (cmd-rewind-serialize-session session)
             (error
              (user-error "Cannot serialize session: %s"
                          (error-message-string err))))))
      (with-temp-file file
        (insert ";; cmd-rewind session plist\n")
        (insert serialized "\n")))

    (message "cmd-rewind session saved: %s" file)))


;;;###autoload
(defun cmd-rewind-load-session (&optional file)
  "Load a saved session plist into `cmd-rewind-last-session'.

Interactively, prompt for a session file.
Optional FILE specifies the file to load."
  (interactive)
  (let* ((directory
          (file-name-as-directory
           (expand-file-name cmd-rewind-session-directory)))
         (session-file
          (or file
              (read-file-name
               "Load cmd-rewind session: "
               directory
               nil
               t
               nil
               (lambda (candidate)
                 (or (file-directory-p candidate)
                     (string-suffix-p ".sexp" candidate))))))
         (session-file (expand-file-name session-file)))

    (unless (file-regular-p session-file)
      (user-error "Not a regular session file: %s" session-file))

    (let ((session
           (condition-case err
               (cmd-rewind-read-session-file session-file)
             (error
              (user-error "Cannot load session: %s"
                          (error-message-string err))))))
      ;; Change the current session only after successful validation.
      (unless (cmd-rewind-valid-session-p session)
        (user-error "Invalid cmd-rewind session file: %s" session-file))
      (setq cmd-rewind-last-session session)
      (message "cmd-rewind session loaded: %s"
               (file-name-nondirectory session-file))
      session)))

(provide 'cmd-rewind)
;;; cmd-rewind.el ends here
