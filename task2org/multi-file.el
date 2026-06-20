;;; task2org/multi-file.el --- Multi-file pull *and* push for task2org  -*- lexical-binding: t; -*-
;;
;; Problem this file solves
;; ─────────────────────────
;; The stock task2org package is single-file by design: both sync directions
;; read/write only `task2org-org-file'.  This creates two classes of bug:
;;
;;   Pull (TW → Org)
;;     task2org-sync-from-taskwarrior looks for :UUID: matches only inside
;;     task2org-org-file.  Any task legitimately living in another file (e.g.
;;     Test1.org) never matches, so a duplicate entry is created in
;;     task2org-org-file on every pull.
;;
;;   Push (Org → TW)
;;     task2org-sync-to-taskwarrior reads tasks only from task2org-org-file.
;;     Tagged TODOs in any other org file are silently ignored and never reach
;;     Taskwarrior.
;;
;; Fix strategy
;; ─────────────
;; Both public sync functions are replaced with versions that first build a
;; list of ALL .org files to consider (via `task2org--sync-files-list') and
;; then operate across that whole set.
;;
;;   Pull override  Before creating a new entry, search every sync file for an
;;                  existing :UUID: match.  Update in place where found; only
;;                  create a fresh entry in task2org-org-file when no match
;;                  exists anywhere.
;;
;;   Push override  Iterate every sync file.  For each file, bind
;;                  `task2org-org-file' dynamically to that file so that UUID
;;                  writeback in fix-idempotent.el's
;;                  `task2org--sync-org-to-taskwarrior' lands in the correct
;;                  buffer rather than always in the default captured.org.

