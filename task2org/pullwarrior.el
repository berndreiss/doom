;;; task2org/pullwarrior.el --- Pull from Taskwarrior on frame focus  -*- lexical-binding: t; -*-
;;
;; Hooks into `after-focus-change-function' to pull from Taskwarrior
;; whenever the Emacs frame regains focus (e.g. clicking on it with the mouse).
;;
;; Safety guard: the pull is skipped if ANY org file in the sync set currently
;; has unsaved changes, to avoid clobbering in-progress edits.

(after! task2org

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
    "Pull from Taskwarrior unless any sync file has unsaved changes."
    (unless (+task2org-any-sync-file-modified-p)
      (let ((+task2org-sync-in-progress t))
        (+task2org-silently (task2org-sync-from-taskwarrior)))))

  (defun +task2org-focus-pull ()
    "Pull from Taskwarrior when the Emacs frame regains focus."
    (when (frame-focus-state)
      (+task2org-auto-pull)))

  (add-function :after after-focus-change-function #'+task2org-focus-pull))
