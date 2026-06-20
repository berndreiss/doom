;;; task2org/fix.el --- Core patches for task2org  -*- lexical-binding: t; -*-
;;
;; Patches applied here:
;;
;; 1. "Invalid action: 32" crash in task2org--update-org-entry
;;    Root cause: stock code calls (org-priority ?\ ) to clear priority.
;;    Modern Org validates the action argument and rejects ASCII 32.
;;    Fix: use 'remove, and only when a literal priority cookie is present.
;;
;; 2. (org-todo STATE) blocks on note prompt when STATE has the "@" flag
;;    CANCELED is defined as "CANCELED(c@)" — the @ means "prompt for a note
;;    when entering this state."  When called from a background timer (the
;;    pull), org-todo tries to open a log-note buffer and hangs.
;;    Fix: bind org-inhibit-logging to t around every programmatic org-todo call.
;;
;; 3. Project headers forced into non-captured files
;;    When a task's TW project changes, stock task2org--update-org-entry cuts
;;    the subtree and recreates it under a new "* ProjectName" heading via
;;    task2org--create-org-entry.  In captured.org this is intentional; in any
;;    other file it creates unwanted top-level project sections.
;;    Fix: only reorganise by project when the current file IS task2org-org-file.
;;    All other files get an in-place update regardless of project changes.
;;
;; 4. WAIT status detection for Taskwarrior 3.x (task2org--update-org-entry)
;;    In TW 2.x, tasks with a future wait: date exported with status "waiting".
;;    In TW 3.x the same tasks export as status "pending" with a wait: field.
;;    Without compensation, the pull maps TW "pending" → org "TODO" and clobbers
;;    the WAIT keyword on every timer tick.
;;    Fix: before calling task2org--tw-status-to-org, check the wait: field; if
;;    it is set to a future UTC timestamp, treat effective-status as "waiting".
;;
;; 5. Robust org→TW timestamp conversion (task2org--org-timestamp-to-tw)
;;    The stock implementation strips the weekday name from dates by removing a
;;    trailing " [A-Za-z]+".  This silently fails for timestamps that include a
;;    time component (e.g. "<2026-06-22 Mon 14:00>") because the string ends
;;    with "00", not an alpha char.  Result: "2026-06-22 Mon 14:00" is sent to
;;    Taskwarrior, which rejects it.
;;    Fix: extract just the YYYY-MM-DD portion directly instead of stripping.
;;    Also handles inactive timestamps [date] and timestamps with no weekday.
;;
;; 6. Deadline/scheduled update robustness in task2org--update-org-entry
;;    org-deadline '(4) and org-schedule '(4) throw "No deadline/scheduled set"
;;    when the entry has a malformed placeholder line (e.g. "  DEADLINE: " with
;;    no timestamp, left by old capture templates).  This aborted the whole
;;    update, leaving the entry partially updated.
;;    Fix: wrap both removal calls with ignore-errors.  Also restructure to
;;    always remove first, then conditionally re-set — this clears stale
;;    placeholder lines before inserting the real timestamp.

