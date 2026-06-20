;;; $DOOMDIR/config.el -*- lexical-binding: t; -*-

;; Place your private configuration here! Remember, you do not need to run 'doom
;; sync' after modifying this file!


;; Some functionality uses this to identify you, e.g. GPG configuration, email
;; clients, file templates and snippets. It is optional.
;; (setq user-full-name "John Doe"
;;       user-mail-address "john@doe.com")

;; Doom exposes five (optional) variables for controlling fonts in Doom:
;;
;; - `doom-font' -- the primary font to use
;; - `doom-variable-pitch-font' -- a non-monospace font (where applicable)
;; - `doom-big-font' -- used for `doom-big-font-mode'; use this for
;;   presentations or streaming.
;; - `doom-symbol-font' -- for symbols
;; - `doom-serif-font' -- for the `fixed-pitch-serif' face
;;
;; See 'C-h v doom-font' for documentation and more examples of what they
;; accept. For example:
;;
;;(setq doom-font (font-spec :family "Fira Code" :size 12 :weight 'semi-light)
;;      doom-variable-pitch-font (font-spec :family "Fira Sans" :size 13))
;;
;; If you or Emacs can't find your font, use 'M-x describe-font' to look them
;; up, `M-x eval-region' to execute elisp code, and 'M-x doom/reload-font' to
;; refresh your font settings. If Emacs still can't find your font, it likely
;; wasn't installed correctly. Font issues are rarely Doom issues!

;; There are two ways to load a theme. Both assume the theme is installed and
;; available. You can either set `doom-theme' or manually load a theme with the
;; `load-theme' function. This is the default:
(setq doom-theme 'doom-one)

;; This determines the style of line numbers in effect. If set to `nil', line
;; numbers are disabled. For relative line numbers, set this to `relative'.
(setq display-line-numbers-type t)

;; If you use `org' and don't want your org files in the default location below,
;; change `org-directory'. It must be set before org loads!
(setq org-directory "~/org/")


;; Whenever you reconfigure a package, make sure to wrap your config in an
;; `with-eval-after-load' block, otherwise Doom's defaults may override your
;; settings. E.g.
;;
;;   (with-eval-after-load 'PACKAGE
;;     (setq x y))
;;
;; The exceptions to this rule:
;;
;;   - Setting file/directory variables (like `org-directory')
;;   - Setting variables which explicitly tell you to set them before their
;;     package is loaded (see 'C-h v VARIABLE' to look them up).
;;   - Setting doom variables (which start with 'doom-' or '+').
;;
;; Here are some additional functions/macros that will help you configure Doom.
;;
;; - `load!' for loading external *.el files relative to this one
;; - `add-load-path!' for adding directories to the `load-path', relative to
;;   this file. Emacs searches the `load-path' when you load packages with
;;   `require' or `use-package'.
;; - `map!' for binding new keys
;;
;; To get information about any of these functions/macros, move the cursor over
;; the highlighted symbol at press 'K' (non-evil users must press 'C-c c k').
;; This will open documentation for it, including demos of how they are used.
;; Alternatively, use `C-h o' to look up a symbol (functions, variables, faces,
;; etc).
;;
;; You can also try 'gd' (or 'C-c c d') to jump to their definition and see how
;; they are implemented.

(setq default-directory "~")
(global-set-key (kbd "C-c c") 'org-capture)
(global-set-key (kbd "C-c a") 'org-agenda)
(after! org
    (setq org-directory (concat default-directory "/orgfiles/"))
    (setq org-default-notes-file (concat org-directory "/notes.org"))
    (setq org-todo-keyword-faces
          '(("TODO" . org-warning) ("STARTED" . "yellow")
            ("CANCELED" . (:foreground "blue" :weight bold))))
    (setq org-todo-keywords
          '((sequence "TODO(t!)" "WAIT(w!)" "|" "DONE(d!)" "CANCELED(c@)")))
    ;;(setq org-agenda-files '("~/orgfiles/todo/agenda.org" "~/orgfiles/todo/captured.org"))
    (load-library "find-lisp")
    (setq org-agenda-files
        (find-lisp-find-files "~/orgfiles/" "\.org$"))
    (setq org-capture-templates
      '(
        ("t" "Todo" entry (file+headline "~/orgfiles/todo/captured.org" "Inbox")
 "* TODO %^{Task} :taskwarrior:\n  :PROPERTIES:\n  :END:\n  %?\n  %a")
        ("n" "Note" entry (file+headline "~/orgfiles/notes.org" "Notes")
         "* %?\n  %i\n  %a")
        ("j" "Journal" entry (file+datetree "~/orgfiles/journal.org")
         "* %U\n  %?")))
    (use-package! task2org
      :config
      (setq task2org-org-file "~/orgfiles/todo/captured.org")
      (setq task2org-task-bin "task")          ; path to taskwarrior binary if not on PATH
      (setq task2org-sync-tag "taskwarrior"))  ; only org tasks with this tag get synced
      (setq task2org-priority-mapping
      '(("H" . "A")    ; High -> Priority A
        ("M" . "B")    ; Medium -> Priority B
        ("L" . "C")))  ; Low -> Priority C
      (setq task2org-status-mapping
      '(("pending"   . "TODO")
        ("completed" . "DONE")
        ("deleted"   . "CANCELED")   ; must match org keyword spelling (1 L)
        ("waiting"   . "WAIT")))

    (defun +org/refile-with-project-property ()
      "Refile and set :Project: to the heading it was filed under."
      (interactive)
      (let ((org-after-refile-insert-hook
             (cons (lambda ()
                     (let ((parent (save-excursion
                                     (when (org-up-heading-safe)
                                       (org-get-heading t t t t)))))
                       (if parent
                           (org-set-property "Project" parent)
                         (org-delete-property "Project"))))
                   org-after-refile-insert-hook)))
        (org-refile)))

    (map! :map org-mode-map
          :localleader
          :desc "Refile with :Project:" "R" #'+org/refile-with-project-property))

(global-set-key (kbd "C-c t i") 'task2org-sync-from-taskwarrior)
(global-set-key (kbd "C-c t e") 'task2org-sync-to-taskwarrior)
(global-set-key (kbd "C-c t s") 'task2org-sync-bidirectional)
(global-set-key (kbd "C-c t c") 'task2org-create-task)

(defun my/org-make-task ()
 "Convert current headline into a TODO, tag it, and set a Project property."
 (interactive)
 (org-back-to-heading t)
 (org-todo "TODO")
 (org-toggle-tag "taskwarrior" 'on)
 (let ((project (completing-read "Project: " (org-property-values "Project"))))
 (org-set-property "Project" project)))
(global-set-key (kbd "C-c t t") 'my/org-make-task)
 ;;(let ((project (completing-read "Project: ")))
  ;; (org-set-property "Project" project)))



(load! "task2org/config.el")
