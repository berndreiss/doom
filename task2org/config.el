;;; task2org/config.el --- Bidirectional Org ↔ Taskwarrior sync wiring  -*- lexical-binding: t; -*-
;;
;; Load order and responsibilities
;; ────────────────────────────────
;; fix.el            Patches the "Invalid action: 32" crash in
;;                   task2org--update-org-entry (Org-mode priority API change).
;;
;; fix-idempotent.el Replaces task2org--sync-org-to-taskwarrior so that
;;                   completing or deleting a task that is already in that state
;;                   in Taskwarrior does not throw an error, and so that the UUID
;;                   is written back to the file the task ACTUALLY lives in
;;                   (not always task2org-org-file).
;;
;; multi-file.el     Overrides BOTH sync directions so that every .org file
;;                   found recursively under task2org-sync-directory is
;;                   considered — not just the single task2org-org-file.
;;
;;                   Pull (TW → Org): before creating a new entry, searches all
;;                   sync files for an existing :UUID: match; only falls back to
;;                   task2org-org-file when none is found.
;;
;;                   Push (Org → TW): iterates every sync file, reads its tasks,
;;                   and syncs the tagged ones.  Dynamically rebinds
;;                   task2org-org-file to each file being processed so that UUID
;;                   writeback in fix-idempotent.el lands in the right buffer.
;;
;; pullwarrior.el        Pulls from Taskwarrior whenever the Emacs frame
;;                   regains focus, but skips the pull when ANY sync file has
;;                   unsaved changes to avoid clobbering in-progress edits.
;;
;; Two-way sync overview
;; ──────────────────────
;;   Org → TW   Fires automatically after saving any .org file found under
;;              task2org-sync-directory (~/orgfiles/ and all subdirectories).
;;              All org entries tagged with task2org-sync-tag ("taskwarrior")
;;              in the whole tree are pushed.
;;
;;   TW → Org   On frame focus.  Each time the Emacs window regains focus,
;;              pulls pending/waiting tasks from Taskwarrior, updating them in
;;              whichever file already owns the UUID or creating them in
;;              task2org-org-file for brand-new tasks.

;; HELPER FUNCTION
(defmacro +task2org-silently (&rest body)
  "Run BODY with sync-related messages suppressed from the echo area."
  `(let ((inhibit-message t))
     ,@body))

(defvar +task2org-sync-in-progress nil
  "Non-nil while a task2org push or pull is running.
The after-save-hook checks this before triggering a push, so that saves
performed internally during a sync (UUID writeback, pull saving files) do
not start a second, re-entrant sync on top of the one already running.")

(load! "fix.el")
(load! "fix-idempotent.el")
(load! "multi-file.el")

(after! task2org
  ;; Point the multi-file layer at the whole orgfiles tree.
  ;; find-lisp-find-files (used in multi-file.el) recurses into subdirectories,
  ;; so todo/captured.org and any future subdirectory files are included
  ;; automatically without any manual bookkeeping.
  (setq task2org-sync-directory (expand-file-name "~/orgfiles/"))


  (defun +task2org-auto-sync-to-taskwarrior-h ()
    "Push all tagged org tasks to Taskwarrior after saving any org file in the sync tree.

Fires for every .org file saved anywhere under `task2org-sync-directory',
not just `task2org-org-file'.  Skipped when `+task2org-sync-in-progress' is
non-nil so that saves performed internally during a sync (UUID writeback,
pull saving modified files) do not start a recursive second sync."
    (when (and (not +task2org-sync-in-progress)
               buffer-file-name
               (string-prefix-p task2org-sync-directory
                                (expand-file-name buffer-file-name))
               (string-suffix-p ".org" buffer-file-name))
      (+task2org-silently (task2org-sync-to-taskwarrior))))

  (add-hook 'after-save-hook #'+task2org-auto-sync-to-taskwarrior-h))

(load! "pullwarrior.el")

;; Safety net: doom/config.el sets task2org-status-mapping with wrong spellings
;; ("CANCELLED", "WAITING") inside an (after! org ...) block that runs when
;; task2org loads via use-package.  By the time that after! org handler finishes,
;; our (after! task2org ...) fix has already been overwritten.
;;
;; This (after! org ...) is REGISTERED after doom's (after! org ...) block (because
;; this file is loaded at the very end of doom/config.el via load!), so it is
;; guaranteed to run after doom's handler and gets the final word.
(after! org
  (setq task2org-status-mapping
        '(("pending"   . "TODO")
          ("completed" . "DONE")
          ("deleted"   . "CANCELED")
          ("waiting"   . "WAIT"))))

