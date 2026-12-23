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
  ;; Note: `org-todo-keywords' is configured by `org-gtd' below.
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
     ;; BEGIN_GEMINI
     ("l" "Lecture")
     ("la" "Announcement" entry
      (file+headline my/course-file "Announcements")
      "* TODO %^{Announcement} :announce:\nSCHEDULED: %^{Date}t\n:PROPERTIES:\n:VIA: %^{Via|both|class|LMS|email}\n:END:\n%?")
     ("ld" "Deadline" entry
      (file+headline my/course-file "Deadlines")
      "* TODO %^{Todo} :deadline:\nDEADLINE: %^{Due}t\n%?")
     ("ll" "Class log" entry
      (file+olp+datetree my/course-file "Class log")
      "* %^{Topic}\n:PROPERTIES:\n:LECTURE_NOTES: %(my/course-capture-notes-link)\n:END:\n** Covered\n%?\n")
     ("lf" "Follow-ups" entry
      (file+olp+datetree my/course-file "Follow-ups")
      "* %^{Topic/Context}\n** Questions/misconceptions\n%?\n** Revisions :revise:\n")
     ("lr" "Revision" entry
      (file+function my/course-file my/course--goto-revisions)
      "* TODO %^{Revision} :revise:%^{Scope|now|next}:\n:PROPERTIES:\n:SOURCE: %(my/course-capture-notes-link)\n:END:\n%?")
     ;; END_GEMINI
     ))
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
;; BEGIN_GEMINI
(cond
 ((eq system-type 'darwin)
  (setq org-agenda-files
        `("~/Documents/org"
          ,(expand-file-name "org" my/cloud-storage)
          ,(expand-file-name "org/roam/" my/cloud-storage)
          ,(expand-file-name "org/roam/daily/" my/cloud-storage)
          "~/Sync/beorg"))
  (setq org-default-notes-file
        (expand-file-name "~/Sync/beorg/inbox.org")))
 ((eq system-type 'gnu/linux)
  (setq org-agenda-files
        `("~/org"
          "~/beorg"
          "~/beorg/projects"
          ,(expand-file-name "org" my/cloud-storage)
          ,(expand-file-name "org/roam/daily/" my/cloud-storage)))
  (setq org-default-notes-file
        (expand-file-name "~/beorg/inbox.org"))))
;; END_GEMINI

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
;; BEGIN_GEMINI
(defcustom my/courses-directory
  (expand-file-name "org/roam/courses" my/cloud-storage)
  "Directory containing per-semester course `.org' files."
  :type 'directory
  :group 'my-config)

(when (file-directory-p my/courses-directory)
  (add-to-list 'org-agenda-files my/courses-directory))

(defun my/course-files ()
  "Return a list of `.org' course files in `my/courses-directory'."
  (when (file-directory-p my/courses-directory)
    (directory-files my/courses-directory t "\\.org\\'")))

(defun my/new-course (code title semester)
  "Create a course file for CODE, TITLE, and SEMESTER and open it."
  (interactive
   "sCourse code (e.g., MATH 161): \nsTitle: \nsSemester: ")
  (make-directory my/courses-directory t)
  (add-to-list 'org-agenda-files my/courses-directory)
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
    (insert (format ":PROPERTIES:\n:CODE: %s\n:SEMESTER: %s\n:STATUS: active\n:NOTES_DIR:\n:END:\n#+title: %s: %s, %s\n#+category: %s\n#+filetags: :course:teaching:\n\n* Announcements\n* Deadlines\n* Class log\n* Follow-ups\n* Revisions\n"
                    code semester code title semester code))
    (goto-char (point-min))
    ;; Make it a Roam node if it lives under `org-roam-directory'.
    (when (and (bound-and-true-p org-roam-directory)
               (file-in-directory-p my/courses-directory org-roam-directory))
      (org-id-get-create))
    (save-buffer)))

(defvar my/course-last nil
  "Base name of the most recently selected course file.")
(defvar my/course--in-capture nil
  "Non-nil while `org-capture' is preparing a template.")
(defvar my/course--current nil
  "Course file cached for the current `org-capture' invocation.")

(defun my/course--with-capture-cache (orig-fn &rest args)
  "Scope `my/course--current' to a single `org-capture' invocation.
ORIG-FN and ARGS are `org-capture' and its arguments.  Dynamic
binding ensures the cache is cleared even if capture is aborted
with `C-g' during template expansion."
  (let ((my/course--in-capture t)
        (my/course--current nil))
    (apply orig-fn args)))

(advice-add 'org-capture :around #'my/course--with-capture-cache)

(defun my/course-file ()
  "Prompt for a course file, caching the choice during `org-capture'."
  (or (and my/course--in-capture my/course--current)
      (let ((files (my/course-files)))
        (unless files
          (user-error "No course files found in %s; run `my/new-course' first"
                      my/courses-directory))
        (let* ((names (mapcar #'file-name-base files))
               (cur (and (buffer-file-name)
                         (file-in-directory-p (buffer-file-name)
                                              my/courses-directory)
                         (file-name-base (buffer-file-name))))
               (default (cond ((and cur (member cur names)) cur)
                              ((and my/course-last (member my/course-last names))
                               my/course-last)))
               (choice (completing-read
                        (format-prompt "Course" default)
                        names nil t nil nil default))
               (path (expand-file-name (concat choice ".org")
                                       my/courses-directory)))
          (setq my/course-last choice)
          (when my/course--in-capture
            (setq my/course--current path))
          path))))

(defun my/course-open ()
  "Open a course file from `my/courses-directory'."
  (interactive)
  (find-file (my/course-file)))

(defun my/course--goto-top-heading (heading)
  "Move point to top-level HEADING in the current Org buffer.
Create HEADING at the end of the buffer if it does not exist yet."
  (goto-char (point-min))
  (if (re-search-forward
       (format "^\\* %s\\(?:[ \t]+:[^ \t\n]+:\\)?[ \t]*$" (regexp-quote heading))
       nil t)
      (goto-char (match-beginning 0))
    (goto-char (point-max))
    (unless (bolp) (insert "\n"))
    (let ((pos (point)))
      (insert "* " heading "\n")
      (goto-char pos))))

(defun my/course--goto-revisions ()
  "Move point to the top-level Revisions heading in a course file."
  (my/course--goto-top-heading "Revisions"))

(defcustom my/course-notes-file-regexp
  "\\.\\(?:tex\\|pdf\\|org\\|md\\|sage\\|ipynb\\)\\'"
  "Regexp matching external lecture-notes filenames for capture links."
  :type 'regexp
  :group 'my-config)

(defun my/course-capture-notes-link ()
  "Return the stored capture link only when capturing from lecture notes.
Checks whether the buffer that invoked `org-capture' visits a file
outside `my/courses-directory' that either lives inside the target
course's `:NOTES_DIR:' property (when set and existing) or matches
`my/course-notes-file-regexp'.  Returns an empty string otherwise."
  (let* ((orig-buf (org-capture-get :original-buffer))
         (orig-file (and (buffer-live-p orig-buf)
                         (buffer-file-name orig-buf)))
         (target-buf (org-capture-get :buffer))
         (raw-notes-dir (when (buffer-live-p target-buf)
                          (with-current-buffer target-buf
                            (org-with-point-at 1
                              (org-entry-get nil "NOTES_DIR")))))
         (notes-dir (when (and raw-notes-dir
                               (not (string-empty-p (string-trim raw-notes-dir))))
                      (expand-file-name (string-trim raw-notes-dir)
                                        my/cloud-storage)))
         (ann (or (org-capture-get :annotation) "")))
    (if (and orig-file
             (not (string-empty-p ann))
             (not (and (file-directory-p my/courses-directory)
                       (file-in-directory-p orig-file my/courses-directory)))
             (not (and (bound-and-true-p minimal-emacs-user-directory)
                       (file-directory-p minimal-emacs-user-directory)
                       (file-in-directory-p orig-file minimal-emacs-user-directory)))
             (if (and notes-dir (file-directory-p notes-dir))
                 (file-in-directory-p orig-file notes-dir)
               (let ((case-fold-search t))
                 (string-match-p my/course-notes-file-regexp orig-file))))
        ann
      "")))

(add-to-list 'org-agenda-custom-commands
             '("C" "Course deadlines (14 days)" agenda ""
               ((org-agenda-span 14)
                (org-agenda-entry-types '(:deadline))
                (org-agenda-files (my/course-files)))))
;; END_GEMINI

(provide 'init-org)
;;; init-org.el ends here
