;;; task2org/pullwarriorsilent.el --- Background periodic pull from Taskwarrior  -*- lexical-binding: t; -*-
;;
;; Starts a repeating timer that calls `task2org-sync-from-taskwarrior'
;; (the multi-file version defined in multi-file.el) at a configurable
;; interval, suppressing all echo-area messages so it never interrupts typing.
;;
;; Safety guard: the pull is skipped if ANY org file in the sync set currently
;; has unsaved changes.  Previously this check only covered task2org-org-file,
;; which meant edits in other files (e.g. Test1.org) could be clobbered by the
;; background pull updating those files on disk.

(after! task2org

  (defcustom +task2org-auto-pull-interval 10
    "Seconds between automatic background pulls from Taskwarrior."
    :type 'integer
    :group 'task2org)

  (defvar +task2org-auto-pull-timer nil
    "Timer object for the periodic Taskwarrior background pull.")

  (defun +task2org-any-sync-file-modified-p ()
    "Return non-nil if any currently-open sync file buffer has unsaved changes.

Uses `task2org--sync-files-list' when available (defined in multi-file.el)
so the check covers every file in the sync tree, not just `task2org-org-file'."
    (let ((files (if (fboundp 'task2org--sync-files-list)
                     (task2org--sync-files-list)
                   (list task2org-org-file)))
          (modified nil))
      (dolist (file files)
        (let ((buf (get-file-buffer file)))
          (when (and buf (buffer-modified-p buf))
            (setq modified t))))
      modified))

  (defun +task2org-auto-pull ()
    "Silently pull from Taskwarrior unless any sync file has unsaved changes.

Suppresses echo-area output so the pull never interrupts typing.  The pull
is skipped entirely when any open buffer for a sync file is modified, to
avoid writing changes to a file the user is actively editing."
    (unless (+task2org-any-sync-file-modified-p)
      (+task2org-silently
       (let ((+task2org-sync-in-progress t))
         (task2org-sync-from-taskwarrior)))))

  (defun +task2org-start-auto-pull ()
    "Start the periodic background pull timer.
Cancels any previously running timer first, so calling this again after
changing `+task2org-auto-pull-interval' takes effect immediately."
    (interactive)
    (when +task2org-auto-pull-timer
      (cancel-timer +task2org-auto-pull-timer))
    (setq +task2org-auto-pull-timer
          (run-with-timer +task2org-auto-pull-interval
                          +task2org-auto-pull-interval
                          #'+task2org-auto-pull)))

  (defun +task2org-stop-auto-pull ()
    "Stop the periodic background pull timer."
    (interactive)
    (when +task2org-auto-pull-timer
      (cancel-timer +task2org-auto-pull-timer)
      (setq +task2org-auto-pull-timer nil)))

  ;; Start automatically when this config loads.
  ;; Use M-x +task2org-stop-auto-pull to disable, or
  ;; M-x +task2org-start-auto-pull to restart after a manual stop.
  (+task2org-start-auto-pull))
