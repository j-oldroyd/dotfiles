;;; init-courses.el --- Course planning and semester lifecycle -*- no-byte-compile: t; lexical-binding: t; -*-

;;; Commentary:

;; Per-semester course tracking, lecture capture templates, active vs. archived
;; course filtering, and Org agenda integration.  Kept separate from
;; `init-grading.el' to preserve the FERPA boundary between course planning
;; materials and student assessment records.

;;; Code:

;; BEGIN_GEMINI
(require 'cl-lib)
(require 'org)
(require 'subr-x)

(defvar org-agenda-custom-commands)
(defvar org-agenda-files)
(defvar org-capture-templates)

(declare-function org-capture-get "org-capture" (prop &optional local))
(declare-function org-id-get-create "org-id" (&optional force))
(declare-function org-roam-db-clear-file "org-roam-db" (&optional filepath))
(declare-function org-roam-db-sync "org-roam-db" (&optional force))
(declare-function org-roam-db-update-file "org-roam-db" (&optional file-path no-require))

;;; Customization

(defgroup courses nil
  "Course planning and semester tracking in Org mode."
  :group 'org
  :prefix "course-")

(defvar course--legacy-directory
  (and (boundp 'my/courses-directory)
       (not (eq (indirect-variable 'my/courses-directory) 'course-directory))
       my/courses-directory)
  "Saved value of `my/courses-directory' before aliasing to `course-directory'.")

(define-obsolete-variable-alias 'my/courses-directory 'course-directory
  "2026-12-23")

