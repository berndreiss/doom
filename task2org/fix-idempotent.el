;;; task2org/fix-idempotent.el --- Idempotent Org→TW push with correct UUID writeback  -*- lexical-binding: t; -*-
;;
;; Fixes applied here:
;;
;; 1. Idempotent complete/delete
;;    The stock task2org--sync-org-to-taskwarrior errors when trying to
;;    complete or delete a task that Taskwarrior has already finalised.
;;    We wrap those calls in ignore-errors so repeated syncs don't crash.
;;
;; 2. Reliable UUID writeback
;;    The stock code uses (search-forward heading nil t) to find the entry
;;    to write the new UUID into.  This is a plain-text search that can match
;;    the heading text appearing anywhere in the buffer — inside the body of a
;;    completely different entry, in a comment, in a link, etc.  When that
;;    happens, (org-back-to-heading t) jumps to the WRONG heading and the UUID
;;    ends up on the wrong entry.  The actual new task is left without a UUID,
;;    so every subsequent push treats it as brand-new and creates yet another
;;    duplicate in Taskwarrior.
;;
;;    Fix: use org-map-entries to iterate headings properly and match by heading
;;    text AND by the absence of an existing UUID property.  This is exactly how
;;    the task was read in the first place, so the match is always correct.
;;
;; 3. Prevent re-entrant push via save-buffer
;;    The UUID writeback calls save-buffer, which fires after-save-hook, which
;;    would call task2org-sync-to-taskwarrior again while the first push is
;;    still running.  Fix: honour the +task2org-sync-in-progress flag (set by
;;    multi-file.el's push/pull functions) so that saves from within a sync
;;    never trigger a second sync.  The save-buffer call here also sets the
;;    flag locally for the same reason.
;;
;; 4. WAIT keyword sync via Taskwarrior's wait: field
;;    In Taskwarrior, a task only has status "waiting" when it carries a future
;;    wait: date — there is no way to set status:waiting directly.  Without
;;    setting wait:, pushing a WAIT org task leaves the TW task as "pending".
;;    The pull then maps TW "pending" back to "TODO" and overwrites the WAIT
;;    state in org on every timer tick.
;;
;;    Fix: when tw-status is "waiting", set wait:2199-01-01 on the TW task
;;    (an effectively infinite hold).  When tw-status is "pending", clear wait:
;;    so TW reverts the task to pending (a no-op if no wait date was set).

(after! task2org
  (defun task2org--sync-org-to-taskwarrior (org-task)
    "Sync ORG-TASK to Taskwarrior."
    (let* ((heading (cdr (assoc 'heading org-task)))
           (uuid (cdr (assoc 'uuid org-task)))
           (todo-state (cdr (assoc 'todo-state org-task)))
           (priority (cdr (assoc 'priority org-task)))
           (deadline (cdr (assoc 'deadline org-task)))
           (scheduled (cdr (assoc 'scheduled org-task)))
           (org-tags    (cdr (assoc 'tags org-task)))
           (user-tags   (delete-dups (remove task2org-sync-tag (append org-tags nil))))
           (tw-tags-str (mapconcat #'identity user-tags ","))
           (project     (cdr (assoc 'project org-task)))
           (tw-priority (task2org--org-char-to-priority priority))
           (tw-priority-code (when tw-priority
                               (task2org--org-priority-to-tw tw-priority)))
           (wait-prop (cdr (assoc 'wait-prop org-task)))
           (tw-status (task2org--org-status-to-tw todo-state))
           (tw-due (task2org--org-timestamp-to-tw deadline))
           (tw-scheduled (task2org--org-timestamp-to-tw scheduled)))

      (cond
       ;; Task already exists in Taskwarrior — update it.
       (uuid
        (when (equal tw-status "completed")
          (ignore-errors (task2org--complete-task uuid)))
        (when (equal tw-status "deleted")
          (ignore-errors (task2org--delete-task uuid)))
        (when (member tw-status '("pending" "waiting"))
          (apply #'task2org--modify-task
                 uuid
                 (let* ((json-object-type 'alist)
       (task-data
        (json-read-from-string
         (shell-command-to-string
          (format "task %s export" uuid))))
       (current-task (aref task-data 0))
       (status (alist-get 'status current-task))
       (wait (alist-get 'wait current-task))
       (current-tw-status
        (if wait
            "waiting"
          status)))
  (message "UUID=%s STATUS=%s WAIT=%s" uuid current-tw-status wait)
  current-tw-status
                 (append
                  (when tw-priority-code (list :priority tw-priority-code))
                  ;; Always send :due — even when nil — so that removing the
                  ;; DEADLINE in Org clears Taskwarrior's due date.
                  ;; `task UUID modify due:' (empty value) removes the field.
                  ;; Without this, deleting a deadline in Org has no effect
                  ;; on the TW side because the key is simply omitted.
                  (list :due       (or tw-due ""))
                  (list :scheduled (or tw-scheduled ""))
                  ;; Fix 4: sync the WAIT keyword via TW's wait: field.
                  ;; TW has no direct status:waiting setter; it derives waiting
                  ;; status from a future wait: date.  If the org entry carries
                  ;; a :WAIT: property (any value TW accepts: a date like
                  ;; 2026-07-01, or a relative spec like 2d), that value is
                  ;; passed through verbatim.  Without a :WAIT: property,
                  ;; 2199-01-01 is used as an indefinite-hold sentinel.
                  ;; Clearing wait: (empty string) reverts TW to pending.
                  (list :wait (if (equal tw-status "waiting") (or wait-prop "2199-01-01") ""))
                  ;; Always send :tags so removing a tag in Org clears it in TW.
                  ;; task2org-sync-tag ("taskwarrior") is excluded — it is a
                  ;; sync marker, not a real user tag.  Empty string clears all TW tags.
                  (list :tags tw-tags-str)
                  ;; Always send :project; empty string clears it in TW.
                  ;; The project is the parent org heading (nil for top-level tasks).
                  (list :project (or project ""))
                  nil)))))

       ;; New task — create it in Taskwarrior and write the UUID back.
       ((and heading (not (equal tw-status "deleted")))
        (let ((properties '()))
          (when tw-priority-code
            (push (cons "priority" tw-priority-code) properties))
          (when tw-due
            (push (cons "due" tw-due) properties))
          (when tw-scheduled
            (push (cons "scheduled" tw-scheduled) properties))
          ;; Fix 4: new tasks starting as WAIT need a wait: value so TW
          ;; assigns them status:waiting from the moment they are created.
          ;; Use the :WAIT: property verbatim if present; fall back to the
          ;; indefinite-hold sentinel 2199-01-01 when there is none.
          (when (equal tw-status "waiting")
            (push (cons "wait" (or wait-prop "2199-01-01")) properties))
          (when user-tags
            (push (cons "tags" tw-tags-str) properties))
          (when project
            (push (cons "project" project) properties))
          (let ((output (task2org--add-task heading properties)))
            (when (string-match "Created task \\([0-9]+\\)" output)
              (let* ((task-id (match-string 1 output))
                     (json-str (task2org--task-command task-id "export"))
                     (tasks (append (json-read-from-string json-str) nil))
                     (new-uuid (when tasks
                                 (task2org--task-get-property (car tasks) 'uuid))))
                (when new-uuid
                  ;; Write UUID back to the org entry.
                  ;;
                  ;; We use org-map-entries instead of the stock search-forward
                  ;; approach.  search-forward matches the heading text as a
                  ;; plain string anywhere in the buffer, which can land inside
                  ;; the *body* of a different entry; org-back-to-heading then
                  ;; points at the wrong heading and the UUID is set there.
                  ;;
                  ;; org-map-entries visits actual headings only, matching by
                  ;; the same org-get-heading call that was used when the task
                  ;; was originally read.  We additionally require no UUID
                  ;; property to avoid stomping an entry that already has one.
                  (with-current-buffer (find-file-noselect task2org-org-file)
                    (org-mode)
                    (catch '+task2org-uuid-written
                      (org-map-entries
                       (lambda ()
                         ;; Require the sync tag as a LOCAL tag so that project
                         ;; container headings (e.g. "* New") are never mistaken
                         ;; for the task heading when their names happen to match.
                         (when (and (equal (org-get-heading t t t t) heading)
                                    (null (org-entry-get nil "UUID"))
                                    (member task2org-sync-tag (org-get-tags nil t)))
                           (org-set-property "UUID" new-uuid)
                           (throw '+task2org-uuid-written t)))
                       nil 'file))
                    ;; Save but suppress the after-save-hook so that writing
                    ;; the UUID does not trigger a recursive push/pull.
                    (let ((+task2org-sync-in-progress t))
                      (save-buffer)))))))))))))

;; Pull direction: sync TW wait: field → Org :WAIT: property
;;
;; TW encodes wait dates as ISO8601 strings (e.g. "20260701T000000Z").
;; After each entry is created or updated from TW data, this advice:
;;   • writes the date in YYYY-MM-DD form to :WAIT: when a non-sentinel
;;     wait is present (anything before year 2199)
;;   • deletes :WAIT: when the wait is absent or is the infinity sentinel
(after! task2org
  (defun +task2org--sync-wait-to-org (task)
    "Set or clear :WAIT: on the org entry whose UUID matches TASK."
    (let* ((uuid (task2org--task-get-property task 'uuid))
           (wait (task2org--task-get-property task 'wait)))
      (save-excursion
        (goto-char (point-min))
        (when (re-search-forward (format ":UUID: +%s" (regexp-quote uuid)) nil t)
          (org-back-to-heading t)
          (if (and wait (not (string-match "^2199" wait))
                   (string-match "^\\([0-9]\\{4\\}\\)\\([0-9]\\{2\\}\\)\\([0-9]\\{2\\}\\)" wait))
              (org-set-property "WAIT"
                                (format "%s-%s-%s"
                                        (match-string 1 wait)
                                        (match-string 2 wait)
                                        (match-string 3 wait)))
            (org-delete-property "WAIT"))))))

  (advice-add 'task2org--update-org-entry :after #'+task2org--sync-wait-to-org)
  (advice-add 'task2org--create-org-entry :after #'+task2org--sync-wait-to-org))