(after! task2org

  (defcustom task2org-sync-directory nil
    "Root directory scanned recursively for .org files to sync.
When non-nil, `task2org--sync-files-list' uses `find-lisp-find-files' on this
path, which recurses into subdirectories.  This takes priority over
`task2org-sync-files' and `org-agenda-files'.
Set this in config.el to e.g. (expand-file-name \"~/orgfiles/\")."
    :type '(choice (const :tag "Disabled" nil) directory)
    :group 'task2org)

  (defcustom task2org-sync-files nil
    "Explicit list of .org files to include in multi-file sync.
Used when `task2org-sync-directory' is nil.  Falls back to
`org-agenda-files', then `task2org-org-file', when this is also nil."
    :type '(repeat file)
    :group 'task2org)

  ;; ── org-get-tasks override: adds project field ───────────────────────────

  (defun task2org--org-get-tasks (&optional file)
    "Get all tasks from org FILE, including the parent heading as `project'.
Identical to the stock function except it adds a (project . STRING-OR-NIL)
pair to each task alist so the push path can sync the project to Taskwarrior."
    (let ((file (or file task2org-org-file))
          (tasks '()))
      (when (file-exists-p file)
        (with-current-buffer (find-file-noselect file)
          (org-mode)
          (org-map-entries
           (lambda ()
             (let* ((heading    (org-get-heading t t t t))
                    (todo-state (org-get-todo-state))
                    (priority   (org-element-property :priority (org-element-at-point)))
                    (tags       (org-get-tags))
                    (uuid       (org-entry-get nil "UUID"))
                    (scheduled  (org-entry-get nil "SCHEDULED"))
                    (deadline   (org-entry-get nil "DEADLINE"))
                    (properties (org-entry-properties))
                    (wait-prop  (org-entry-get nil "WAIT"))
                    ;; A :Project: property on the entry takes priority over
                    ;; the parent heading, so tasks in non-standard file
                    ;; structures can still carry an explicit project name.
                    (project    (or (org-entry-get nil "Project")
                                    (save-excursion
                                      (when (and (> (org-outline-level) 1)
                                                 (org-up-heading-safe))
                                        (org-get-heading t t t t))))))
               (push (list (cons 'heading    heading)
                           (cons 'todo-state todo-state)
                           (cons 'priority   priority)
                           (cons 'tags       tags)
                           (cons 'uuid       uuid)
                           (cons 'scheduled  scheduled)
                           (cons 'deadline   deadline)
                           (cons 'properties properties)
                           (cons 'project    project)
                           (cons 'wait-prop  wait-prop))
                     tasks)))
           nil 'file)))
      (nreverse tasks)))

  ;; ── Shared helper ────────────────────────────────────────────────────────

  (defun task2org--sync-files-list ()
    "Return the current set of org files to consider for multi-file sync.

Priority order:
  1. All .org files found recursively under `task2org-sync-directory'.
  2. The explicit list in `task2org-sync-files'.
  3. `org-agenda-files'.
  4. The single `task2org-org-file' as a last resort."
    (or (when (and (boundp 'task2org-sync-directory) task2org-sync-directory)
          (find-lisp-find-files task2org-sync-directory "\\.org$"))
        (when (boundp 'task2org-sync-files) task2org-sync-files)
        (org-agenda-files)
        (list task2org-org-file)))

  (defun task2org--find-org-entry-file (uuid files)
    "Return the first file in FILES whose content contains a :UUID: PROPERTY matching UUID.
Returns nil when no file matches."
    (catch 'found
      (dolist (file files)
        (when (file-exists-p file)
          (with-current-buffer (find-file-noselect file)
            (save-excursion
              (goto-char (point-min))
              (when (re-search-forward (format ":UUID: +%s" (regexp-quote uuid)) nil t)
                (throw 'found file))))))
      nil))

  ;; ── Pull helpers ─────────────────────────────────────────────────────────

  (defun task2org--get-tasks-raw (filter)
    "Get tasks from Taskwarrior using FILTER without any hardcoded exclusions.

The stock `task2org--get-tasks' always appends `status.not:deleted' to every
query, making it impossible to fetch deleted tasks at all.  This function
calls the Taskwarrior binary directly so the filter is used as-is."
    (condition-case nil
        (let ((json-str (apply #'task2org--task-command
                               (append (split-string filter) '("export")))))
          (when (and json-str (not (string-empty-p json-str)))
            (append (json-read-from-string json-str) nil)))
      (error nil)))

  (defun task2org--get-finished-tasks ()
    "Return all completed and deleted Taskwarrior tasks.

These are intentionally excluded from `task2org--get-tasks' (which always
adds status.not:deleted), so we fetch them separately:
  • completed: via the normal filtered call (no conflict with the exclusions)
  • deleted:   via a raw call bypassing the exclusion filter
Errors from either source are swallowed so a failure on one side does not
abort the other."
    (let ((completed (condition-case nil
                         (task2org--get-tasks "status:completed")
                       (error nil)))
          (deleted   (task2org--get-tasks-raw "status:deleted")))
      (append (or completed '()) (or deleted '()))))

  ;; ── Pull override: TW → Org ───────────────────────────────────────────────

  (defun task2org-sync-from-taskwarrior (&optional filter)
    "Import tasks from Taskwarrior to Org-mode, searching across ALL sync files.

Before creating a new org entry for a Taskwarrior task, every file returned
by `task2org--sync-files-list' is searched for an existing :UUID: match.
If found, the entry is updated in place in whichever file owns it.  Only
when no match exists anywhere is a new entry created — in `task2org-org-file'
(same default as the stock function).

Optional FILTER is a Taskwarrior filter string.  Nil means
\"status:pending or status:waiting\".  Empty string means all tasks.
With a prefix argument, prompts interactively for a filter."
    (interactive
     (list (when current-prefix-arg
             (read-string "Taskwarrior filter (empty for all pending/waiting): " nil nil))))
    (let* ((+task2org-sync-in-progress t)
           (default-filter "status:pending or status:waiting")
           (filter-to-use (cond
                           ((null filter) default-filter)
                           ((string-empty-p filter) "")
                           (t filter)))
           (files (task2org--sync-files-list))
           (count 0)
           (updated-files '()))

      ;; Phase 1: pending/waiting tasks.
      ;; These may CREATE new org entries when no UUID match is found.
      (dolist (task (task2org--get-tasks filter-to-use))
        (let* ((uuid (task2org--task-get-property task 'uuid))
               (existing-file (task2org--find-org-entry-file uuid files))
               (target-file (or existing-file task2org-org-file)))
          (with-current-buffer (find-file-noselect target-file)
            (org-mode)
            (goto-char (point-min))
            (if (re-search-forward (format ":UUID: +%s" (regexp-quote uuid)) nil t)
                (when (task2org--update-org-entry task)
                  (setq count (1+ count)))
              (goto-char (point-max))
              (unless (bolp) (insert "\n"))
              (task2org--create-org-entry task)
              (setq count (1+ count)))
            (add-to-list 'updated-files target-file))))

      ;; Phase 2: completed/deleted tasks.
      ;; ONLY update existing entries — never create new ones for finished tasks.
      ;; This is how Taskwarrior deletions and completions become visible in Org:
      ;; the stock pull filter (status:pending or status:waiting) never returns
      ;; them, so without this phase they would remain TODO in Org forever.
      (dolist (task (task2org--get-finished-tasks))
        (let* ((uuid (task2org--task-get-property task 'uuid))
               (existing-file (task2org--find-org-entry-file uuid files)))
          (when existing-file
            (with-current-buffer (find-file-noselect existing-file)
              (org-mode)
              (goto-char (point-min))
              (when (re-search-forward (format ":UUID: +%s" (regexp-quote uuid)) nil t)
                (when (task2org--update-org-entry task)
                  (setq count (1+ count)))
                (add-to-list 'updated-files existing-file))))))

      (dolist (file updated-files)
        (with-current-buffer (find-file-noselect file)
          (save-buffer)))
      (message "Synced %d task(s) from Taskwarrior across %d file(s)"
               count (length files))))

  ;; ── Push override: Org → TW ───────────────────────────────────────────────

  (defun task2org-sync-to-taskwarrior ()
    "Export tagged org tasks to Taskwarrior from ALL sync files.

Iterates every file returned by `task2org--sync-files-list'.  For each
file, reads its org headings and pushes those tagged with
`task2org-sync-tag' to Taskwarrior.

`task2org-org-file' is dynamically rebound to the file being processed
during each iteration.  This ensures that `task2org--sync-org-to-taskwarrior'
(in fix-idempotent.el) writes the UUID of a newly created Taskwarrior task
back to the correct org file — the one the task actually lives in — rather
than always writing it to the default captured.org."
    (interactive)
    (let ((+task2org-sync-in-progress t)
          (files (task2org--sync-files-list))
          (total 0))
      (dolist (file files)
        (when (file-exists-p file)
          ;; Rebind task2org-org-file so UUID writeback in
          ;; task2org--sync-org-to-taskwarrior targets this file.
          (let* ((task2org-org-file file)
                 (org-tasks (task2org--org-get-tasks file))
                 (count 0))
            (dolist (task org-tasks)
              (let ((tags     (cdr (assoc 'tags     task)))
                    (todo-kw  (cdr (assoc 'todo-state task))))
                ;; Require both the sync tag AND a TODO keyword.
                ;; org-map-entries visits every heading, including container /
                ;; project headings that carry :taskwarrior: only for tag
                ;; inheritance.  Without the todo-kw guard, saving any file
                ;; would push those headings as brand-new Taskwarrior tasks
                ;; on every save (they have no UUID so a new task is created
                ;; each time).  This is especially noticeable when the user
                ;; edits a child entry (e.g. adds a SCHEDULED date) and
                ;; saves — the parent heading gets picked up too.
                (when (and todo-kw (member task2org-sync-tag tags))
                  (task2org--sync-org-to-taskwarrior task)
                  (setq count (1+ count)))))
            (setq total (+ total count)))))
      (message "Synced %d task(s) from Org to Taskwarrior across %d file(s)"
               total (length files)))))
