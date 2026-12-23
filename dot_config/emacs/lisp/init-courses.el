;;; init-courses.el --- Course planning and semester lifecycle -*- no-byte-compile: t; lexical-binding: t; -*-

;;; Commentary:

;; Per-semester course tracking, lecture capture templates, active vs. archived
;; course filtering, and Org agenda integration.  Kept separate from
;; `init-grading.el' to preserve the FERPA boundary between course planning
;; materials and student assessment records.

;;; Code:

;; BEGIN_GEMINI
(require 'calendar)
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

(defcustom course-todo-keywords-header
  "#+TODO: TODO(T) NEXT(N) WAIT(W) | DONE(D) CNCL(C)\n#+TODO: PLAN(p) READY(r) | TAUGHT(t) SKIP(s)"
  "Buffer-local `#+TODO:' lines inserted by `course-new'.
Includes the global GTD workflow alongside lecture states so tasks in
Announcements, Deadlines, and Revisions keep full Org/GTD compatibility."
  :type 'string
  :group 'courses)

(defcustom course-columns-format
  "%6LECTURE_NUM(Num) %12SCHEDULED(Date) %7TODO(State) %42ITEM(Topic) %18TEXTBOOK(Text) %TAGS"
  "Value for the `#+COLUMNS:' keyword inserted by `course-new'."
  :type 'string
  :group 'courses)

(defcustom course-lecture-subheadings
  '(("Plan")
    ("Covered")
    ("Questions & Misconceptions")
    ("Revisions" . ":revise:"))
  "Subheadings created inside each standardized lecture entry.
Each element is a cons cell (TITLE . TAGS), where TAGS is nil or a tag
string such as \":revise:\"."
  :type '(repeat (cons (string :tag "Heading title")
                       (choice (const :tag "No tags" nil)
                               (string :tag "Tag string"))))
  :group 'courses)

