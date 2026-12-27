# AGENTS.md

Read this file before changing the project.

## Project

`cmd-rewind.el` is an Emacs Lisp package (Emacs 29.1+, lexical-binding) that records and replays the last built-in `completing-read` session, inspired by `ivy-resume`. It uses native Emacs APIs, has no third-party package dependencies, and targets built-in completion without Ivy/Vertico/Consult.

## Public behavior

- Setup: place `cmd-rewind.el` on load-path, then `(require 'cmd-rewind)` and `(cmd-rewind-mode 1)`.
- Record the arguments, collection, and minibuffer input of interactive `completing-read` calls; `cmd-rewind-resume` re-runs the original command and replays the saved call.
- Entry points: `cmd-rewind-mode`, `cmd-rewind-resume`, `cmd-rewind-clear`, `cmd-rewind-save-session`, and `cmd-rewind-load-session`.
- `cmd-rewind-excluded-commands` excludes command names from recording and replay; preserve the default exclusions for resume/helper commands such as `execute-extended-command`.
- Saved completion arguments and collection are reused as-is and may become stale if the underlying data changes.
- A command that does not call `completing-read` during replay cannot be resumed. Other input APIs and commands using them are not necessarily supported.
- During replay `cmd-rewind-replay-session` is non-nil. A command may skip expensive collection preparation only when the saved collection remains valid and the skipped work is not required elsewhere in the command.

## Requirements and invariants

- Each recorded command must call `completing-read` once; add commands that call it multiple times to `cmd-rewind-excluded-commands`.
- Replay the saved `completing-read` arguments and collection; do not assume a front-end-specific completion API.
- Replay the saved `completing-read` call at most once per `cmd-rewind-resume`; after `cmd-rewind-completing-read-replaying-p` is set, later and nested calls run normally without recording.
- Excluded commands are never recorded or replayed. During resume, `current-minibuffer-command` is the excluded `cmd-rewind-resume`, so the replay branch must check the saved target command against `cmd-rewind-excluded-commands` rather than treating that as an excluded target.
- `:completing-read-input` must represent the minibuffer state **before** the command that exits the minibuffer runs (before pressing RET, completing, or selecting a candidate). This is what lets `cmd-rewind-resume` restore the pre-exit state and all candidate choices.
- `minibuffer-exit-hook` is only a fallback when pre-command capture did not run; do not overwrite an existing pre-command capture.
- During replay, do not record a new session, but still capture edited input and update the replayed session's `:completing-read-input`.
- `cmd-rewind-valid-session-p` must reject a `:command` that is not `commandp`.
- `cmd-rewind-load-session` must validate the full session structure before replacing `cmd-rewind-last-session`; malformed files must leave the current session unchanged.
- `cmd-rewind-save-session` must validate the current session before prompting for a filename.
- `cmd-rewind-resume` must fall back to the current `default-directory` when the saved `:directory` no longer exists.
- Keep `cmd-rewind-completing-read-replaying-p` guards in `cmd-rewind-around-completing-read`; it marks the saved call as consumed and prevents replaying it again or recording nested/later calls.
- Anonymous interactive functions are not recorded or replayed.
- Use `when` or `cond` instead of `if`.
- Keep changes minimal and update `README.org` when user-visible behavior changes.

## Testing and workflow

- Run `make test` after code changes. It byte-compiles the package and runs the ERT tests.
- Add or update tests in `tests/cmd-rewind-tests.el` for every behavior change.
- After every code change, automatically `git commit` the relevant files and report the commit ID and message; do not wait to be asked.
