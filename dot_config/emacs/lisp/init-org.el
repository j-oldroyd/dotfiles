;;; init-org.el --- Configuration for org-mode  -*- no-byte-compile: t; lexical-binding: t; -*-

;;; Commentary:

;; My customizations for Org mode, including org-gtd. Some of this is based on
;; Emacs Bedrock.

;;; Code:
;; Org mode is a major mode designed for organizing notes, planning, task
;; management, and authoring documents using plain text with a simple and
;; expressive markup syntax. It supports hierarchical outlines, TODO lists,
;; scheduling, deadlines, time tracking, and exporting to multiple formats
;; including HTML, LaTeX, PDF, and Markdown.
(use-package org
  ;; Right now Elpaca manages Org mode and installs the latest version.
  :ensure (:wait t)
  :commands (org-mode org-version)
  :bind (:map global-map
              ("C-c l" . org-store-link)
              ("C-c a" . 'org-agenda)
              ("C-c c" . 'org-capture)
              ("C-c b" . 'org-switchb))
  :mode
  ("\\.org\\'" . org-mode)
  :init
  (setq org-hide-leading-stars t)
  (setq org-startup-indented t)
  (setq org-adapt-indentation nil)
  (setq org-edit-src-content-indentation 0)
  (setq org-startup-truncated t)
  :config
  ;; Citation support
  (require 'oc-csl)

  ;; Make org-open-at-point follow file links in the same window
  (setf (cdr (assoc 'file org-link-frame-setup)) 'find-file)

  ;; Make exporting quotes better
  (setq org-export-with-smart-quotes t)

  ;; Exporters
  (require 'ox-md)
  (require 'ox-latex)
  (add-to-list 'org-latex-classes
               '("wvwcslides"
                 "\\documentclass{wvwcslides}
               [NO-DEFAULT-PACKAGES]
               [PACKAGES]
               [EXTRA]"
                 ("\\section{%s}" . "\\section*{%s}")
                 ("\\subsection{%s}" . "\\subsection*{%s}")
                 ("\\subsubsection{%s}" . "\\subsubsection*{%s}")
                 ("\\paragraph{%s}" . "\\paragraph*{%s}")
                 ("\\subparagraph{%s}" . "\\subparagraph*{%s}")))

  ;; Org Babel settings
  (org-babel-do-load-languages
   'org-babel-load-languages '((octave . t)
                               (gnuplot . t)
                               (python . t)
                               (latex . t)))

  :hook ((org-mode . visual-line-mode)  ; wrap lines at word breaks
         (org-mode . jinx-mode)         ; spell checking!
         (org-mode . toggle-input-method)
         (org-mode . org-latex-preview-mode))

  :custom
  (org-src-fontify-natively t)
  (org-adapt-indentation t)
  (org-todo-keywords
   '((sequence "TODO(t)" "NEXT(n)"
               "|" "CANCELED(c)" "DONE(d)" "WAITING(w)")))
  (org-todo-keyword-faces
   '(("TODO" . org-todo)
     ("NEXT" . (:foreground "#D35400" :weight bold))
     ("CNCL" . (:foreground "#7F8CFD" :strike-through t :weight bold))
     ("WAIT" . (:foreground "#8E44AD" :weight bold))))
  (org-capture-templates
   `(("t" "Todo" entry (file org-default-notes-file)
      "* TODO %?\n%u\n%a\n" :clock-in t :clock-resume t)
     ("m" "Meeting" entry
      (file+olp+datetree ,(expand-file-name "calendar-beorg.org" my/sync-directory))
      "* %^{Event Name} %^{Date}t :meeting:\n:PROPERTIES:\n:WITH: %(my/meeting-person-link)\n:END:\n%?")
     ("d" "Diary" entry (file+datetree "~/org/diary.org")
      "* %?\n%U\n" :clock-in t :clock-resume t)
     ("i" "Idea" entry (file org-default-notes-file)
      "* %? :IDEA: \n%t" :clock-in t :clock-resume t)
     ("f" "Fleeting note" entry  (file org-default-notes-file)
      "* TODO %^{Note title}\nContext: %a\n%?" :empty-lines-before 1 )
     ("n" "Next Task" entry (file+headline org-default-notes-file "Tasks")
      "** NEXT %? \nDEADLINE: %t")
     ("l" "Lecture")
     ("la" "Announcement" entry
      (file+headline my/course-file "Announcements")
      "* %^{Date}t %^{Announcement} :announce:\nVia: %^{Via|class|LMS}\n%?")
     ("ld" "Deadline" entry
      (file+headline my/course-file "Deadlines")
      "* TODO %^{Todo} :deadline:\nDEADLINE: %^{Due}t\n%?")
     ("ll" "Class log" entry
      (file+olp+datetree my/course-file "Class log")
      "* %^{Topic}\n:PROPERTIES:\n:LECTURE_NOTES: %a\n:END:\n** Covered\n%?\n")
     ("lf" "Follow-ups" entry
      (file+olp+datetree my/course-file "Follow-ups")
      "** Questions/misconceptions\n** Revisions :revise:\n")))
  ;; Toggle TeX input with "C-\"
  (default-input-method "TeX")
  ;; Set up bibliography locations
  (org-cite-global-bibliography (list my/bibliography-file))
  (org-cite-insert-processor 'citar)
  (org-cite-follow-processor 'citar)
  (org-cite-activate-processor 'citar))

(use-package ob-sagemath
  :ensure t)

;; Ob-sagemath supports only evaluating with a session.
(setq org-babel-default-header-args:sage '((:session . t)
                                           (:results . "output")))

;; Do not confirm before evaluation
(setq org-confirm-babel-evaluate nil)

;; Show images when opening a file.
(setq org-startup-with-inline-images t)

;; Show images after evaluating code blocks.
(add-hook 'org-babel-after-execute-hook 'org-display-inline-images)

;; BEGIN_CLAUDE
(defun my/org-in-math-p ()
  "Return non-nil if point is strictly inside an Org LaTeX fragment/environment."
  (when (derived-mode-p 'org-mode)
    (let ((ctx (org-element-context)))
      (when (memq (org-element-type ctx) '(latex-fragment latex-environment))
        (let ((beg (org-element-property :begin ctx))
              ;; :end includes trailing whitespace, so trim it back.
              (end (save-excursion
                     (goto-char (org-element-property :end ctx))
                     (skip-chars-backward " \t\n")
                     (point))))
          (and (> (point) beg) (< (point) end)))))))

(defun my/quail-skip-in-org-math (orig-fn key)
  "Around advice for `quail-input-method': bypass Quail in Org math."
  (if (my/org-in-math-p)
      (list key)                        ; insert the key unchanged
    (funcall orig-fn key)))
;; END_CLAUDE

(advice-add 'quail-input-method :around #'my/quail-skip-in-org-math)

;; Sets up org-mode files for capture/refile.
(cond
 ((eq system-type 'darwin)
  (setq org-agenda-files '("~/Documents/org"
                           "~/Google Drive/My Drive/org"
                           "~/Google Drive/My Drive/org/roam/"
                           "~/Google Drive/My Drive/org/roam/daily/"
                           "~/Sync/beorg"))
  (setq org-default-notes-file
        (expand-file-name "~/Sync/beorg/inbox.org")))
 ((eq system-type 'gnu/linux)
  (setq org-agenda-files '("~/org"
                           "~/beorg"
                           "~/beorg/projects"
                           "~/GoogleDrive/org"
                           "~/GoogleDrive/org/roam/daily/"))
  (setq org-default-notes-file
        (expand-file-name "~/beorg/inbox.org"))))

(setq org-refile-targets
      '((nil :maxlevel . 3)
        (org-agenda-files :maxlevel . 3)))

;; Set effort estimates globally
(setq org-global-properties
      '(("Effort_ALL". "0 0:10 0:30 1:00 2:00 3:00 4:00 8:00")))

(setopt org-agenda-prefix-format '((agenda . " %i %-12:c%?-12t%-6e% s")
                                   (todo . " %i %-12:c %-6e")
                                   (tags . " %i %-12:c")
                                   (search . " %i %-12:c")))

;; Make Org mode look a little nicer.
(use-package org-modern
  :ensure t
  :hook
  ((org-mode . org-modern-mode)
   (org-agenda-finalize . org-modern-agenda)))

;;; Previews
;; LaTeX previews
;; I use the new org-latex-preview feature to preview LaTeX in Org mode.  This
;; requires a newer version of Org (≥10) than is currently built into Emacs, so
;; Elpaca manages the installation of Org.
(use-package org-latex-preview
  :ensure nil
  :after org

  :custom
  (org-latex-preview-process-default 'dvisvgm)
  (org-latex-preview-mode-ignored-commands '(next-line previous-line))
  (org-latex-preview-numbered t)
  (org-latex-preview-mode-display-live t)
  (org-latex-preview-mode-update-delay 0.25)
  (org-latex-preview-process-precompile t))

;;; Org-transclusion
;; Org-transclusion lets you insert text from another file.  For example, I can
;; define course outcomes in a file outcomes.org and then insert them
;; programmatically into a rubric.
;; TODO: Look into setting this up.
(use-package org-transclusion
  :ensure t)

;;; GTD
;; org-gtd implements an opinionated GTD workflow into Org mode.
(use-package org-gtd
  :ensure t
  :after org
  :demand t
  :init
  ;; Suppress upgrade warnings (must be set before package loads)
  (setq org-gtd-update-ack "4.0.0")
  ;; Where org-gtd will keep its files (defaults to ~/gtd/)
  (cond ((eq system-type 'gnu/linux)
         (setq org-gtd-directory "~/beorg/gtd/"))
        ((eq system-type 'darwin)
         (setq org-gtd-directory "~/Sync/beorg/gtd/")))

  :custom
  ;; Configure TODO keyword states (options like "TODO(t)" or "DONE(d!)" are fine)
  (org-todo-keywords '((sequence "TODO(T)" "NEXT(N)" "WAIT(W)" "|"
                                 "DONE(D)" "CNCL(C)")))

  ;; Map GTD semantic states to your keywords
  (org-gtd-keyword-mapping '((todo . "TODO")
                             (next . "NEXT")
                             (wait . "WAIT")
                             (canceled . "CNCL")
                             (done . "DONE")))

  (org-gtd-areas-of-focus '("Home" "Health" "Family" "Teaching" "Research"
                            "Advising" "Service"))

  :config
  ;; REQUIRED: Enable org-edna for project dependencies
  (org-edna-mode 1)

  ;; Add org-gtd files to your agenda (must be in :config so org-gtd-directory is defined)
  (push org-gtd-directory org-agenda-files)

  :bind
  ;; Global keybindings (work anywhere in Emacs)
  (("C-c d c" . org-gtd-capture)
   ("C-c d e" . org-gtd-engage)
   ("C-c d p" . org-gtd-process-inbox)
   ("C-c d m" . org-gtd-reflect-someday-review)
   ("C-c d n" . org-gtd-show-all-next)
   ("C-c d r" . org-gtd-command-center)
   ("C-c d s" . org-gtd-reflect-stuck-projects)

   ;; Keybinding for organizing items (only works in clarify buffers)
   :map org-gtd-clarify-mode-map
   ("C-c c" . org-gtd-organize)

   ;; Quick actions on tasks in agenda views (optional but recommended)
   :map org-agenda-mode-map
   ("C-c ." . org-gtd-agenda-transient)))

;;; Agenda views
;; BEGIN_CLAUDE
(use-package org-super-agenda
  :after org
  :config (org-super-agenda-mode 1))

(setopt org-agenda-custom-commands
        '(("d" "Daily dashboard"
           ((agenda "" ((org-agenda-span 1)
                        (org-super-agenda-groups
                         '((:name "Overdue" :deadline past)
                           ;; (:name "Meetings" :tag "meeting" :time-grid t)
                           (:name "Scheduled" :time-grid t)
                           (:name "Due soon" :deadline future)))))
            (todo "NEXT" ((org-agenda-overriding-header "Next actions")
                          (org-super-agenda-groups
                           '((:name "Teaching" :tag "teaching")
                             (:name "Research" :tag "research")
                             (:name "Service" :tag "service")
                             (:name "Advising" :tag "advising")
                             (:auto-category t)))))))))
;; END_CLAUDE

;;; Course management and assessment
;; Courses are tracked using one `.org' file per semester.
;; BEGIN_CLAUDE
(defvar my/courses-directory (expand-file-name "org/roam/courses" my/cloud-storage)
  "Location of course files.")
(add-to-list 'org-agenda-files my/courses-directory)

(defun my/new-course (code title semester)
  "Create a course file for CODE, TITLE, SEMESTER and open it."
  (interactive
   "sCourse code (e.g., MATH 161): \nsTitle: \nsSemester: ")
  (make-directory my/courses-directory t)
  (let ((file (expand-file-name
               (concat (mapconcat
                        (lambda (s)
                          (downcase (replace-regexp-in-string
                                     "[^[:alnum:]]+" "" s)))
                        (list code semester) "-")
                       ".org")
               my/courses-directory)))
    (when (file-exists-p file)
      (user-error "%s already exists" file))
    (find-file file)
    (insert (format "#+title: %s: %s, %s\n#+filetags: :course:\n\n* Announcements\n* Deadlines\n* Class log\n* Follow-ups\n"
                    code title semester))
    (goto-char (point-min))
    ;; Make it a Roam node if it lives under `org-roam-directory'.
    (when (and (bound-and-true-p org-roam-directory)
               (string-prefix-p (expand-file-name org-roam-directory)
                                (expand-file-name my/courses-directory)))
      (org-id-get-create))
    (save-buffer)))

(defvar my/course-last nil)
(defvar my/course--current nil)
(defun my/course-file ()
  "Prompt for a course file, once per capture."
  ;; Check if `my/course--current' is already defined.  If not, define it.
  (or my/course--current
      (let ((choice (completing-read
                     "Course: "
                     (mapcar #'file-name-base
                             (directory-files my/courses-directory nil "\\.org\\'"))
                     nil t nil nil my/course-last)))
        (setq my/course-last choice
              my/course--current (expand-file-name (concat choice ".org")
                                                   my/courses-directory)))))

(add-hook 'org-capture-after-finalize-hook
          (lambda () (setq my/course--current nil)))

(add-to-list 'org-agenda-custom-commands
             '("C" "Course deadlines (14 days)" agenda ""
               ((org-agenda-span 14)
                (org-agenda-entry-types '(:deadline))
                (org-agenda-files
                 (directory-files my/courses-directory t "\\.org\\'")))))

(provide 'init-org)
;;; init-org.el ends here