(defcustom course-directory
  (expand-file-name "org/roam/courses"
                    (or (bound-and-true-p my/cloud-storage) "~"))
  "Directory containing per-semester course `.org' files."
  :type 'directory
  :group 'courses)

(when course--legacy-directory
  (setq course-directory course--legacy-directory
        course--legacy-directory nil))

(defcustom course-archive-subdirectory "archive"
  "Subdirectory inside `course-directory' for archived course files.
When non-nil and non-empty, `course-archive' moves archived course files
into this subdirectory in addition to setting `:STATUS: archived'.  When
nil or empty, `course-archive' updates `:STATUS: archived' in place."
  :type '(choice (const :tag "Archive in place only" nil)
                 (string :tag "Archive subdirectory"))
  :group 'courses)

(defvar course--legacy-notes-file-regexp
  (and (boundp 'my/course-notes-file-regexp)
       (not (eq (indirect-variable 'my/course-notes-file-regexp)
                'course-notes-file-regexp))
       my/course-notes-file-regexp)
  "Saved value of `my/course-notes-file-regexp' before aliasing.")

(define-obsolete-variable-alias 'my/course-notes-file-regexp
  'course-notes-file-regexp "2026-12-23")

(defcustom course-notes-file-regexp
  "\\.\\(?:tex\\|pdf\\|org\\|md\\|sage\\|ipynb\\)\\'"
  "Regexp matching external lecture-notes filenames for capture links."
  :type 'regexp
  :group 'courses)

(when course--legacy-notes-file-regexp
  (setq course-notes-file-regexp course--legacy-notes-file-regexp
        course--legacy-notes-file-regexp nil))

;;; Internal path & status helpers

(defun course--archive-directory ()
  "Return the expanded archive directory path, or nil if disabled."
  (when (and (stringp course-archive-subdirectory)
             (not (string-empty-p (string-trim course-archive-subdirectory))))
    (expand-file-name (string-trim course-archive-subdirectory)
                      course-directory)))

(defun course--normalize-path (path)
  "Expand PATH, resolving symlinks on the existing parent prefix."
  (let ((expanded (expand-file-name path)))
    (if (file-exists-p expanded)
        (file-truename expanded)
      (let ((parent (file-name-directory expanded))
            (leaf (file-name-nondirectory expanded)))
        (if (and parent (file-exists-p parent))
            (expand-file-name leaf (file-truename parent))
          expanded)))))

(defun course--path-in-directory-p (path dir)
  "Return non-nil if PATH equals DIR or resides inside DIR.
Handles symlinks and paths that no longer exist on disk."
  (let* ((norm-dir (file-name-as-directory (course--normalize-path dir)))
         (norm-path (course--normalize-path path)))
    (or (string= (file-name-as-directory norm-path) norm-dir)
        (string-prefix-p norm-dir norm-path))))

(defun course--buffer-status ()
  "Return the trimmed file-level `:STATUS:' value in the current buffer, or nil."
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (let ((case-fold-search t)
            (limit (or (save-excursion
                         (when (re-search-forward "^\\*+ " nil t)
                           (match-beginning 0)))
                       (point-max))))
        (or
         (save-excursion
           (when (re-search-forward "^[ \t]*:PROPERTIES:[ \t]*$" limit t)
             (let ((drawer-beg (point))
                   (drawer-end (save-excursion
                                 (when (re-search-forward "^[ \t]*:END:[ \t]*$"
                                                          limit t)
                                   (match-beginning 0)))))
               (when drawer-end
                 (goto-char drawer-beg)
                 (when (re-search-forward
                        "^[ \t]*:STATUS:[ \t]*\\(.*?\\)[ \t]*$"
                        drawer-end t)
                   (let ((val (string-trim (match-string-no-properties 1))))
                     (unless (string-empty-p val) val)))))))
         (save-excursion
           (when (re-search-forward
                  "^[ \t]*#\\+PROPERTY:[ \t]+STATUS[ \t]+\\(.*?\\)[ \t]*$"
                  limit t)
             (let ((val (string-trim (match-string-no-properties 1))))
               (unless (string-empty-p val) val)))))))))

(defun course--file-status (file)
  "Return the file-level `:STATUS:' property of course FILE, or nil.
Reads from a live visiting buffer when available so unsaved edits are
respected; otherwise reads the header of FILE without activating Org mode."
  (let ((buf (find-buffer-visiting file)))
    (if buf
        (with-current-buffer buf
          (course--buffer-status))
      (when (file-readable-p file)
        (with-temp-buffer
          (insert-file-contents file nil 0 4096)
          (course--buffer-status))))))

(defun course--archived-p (file)
  "Return non-nil if course FILE is archived.
A course is archived if it resides under `course-archive-subdirectory' or
has a file-level `:STATUS:' property of \"archived\" (case-insensitive)."
  (let ((archive-dir (course--archive-directory))
        (status (course--file-status file)))
    (or (and archive-dir
             (course--path-in-directory-p file archive-dir))
        (and status
             (string= (downcase status) "archived")))))

;;; Listing & agenda synchronization

(defun course-files (&optional include-archived)
  "Return `.org' course files in `course-directory'.
When INCLUDE-ARCHIVED is non-nil, also include `.org' files stored inside
`course-archive-subdirectory'."
  (let ((top (when (file-directory-p course-directory)
               (directory-files course-directory t "\\`[^.].*\\.org\\'")))
        (archived (when include-archived
                    (let ((dir (course--archive-directory)))
                      (when (and dir (file-directory-p dir))
                        (directory-files dir t "\\`[^.].*\\.org\\'"))))))
    (append top archived)))

(defun course-active-files ()
  "Return active course `.org' files in `course-directory'.
Excludes files inside `course-archive-subdirectory' and any course file
whose file-level `:STATUS:' property is \"archived\"."
  (cl-remove-if #'course--archived-p (course-files nil)))

(defun course-archived-files ()
  "Return archived course `.org' files across `course-directory' and archive."
  (cl-remove-if-not #'course--archived-p (course-files t)))

(defun course-sync-agenda-files ()
  "Synchronize active course files into `org-agenda-files'.
Removes `course-directory' and any previously registered course files
inside it, then appends `course-active-files' so archived courses do not
slow down or clutter Org Agenda."
  (interactive)
  (when (listp org-agenda-files)
    (let* ((kept (cl-remove-if
                  (lambda (entry)
                    (and (stringp entry)
                         (course--path-in-directory-p entry course-directory)))
                  org-agenda-files))
           (active (course-active-files)))
      (setq org-agenda-files (append kept active))
      (when (called-interactively-p 'interactive)
        (message "Synced %d active course file(s) into org-agenda-files"
                 (length active)))
      org-agenda-files)))

;;; Course lifecycle commands

(defun course-new (code title semester)
  "Create a course file for CODE, TITLE, and SEMESTER and open it."
  (interactive
   "sCourse code (e.g., MATH 161): \nsTitle: \nsSemester: ")
  (make-directory course-directory t)
  (let ((file (expand-file-name
               (concat (mapconcat
                        (lambda (s)
                          (downcase (replace-regexp-in-string
                                     "[^[:alnum:]]+" "" s)))
                        (list code semester) "-")
                       ".org")
               course-directory)))
    (when (file-exists-p file)
      (user-error "%s already exists" file))
    (find-file file)
    (insert (format ":PROPERTIES:\n:CODE: %s\n:SEMESTER: %s\n:STATUS: active\n:NOTES_DIR:\n:END:\n#+title: %s: %s, %s\n#+category: %s\n#+filetags: :course:teaching:\n\n* Announcements\n* Deadlines\n* Class log\n* Follow-ups\n* Revisions\n"
                    code semester code title semester code))
    (goto-char (point-min))
    ;; Make it a Roam node if it lives under `org-roam-directory'.
    (when (and (bound-and-true-p org-roam-directory)
               (file-in-directory-p course-directory org-roam-directory))
      (require 'org-id)
      (org-id-get-create))
    (save-buffer)
    (course-sync-agenda-files)
    file))

(defun course--set-file-status (file status)
  "Set the file-level `:STATUS:' property of course FILE to STATUS."
  (let ((buf (find-buffer-visiting file)))
    (if buf
        (with-current-buffer buf
          (save-excursion
            (save-restriction
              (widen)
              (org-with-point-at 1
                (org-entry-put nil "STATUS" status))))
          (save-buffer))
      (with-temp-buffer
        (insert-file-contents file)
        (delay-mode-hooks (org-mode))
        (org-with-point-at 1
          (org-entry-put nil "STATUS" status))
        (write-region (point-min) (point-max) file nil 'silent)))))

(defun course--refresh-org-roam (&optional old-file new-file)
  "Refresh the Org-roam database after moving or updating a course file.
Clears OLD-FILE (when non-nil) and updates NEW-FILE (when non-nil) if
Org-roam is loaded and `course-directory' resides under
`org-roam-directory'."
  (when (and (featurep 'org-roam)
             (bound-and-true-p org-roam-directory)
             (file-directory-p course-directory)
             (file-in-directory-p course-directory org-roam-directory))
    (if (or (fboundp 'org-roam-db-clear-file)
            (fboundp 'org-roam-db-update-file))
        (progn
          (when (and old-file (fboundp 'org-roam-db-clear-file))
            (org-roam-db-clear-file old-file))
          (when (and new-file (fboundp 'org-roam-db-update-file))
            (org-roam-db-update-file new-file)))
      (when (fboundp 'org-roam-db-sync)
        (org-roam-db-sync)))))

;;; Selection & capture cache

(defvar course--last nil
  "Candidate key of the most recently selected active course file.")
(defvar course--in-capture nil
  "Non-nil while `org-capture' is preparing a template.")
(defvar course--current nil
  "Course file cached for the current `org-capture' invocation.")

(defun course--with-capture-cache (orig-fn &rest args)
  "Scope `course--current' to a single `org-capture' invocation.
ORIG-FN and ARGS are `org-capture' and its arguments.  Dynamic binding
ensures the cache is cleared even if capture is aborted with `C-g' during
template expansion."
  (let ((course--in-capture t)
        (course--current nil))
    (apply orig-fn args)))

(advice-add 'org-capture :around #'course--with-capture-cache)

(defun course--candidate-key (file)
  "Return the completion key for course FILE relative to `course-directory'."
  (file-name-sans-extension
   (file-relative-name (course--normalize-path file)
                       (course--normalize-path course-directory))))

(defun course-file (&optional prompt include-archived)
  "Prompt for a course file, caching the choice during `org-capture'.
PROMPT overrides the default \"Course\" prompt string.  When
INCLUDE-ARCHIVED is non-nil, archived courses are also offered."
  (or (and (not include-archived)
           (not prompt)
           course--in-capture
           course--current)
      (let ((files (if include-archived
                       (course-files t)
                     (course-active-files))))
        (unless files
          (user-error "No %scourse files found in %s; run `course-new' first"
                      (if include-archived "" "active ")
                      course-directory))
        (let* ((alist (mapcar (lambda (f) (cons (course--candidate-key f) f))
                              files))
               (names (mapcar #'car alist))
               (cur (and (buffer-file-name)
                         (course--path-in-directory-p (buffer-file-name)
                                                      course-directory)
                         (course--candidate-key (buffer-file-name))))
               (default (cond ((and cur (member cur names)) cur)
                              ((and course--last (member course--last names))
                               course--last)))
               (choice (completing-read
                        (format-prompt (or prompt "Course") default)
                        names nil t nil nil default))
               (path (cdr (assoc choice alist))))
          (unless (course--archived-p path)
            (setq course--last choice))
          (when (and course--in-capture (not include-archived) (not prompt))
            (setq course--current path))
          path))))

(defun course-open (&optional include-archived)
  "Open a course file from `course-directory'.
With prefix argument INCLUDE-ARCHIVED, also offer archived courses."
  (interactive "P")
  (find-file (course-file (if include-archived "Open course (all)" "Open course")
                          include-archived)))

(defun course-archive (file &optional in-place)
  "Archive completed course FILE.
Sets `:STATUS:' to \"archived\" and, unless IN-PLACE is non-nil or
`course-archive-subdirectory' is nil, moves FILE into the archive
subdirectory.  Refreshes `org-agenda-files' and Org-roam afterward.
Returns the resulting file path."
  (interactive
   (list (course-file "Archive course") current-prefix-arg))
  (unless (and file (file-exists-p file))
    (user-error "Course file does not exist: %s" file))
  (let* ((orig (expand-file-name file))
         (orig-key (course--candidate-key orig))
         (archive-dir (unless in-place (course--archive-directory)))
         (should-move (and archive-dir
                           (not (course--path-in-directory-p orig archive-dir))))
         (target (if should-move
                     (expand-file-name (file-name-nondirectory orig) archive-dir)
                   orig)))
    (when (and should-move (file-exists-p target))
      (user-error "Archive destination already exists: %s" target))
    (course--set-file-status orig "archived")
    (when should-move
      (make-directory archive-dir t)
      (rename-file orig target)
      (when-let* ((buf (find-buffer-visiting orig)))
        (with-current-buffer buf
          (set-visited-file-name target t t)
          (set-buffer-modified-p nil))))
    (when (equal course--last orig-key)
      (setq course--last nil))
    (course-sync-agenda-files)
    (course--refresh-org-roam (when should-move orig) target)
    (message (if should-move
                 "Archived course to %s"
               "Marked course archived in place: %s")
             (abbreviate-file-name target))
    target))

;;; Capture targets, templates & agenda commands

(defun course--goto-top-heading (heading)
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

(defun course--goto-revisions ()
  "Move point to the top-level Revisions heading in a course file."
  (course--goto-top-heading "Revisions"))

(defun course-capture-notes-link ()
  "Return the stored capture link only when capturing from lecture notes.
Checks whether the buffer that invoked `org-capture' visits a file
outside `course-directory' that either lives inside the target course's
`:NOTES_DIR:' property (when set and existing) or matches
`course-notes-file-regexp'.  Returns an empty string otherwise."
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
                                        (or (bound-and-true-p my/cloud-storage)
                                            "~"))))
         (ann (or (org-capture-get :annotation) "")))
    (if (and orig-file
             (not (string-empty-p ann))
             (not (and (file-directory-p course-directory)
                       (file-in-directory-p orig-file course-directory)))
             (not (and (bound-and-true-p minimal-emacs-user-directory)
                       (file-directory-p minimal-emacs-user-directory)
                       (file-in-directory-p orig-file minimal-emacs-user-directory)))
             (if (and notes-dir (file-directory-p notes-dir))
                 (file-in-directory-p orig-file notes-dir)
               (let ((case-fold-search t))
                 (string-match-p course-notes-file-regexp orig-file))))
        ann
      "")))

(defvar course-capture-templates
  '(("l" "Lecture")
    ("la" "Announcement" entry
     (file+headline course-file "Announcements")
     "* TODO %^{Announcement} :announce:\nSCHEDULED: %^{Date}t\n:PROPERTIES:\n:VIA: %^{Via|both|class|LMS|email}\n:END:\n%?")
    ("ld" "Deadline" entry
     (file+headline course-file "Deadlines")
     "* TODO %^{Todo} :deadline:\nDEADLINE: %^{Due}t\n%?")
    ("ll" "Class log" entry
     (file+olp+datetree course-file "Class log")
     "* %^{Topic}\n:PROPERTIES:\n:LECTURE_NOTES: %(course-capture-notes-link)\n:END:\n** Covered\n%?\n")
    ("lf" "Follow-ups" entry
     (file+olp+datetree course-file "Follow-ups")
     "* %^{Topic/Context}\n** Questions/misconceptions\n%?\n** Revisions :revise:\n")
    ("lr" "Revision" entry
     (file+function course-file course--goto-revisions)
     "* TODO %^{Revision} :revise:%^{Scope|now|next}:\n:PROPERTIES:\n:SOURCE: %(course-capture-notes-link)\n:END:\n%?"))
  "Org capture templates for course tracking under the `l' prefix.")

(defun course--register-capture-templates ()
  "Register `course-capture-templates' in `org-capture-templates' idempotently."
  (let ((keys (mapcar #'car course-capture-templates)))
    (setq org-capture-templates
          (append (cl-remove-if (lambda (tpl) (member (car tpl) keys))
                                (bound-and-true-p org-capture-templates))
                  course-capture-templates))))

(defun course--register-agenda-commands ()
  "Register course agenda views in `org-agenda-custom-commands' idempotently."
  (let ((cmd '("C" "Course deadlines (14 days)" agenda ""
               ((org-agenda-span 14)
                (org-agenda-entry-types '(:deadline))
                (org-agenda-files (course-active-files))))))
    (setq org-agenda-custom-commands
          (append (cl-remove-if (lambda (entry) (equal (car entry) "C"))
                                (bound-and-true-p org-agenda-custom-commands))
                  (list cmd)))))

;;; Backward-compatibility aliases

(define-obsolete-function-alias 'my/course-files #'course-active-files
  "2026-12-23")
(define-obsolete-function-alias 'my/new-course #'course-new
  "2026-12-23")
(define-obsolete-function-alias 'my/course-file #'course-file
  "2026-12-23")
(define-obsolete-function-alias 'my/course-open #'course-open
  "2026-12-23")
(define-obsolete-function-alias 'my/course-capture-notes-link
  #'course-capture-notes-link "2026-12-23")
(define-obsolete-function-alias 'my/course--goto-revisions
  #'course--goto-revisions "2026-12-23")

;;; Initialization

(course-sync-agenda-files)
(course--register-capture-templates)
(course--register-agenda-commands)
;; END_GEMINI

(provide 'init-courses)
;;; init-courses.el ends here