(defcustom course-fixed-tags '("exam" "fixed")
  "Org tags marking fixed-date milestones skipped by `course-shift-lectures'."
  :type '(repeat string)
  :group 'courses)

(defcustom course-movable-states '("PLAN" "READY")
  "Lecture TODO states shifted by `course-shift-lectures'."
  :type '(repeat string)
  :group 'courses)

(defcustom course-semester-holidays nil
  "List of holiday dates or date ranges skipped by course scheduling.
Each element is either an ISO date string \"YYYY-MM-DD\" or a cons cell
\(START . END) of ISO date strings representing an inclusive break range."
  :type '(repeat (choice (string :tag "Single date (YYYY-MM-DD)")
                         (cons :tag "Date range (inclusive)"
                               (string :tag "Start (YYYY-MM-DD)")
                               (string :tag "End (YYYY-MM-DD)"))))
  :group 'courses)

;;; Internal calendar & date helpers

(defun course--iso-to-gregorian (iso)
  "Convert ISO date string \"YYYY-MM-DD\" to Gregorian list (MONTH DAY YEAR)."
  (let ((trimmed (and (stringp iso) (string-trim iso))))
    (save-match-data
      (unless (and trimmed
                   (string-match
                    "\\`\\([0-9]\\{4\\}\\)-\\([0-9]\\{2\\}\\)-\\([0-9]\\{2\\}\\)\\'"
                    trimmed))
        (user-error "Expected ISO date YYYY-MM-DD, got: %S" iso))
      (let ((year (string-to-number (match-string 1 trimmed)))
            (month (string-to-number (match-string 2 trimmed)))
            (day (string-to-number (match-string 3 trimmed))))
        (list month day year)))))

(defun course--iso-to-abs (iso)
  "Convert ISO date string \"YYYY-MM-DD\" to a calendar absolute day number."
  (calendar-absolute-from-gregorian (course--iso-to-gregorian iso)))

(defun course--abs-to-iso (abs-day)
  "Convert calendar absolute day number ABS-DAY to \"YYYY-MM-DD\"."
  (pcase-let ((`(,month ,day ,year)
               (calendar-gregorian-from-absolute abs-day)))
    (format "%04d-%02d-%02d" year month day)))

(defun course--abs-to-org-timestamp (abs-day &optional suffix)
  "Format calendar absolute day ABS-DAY as an active Org timestamp.
Optional SUFFIX (such as a time range \" 10:00-10:50\") is appended
before the closing `>'."
  (let* ((greg (calendar-gregorian-from-absolute abs-day))
         (iso (course--abs-to-iso abs-day))
         (dow (calendar-day-name greg t)))
    (format "<%s %s%s>" iso dow (or suffix ""))))

(defun course--today-abs ()
  "Return today's date as a calendar absolute day number."
  (calendar-absolute-from-gregorian (calendar-current-date)))

(defun course--iso-to-time (iso)
  "Convert ISO date string \"YYYY-MM-DD\" to an Emacs time at local noon."
  (pcase-let ((`(,month ,day ,year) (course--iso-to-gregorian iso)))
    (encode-time (list 0 0 12 day month year nil -1 nil))))

(defun course--format-lecture-entry (num abs-day &optional title state)
  "Return standardized Org text for a level-2 lecture entry.
NUM is the lecture label (e.g., \"L01\"), ABS-DAY is the scheduled
calendar absolute day number, TITLE is an optional topic string, and
STATE defaults to \"PLAN\"."
  (let* ((kw (or state "PLAN"))
         (clean-title (when (and title (not (string-empty-p (string-trim title))))
                        (string-trim title)))
         (heading (if clean-title
                      (format "** %s %s — %s" kw num clean-title)
                    (format "** %s %s —" kw num)))
         (subs (mapconcat
                (lambda (sub)
                  (if (cdr sub)
                      (format "*** %s %s" (car sub) (cdr sub))
                    (format "*** %s" (car sub))))
                course-lecture-subheadings
                "\n")))
    (format "%s\nSCHEDULED: %s\n:PROPERTIES:\n:LECTURE_NUM: %s\n:TEXTBOOK:\n:LECTURE_NOTES:\n:END:\n%s\n"
            heading
            (course--abs-to-org-timestamp abs-day)
            num
            subs)))

;;; Schedule generation & lecture shifting

(defun course--parse-meeting-days (spec)
  "Parse meeting-day SPEC into a sorted, unique list of weekday numbers.
Weekday numbers follow `calendar-day-of-week' (0=Sun, 1=Mon, ..., 6=Sat).
Accepts compact codes like \"MWF\", \"TR\", \"TTh\", or day names like
\"Mon, Wed, Fri\"."
  (unless (and (stringp spec) (not (string-empty-p (string-trim spec))))
    (user-error "Meeting days cannot be empty"))
  (let* ((clean (downcase (replace-regexp-in-string "[ \t,/;-]+" "" spec)))
         (len (length clean))
         (pos 0)
         (case-fold-search t)
         (token-re (concat
                    "\\`"
                    "\\(sun\\(?:day\\)?\\|mon\\(?:day\\)?\\|tue\\(?:sday\\)?"
                    "\\|wed\\(?:nesday\\)?\\|thu\\(?:rsday\\)?\\|fri\\(?:day\\)?"
                    "\\|sat\\(?:urday\\)?\\|su\\|mo\\|tu\\|we\\|th\\|fr\\|sa"
                    "\\|[mtwrfsu]\\)"))
         days)
    (while (< pos len)
      (if (string-match token-re (substring clean pos))
          (let* ((tok (match-string 1 (substring clean pos)))
                 (day (cond
                       ((member tok '("sunday" "sun" "su" "u")) 0)
                       ((member tok '("monday" "mon" "mo" "m")) 1)
                       ((member tok '("tuesday" "tue" "tu" "t")) 2)
                       ((member tok '("wednesday" "wed" "we" "w")) 3)
                       ((member tok '("thursday" "thu" "th" "r")) 4)
                       ((member tok '("friday" "fri" "fr" "f")) 5)
                       ((member tok '("saturday" "sat" "sa" "s")) 6))))
            (cl-pushnew day days)
            (setq pos (+ pos (length tok))))
        (user-error "Invalid meeting days specification: %s" spec)))
    (unless days
      (user-error "No valid weekdays parsed from: %s" spec))
    (sort days #'<)))

(defun course--format-meeting-days (weekdays)
  "Format weekday number list WEEKDAYS as a canonical compact string."
  (let ((order '(1 2 3 4 5 6 0))
        (codes '((0 . "U") (1 . "M") (2 . "T") (3 . "W")
                 (4 . "R") (5 . "F") (6 . "S"))))
    (mapconcat (lambda (d) (cdr (assq d codes)))
               (cl-remove-if-not (lambda (d) (memq d weekdays)) order)
               "")))

(defun course--parse-holiday-item (item)
  "Parse a single holiday ITEM into a cons cell (START-ABS . END-ABS)."
  (cond
   ((consp item)
    (let ((s (course--iso-to-abs (car item)))
          (e (course--iso-to-abs (cdr item))))
      (when (> s e)
        (user-error "Holiday range start %s is after end %s"
                    (car item) (cdr item)))
      (cons s e)))
   ((stringp item)
    (let ((trimmed (string-trim item)))
      (if (string-match
           "\\`\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\)[ \t]*\\(?:\\.\\.\\|--\\|to\\)[ \t]*\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\)\\'"
           trimmed)
          (let* ((s-str (match-string 1 trimmed))
                 (e-str (match-string 2 trimmed))
                 (s (course--iso-to-abs s-str))
                 (e (course--iso-to-abs e-str)))
            (when (> s e)
              (user-error "Holiday range start %s is after end %s"
                          s-str e-str))
            (cons s e))
        (let ((d (course--iso-to-abs trimmed)))
          (cons d d)))))
   (t (user-error "Invalid holiday entry: %S" item))))

(defun course--parse-holiday-spec (spec)
  "Parse holiday SPEC (a list or comma-separated string) into absolute ranges."
  (cond
   ((null spec) nil)
   ((stringp spec)
    (let ((trimmed (string-trim spec)))
      (unless (string-empty-p trimmed)
        (mapcar #'course--parse-holiday-item
                (split-string trimmed "[,;]+" t "[ \t\n]+")))))
   ((listp spec)
    (mapcar #'course--parse-holiday-item spec))
   (t (user-error "Invalid holiday specification: %S" spec))))

(defun course--effective-holidays (&optional extra)
  "Return combined holiday absolute-day ranges for the current course buffer.
Merges `course-semester-holidays', the buffer's `:HOLIDAYS:' property,
and optional EXTRA holiday specification."
  (let ((buf-holidays (org-with-point-at 1 (org-entry-get nil "HOLIDAYS"))))
    (append (course--parse-holiday-spec course-semester-holidays)
            (course--parse-holiday-spec buf-holidays)
            (course--parse-holiday-spec extra))))

(defun course--holiday-p (abs-day holiday-ranges)
  "Return non-nil if ABS-DAY falls within any range in HOLIDAY-RANGES."
  (cl-some (lambda (range) (<= (car range) abs-day (cdr range)))
           holiday-ranges))

(defun course--meeting-day-p (abs-day weekdays holiday-ranges)
  "Return non-nil if ABS-DAY is a valid non-holiday class meeting day."
  (and (memq (calendar-day-of-week (calendar-gregorian-from-absolute abs-day))
             weekdays)
       (not (course--holiday-p abs-day holiday-ranges))))

(defun course--generate-meeting-dates (start-abs end-abs weekdays holiday-ranges)
  "Return list of absolute days from START-ABS to END-ABS matching schedule.
Includes days whose weekday is in WEEKDAYS and that do not fall inside
HOLIDAY-RANGES."
  (when (> start-abs end-abs)
    (user-error "Term start date (%s) is after end date (%s)"
                (course--abs-to-iso start-abs)
                (course--abs-to-iso end-abs)))
  (let ((day start-abs)
        dates)
    (while (<= day end-abs)
      (when (course--meeting-day-p day weekdays holiday-ranges)
        (push day dates))
      (setq day (1+ day)))
    (nreverse dates)))

(defun course--step-meeting-day (abs-day delta weekdays holiday-ranges
                                         &optional blocked-abs)
  "Shift ABS-DAY by DELTA valid meeting days along WEEKDAYS and HOLIDAY-RANGES.
Skips any date present in BLOCKED-ABS (such as fixed-date exams).
Positive DELTA shifts forward; negative DELTA shifts backward."
  (if (zerop delta)
      abs-day
    (let ((step (if (> delta 0) 1 -1))
          (remaining (abs delta))
          (cur abs-day)
          (guard 0))
      (while (> remaining 0)
        (setq cur (+ cur step)
              guard (1+ guard))
        (when (> guard 10000)
          (user-error "Could not find a valid meeting day within 10,000 days"))
        (when (and (course--meeting-day-p cur weekdays holiday-ranges)
                   (not (member cur blocked-abs)))
          (setq remaining (1- remaining))))
      cur)))

(defun course--set-heading-scheduled-abs (pos new-abs)
  "Update the `SCHEDULED:' timestamp on the heading at POS to NEW-ABS.
Preserves any time-of-day or repeater suffix inside the timestamp."
  (save-excursion
    (goto-char pos)
    (org-back-to-heading t)
    (let ((end (save-excursion (outline-next-heading) (point))))
      (if (re-search-forward
           "SCHEDULED:[ \t]*<\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\)[ \t]+[A-Za-z]+\\([^>]*\\)>"
           end t)
          (let ((suffix (match-string-no-properties 2)))
            (replace-match
             (concat "SCHEDULED: "
                     (course--abs-to-org-timestamp new-abs suffix))
             t t))
        (user-error "Heading at position %d has no SCHEDULED timestamp" pos)))))

(defun course--next-lecture-number (lectures)
  "Return the next integer lecture number after existing LECTURES."
  (let ((max-num 0))
    (dolist (lec lectures)
      (let ((num-str (plist-get lec :num)))
        (when (and num-str (string-match "\\([0-9]+\\)" num-str))
          (setq max-num (max max-num (string-to-number (match-string 1 num-str)))))))
    (1+ max-num)))

(defun course--read-holidays-calendar (&optional existing anchor-iso)
  "Interactively select holiday dates and break ranges via `org-read-date'.
EXISTING is an optional comma-separated holiday string to pre-populate.
ANCHOR-ISO is an optional \"YYYY-MM-DD\" date used as the initial calendar
focus (which then advances as dates are selected).  Returns a
comma-separated holiday string (empty string if none)."
  (let* ((items (when (and (stringp existing)
                           (not (string-empty-p (string-trim existing))))
                  (split-string (string-trim existing) "[,;]+" t "[ \t\n]+")))
         (anchor-time (when (and (stringp anchor-iso)
                                 (not (string-empty-p (string-trim anchor-iso))))
                        (ignore-errors (course--iso-to-time anchor-iso))))
         (global-hint (if course-semester-holidays
                          (format " (+%d global)" (length course-semester-holidays))
                        ""))
         (done nil))
    (while (not done)
      (let* ((summary (if items (string-join items ", ") "none"))
             (actions (if items
                          "(d)ay, (r)ange, (u)ndo, (c)lear, (RET/q) done"
                        "(d)ay, (r)ange, (RET/q) done"))
             (choices (if items
                          '(?d ?r ?u ?c ?q ?\r ?\n)
                        '(?d ?r ?q ?\r ?\n)))
             (prompt (format "Extra holidays%s [%s] — %s: "
                             global-hint summary actions))
             (ch (read-char-choice prompt choices)))
        (pcase ch
          (?d
           (when-let* ((d (condition-case nil
                              (org-read-date nil nil nil "Holiday date: "
                                             anchor-time)
                            (quit nil))))
             (setq items (append items (list d))
                   anchor-time (course--iso-to-time d))))
          (?r
           (when-let* ((s (condition-case nil
                              (org-read-date nil nil nil "Break start date: "
                                             anchor-time)
                            (quit nil))))
             (setq anchor-time (course--iso-to-time s))
             (when-let* ((e (condition-case nil
                                (org-read-date nil nil nil
                                               (format "Break end date (from %s): " s)
                                               anchor-time)
                              (quit nil))))
               (if (> (course--iso-to-abs s) (course--iso-to-abs e))
                   (progn
                     (message "Ignored break range: end %s is before start %s" e s)
                     (unless noninteractive (sit-for 1.2)))
                 (let ((entry (if (string= s e) s (format "%s..%s" s e))))
                   (setq items (append items (list entry))
                         anchor-time (course--iso-to-time e)))))))
          (?u (setq items (butlast items)))
          (?c (setq items nil))
          ((or ?\r ?\n ?q) (setq done t)))))
    (string-join items ", ")))

(defun course-edit-holidays ()
  "Interactively edit the current course's `:HOLIDAYS:' via Org Calendar."
  (interactive)
  (unless (derived-mode-p 'org-mode)
    (user-error "Run `course-edit-holidays' inside an Org course buffer"))
  (let* ((existing (org-with-point-at 1 (org-entry-get nil "HOLIDAYS")))
         (anchor (org-with-point-at 1 (org-entry-get nil "TERM_START")))
         (result (course--read-holidays-calendar existing anchor)))
    (org-with-point-at 1
      (if (string-empty-p result)
          (org-entry-delete nil "HOLIDAYS")
        (org-entry-put nil "HOLIDAYS" result)))
    (message (if (string-empty-p result)
                 "Cleared course :HOLIDAYS:"
               "Updated course :HOLIDAYS: to %s")
             result)
    result))

(defun course-generate-schedule (start-date end-date meeting-days &optional holidays)
  "Generate numbered `* Lectures' entries for the current course buffer.
START-DATE and END-DATE are ISO strings \"YYYY-MM-DD\", MEETING-DAYS is a
weekday specification such as \"MWF\" or \"TR\", and optional HOLIDAYS is
a comma-separated string or list of extra holiday dates/ranges (merged
with `course-semester-holidays').  Interactively, holidays and multi-day
breaks are selected using Org's calendar interface (`org-read-date').
Stores `:MEETING_DAYS:', `:TERM_START:', and `:TERM_END:' in the file's
top property drawer.  Returns the list of generated ISO date strings."
  (interactive
   (progn
     (unless (derived-mode-p 'org-mode)
       (user-error "Run `course-generate-schedule' inside an Org course buffer"))
     (let* ((def-start (org-with-point-at 1 (org-entry-get nil "TERM_START")))
            (def-end (org-with-point-at 1 (org-entry-get nil "TERM_END")))
            (def-days (or (let ((d (org-with-point-at 1
                                     (org-entry-get nil "MEETING_DAYS"))))
                            (unless (or (null d) (string-empty-p (string-trim d)))
                              (string-trim d)))
                          "MWF"))
            (def-hols (org-with-point-at 1 (org-entry-get nil "HOLIDAYS")))
            (start-default (when (and def-start
                                      (not (string-empty-p (string-trim def-start))))
                             (ignore-errors (course--iso-to-time def-start))))
            (start (org-read-date nil nil nil
                                  (if start-default
                                      (format "Term start (current %s): " def-start)
                                    "Term start: ")
                                  start-default))
            (end-default (or (when (and def-end
                                        (not (string-empty-p (string-trim def-end))))
                               (ignore-errors (course--iso-to-time def-end)))
                             (ignore-errors (course--iso-to-time start))))
            (end (org-read-date nil nil nil
                                (if (and def-end (not (string-empty-p def-end)))
                                    (format "Term end (current %s): " def-end)
                                  "Term end: ")
                                end-default))
            (days (completing-read
                   (format-prompt "Meeting days" def-days)
                   '("MWF" "TR" "MW" "MTWR" "MTWRF")
                   nil nil nil nil def-days))
            (hols (course--read-holidays-calendar def-hols start)))
       (list start end days hols))))
  (unless (derived-mode-p 'org-mode)
    (user-error "Run `course-generate-schedule' inside an Org course buffer"))
  (let* ((weekdays (course--parse-meeting-days meeting-days))
         (canonical-days (course--format-meeting-days weekdays))
         (start-abs (course--iso-to-abs start-date))
         (end-abs (course--iso-to-abs end-date))
         (holiday-ranges
          (if (stringp holidays)
              (append (course--parse-holiday-spec course-semester-holidays)
                      (course--parse-holiday-spec holidays))
            (course--effective-holidays holidays)))
         (dates (course--generate-meeting-dates
                 start-abs end-abs weekdays holiday-ranges))
         (existing (course--collect-lectures)))
    (unless dates
      (user-error "No valid meeting dates between %s and %s for %s"
                  start-date end-date canonical-days))
    (when (and existing
               (called-interactively-p 'interactive)
               (not (y-or-n-p
                     (format "* Lectures already has %d entries.  Append %d new lectures? "
                             (length existing) (length dates)))))
      (user-error "Schedule generation cancelled"))
    (save-excursion
      (save-restriction
        (widen)
        (org-with-point-at 1
          (org-entry-put nil "MEETING_DAYS" canonical-days)
          (org-entry-put nil "TERM_START" start-date)
          (org-entry-put nil "TERM_END" end-date)
          (when (stringp holidays)
            (let ((trimmed (string-trim holidays)))
              (if (string-empty-p trimmed)
                  (org-entry-delete nil "HOLIDAYS")
                (org-entry-put nil "HOLIDAYS" trimmed)))))
        (course--goto-lectures)
        (let* ((sec-end (save-excursion
                          (org-end-of-subtree t t)
                          (point)))
               (next-num (course--next-lecture-number existing))
               (width (max 2 (length (number-to-string
                                      (+ next-num (length dates) -1))))))
          (goto-char sec-end)
          (unless (bolp) (insert "\n"))
          (dolist (abs-day dates)
            (let ((label (format (format "L%%0%dd" width) next-num)))
              (insert (course--format-lecture-entry label abs-day))
              (setq next-num (1+ next-num)))))))
    (message "Generated %d %s lecture(s) from %s to %s"
             (length dates) canonical-days start-date end-date)
    (mapcar #'course--abs-to-iso dates)))

(defun course--current-lecture-pos (lectures)
  "Return the start position of the level-2 lecture at or enclosing point.
LECTURES is the list returned by `course--collect-lectures'."
  (save-excursion
    (when (ignore-errors (org-back-to-heading t) t)
      (while (> (org-current-level) 2)
        (outline-up-heading 1 t))
      (when (= (org-current-level) 2)
        (let ((pos (point)))
          (when (cl-find pos lectures :key (lambda (l) (plist-get l :pos)))
            pos))))))

(defun course-shift-lectures (delta &optional meeting-days)
  "Shift the lecture at point and subsequent un-taught lectures by DELTA days.
DELTA is a signed count of class meeting days (positive shifts later,
negative shifts earlier) along the course's `:MEETING_DAYS:' and holiday
schedule (`course-semester-holidays' plus `:HOLIDAYS:').  Only lectures
whose TODO state is in `course-movable-states' (\"PLAN\"/\"READY\") are
shifted.  Fixed milestones (tagged via `course-fixed-tags' or with a
truthy `:FIXED:' property) keep their dates and are skipped over.
Optional MEETING-DAYS overrides `:MEETING_DAYS:' when provided.
Returns an alist of (TITLE . NEW-ISO-DATE) for shifted lectures."
  (interactive
   (list (read-number
          "Shift by N meeting days (positive=later, negative=earlier): " 1)))
  (unless (derived-mode-p 'org-mode)
    (user-error "Run `course-shift-lectures' inside an Org course buffer"))
  (unless (integerp delta)
    (user-error "Shift delta must be an integer, got: %S" delta))
  (let* ((lectures (course--collect-lectures))
         (start-pos (course--current-lecture-pos lectures)))
    (unless start-pos
      (user-error "Move point onto a lecture entry under `* Lectures' first"))
    (let* ((stored-days (org-with-point-at 1 (org-entry-get nil "MEETING_DAYS")))
           (raw-days
            (cond
             ((and meeting-days (not (string-empty-p (string-trim meeting-days))))
              meeting-days)
             ((and stored-days (not (string-empty-p (string-trim stored-days))))
              stored-days)
             ((called-interactively-p 'interactive)
              (let ((chosen (completing-read
                             "Meeting days (saved to :MEETING_DAYS:): "
                             '("MWF" "TR" "MW" "MTWR" "MTWRF")
                             nil nil nil nil "MWF")))
                (org-with-point-at 1
                  (org-entry-put nil "MEETING_DAYS"
                                 (course--format-meeting-days
                                  (course--parse-meeting-days chosen))))
                chosen))
             (t (user-error "Set `:MEETING_DAYS:' or pass MEETING-DAYS"))))
           (weekdays (course--parse-meeting-days raw-days))
           (holiday-ranges (course--effective-holidays))
           (term-end-str (org-with-point-at 1 (org-entry-get nil "TERM_END")))
           (term-end-abs (when (and term-end-str
                                    (not (string-empty-p
                                          (string-trim term-end-str))))
                           (course--iso-to-abs term-end-str)))
           (blocked-abs
            (delq nil
                  (mapcar (lambda (lec)
                            (when (plist-get lec :fixed)
                              (plist-get lec :abs)))
                          lectures)))
           (targets
            (cl-remove-if-not
             (lambda (lec)
               (and (>= (plist-get lec :pos) start-pos)
                    (not (plist-get lec :fixed))
                    (plist-get lec :abs)
                    (member (plist-get lec :todo) course-movable-states)))
             lectures))
           (overflow 0)
           results)
      (unless targets
        (user-error "No movable (%s) scheduled lectures found at or after point"
                    (string-join course-movable-states "/")))
      ;; Update from bottom to top so earlier edits never shift later positions.
      (dolist (lec (reverse targets))
        (let* ((new-abs (course--step-meeting-day
                         (plist-get lec :abs) delta
                         weekdays holiday-ranges blocked-abs))
               (new-iso (course--abs-to-iso new-abs)))
          (course--set-heading-scheduled-abs (plist-get lec :pos) new-abs)
          (when (and term-end-abs (> new-abs term-end-abs))
            (setq overflow (1+ overflow)))
          (push (cons (plist-get lec :title) new-iso) results)))
      (if (> overflow 0)
          (message "Shifted %d lecture(s) by %+d meeting day(s) (WARNING: %d now fall after :TERM_END: %s)"
                   (length targets) delta overflow term-end-str)
        (message "Shifted %d lecture(s) by %+d meeting day(s)"
                 (length targets) delta))
      results)))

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
    (insert (format ":PROPERTIES:\n:CODE: %s\n:SEMESTER: %s\n:STATUS: active\n:NOTES_DIR:\n:GRADEBOOK_DIR:\n:MEETING_DAYS:\n:TERM_START:\n:TERM_END:\n:END:\n#+title: %s: %s, %s\n#+category: %s\n#+filetags: :course:teaching:\n%s\n#+COLUMNS: %s\n\n* Learning Outcomes\n* Announcements\n* Deadlines\n* Lectures\n* Revisions\n"
                    code semester code title semester code
                    course-todo-keywords-header
                    course-columns-format))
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

(defun course--goto-announcements ()
  "Move point to the top-level Announcements heading in a course file."
  (course--goto-top-heading "Announcements"))

(defun course--goto-deadlines ()
  "Move point to the top-level Deadlines heading in a course file."
  (course--goto-top-heading "Deadlines"))

(defun course--goto-lectures ()
  "Move point to the top-level Lectures heading in a course file."
  (course--goto-top-heading "Lectures"))

(defun course--goto-revisions ()
  "Move point to the top-level Revisions heading in a course file."
  (course--goto-top-heading "Revisions"))

(defun course--heading-scheduled-iso ()
  "Return the `SCHEDULED:' ISO date string of the heading at point, or nil."
  (save-excursion
    (org-back-to-heading t)
    (let ((end (save-excursion (outline-next-heading) (point))))
      (when (re-search-forward
             "SCHEDULED:[ \t]*<\\([0-9]\\{4\\}-[0-9]\\{2\\}-[0-9]\\{2\\}\\)"
             end t)
        (match-string-no-properties 1)))))

(defun course--lecture-fixed-p (tags fixed-prop)
  "Return non-nil if a lecture with TAGS and FIXED-PROP is fixed-date."
  (or (cl-some (lambda (tag) (member tag course-fixed-tags)) tags)
      (and fixed-prop
           (not (member (downcase (string-trim fixed-prop))
                        '("" "nil" "no" "false"))))))

(defun course--collect-lectures ()
  "Collect level-2 lecture entries under `* Lectures' in the current buffer.
Returns a list of plists in buffer order with keys :pos, :num, :title,
:todo, :date, :abs, :tags, :fixed, and :label."
  (save-excursion
    (save-restriction
      (widen)
      (goto-char (point-min))
      (when (re-search-forward
             "^\\* Lectures\\(?:[ \t]+:[^ \t\n]+:\\)?[ \t]*$" nil t)
        (let ((sec-end (save-excursion
                         (if (re-search-forward "^\\* " nil t)
                             (match-beginning 0)
                           (point-max))))
              lectures)
          (while (re-search-forward "^\\*\\* " sec-end t)
            (let* ((pos (match-beginning 0))
                   (todo (org-get-todo-state))
                   (title (org-get-heading t t t t))
                   (tags (org-get-tags nil t))
                   (num (org-entry-get nil "LECTURE_NUM"))
                   (fixed-prop (org-entry-get nil "FIXED"))
                   (date (course--heading-scheduled-iso))
                   (abs-day (when date (course--iso-to-abs date)))
                   (fixed (course--lecture-fixed-p tags fixed-prop))
                   (label (concat
                           (or date "unscheduled")
                           " | "
                           title
                           (if todo (format " [%s]" todo) ""))))
              (push (list :pos pos
                          :num num
                          :title title
                          :todo todo
                          :date date
                          :abs abs-day
                          :tags tags
                          :fixed fixed
                          :label label)
                    lectures)))
          (nreverse lectures))))))

(defun course--default-lecture (lectures &optional today-abs)
  "Select the default lecture plist from LECTURES for TODAY-ABS.
Prefers today's lecture, then the most recent lecture on or before
TODAY-ABS, then the earliest upcoming lecture, and finally the last entry."
  (let* ((today (or today-abs (course--today-abs)))
         (dated (cl-remove-if-not (lambda (l) (plist-get l :abs)) lectures))
         (on-today (cl-find today dated :key (lambda (l) (plist-get l :abs))))
         (past (cl-remove-if-not (lambda (l) (<= (plist-get l :abs) today))
                                 dated))
         (future (cl-remove-if-not (lambda (l) (> (plist-get l :abs) today))
                                   dated)))
    (cond
     (on-today on-today)
     (past (car (sort (copy-sequence past)
                      (lambda (a b)
                        (> (plist-get a :abs) (plist-get b :abs))))))
     (future (car (sort (copy-sequence future)
                        (lambda (a b)
                          (< (plist-get a :abs) (plist-get b :abs))))))
     (t (car (last lectures))))))

(defun course--goto-lecture-subheading (lecture-pos heading &optional tags)
  "Move point to `*** HEADING' inside the lecture subtree at LECTURE-POS.
Creates `*** HEADING' (with optional TAGS string such as \":revise:\") at
the end of the lecture subtree if it does not exist yet."
  (goto-char lecture-pos)
  (let ((sub-end (save-excursion
                   (org-end-of-subtree t t)
                   (point))))
    (if (re-search-forward
         (format "^\\*\\*\\* %s\\(?:[ \t]+:[^ \t\n]+:\\)?[ \t]*$"
                 (regexp-quote heading))
         sub-end t)
        (goto-char (match-beginning 0))
      (goto-char sub-end)
      (unless (bolp) (insert "\n"))
      (let ((pos (point)))
        (insert "*** " heading (if tags (concat " " tags) "") "\n")
        (goto-char pos)))))

(defun course--create-fallback-lecture (&optional today-abs)
  "Create a lecture entry for TODAY-ABS under `* Lectures' and return its pos."
  (let ((abs-day (or today-abs (course--today-abs))))
    (course--goto-lectures)
    (let ((sec-end (save-excursion
                     (org-end-of-subtree t t)
                     (point))))
      (goto-char sec-end)
      (unless (bolp) (insert "\n"))
      (let ((pos (point)))
        (insert (course--format-lecture-entry "L01" abs-day
                                              (course--abs-to-iso abs-day)))
        pos))))

(defun course--prompt-lecture (lectures &optional prompt allow-course-level)
  "Prompt for a lecture from LECTURES using PROMPT.
Returns a lecture plist, or `:course-level' when ALLOW-COURSE-LEVEL is
non-nil and the user selects top-level `* Revisions'."
  (let* ((course-opt "[Course-level] * Revisions")
         (alist (mapcar (lambda (l) (cons (plist-get l :label) l)) lectures))
         (def-lec (course--default-lecture lectures))
         (default (cond
                   (def-lec (plist-get def-lec :label))
                   (allow-course-level course-opt)))
         (candidates (if allow-course-level
                         (cons course-opt (mapcar #'car alist))
                       (mapcar #'car alist)))
         (choice (completing-read
                  (format-prompt (or prompt "Lecture") default)
                  candidates nil t nil nil default)))
    (if (and allow-course-level (equal choice course-opt))
        :course-level
      (cdr (assoc choice alist)))))

(defun course--capture-target-lecture-note ()
  "Position point on a lecture's Covered or Questions subheading for capture.
Defaults to today's or the most recent scheduled lecture.  If `* Lectures'
has no entries yet, creates one for today."
  (let* ((lectures (course--collect-lectures))
         (lec-pos (if lectures
                      (plist-get (course--prompt-lecture lectures "Lecture") :pos)
                    (course--create-fallback-lecture)))
         (section (completing-read
                   (format-prompt "Section" "Covered")
                   '("Covered" "Questions & Misconceptions" "Plan")
                   nil t nil nil "Covered")))
    (course--goto-lecture-subheading lec-pos section)))

(defun course--capture-target-revision ()
  "Position point on a chosen lecture's `*** Revisions' or top `* Revisions'."
  (let ((lectures (course--collect-lectures)))
    (if (null lectures)
        (course--goto-revisions)
      (let ((choice (course--prompt-lecture lectures "Revision target" t)))
        (if (eq choice :course-level)
            (course--goto-revisions)
          (course--goto-lecture-subheading
           (plist-get choice :pos) "Revisions" ":revise:"))))))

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
     (file+function course-file course--goto-announcements)
     "* TODO %^{Announcement} :announce:\nSCHEDULED: %^{Date}t\n:PROPERTIES:\n:VIA: %^{Via|both|class|LMS|email}\n:END:\n- [ ] In class\n- [ ] Posted on LMS\n%?")
    ("ld" "Deadline" entry
     (file+function course-file course--goto-deadlines)
     "* TODO %^{Deadline} :deadline:\nDEADLINE: %^{Due}t\n%?")
    ("ll" "Lecture log / note" item
     (file+function course-file course--capture-target-lecture-note)
     "- %?")
    ("lr" "Revision" entry
     (file+function course-file course--capture-target-revision)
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