(after! task2org

  ;; ── Fix: task2org--create-org-entry ──────────────────────────────────────
  ;; Stock code does (mapcar #'symbol-name tags) but TW JSON exports tags as
  ;; strings, not symbols → wrong-type-argument: symbolp on every task with tags.
  ;; Also: store project as :Project: property instead of a tag (consistent
  ;; with task2org--update-org-entry below).

  (defun task2org--create-org-entry (task)
    "Create an Org entry from Taskwarrior TASK."
    (let* ((description (task2org--task-get-property task 'description))
           (uuid        (task2org--task-get-property task 'uuid))
           (status      (task2org--task-get-property task 'status))
           (priority    (task2org--task-get-property task 'priority))
           (project     (task2org--task-get-property task 'project))
           (tags        (task2org--task-get-property task 'tags))
           (due         (task2org--task-get-property task 'due))
           (todo-state  (task2org--tw-status-to-org status))
           (org-priority (task2org--tw-priority-to-org priority)))

      (task2org--find-or-create-project project)

      (unless (bolp) (insert "\n"))
      (insert (format "** %s %s\n" todo-state description))

      (when org-priority
        (forward-line -1)
        (org-priority (string-to-char org-priority))
        (forward-line 1))

      (org-set-property "UUID" uuid)

      (when due
        (let ((deadline-str (task2org--format-timestamp due)))
          (when deadline-str
            (forward-line -1)
            (org-deadline nil deadline-str)
            (forward-line 1))))

      (org-back-to-heading t)
      (when project
        (org-set-property "Project" project))
      (let* ((tw-tags  (when tags (mapcar (lambda (tag) (format "%s" tag)) tags)))
             (tag-list (delete-dups (delq nil (append tw-tags (list task2org-sync-tag))))))
        (org-set-tags tag-list))))

  ;; ── Fix 5: task2org--org-timestamp-to-tw ─────────────────────────────────

  (defun task2org--org-timestamp-to-tw (org-timestamp)
    "Convert an Org timestamp string to a Taskwarrior date (YYYY-MM-DD).
Handles active <date> and inactive [date] timestamps with or without a
weekday name or time component:
  \"<2026-06-22 Mon>\"       → \"2026-06-22\"
  \"<2026-06-22 Mon 14:00>\" → \"2026-06-22\"
  \"[2026-06-22 Mon]\"       → \"2026-06-22\"
  \"<2026-06-22>\"           → \"2026-06-22\""
    (when (and org-timestamp
               (string-match "\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\)"
                             org-timestamp))
      (match-string 1 org-timestamp)))

  ;; ── Fix 1 + 2 + 3 + 4 + 6: task2org--update-org-entry ───────────────────

  (defun task2org--update-org-entry (task)
    "Update existing Org entry with data from Taskwarrior TASK.
In task2org-org-file (captured.org) entries are moved to match the task's
project heading when the project changes.  In every other file the entry is
updated in place — no project heading is created or imposed."
    (let* ((uuid        (task2org--task-get-property task 'uuid))
           (description (task2org--task-get-property task 'description))
           (status      (task2org--task-get-property task 'status))
           (priority    (task2org--task-get-property task 'priority))
           (new-project (task2org--task-get-property task 'project))
           (tags        (task2org--task-get-property task 'tags))
           (due         (task2org--task-get-property task 'due))
           (scheduled   (task2org--task-get-property task 'scheduled))
           (wait        (task2org--task-get-property task 'wait))
           ;; TW 3.x exports tasks with a future wait: date as status "pending"
           ;; rather than "waiting" (changed from 2.x behaviour).  Detect this
           ;; by comparing the wait timestamp to now in UTC so that the WAIT
           ;; org keyword is correctly preserved on pull rather than being reset
           ;; to TODO every timer tick.
           (effective-status
            (if (and (equal status "pending")
                     wait
                     (string> wait (format-time-string "%Y%m%dT%H%M%SZ" nil t)))
                "waiting"
              status))
           (todo-state  (task2org--tw-status-to-org effective-status))
           (org-priority (task2org--tw-priority-to-org priority)))

      (goto-char (point-min))
      (when (re-search-forward (format ":UUID: +%s" uuid) nil t)
        (org-back-to-heading t)

        ;; Guard: only update headings that carry task2org-sync-tag as a LOCAL
        ;; tag.  Project container headings (e.g. "* New") intentionally lack
        ;; this tag, so if one somehow acquired a UUID via the writeback path,
        ;; we must not call org-todo on it — that would stamp a spurious TODO
        ;; keyword on the container and corrupt the file structure.
        (when (member task2org-sync-tag (org-get-tags nil t))
          (let* ((current-parent    (save-excursion
                                      (when (org-up-heading-safe)
                                        (org-get-heading t t t t))))
                 (effective-project (or new-project "No Project"))
                 (project-changed   (not (equal current-parent effective-project)))
                 ;; Only reorganise by project in the designated captured file.
                 ;; Forcing project headings into arbitrary user files (Test1.org
                 ;; etc.) creates unwanted structure the user did not ask for.
                 (in-captured-file  (file-equal-p (buffer-file-name)
                                                   (expand-file-name task2org-org-file))))

            (if (and project-changed in-captured-file)
                ;; Captured file: move the entry to the correct project heading.
                ;; stock create-org-entry uses (symbol-name tag) which fails for
                ;; the string tags TW JSON exports.  Fix up tags and :Project:
                ;; property immediately after — point is at the heading because
                ;; create-org-entry calls org-back-to-heading before returning.
                (progn
                  (org-cut-subtree)
                  (task2org--create-org-entry task)
                  (let* ((tw-tags  (when tags (mapcar (lambda (tag) (format "%s" tag)) tags)))
                         (tag-list (delete-dups (delq nil (append tw-tags (list task2org-sync-tag))))))
                    (org-set-tags tag-list))
                  (if new-project
                      (org-set-property "Project" new-project)
                    (org-delete-property "Project")))

              ;; All other files, or same project: update in place.
              ;; Fix 2: org-inhibit-logging suppresses the note prompt triggered
              ;; by the "@" flag in "CANCELED(c@)".  Without this, calling
              ;; org-todo from a background timer opens a log-note buffer and
              ;; hangs (or errors) in non-interactive contexts.
              (let ((org-inhibit-logging t))
                (org-todo todo-state))
              (org-edit-headline description)

              ;; Fix 1: use 'remove to clear priority.
              ;; org-priority validates its ACTION argument against
              ;; org-priority-highest/lowest; ASCII 32 (?\  ) is out of range.
              ;; Also guard with a literal-cookie check: (org-entry-get nil
              ;; "PRIORITY") returns the *default* priority even when no cookie
              ;; is present, so we'd always call 'remove and hit org's "No
              ;; priority cookie found" error.
              (if org-priority
                  (org-priority (string-to-char org-priority))
                (when (save-excursion
                        (org-back-to-heading t)
                        (looking-at org-complex-heading-regexp)
                        (match-string 3))
                  (org-priority 'remove)))

              ;; Fix 6: always clear the planning keyword first, then re-set it
              ;; when a date exists.  Clearing first removes malformed placeholder
              ;; lines (e.g. "  DEADLINE: " with no timestamp, inserted by old
              ;; capture templates) that would otherwise accumulate alongside the
              ;; real timestamp.  ignore-errors handles the case where no planning
              ;; keyword is present at all (org throws "No deadline/scheduled set").
              (ignore-errors (org-deadline '(4)))
              (when due
                (let ((deadline-str (task2org--format-timestamp due)))
                  (when deadline-str
                    (org-deadline nil deadline-str))))

              (ignore-errors (org-schedule '(4)))
              (when scheduled
                (let ((scheduled-str (task2org--format-timestamp scheduled)))
                  (when scheduled-str
                    (org-schedule nil scheduled-str))))

              ;; Project → :project: property, not a tag.
              ;; In captured.org the project is already encoded in the parent
              ;; heading structure; in other files a property is cleaner than
              ;; polluting the tag list.
              (if new-project
                  (org-set-property "Project" new-project)
                (org-delete-property "Project"))

              (let* (;; TW exports tags as a JSON array of strings; older code
                     ;; assumed symbols.  Handle both to be safe.
                     (tw-tags    (when tags (mapcar (lambda (tag) (format "%s" tag)) tags)))
                     (tag-list   (delete-dups
                                  (delq nil
                                        (append tw-tags
                                                (list task2org-sync-tag))))))
                ;; org-set-tags rewrites the heading tag string even when the
                ;; content is identical, marking the buffer modified and causing
                ;; an unnecessary push cycle.  Skip the call when local tags
                ;; already match (order-insensitive).
                (unless (equal (sort (copy-sequence tag-list) #'string<)
                               (sort (copy-sequence (org-get-tags nil t)) #'string<))
                  (org-set-tags tag-list)))))
            t))))

  ;; ── Fix: task2org--org-status-to-tw keyword spelling ─────────────────────

  ;; Stock code checks for "CANCELLED" (2 L's) and "WAITING", but this config
  ;; defines "CANCELED" (1 L) and "WAIT".  Handle both spellings so that
  ;; marking a task done in Org correctly propagates to Taskwarrior regardless
  ;; of which spelling is in effect.
  (defun task2org--org-status-to-tw (org-status)
    "Convert Org TODO keyword ORG-STATUS to Taskwarrior status."
    (cond
     ((member org-status '("DONE" "COMPLETED"))        "completed")
     ((member org-status '("CANCELLED" "CANCELED"))    "deleted")
     ((member org-status '("WAITING"   "WAIT"))        "waiting")
     (t                                                 "pending"))))
