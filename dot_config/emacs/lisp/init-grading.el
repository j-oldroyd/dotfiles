;;; init-grading.el --- Configuration for grading workflow -*- no-byte-compile: t; lexical-binding: t; -*-

;;; Commentary:

;; Customizations that support grading in Org mode.  This is mostly
;; Claude-produced code at this point.

;;; Code:
(require 'cl-lib)
(require 'subr-x)
(require 'transient)

;;; Rubrics
(defgroup grading nil
  "Grading and learning-outcome tracking in Org mode."
  :group 'org
  :prefix "grading-")

;; Layout assumed (see rubrics.org and gradebook-template.org):
;;
;;   rubrics.org         * Q1                       <- question
;;                       ** Criterion text :LO1:    <- criterion, with
;;                          :RUBRIC_ID: and :MAX:
;;
;;   gradebook           * Exam 1
;;                       ** Student name            <- `grading-student-level'
;;                       *** Q1                     <- same title as master
;;                       **** Criterion text :LO1:  <- :RUBRIC_ID:, :MAX:, :SCORE:
;;
;; `grading-sync-rubric' copies title, tags and :MAX: from the master to
;; every student's criteria, adds criteria that are new, and never touches
;; :SCORE: or the entry body (your feedback).

(defcustom grading-rubric-file "rubrics.org"
  "Master rubric file, relative to the gradebook's directory."
  :type 'file
  :group 'grading)

;; BEGIN_GEMINI
(defun grading--rubric-file ()
  "Return the expanded path to the active master rubric file.
Checks the inherited `:RUBRIC_FILE:' property at point before falling
back to `grading-rubric-file'."
  (expand-file-name
   (or (and (derived-mode-p 'org-mode)
            (org-entry-get nil "RUBRIC_FILE" t))
       grading-rubric-file)))
;; END_GEMINI

(defun grading--call-in-org-file (file fn)
  "Call FN with point in a buffer holding FILE's contents, in Org mode.
If FILE is already being visited, use that buffer so unsaved edits are
seen.  Otherwise read the file into a temporary buffer, which avoids the
hooks, prompts and leftover buffers of `find-file-noselect'."
  (let ((buf (find-buffer-visiting file)))
    (if buf
        (with-current-buffer buf
          (save-excursion
            (save-restriction
              (widen)
              (funcall fn))))
      (with-temp-buffer
        (insert-file-contents file)
        (delay-mode-hooks (org-mode))
        (funcall fn)))))

;; TODO: Look into making this select rubric interactively.  This would allow me
;; to keep a single `gradebook.org' file with assignments separated by headings
;; and student information filled in by selecting appropriate rubrics.
(defun grading--rubric ()
  "Return an alist (QUESTION . CRITERIA) read from `grading-rubric-file'.
Each criterion is a plist with keys :id, :title, :tags and :max."
  (let ((file (grading--rubric-file))
        result)
    (grading--call-in-org-file
     file
     (lambda ()
       (org-map-entries
        (lambda ()
          (cond
           ((= (org-current-level) 1)
            (push (list (org-get-heading t t t t)) result))
           ((and result (org-entry-get nil "RUBRIC_ID"))
            (push (list :id (org-entry-get nil "RUBRIC_ID")
                        :title (org-get-heading t t t t)
                        :tags (org-get-tags nil t)
                        :max (org-entry-get nil "MAX"))
                  (cdar result))))))))
    (mapcar (lambda (q) (cons (car q) (reverse (cdr q))))
            (nreverse result))))

(defun grading--criterion-string (crit level)
  "Return Org text for criterion CRIT as a heading at LEVEL, with an empty score."
  (let ((tags (plist-get crit :tags)))
    (format "%s %s%s\n:PROPERTIES:\n:RUBRIC_ID: %s\n:SCORE:\n:MAX: %s\n:END:\n"
            (make-string level ?*)
            (plist-get crit :title)
            (if tags (format " :%s:" (string-join tags ":")) "")
            (plist-get crit :id)
            (or (plist-get crit :max) 0))))

(defun grading--question-string (question crits level)
  "Return Org text for QUESTION at LEVEL with all of CRITS beneath it."
  (concat (format "%s %s\n" (make-string level ?*) question)
          (mapconcat (lambda (c) (grading--criterion-string c (1+ level)))
                     crits "")))

(defun grading--marker ()
  "Return a marker at point that advances when text is inserted there."
  (let ((m (point-marker)))
    (set-marker-insertion-type m t)
    m))

(defun grading--insert-at-subtree-end (string)
  "Insert STRING at the end of the current subtree, starting on a fresh line."
  (org-end-of-subtree t t)
  (unless (bolp) (insert "\n"))
  (insert string))

;; BEGIN_GEMINI
(defun grading-add-student (name)
  "Add a heading for NAME built from the master rubric.
Inserts the new student at `grading-student-level' at the end of the
enclosing assignment heading (level `1-' `grading-student-level'), so
this may be called from anywhere inside the assignment—including from
another student or criterion heading.  See also
`grading-add-student-from-template' for the simpler, template-based
version."
  (interactive "sStudent: ")
  (let* ((level grading-student-level)
         (parent-level (1- level))
         (rubric (grading--rubric))
         (entry (concat (format "%s %s\n" (make-string level ?*) name)
                        (mapconcat (lambda (q)
                                     (grading--question-string (car q) (cdr q) (1+ level)))
                                   rubric ""))))
    (if (<= parent-level 0)
        (progn
          (goto-char (point-max))
          (unless (bolp) (insert "\n"))
          (insert entry))
      (unless (and (org-current-level)
                   (>= (org-current-level) parent-level))
        (user-error "Point is not inside a level-%d assignment heading" parent-level))
      (while (and (> (org-current-level) parent-level)
                  (org-up-heading-safe)))
      (unless (= (org-current-level) parent-level)
        (user-error "No enclosing level-%d assignment heading found" parent-level))
      (grading--insert-at-subtree-end entry))
    (grading--maybe-refresh-overlays)))
;; END_GEMINI

(defun grading--update-criterion (crit)
  "Update the entry at point from CRIT, leaving :SCORE: and the body alone."
  (org-edit-headline (plist-get crit :title))
  (org-set-tags (plist-get crit :tags))
  (org-set-property "MAX" (format "%s" (or (plist-get crit :max) 0))))

;; BEGIN_GEMINI
(defun grading-sync-rubric ()
  "Propagate the master rubric to every student, preserving scores and feedback.
Criteria are matched by `:RUBRIC_ID:'.  New criteria are appended to the
end of the matching question, and newly added questions are appended to
the end of each student subtree.  Criteria that no longer exist in the
master are left alone and listed in the `*grading-sync*' buffer.

When the current heading inherits a `:RUBRIC_FILE:' property and
`grading-student-level' is greater than 1, syncing is scoped to the
enclosing assignment subtree."
  (interactive)
  (let ((rubric (grading--rubric))
        (qlevel (1+ grading-student-level))
        (scoped (and (> grading-student-level 1)
                     (org-entry-get nil "RUBRIC_FILE" t)))
        smarkers orphans (updated 0) (added 0) (added-questions 0))
    (save-excursion
      (save-restriction
        (if scoped
            (let ((parent-level (1- grading-student-level)))
              (while (and (org-current-level)
                          (> (org-current-level) parent-level)
                          (org-up-heading-safe)))
              (if (and (org-current-level) (= (org-current-level) parent-level))
                  (org-narrow-to-subtree)
                (widen)))
          (widen))
        ;; Collect student entries that hold rubric criteria or matching questions.
        (org-map-entries
         (lambda ()
           (when (= (org-current-level) grading-student-level)
             (let (is-student)
               (org-map-entries
                (lambda ()
                  (when (or (org-entry-get nil "RUBRIC_ID")
                            (and (= (org-current-level) qlevel)
                                 (assoc (org-get-heading t t t t) rubric)))
                    (setq is-student t)))
                nil 'tree)
               (when is-student
                 (push (grading--marker) smarkers))))))
        (dolist (sm (nreverse smarkers))
          (goto-char sm)
          (let ((student (org-get-heading t t t t))
                (qmap (make-hash-table :test #'equal)))
            (org-map-entries
             (lambda ()
               (when (= (org-current-level) qlevel)
                 (puthash (org-get-heading t t t t) (grading--marker) qmap)))
             nil 'tree)
            (dolist (q rubric)
              (let* ((qname (car q))
                     (crits (cdr q))
                     (qm (gethash qname qmap)))
                (if qm
                    (progn
                      (goto-char qm)
                      (let ((existing (make-hash-table :test #'equal))
                            (seen (make-hash-table :test #'equal)))
                        (org-map-entries
                         (lambda ()
                           (let ((id (org-entry-get nil "RUBRIC_ID")))
                             (when id (puthash id (grading--marker) existing))))
                         nil 'tree)
                        (dolist (c crits)
                          (let* ((id (plist-get c :id))
                                 (cm (gethash id existing)))
                            (puthash id t seen)
                            (if cm
                                (progn (goto-char cm)
                                       (grading--update-criterion c)
                                       (cl-incf updated))
                              (goto-char qm)
                              (grading--insert-at-subtree-end
                               (grading--criterion-string c (1+ qlevel)))
                              (cl-incf added))))
                        (maphash (lambda (id _cm)
                                   (unless (gethash id seen)
                                     (push (format "%s / %s / %s" student qname id) orphans)))
                                 existing)))
                  (goto-char sm)
                  (grading--insert-at-subtree-end
                   (grading--question-string qname crits qlevel))
                  (cl-incf added-questions)
                  (cl-incf added (length crits)))))))))
    (when orphans
      (with-current-buffer (get-buffer-create "*grading-sync*")
        (erase-buffer)
        (insert "Criteria no longer in the master rubric (left untouched):\n")
        (dolist (o (nreverse orphans)) (insert "  " o "\n"))
        (display-buffer (current-buffer))))
    (message "Rubric sync: %d criteria updated, %d added%s%s"
             updated added
             (if (> added-questions 0)
                 (format " (%d new questions)" added-questions)
               "")
             (if orphans (format ", %d orphaned" (length orphans)) ""))
    (grading--maybe-refresh-overlays)))

(defun grading-add-rubric-item (qname title tags max-val)
  "Add a new criterion to QNAME in the master rubric and sync all students.
TITLE is the criterion headline text, TAGS is a list of tag strings, and
MAX-VAL is the maximum points (number or numeric string).  After syncing,
move point onto the newly inserted criterion for the current student."
  (interactive
   (let* ((q (or (grading--question-at-point)
                 (completing-read "Question: " (mapcar #'car (grading--rubric)) nil nil)))
          (t-str (string-trim (read-string (format "Criterion (%s): " q))))
          (tags-raw (read-string "Tags (e.g., LO1 LO2): "))
          (max-raw (string-trim (read-string "Max points (default 0): "))))
     (when (string-empty-p t-str)
       (user-error "Criterion title cannot be empty"))
     (when (and (not (string-empty-p max-raw))
                (not (string-match-p "\\`[+-]?\\(?:[0-9]+\\(?:\\.[0-9]*\\)?\\|\\.[0-9]+\\)\\'" max-raw)))
       (user-error "Invalid max points: %S" max-raw))
     (list q
           t-str
           (cl-remove-if #'string-empty-p (split-string tags-raw "[:[:space:]]+" t))
           (if (string-empty-p max-raw) "0" max-raw))))
  (let* ((rubric-file (grading--rubric-file))
         (student (grading--student-at-point))
         (gradebook-buf (current-buffer))
         (max-str (if (numberp max-val) (grading--num max-val) (string-trim (format "%s" max-val))))
         (clean-tags (cl-remove-if #'string-empty-p (or tags nil)))
         (tag-str (if clean-tags (format " :%s:" (string-join clean-tags ":")) ""))
         (visited (find-buffer-visiting rubric-file))
         (rbuf (or visited (find-file-noselect rubric-file)))
         new-id)
    (unwind-protect
        (with-current-buffer rbuf
          (save-excursion
            (save-restriction
              (widen)
              (goto-char (point-min))
              (let (qpos)
                (org-map-entries
                 (lambda ()
                   (when (and (not qpos)
                              (= (org-current-level) 1)
                              (equal (org-get-heading t t t t) qname))
                     (setq qpos (point)))))
                (if qpos
                    (goto-char qpos)
                  (goto-char (point-max))
                  (unless (bolp) (insert "\n"))
                  (setq qpos (point))
                  (insert (format "* %s\n" qname))
                  (goto-char qpos)))
              (setq new-id (grading-next-rubric-id))
              (grading--insert-at-subtree-end
               (format "** %s%s\n:PROPERTIES:\n:RUBRIC_ID: %s\n:MAX: %s\n:END:\n"
                       title tag-str new-id max-str))
              (save-buffer))))
      (unless visited
        (kill-buffer rbuf)))
    (with-current-buffer gradebook-buf
      (grading-sync-rubric)
      (when student
        (let (target)
          (save-excursion
            (save-restriction
              (widen)
              (org-map-entries
               (lambda ()
                 (when (and (not target)
                            (equal (grading--student-at-point) student)
                            (equal (org-entry-get nil "RUBRIC_ID") new-id))
                   (setq target (point)))))))
          (when target
            (goto-char target)
            (grading--reveal-and-report))))
      new-id)))

(defun grading--csv-first-field (line)
  "Extract the first field from CSV LINE, supporting double quotes."
  (let ((s (string-trim-left line)))
    (if (string-prefix-p "\"" s)
        (let ((i 1) (len (length s)) (chars nil) done)
          (while (and (< i len) (not done))
            (let ((ch (aref s i)))
              (cond
               ((and (= ch ?\") (< (1+ i) len) (= (aref s (1+ i)) ?\"))
                (push ?\" chars)
                (setq i (+ i 2)))
               ((= ch ?\")
                (setq done t))
               (t
                (push ch chars)
                (setq i (1+ i))))))
          (string-trim (concat (nreverse chars))))
      (string-trim (car (split-string s ","))))))

(defun grading--read-roster-names (file)
  "Read student names from plain-text or CSV roster FILE.
Blank lines and lines starting with `#' are ignored.  For `.csv' files,
the first column is extracted and a common header row is skipped."
  (let ((is-csv (string-suffix-p ".csv" (downcase file)))
        (first-row t)
        names)
    (with-temp-buffer
      (insert-file-contents file)
      (dolist (line (split-string (buffer-string) "\r?\n"))
        (let ((trimmed (string-trim line)))
          (unless (or (string-empty-p trimmed)
                      (string-prefix-p "#" trimmed))
            (let ((name (if is-csv (grading--csv-first-field trimmed) trimmed)))
              (cond
               ((and is-csv first-row
                     (member (downcase name) '("student" "name" "student name" "full name")))
                nil)
               ((not (string-empty-p name))
                (push name names)))
              (setq first-row nil))))))
    (nreverse names)))

(defun grading-add-roster (file)
  "Import student names from FILE into the current assignment, skipping duplicates.
FILE may be a plain-text list (one name per line) or a `.csv' file whose
first column holds student names."
  (interactive "fRoster file: ")
  (let* ((names (grading--read-roster-names file))
         (rubric (grading--rubric))
         (level grading-student-level)
         (parent-level (1- level))
         (seen (make-hash-table :test #'equal))
         (added 0)
         (skipped 0)
         parent-pos)
    (when (<= parent-level 0)
      (save-excursion
        (save-restriction
          (widen)
          (org-map-entries
           (lambda ()
             (when (= (org-current-level) level)
               (puthash (org-get-heading t t t t) t seen)))))))
    (when (> parent-level 0)
      (save-excursion
        (unless (and (org-current-level)
                     (>= (org-current-level) parent-level))
          (user-error "Point is not inside a level-%d assignment heading" parent-level))
        (while (and (> (org-current-level) parent-level)
                    (org-up-heading-safe)))
        (unless (= (org-current-level) parent-level)
          (user-error "No enclosing level-%d assignment heading found" parent-level))
        (setq parent-pos (point))
        (org-map-entries
         (lambda ()
           (when (= (org-current-level) level)
             (puthash (org-get-heading t t t t) t seen)))
         nil 'tree)))
    (dolist (name names)
      (if (gethash name seen)
          (cl-incf skipped)
        (let ((entry (concat (format "%s %s\n" (make-string level ?*) name)
                             (mapconcat (lambda (q)
                                          (grading--question-string (car q) (cdr q) (1+ level)))
                                        rubric ""))))
          (if (<= parent-level 0)
              (progn
                (goto-char (point-max))
                (unless (bolp) (insert "\n"))
                (insert entry))
            (goto-char parent-pos)
            (grading--insert-at-subtree-end entry))
          (puthash name t seen)
          (cl-incf added))))
    (grading--maybe-refresh-overlays)
    (message "Roster import: %d added, %d skipped" added skipped)))
;; END_GEMINI

;; BEGIN_GEMINI
(defun grading--slugify (text)
  "Convert TEXT into a lowercase hyphen-separated identifier."
  (string-trim
   (replace-regexp-in-string "[^[:alnum:]]+" "-" (downcase text))
   "-+" "-+"))

(defun grading-next-rubric-id ()
  "Return the next unique `:RUBRIC_ID:' for the current question subtree.
Uses the enclosing level-1 heading as a slugified prefix (for example,
\"Q1\" yields \"q1-1\", \"q1-2\", ...) and increments past the highest
existing numeric suffix for that prefix in the question subtree so
deleted IDs are never reused.  Falls back to \"item-N\" if point is
not under a level-1 heading."
  (save-excursion
    (save-restriction
      (widen)
      (let ((in-question nil)
            (prefix "item")
            (max-n 0))
        (when (ignore-errors (org-back-to-heading t))
          (while (and (> (org-current-level) 1)
                      (org-up-heading-safe)))
          (when (= (org-current-level) 1)
            (setq in-question t)
            (let ((slug (grading--slugify (org-get-heading t t t t))))
              (unless (string-empty-p slug)
                (setq prefix slug)))))
        (let ((rx (format "\\`%s-\\([0-9]+\\)\\'" (regexp-quote prefix))))
          (org-map-entries
           (lambda ()
             (when-let* ((id (org-entry-get nil "RUBRIC_ID"))
                         ((string-match rx id)))
               (setq max-n (max max-n (string-to-number (match-string 1 id))))))
           nil (when in-question 'tree)))
        (format "%s-%d" prefix (1+ max-n))))))
;; END_GEMINI

;;; Outcomes
;; Convention: each question is a heading with a :SCORE: and :MAX:
;; property and outcome tags such as :LO1:LO3:.  Its parent heading is
;; the student.  Questions with an empty :SCORE: are treated as ungraded.

(defcustom grading-outcome-regexp "^LO[0-9]+$"
  "Tags matching this regexp are treated as learning outcomes."
  :type 'regexp
  :group 'grading)

(defcustom grading-questions
  '(("Q1" ("LO1") 10)
    ("Q2" ("LO1" "LO2") 10)
    ("Q3" ("LO3") 15))
  "Question template used by `grading-add-student-from-template'.
Each entry is (TITLE (OUTCOME-TAGS...) MAX-POINTS)."
  :type '(repeat (list string (repeat string) integer))
  :group 'grading)

(defcustom grading-student-level 2
  "Outline level of the headings that name students."
  :type 'integer
  :group 'grading)

(defun grading--student-at-point ()
  "Return the title of the ancestor heading at `grading-student-level'."
  (save-excursion
    (when (and (org-current-level)
               (>= (org-current-level) grading-student-level))
      (while (and (> (org-current-level) grading-student-level)
                  (org-up-heading-safe)))
      (org-get-heading t t t t))))

(defun grading--pct (score max)
  "Return SCORE/MAX as a percentage string, or \"\" if MAX is not positive."
  (if (> max 0) (format "%.1f" (* 100.0 (/ (float score) max))) ""))

;; BEGIN_GEMINI
(defun grading--question-graded-p (crits)
  "Return non-nil if at least one criterion in CRITS has a `:score'."
  (cl-some (lambda (c) (plist-get c :score)) crits))

(defun grading--records ()
  "Return a list of (STUDENT OUTCOME SCORE MAX) for graded entries.
For rubric-based questions (subtrees containing `:RUBRIC_ID:' criteria),
a question is treated as graded once any criterion in it has a non-blank
`:SCORE:'; unscored criteria in that question contribute 0 to SCORE and
still contribute their `:MAX:' to MAX.  Completely ungraded questions
are excluded.  Template-based entries without `:RUBRIC_ID:' children
continue to require a non-blank `:SCORE:'."
  (let ((qlevel (1+ grading-student-level))
        qmarkers records)
    (save-excursion
      (save-restriction
        (widen)
        (org-map-entries
         (lambda ()
           (when (= (org-current-level) qlevel)
             (push (point-marker) qmarkers))))
        (dolist (m (nreverse qmarkers))
          (goto-char m)
          (let ((student (grading--student-at-point))
                crits)
            (org-map-entries
             (lambda ()
               (when (org-entry-get nil "RUBRIC_ID")
                 (let ((score (org-entry-get nil "SCORE"))
                       (mx (org-entry-get nil "MAX")))
                   (push (list :score (and score (not (string-blank-p score))
                                           (string-to-number score))
                               :max (string-to-number (or mx "0"))
                               :tags (org-get-tags nil t))
                         crits))))
             nil 'tree)
            (if crits
                (when (grading--question-graded-p crits)
                  (dolist (c (nreverse crits))
                    (let ((sc (or (plist-get c :score) 0))
                          (mx (plist-get c :max)))
                      (dolist (lo (cl-remove-if-not
                                   (lambda (tag) (string-match-p grading-outcome-regexp tag))
                                   (plist-get c :tags)))
                        (push (list student lo sc mx) records)))))
              ;; Fallback for template-based questions without :RUBRIC_ID: criteria.
              (let ((score (org-entry-get nil "SCORE")))
                (when (and score (not (string-blank-p score)))
                  (let ((sc (string-to-number score))
                        (mx (string-to-number (or (org-entry-get nil "MAX") "0"))))
                    (dolist (lo (cl-remove-if-not
                                 (lambda (tag) (string-match-p grading-outcome-regexp tag))
                                 (org-get-tags nil t)))
                      (push (list student lo sc mx) records))))))))))
    (nreverse records)))
;; END_GEMINI

;; BEGIN_GEMINI
(defcustom grading-proficiency-threshold 75
  "Percentage threshold for counting a student as proficient on an outcome."
  :type 'number
  :group 'grading)

(defun grading--mean (nums)
  "Return the arithmetic mean of NUMS as a float, or nil if NUMS is empty."
  (when nums
    (/ (float (apply #'+ nums)) (length nums))))

(defun grading--quantile (sorted-nums p)
  "Return quantile P (in [0, 1]) of SORTED-NUMS using linear interpolation."
  (let ((n (length sorted-nums)))
    (cond
     ((= n 0) nil)
     ((= n 1) (float (car sorted-nums)))
     (t
      (let* ((idx (* (float p) (1- n)))
             (lo (floor idx))
             (hi (ceiling idx))
             (frac (- idx lo)))
        (+ (* (- 1.0 frac) (nth lo sorted-nums))
           (* frac (nth hi sorted-nums))))))))

(defun grading--median (nums)
  "Return the median of NUMS as a float, or nil if NUMS is empty."
  (when nums
    (grading--quantile (sort (copy-sequence nums) #'<) 0.5)))

(defun grading--sd (nums)
  "Return the sample standard deviation of NUMS, or nil if fewer than 2 items."
  (let ((n (length nums)))
    (when (>= n 2)
      (let* ((m (grading--mean nums))
             (ss (cl-loop for x in nums sum (expt (- (float x) m) 2))))
        (sqrt (/ ss (1- n)))))))

(defun grading--fmt1 (x)
  "Format number X to one decimal place, or \"\" when X is nil."
  (if x (format "%.1f" x) ""))

(defun grading--all-student-data ()
  "Return a list of student data plists for every student in the buffer.
Headings at `grading-student-level' without any rubric criteria are skipped."
  (let (markers students)
    (save-excursion
      (save-restriction
        (widen)
        (org-map-entries
         (lambda ()
           (when (= (org-current-level) grading-student-level)
             (push (point-marker) markers))))
        (dolist (m (nreverse markers))
          (goto-char m)
          (let ((data (grading--student-data)))
            (when (cl-some #'cdr (plist-get data :questions))
              (push data students))))))
    (nreverse students)))

(defun grading-outcome-summary ()
  "Class-wide student-level proficiency summary per outcome as Org table rows.
Computes each student's percentage on each outcome first, then reports
N, Mean %, Median %, and the percentage (and count) of students meeting
`grading-proficiency-threshold'.  Includes a Description column when
`grading-outcome-descriptions' is non-nil."
  (let ((by-student (make-hash-table :test #'equal))
        (los-set (make-hash-table :test #'equal))
        rows)
    (dolist (r (grading--records))
      (pcase-let ((`(,student ,lo ,score ,mx) r))
        (when student
          (puthash lo t los-set)
          (let* ((key (cons student lo))
                 (cell (gethash key by-student (list 0 0))))
            (puthash key (list (+ (car cell) score) (+ (cadr cell) mx)) by-student)))))
    (let (los)
      (maphash (lambda (lo _v) (push lo los)) los-set)
      (setq los (sort los #'string-version-lessp))
      (dolist (lo los)
        (let (pcts)
          (maphash (lambda (key cell)
                     (when (and (equal (cdr key) lo) (> (cadr cell) 0))
                       (push (* 100.0 (/ (float (car cell)) (cadr cell))) pcts)))
                   by-student)
          (let* ((n (length pcts))
                 (prof (cl-count-if (lambda (p) (>= p grading-proficiency-threshold)) pcts))
                 (prof-str (if (> n 0)
                               (format "%s%% (%d/%d)"
                                       (grading--fmt1 (* 100.0 (/ (float prof) n)))
                                       prof n)
                             ""))
                 (base (list lo n
                             (grading--fmt1 (grading--mean pcts))
                             (grading--fmt1 (grading--median pcts))
                             prof-str)))
            (push (if grading-outcome-descriptions
                      (cons lo (cons (or (cdr (assoc lo grading-outcome-descriptions)) "")
                                     (cdr base)))
                    base)
                  rows)))))
    (let ((prof-hdr (format "Proficient (>=%s%%)" (grading--num grading-proficiency-threshold))))
      (append (list (if grading-outcome-descriptions
                        (list "Outcome" "Description" "N" "Mean %" "Median %" prof-hdr)
                      (list "Outcome" "N" "Mean %" "Median %" prof-hdr))
                    'hline)
              (nreverse rows)))))

(defun grading-outcome-by-student ()
  "Percentage per student (rows) per outcome (columns)."
  (let* ((records (grading--records))
         (los (sort (delete-dups (mapcar #'cadr records)) #'string-version-lessp))
         (students (delete-dups (delq nil (mapcar #'car records)))))
    (append
     (list (cons "Student" los) 'hline)
     (mapcar
      (lambda (s)
        (cons s
              (mapcar
               (lambda (lo)
                 (let ((sc 0) (mx 0))
                   (dolist (r records)
                     (when (and (equal (car r) s) (equal (cadr r) lo))
                       (cl-incf sc (nth 2 r))
                       (cl-incf mx (nth 3 r))))
                   (grading--pct sc mx)))
               los)))
      students))))

(defun grading-item-analysis ()
  "Return per-criterion item analysis as rows suitable for an Org table.
For each criterion across all graded instances of its question, reports
Question, Criterion, LO, Max, N, Mean, Median, % Full, and % Zero.
Zero-max criteria leave % Full and % Zero blank."
  (let ((students (grading--all-student-data))
        (meta (make-hash-table :test #'equal))
        (scores-map (make-hash-table :test #'equal))
        order)
    (dolist (data students)
      (dolist (q (plist-get data :questions))
        (let* ((qname (car q))
               (crits (cdr q))
               (q-graded (grading--question-graded-p crits)))
          (dolist (c crits)
            (let ((key (cons qname (or (plist-get c :id) (plist-get c :title)))))
              (unless (gethash key meta)
                (push key order)
                (puthash key
                         (list :qname qname
                               :title (plist-get c :title)
                               :los (cl-remove-if-not
                                     (lambda (tag) (string-match-p grading-outcome-regexp tag))
                                     (plist-get c :tags))
                               :max (or (plist-get c :max) 0))
                         meta))
              (when q-graded
                (push (or (plist-get c :score) 0) (gethash key scores-map))))))))
    (append
     '(("Question" "Criterion" "LO" "Max" "N" "Mean" "Median" "% Full" "% Zero") hline)
     (mapcar
      (lambda (key)
        (let* ((m (gethash key meta))
               (mx (plist-get m :max))
               (sc (gethash key scores-map))
               (n (length sc))
               (full (when (and (> n 0) (> mx 0))
                       (grading--pct (cl-count-if (lambda (x) (>= x mx)) sc) n)))
               (zero (when (and (> n 0) (> mx 0))
                       (grading--pct (cl-count-if (lambda (x) (<= x 0)) sc) n))))
          (list (plist-get m :qname)
                (plist-get m :title)
                (string-join (sort (copy-sequence (plist-get m :los)) #'string-version-lessp) ",")
                (grading--num mx)
                n
                (grading--fmt1 (grading--mean sc))
                (grading--fmt1 (grading--median sc))
                (or full "")
                (or zero ""))))
      (nreverse order)))))

(defun grading--column-stat-row (label cols fn)
  "Build a summary table row starting with LABEL by applying FN to each list in COLS."
  (cons label (mapcar (lambda (vals) (grading--fmt1 (funcall fn vals))) cols)))

(defun grading-student-summary ()
  "Return per-student scores by question, totals, and class statistics."
  (let* ((students (grading--all-student-data))
         (q-set (make-hash-table :test #'equal))
         qnames)
    (dolist (data students)
      (dolist (q (plist-get data :questions))
        (unless (gethash (car q) q-set)
          (puthash (car q) t q-set)
          (push (car q) qnames))))
    (setq qnames (nreverse qnames))
    (let* ((q-cols (make-list (length qnames) nil))
           totals pcts student-rows)
      (dolist (data students)
        (let* ((all (grading--criteria-of data))
               (any-graded (grading--question-graded-p all))
               (exam-max (grading--sum all :max))
               (exam-tot (grading--sum all :score))
               (q-cells
                (cl-loop for qname in qnames
                         for i from 0
                         for q = (assoc qname (plist-get data :questions))
                         for crits = (cdr q)
                         collect (if (and crits (grading--question-graded-p crits))
                                     (let ((qt (grading--sum crits :score)))
                                       (push qt (nth i q-cols))
                                       (grading--num qt))
                                   ""))))
          (when any-graded
            (push exam-tot totals)
            (when (> exam-max 0)
              (push (* 100.0 (/ (float exam-tot) exam-max)) pcts)))
          (push (append (list (plist-get data :name))
                        q-cells
                        (list (if any-graded (grading--num exam-tot) "")
                              (grading--num exam-max)
                              (if (and any-graded (> exam-max 0))
                                  (grading--pct exam-tot exam-max)
                                "")))
                student-rows)))
      (let* ((stat-cols (append (mapcar #'nreverse q-cols)
                                (list (nreverse totals) nil (nreverse pcts))))
             (stat-rows
              (list
               (grading--column-stat-row "Mean" stat-cols #'grading--mean)
               (grading--column-stat-row "Median" stat-cols #'grading--median)
               (grading--column-stat-row "SD" stat-cols #'grading--sd)
               (grading--column-stat-row "Min" stat-cols (lambda (xs) (when xs (apply #'min xs))))
               (grading--column-stat-row "Q1" stat-cols (lambda (xs) (when xs (grading--quantile (sort (copy-sequence xs) #'<) 0.25))))
               (grading--column-stat-row "Q3" stat-cols (lambda (xs) (when xs (grading--quantile (sort (copy-sequence xs) #'<) 0.75))))
               (grading--column-stat-row "Max" stat-cols (lambda (xs) (when xs (apply #'max xs)))))))
        (append
         (list (append '("Student") qnames '("Total" "Max" "%")) 'hline)
         (nreverse student-rows)
         (cons 'hline stat-rows))))))

(defun grading--insert-table (rows)
  "Insert ROWS as an aligned Org table at point."
  (insert (orgtbl-to-orgtbl rows nil) "\n")
  (forward-line -1)
  (org-table-align))

(defun grading-insert-outcome-summary ()
  "Insert the class-wide outcome summary as an Org table at point."
  (interactive)
  (grading--insert-table (grading-outcome-summary)))

(defun org-dblock-write:grading-outcomes (_params)
  "Dynamic block writer for `grading-outcome-summary'."
  (grading--insert-table (grading-outcome-summary)))

(defun org-dblock-write:grading-outcomes-by-student (_params)
  "Dynamic block writer for `grading-outcome-by-student'."
  (grading--insert-table (grading-outcome-by-student)))

(defun org-dblock-write:grading-summary (_params)
  "Dynamic block writer for `grading-student-summary'."
  (grading--insert-table (grading-student-summary)))

(defcustom grading-histogram-bin-size 5
  "Default bin width in points for `grading-distribution-histogram'."
  :type 'number
  :group 'grading)

(defun grading--normalize-bin-size (bin-size)
  "Return a positive numeric bin size derived from BIN-SIZE.
Falls back to `grading-histogram-bin-size' when BIN-SIZE is nil or zero."
  (let ((size (if (or (null bin-size) (and (numberp bin-size) (zerop bin-size)))
                  grading-histogram-bin-size
                bin-size)))
    (unless (and (numberp size) (> size 0))
      (user-error "Histogram bin size must be a positive number: %S" size))
    size))

(defun grading-distribution-histogram-rows (&optional bin-size)
  "Return binned score-distribution rows suitable for an Org table.
Uses graded student totals from `grading--all-student-data' (no student
names are included) and groups them into bins of width BIN-SIZE
\(defaulting to `grading-histogram-bin-size')."
  (let* ((size (grading--normalize-bin-size bin-size))
         (students (grading--all-student-data))
         (scores '())
         (frequencies (make-hash-table :test #'eql)))
    (dolist (data students)
      (let ((all (grading--criteria-of data)))
        (when (grading--question-graded-p all)
          (push (grading--sum all :score) scores))))
    (if (null scores)
        '(("Range" "Frequency") hline)
      (let* ((min-idx (min 0 (floor (apply #'min scores) size)))
             (max-idx (floor (apply #'max scores) size))
             rows)
        (dolist (score scores)
          (let ((idx (floor score size)))
            (puthash idx (1+ (gethash idx frequencies 0)) frequencies)))
        (let ((idx min-idx))
          (while (<= idx max-idx)
            (let* ((lo (* idx size))
                   (hi (if (integerp size)
                           (+ lo (1- size))
                         (+ lo size)))
                   (label (format "%s-%s" (grading--num lo) (grading--num hi))))
              (push (list label (gethash idx frequencies 0)) rows))
            (cl-incf idx)))
        (append '(("Range" "Frequency") hline) (nreverse rows))))))

(defun org-dblock-write:grading-histogram (params)
  "Dynamic block writer for `grading-distribution-histogram-rows'.
Accepts an optional `:bin-size' parameter."
  (grading--insert-table
   (grading-distribution-histogram-rows (plist-get params :bin-size))))

(defun grading-distribution-histogram (&optional bin-size)
  "Generate a grade distribution table and Gnuplot histogram buffer.
Uses graded student totals from the current gradebook buffer and groups
them into bins of width BIN-SIZE (defaulting to
`grading-histogram-bin-size').  The output buffer contains both an
Org `#+PLOT:' header (`C-c \" g') and a runnable Gnuplot Babel block
\(`C-c C-c')."
  (interactive
   (list (let ((raw (read-string
                     (format "Bin size (default %s): "
                             (grading--num grading-histogram-bin-size)))))
           (if (string-blank-p raw)
               grading-histogram-bin-size
             (string-to-number raw)))))
  (let* ((size (grading--normalize-bin-size bin-size))
         (rows (grading-distribution-histogram-rows size))
         (data-rows (cddr rows))
         (source-dir default-directory)
         (base (if (buffer-file-name)
                   (file-name-sans-extension (file-name-nondirectory (buffer-file-name)))
                 "gradebook"))
         (plot-file (concat base "-dist.png"))
         (title (grading--gradebook-title)))
    (if (null data-rows)
        (message "No graded students found in current gradebook")
      (with-current-buffer (get-buffer-create "*Grade Distribution*")
        (erase-buffer)
        (setq default-directory source-dir)
        (insert (format "#+TITLE: %s — Grade Distribution\n" title)
                (format "#+DATE: %s\n" (format-time-string "%Y-%m-%d"))
                "#+OPTIONS: toc:nil\n\n"
                (format "Bin size: %s points\n\n" (grading--num size))
                "#+ATTR_LATEX: :width 10cm\n"
                (format "#+PLOT: title:\"Grade Distribution (Bin Size: %s)\" ind:1 type:2d with:boxes set:\"style fill solid\" set:\"yrange [0:]\"\n"
                        (grading--num size))
                "#+NAME: distribution-table\n")
        (grading--insert-table rows)
        (goto-char (point-max))
        (insert (format "\n#+BEGIN_SRC gnuplot :var data=distribution-table :file %s :results graphics file :exports results\n"
                        plot-file)
                (format "set title '%s — Grade Distribution'\n"
                        (replace-regexp-in-string "'" "''" title))
                "set style data histograms\n"
                "set style fill solid\n"
                "set yrange [0:*]\n"
                "set boxwidth 0.75\n"
                "set xlabel 'Score Range'\n"
                "set ylabel 'Frequency'\n"
                "plot data using 2:xtic(1) notitle\n"
                "#+END_SRC\n")
        (org-mode)
        (goto-char (point-min))
        (display-buffer (current-buffer))
        (message "Press 'C-c C-c' in the gnuplot block or 'C-c \" g' in the table to generate the graph.")))))

(defun org-dblock-write:grading-items (_params)
  "Dynamic block writer for `grading-item-analysis'."
  (grading--insert-table (grading-item-analysis)))

(defun grading-insert-report-blocks ()
  "Insert refreshable Org dynamic blocks for all grading assessment tables."
  (interactive)
  (let ((lvl (make-string grading-student-level ?*)))
    (insert (format "%s Assessment Summary\n\n" lvl)
            "#+BEGIN: grading-outcomes\n#+END:\n\n"
            "#+BEGIN: grading-summary\n#+END:\n\n"
            ;; FIXME: `grading-items' produces a hard-to-read table that is too big.
            ;; "#+BEGIN: grading-items\n#+END:\n\n"
            "#+BEGIN: grading-outcomes-by-student\n#+END:\n"))
  (org-update-all-dblocks))

(defun grading--csv-escape (val)
  "Format VAL as a properly escaped CSV field."
  (let ((s (format "%s" (or val ""))))
    (if (string-match-p "[,\"\r\n]" s)
        (concat "\"" (replace-regexp-in-string "\"" "\"\"" s) "\"")
      s)))

(defun grading-export-csv (file)
  "Export student totals, per-question scores, and LO percentages to CSV FILE."
  (interactive
   (let* ((base (if (buffer-file-name)
                    (file-name-sans-extension (file-name-nondirectory (buffer-file-name)))
                  "gradebook"))
          (default (concat base "-scores.csv")))
     (list (read-file-name "Export CSV to: " nil nil nil default))))
  (let* ((students (grading--all-student-data))
         (q-set (make-hash-table :test #'equal))
         (lo-set (make-hash-table :test #'equal))
         qnames los)
    (dolist (data students)
      (dolist (q (plist-get data :questions))
        (unless (gethash (car q) q-set)
          (puthash (car q) t q-set)
          (push (car q) qnames))
        (dolist (c (cdr q))
          (dolist (tag (plist-get c :tags))
            (when (and (string-match-p grading-outcome-regexp tag)
                       (not (gethash tag lo-set)))
              (puthash tag t lo-set)
              (push tag los))))))
    (setq qnames (nreverse qnames))
    (setq los (sort los #'string-version-lessp))
    (with-temp-file file
      (insert (mapconcat #'grading--csv-escape
                         (append '("Student" "Total" "Max" "%")
                                 qnames
                                 (mapcar (lambda (lo) (concat lo " %")) los))
                         ",")
              "\n")
      (dolist (data students)
        (let* ((all (grading--criteria-of data))
               (any-graded (grading--question-graded-p all))
               (exam-tot (grading--sum all :score))
               (exam-max (grading--sum all :max))
               (lo-totals (make-hash-table :test #'equal)))
          (dolist (q (plist-get data :questions))
            (let ((crits (cdr q)))
              (when (grading--question-graded-p crits)
                (dolist (c crits)
                  (let ((sc (or (plist-get c :score) 0))
                        (mx (or (plist-get c :max) 0)))
                    (dolist (tag (plist-get c :tags))
                      (when (string-match-p grading-outcome-regexp tag)
                        (let ((cell (gethash tag lo-totals (list 0 0))))
                          (puthash tag (list (+ (car cell) sc) (+ (cadr cell) mx)) lo-totals)))))))))
          (insert (mapconcat
                   #'grading--csv-escape
                   (append
                    (list (plist-get data :name)
                          (if any-graded (grading--num exam-tot) "")
                          (grading--num exam-max)
                          (if (and any-graded (> exam-max 0))
                              (grading--pct exam-tot exam-max)
                            ""))
                    (mapcar (lambda (qname)
                              (let ((crits (cdr (assoc qname (plist-get data :questions)))))
                                (if (and crits (grading--question-graded-p crits))
                                    (grading--num (grading--sum crits :score))
                                  "")))
                            qnames)
                    (mapcar (lambda (lo)
                              (if-let* ((cell (gethash lo lo-totals))
                                        ((> (cadr cell) 0)))
                                  (grading--pct (car cell) (cadr cell))
                                ""))
                            los))
                   ",")
                  "\n"))))
    (message "Wrote %s (%d students)" file (length students))
    file))
;; END_GEMINI

(defun grading-add-student-from-template (name)
  "Add a heading for NAME, with the questions in `grading-questions', below point.
This is the simple template-based version.  `grading-add-student' (defined
above) builds the student from the master rubric instead."
  (interactive "sStudent: ")
  (let* ((level (1+ (or (org-current-level) 0)))
         (stars (make-string level ?*))
         (sub (make-string (1+ level) ?*)))
    (org-end-of-subtree t t)
    (insert (format "\n%s %s\n" stars name))
    (dolist (q grading-questions)
      (insert (format "%s %s :%s:\n:PROPERTIES:\n:SCORE: \n:MAX: %d\n:END:\n"
                      sub (car q) (string-join (cadr q) ":") (nth 2 q))))))


;;; Exports
;; Builds one report per student (overall comments, each question and
;; criterion with score/max and your comment, plus a learning-outcome
;; summary) and exports it to PDF with ox-latex.  Comments are ordinary Org
;; text, so LaTeX math such as $\det A \neq 0$ or \[ ... \] works.
;;
;; The report is generated from the student's subtree only, so no other
;; student's data can leak into it.  Reports are written to
;; `grading-feedback-directory' and can be regenerated at any time.

(defcustom grading-feedback-directory "feedback/"
  "Directory for generated feedback files, relative to the gradebook."
  :type 'directory
  :group 'grading)

(defcustom grading-feedback-title nil
  "Title for feedback documents.  Nil means use the gradebook's #+TITLE."
  :type '(choice (const :tag "Gradebook title" nil) string)
  :group 'grading)

(defcustom grading-feedback-header
  "#+LATEX_HEADER: \\usepackage[margin=1in]{geometry}
#+LATEX_HEADER: \\usepackage{amsmath,amssymb,amsthm}
#+OPTIONS: toc:nil num:nil author:nil date:nil ^:nil"
  "Org export keywords placed at the top of every feedback document."
  :type 'string
  :group 'grading)

(defcustom grading-outcome-descriptions nil
  "Alist of (TAG . DESCRIPTION) used in the outcome summary.
For example: ((\"LO1\" . \"Verify that a set is a basis\"))."
  :type '(alist :key-type string :value-type string)
  :group 'grading)

;;;; Reading a student's subtree

(defun grading--entry-body ()
  "Return the text of the entry at point, after its drawers and before children."
  (save-excursion
    (org-back-to-heading t)
    (let ((end (save-excursion (outline-next-heading) (point)))
          (start (progn (org-end-of-meta-data t) (point))))
      (if (< start end)
          (string-trim (buffer-substring-no-properties start end))
        ""))))

(defun grading--student-data ()
  "Return a plist describing the student whose subtree contains point.
Keys: :name, :comment, and :questions, an alist (QUESTION . CRITERIA)
where each criterion is a plist with :title :score :max :tags :comment."
  (save-excursion
    (unless (and (org-current-level)
                 (>= (org-current-level) grading-student-level))
      (user-error "Point is not inside a student heading"))
    (while (and (> (org-current-level) grading-student-level)
                (org-up-heading-safe)))
    (org-back-to-heading t)
    (let ((name (org-get-heading t t t t))
          (comment (grading--entry-body))
          (qlevel (1+ grading-student-level))
          questions)
      (org-map-entries
       (lambda ()
         (cond
          ((= (org-current-level) qlevel)
           (push (list (org-get-heading t t t t)) questions))
          ((and questions (org-entry-get nil "RUBRIC_ID"))
           (let ((id (org-entry-get nil "RUBRIC_ID"))
                 (score (org-entry-get nil "SCORE"))
                 (mx (org-entry-get nil "MAX")))
             (push (list :id id
                         :title (org-get-heading t t t t)
                         :score (and score (not (string-blank-p score))
                                     (string-to-number score))
                         :max (string-to-number (or mx "0"))
                         :tags (org-get-tags nil t)
                         :comment (grading--entry-body))
                   (cdar questions))))))
       nil 'tree)
      (list :name name
            :comment comment
            :questions (mapcar (lambda (q) (cons (car q) (reverse (cdr q))))
                               (nreverse questions))))))

;;;; Building the report

(defun grading--num (x)
  "Format number X compactly (3.0 -> \"3\", 2.5 -> \"2.5\")."
  (format "%g" x))

(defun grading--criteria-of (data)
  "Return all criteria plists in student DATA."
  (cl-loop for q in (plist-get data :questions) append (cdr q)))

;; BEGIN_GEMINI
(defun grading--sum (crits key)
  "Sum KEY (:score or :max) over CRITS.
Unscored criteria contribute 0 to `:score' and still contribute their
`:max' to the total."
  (cl-loop for c in crits
           sum (or (plist-get c key) 0)))

(defun grading--score-string (score mx &optional question-graded)
  "Return a formatted score string for SCORE out of MX.
When MX is not positive (for example, a Miscellaneous or bonus item),
omit the denominator so \"10/0\" is never shown.  When SCORE is nil,
return \"0/MX\" if QUESTION-GRADED is non-nil, or \"not graded\"
otherwise."
  (cond
   (score
    (if (> mx 0)
        (format "%s/%s" (grading--num score) (grading--num mx))
      (format "%s %s" (grading--num score) (if (= (abs score) 1) "pt" "pts"))))
   (question-graded
    (if (> mx 0)
        (format "0/%s" (grading--num mx))
      "0 pts"))
   (t "not graded")))

(defun grading--outcome-rows (crits)
  "Return a sorted list of (OUTCOME SCORE MAX) from CRITS.
Unscored criteria contribute 0 to SCORE and still contribute their
`:max' to MAX."
  (let (alist)
    (dolist (c crits)
      (let ((sc (or (plist-get c :score) 0))
            (mx (or (plist-get c :max) 0)))
        (dolist (tag (plist-get c :tags))
          (when (string-match-p grading-outcome-regexp tag)
            (let ((cell (assoc tag alist)))
              (unless cell
                (setq cell (list tag 0 0))
                (push cell alist))
              (cl-incf (nth 1 cell) sc)
              (cl-incf (nth 2 cell) mx))))))
    (sort alist (lambda (a b) (string-version-lessp (car a) (car b))))))

(defun grading--ungraded-questions (data)
  "Return the number of questions in student DATA with criteria but no scores."
  (cl-count-if (lambda (q)
                 (and (cdr q)
                      (not (grading--question-graded-p (cdr q)))))
               (plist-get data :questions)))

(defun grading--feedback-org (data title)
  "Return the Org source of the feedback report for student DATA."
  (let* ((all (grading--criteria-of data))
         (total (grading--sum all :score))
         (mx (grading--sum all :max)))
    (with-temp-buffer
      (insert (format "#+TITLE: %s\n%s\n\n" title grading-feedback-header))
      (insert (format "*Student:* %s\n\n*Total:* %s/%s (%s%%)\n\n"
                      (plist-get data :name)
                      (grading--num total) (grading--num mx)
                      (grading--pct total mx)))
      (unless (string-empty-p (plist-get data :comment))
        (insert "* Overall comments\n" (plist-get data :comment) "\n\n"))
      (dolist (q (plist-get data :questions))
        (let* ((crits (cdr q))
               (q-graded (grading--question-graded-p crits)))
          (insert (format "* %s (%s/%s%s)\n" (car q)
                          (grading--num (grading--sum crits :score))
                          (grading--num (grading--sum crits :max))
                          (if (or q-graded (null crits)) "" " --- not graded")))
          (dolist (c crits)
            (let ((score (plist-get c :score))
                  (cmx (plist-get c :max))
                  (comment (plist-get c :comment)))
              ;; Omit unused zero-max items (e.g., blank Miscellaneous) from the PDF.
              (unless (and (null score) (<= cmx 0) (string-empty-p comment))
                (insert (format "** %s --- %s\n"
                                (plist-get c :title)
                                (grading--score-string score cmx q-graded)))
                (unless (string-empty-p comment)
                  (insert comment "\n"))
                (insert "\n"))))))
      (let ((rows (grading--outcome-rows all)))
        (when rows
          (insert "* Learning outcomes\n")
          (dolist (r rows)
            (let ((desc (cdr (assoc (car r) grading-outcome-descriptions))))
              (insert (format "- %s :: %s/%s (%s%%)\n"
                              (if desc (format "%s: %s" (car r) desc) (car r))
                              (grading--num (nth 1 r))
                              (grading--num (nth 2 r))
                              (grading--pct (nth 1 r) (nth 2 r))))))
          (insert "\n")))
      (buffer-string))))
;; END_GEMINI

;;;; Writing and exporting

(defun grading--gradebook-title ()
  "Return the title to use on feedback documents."
  (or grading-feedback-title
      (car (cdr (assoc "TITLE" (org-collect-keywords '("TITLE")))))
      "Feedback"))

;; BEGIN_GEMINI
(defun grading--student-slug (name)
  "Return a safe filename slug for student NAME, signaling an error if empty."
  (let ((slug (grading--slugify name)))
    (when (string-empty-p slug)
      (user-error "Cannot derive feedback filename from student name %S" name))
    slug))
;; END_GEMINI

(defun grading--write-feedback (data title)
  "Write the Org feedback file for student DATA and return its path."
  (let* ((dir (expand-file-name grading-feedback-directory))
         (slug (grading--student-slug (plist-get data :name)))
         (file (expand-file-name (concat slug ".org") dir)))
    (make-directory dir t)
    (with-temp-file file
      (insert (grading--feedback-org data title)))
    file))

;; BEGIN_GEMINI
(defcustom grading-cleanup-export-files t
  "When non-nil, delete intermediate .org/.tex/.aux/.log/.out files after PDF export."
  :type 'boolean
  :group 'grading)

(defun grading--export-feedback-file (file)
  "Export the Org FILE to PDF with ox-latex and return the PDF's path.
When `grading-cleanup-export-files' is non-nil and the PDF is produced
successfully, remove intermediate `.org', `.tex', `.aux', `.log', and
`.out' files so the feedback directory holds only PDFs."
  (let ((buf (find-file-noselect file))
        pdf)
    (unwind-protect
        (with-current-buffer buf
          (setq pdf (org-latex-export-to-pdf)))
      (kill-buffer buf))
    (when (and grading-cleanup-export-files pdf (file-exists-p pdf))
      (let ((base (file-name-sans-extension file)))
        (dolist (path (cons file (mapcar (lambda (ext) (concat base ext))
                                         '(".tex" ".aux" ".log" ".out"))))
          (when (file-exists-p path)
            (delete-file path)))))
    pdf))
;; END_GEMINI

;;;###autoload
(defun grading-export-student ()
  "Export a PDF of feedback for the student whose subtree contains point."
  (interactive)
  (let* ((data (grading--student-data))
         (title (grading--gradebook-title))
         (ungraded (grading--ungraded-questions data)))
    (when (or (zerop ungraded)
              (y-or-n-p (format "%d %s not graded yet.  Export anyway? "
                                ungraded
                                (if (= ungraded 1) "question is" "questions are"))))
      (let ((pdf (grading--export-feedback-file
                  (grading--write-feedback data title))))
        (message "Wrote %s" pdf)
        pdf))))

;; BEGIN_GEMINI
;;;###autoload
(defun grading-export-all-students ()
  "Export a feedback PDF for every student heading in the buffer.
Headings at `grading-student-level' with no rubric criteria beneath them
(such as an Outcomes or Summary section) are skipped.  Signals an error
before writing any files if two students map to the same filename slug."
  (interactive)
  (let ((title (grading--gradebook-title))
        (seen-slugs (make-hash-table :test #'equal))
        markers students (done 0) (incomplete 0))
    (save-excursion
      (save-restriction
        (widen)
        (org-map-entries
         (lambda ()
           (when (= (org-current-level) grading-student-level)
             (push (point-marker) markers))))
        ;; Collect and validate all slugs before writing any files.
        (dolist (m (nreverse markers))
          (goto-char m)
          (let ((data (grading--student-data)))
            (when (cl-some #'cdr (plist-get data :questions))
              (let* ((name (plist-get data :name))
                     (slug (grading--student-slug name))
                     (prev (gethash slug seen-slugs)))
                (when prev
                  (user-error "Duplicate feedback filename slug %S for students %S and %S"
                              slug prev name))
                (puthash slug name seen-slugs)
                (push data students)))))))
    (let* ((ordered (nreverse students))
           (total (length ordered)))
      (dolist (data ordered)
        (message "Exporting feedback (%d/%d): %s..."
                 (1+ done) total (plist-get data :name))
        (when (> (grading--ungraded-questions data) 0)
          (cl-incf incomplete))
        (grading--export-feedback-file
         (grading--write-feedback data title))
        (cl-incf done)))
    (message "Exported feedback for %d students%s" done
             (if (> incomplete 0)
                 (format " (%d with ungraded questions)" incomplete)
               ""))))
;; END_GEMINI

;; BEGIN_GEMINI
;;; Interactive Grading
(defcustom grading-auto-advance t
  "When non-nil, advance after setting a score."
  :type 'boolean
  :group 'grading)

(defcustom grading-advance-direction 'criterion
  "Where auto-advance moves after scoring a criterion.
`criterion' moves to the next criterion in the buffer (student-by-student).
`student-criterion' jumps to the same criterion under the next student."
  :type '(choice (const :tag "Next criterion" criterion)
                 (const :tag "Same criterion, next student" student-criterion))
  :group 'grading)

(defcustom grading-show-score-overlays t
  "When non-nil, display live score badges on headings in `org-grader-mode'."
  :type 'boolean
  :group 'grading)

(defface grading-score-overlay-face
  '((t :inherit success :weight normal))
  "Face used for graded score overlays."
  :group 'grading)

(defface grading-ungraded-overlay-face
  '((t :inherit shadow :slant italic))
  "Face used for ungraded score overlays."
  :group 'grading)

;;;; Context & criterion helpers

(defun grading--criterion-p ()
  "Return non-nil if the heading at point is a gradable criterion."
  (and (org-current-level)
       (or (org-entry-get nil "RUBRIC_ID")
           (org-entry-get nil "MAX"))
       t))

(defun grading--assert-gradable ()
  "Move to the current heading and ensure it is a gradable criterion."
  (unless (ignore-errors (org-back-to-heading t))
    (user-error "Point is not inside a heading"))
  (unless (grading--criterion-p)
    (user-error "Heading has no :RUBRIC_ID: or :MAX: property")))

(defun grading--assert-criterion ()
  "Move to the current heading and return its :RUBRIC_ID: or signal an error."
  (unless (ignore-errors (org-back-to-heading t))
    (user-error "Point is not inside a heading"))
  (or (org-entry-get nil "RUBRIC_ID")
      (user-error "Heading has no :RUBRIC_ID: property")))

(defun grading--question-at-point ()
  "Return the title of the ancestor heading at `1+' `grading-student-level'."
  (let ((qlevel (1+ grading-student-level)))
    (save-excursion
      (when (and (org-current-level)
                 (>= (org-current-level) qlevel))
        (while (and (> (org-current-level) qlevel)
                    (org-up-heading-safe)))
        (when (= (org-current-level) qlevel)
          (org-get-heading t t t t))))))

(defun grading--parse-score-prop ()
  "Return numeric `:SCORE:' at point, or nil if blank or absent."
  (let ((raw (org-entry-get nil "SCORE")))
    (and raw (not (string-blank-p raw)) (string-to-number raw))))

(defun grading--parse-max-prop ()
  "Return numeric `:MAX:' at point, defaulting to 0."
  (string-to-number (or (org-entry-get nil "MAX") "0")))

(defun grading--context-summary ()
  "Return a compact status line describing the grading entry at point."
  (save-excursion
    (if (ignore-errors (org-back-to-heading t))
        (let* ((student (grading--student-at-point))
               (question (grading--question-at-point))
               (title (org-get-heading t t t t))
               (parts (delq nil (list student
                                      (and (not (equal question student)) question)
                                      (and (not (equal title question))
                                           (not (equal title student))
                                           title))))
               (badge (when (grading--criterion-p)
                        (let ((sc (grading--parse-score-prop))
                              (mx (grading--parse-max-prop)))
                          (cond
                           (sc (format "[%s]" (grading--score-string sc mx t)))
                           ((> mx 0) (format "[—/%s]" (grading--num mx)))
                           (t "[—]"))))))
          (concat (string-join parts "  |  ")
                  (if badge (concat "  " badge) "")))
      "No heading at point")))

(defun grading--question-has-zero-max-score-p ()
  "Return non-nil if the enclosing question has a scored zero-max criterion."
  (let ((qlevel (1+ grading-student-level))
        found)
    (save-excursion
      (when (and (org-current-level)
                 (>= (org-current-level) qlevel))
        (while (and (> (org-current-level) qlevel)
                    (org-up-heading-safe)))
        (when (= (org-current-level) qlevel)
          (org-map-entries
           (lambda ()
             (when (and (org-entry-get nil "RUBRIC_ID")
                        (<= (grading--parse-max-prop) 0)
                        (grading--parse-score-prop))
               (setq found t)))
           nil 'tree))))
    found))

(defun grading--criterion-needs-grade-p ()
  "Return non-nil if the criterion at point still needs a score."
  (and (grading--criterion-p)
       (null (grading--parse-score-prop))
       (> (grading--parse-max-prop) 0)
       (not (and (org-entry-get nil "RUBRIC_ID")
                 (grading--question-has-zero-max-score-p)))))

;;;; Live score overlays

(defun grading--clear-overlays (&optional beg end)
  "Remove grading score overlays between BEG and END (or the whole buffer)."
  (remove-overlays beg end 'grading-score-overlay t))

(defun grading--put-score-overlay (pos text face)
  "Place a score overlay showing TEXT with FACE at buffer position POS."
  (let ((ov (make-overlay pos pos nil t nil)))
    (overlay-put ov 'grading-score-overlay t)
    (overlay-put ov 'after-string (propertize (concat " " text) 'face face))))

(defun grading--apply-overlays-in-region (beg end)
  "Refresh grading score overlays on headings inside BEG..END."
  (grading--clear-overlays beg end)
  (let ((qlevel (1+ grading-student-level)))
    (save-excursion
      (save-restriction
        (narrow-to-region beg end)
        (org-map-entries
         (lambda ()
           (let ((lvl (org-current-level))
                 (eol (line-end-position)))
             (cond
              ((= lvl grading-student-level)
               (let* ((data (grading--student-data))
                      (crits (grading--criteria-of data)))
                 (when crits
                   (let ((tot (grading--sum crits :score))
                         (mx (grading--sum crits :max))
                         (any-graded (grading--question-graded-p crits)))
                     (if any-graded
                         (grading--put-score-overlay
                          eol
                          (format "[%s/%s · %s%%]"
                                  (grading--num tot)
                                  (grading--num mx)
                                  (grading--pct tot mx))
                          'grading-score-overlay-face)
                       (grading--put-score-overlay
                        eol
                        (format "[ungraded · /%s]" (grading--num mx))
                        'grading-ungraded-overlay-face))))))
              ((= lvl qlevel)
               (let (crits)
                 (org-map-entries
                  (lambda ()
                    (when (org-entry-get nil "RUBRIC_ID")
                      (push (list :score (grading--parse-score-prop)
                                  :max (grading--parse-max-prop))
                            crits)))
                  nil 'tree)
                 (when crits
                   (let ((tot (grading--sum crits :score))
                         (mx (grading--sum crits :max)))
                     (if (grading--question-graded-p crits)
                         (grading--put-score-overlay
                          eol
                          (format "[%s/%s]" (grading--num tot) (grading--num mx))
                          'grading-score-overlay-face)
                       (grading--put-score-overlay
                        eol
                        (format "[—/%s]" (grading--num mx))
                        'grading-ungraded-overlay-face))))))
              ((grading--criterion-p)
               (let ((sc (grading--parse-score-prop))
                     (mx (grading--parse-max-prop)))
                 (cond
                  (sc
                   (grading--put-score-overlay
                    eol
                    (format "[%s]" (grading--score-string sc mx t))
                    'grading-score-overlay-face))
                  ((> mx 0)
                   (grading--put-score-overlay
                    eol
                    (format "[—/%s]" (grading--num mx))
                    'grading-ungraded-overlay-face)))))))))))))

(defun grading-refresh-overlays ()
  "Rebuild live score overlays across the entire buffer."
  (interactive)
  (save-excursion
    (save-restriction
      (widen)
      (grading--clear-overlays)
      (when grading-show-score-overlays
        (grading--apply-overlays-in-region (point-min) (point-max))))))

(defun grading--refresh-student-overlays ()
  "Refresh score overlays for the student subtree containing point."
  (when (and (bound-and-true-p org-grader-mode)
             grading-show-score-overlays)
    (let (beg end)
      (save-excursion
        (save-restriction
          (widen)
          (when (and (ignore-errors (org-back-to-heading t))
                     (>= (org-current-level) grading-student-level))
            (while (and (> (org-current-level) grading-student-level)
                        (org-up-heading-safe)))
            (when (= (org-current-level) grading-student-level)
              (setq beg (point))
              (org-end-of-subtree t t)
              (setq end (point))))))
      (if (and beg end)
          (grading--apply-overlays-in-region beg end)
        (grading-refresh-overlays)))))

(defun grading--maybe-refresh-overlays ()
  "Refresh all score overlays if `org-grader-mode' and overlays are enabled."
  (when (and (bound-and-true-p org-grader-mode)
             grading-show-score-overlays)
    (grading-refresh-overlays)))

;;;; Fast point entry

(defun grading--parse-score-input (input max-val)
  "Parse raw score INPUT relative to MAX-VAL and return a normalized string.
An empty string clears the score.  When MAX-VAL is positive, negative
input such as \"-1\" is treated as a deduction from MAX-VAL (clamped at 0)."
  (let ((trimmed (string-trim input)))
    (cond
     ((string-empty-p trimmed) "")
     ((not (string-match-p "\\`[+-]?\\(?:[0-9]+\\(?:\\.[0-9]*\\)?\\|\\.[0-9]+\\)\\'" trimmed))
      (user-error "Invalid score: %S" input))
     ((and (> max-val 0) (string-prefix-p "-" trimmed))
      (grading--num (max 0 (+ max-val (string-to-number trimmed)))))
     (t
      (let ((val (string-to-number trimmed)))
        (when (and (> max-val 0)
                   (> val max-val)
                   (not (y-or-n-p (format "Score %s exceeds max %s.  Set anyway? "
                                          (grading--num val) (grading--num max-val)))))
          (user-error "Score cancelled"))
        (grading--num val))))))

(defun grading--apply-score (score-str &optional allow-advance)
  "Write SCORE-STR to `:SCORE:', refresh overlays, and optionally advance."
  (org-set-property "SCORE" score-str)
  (grading--refresh-student-overlays)
  (if (and allow-advance grading-auto-advance)
      (grading--maybe-advance)
    (message "%s" (grading--context-summary))))

(defun grading-set-score (&optional score)
  "Set `:SCORE:' for the rubric item at point.
With a numeric prefix argument, apply SCORE directly (negative values
deduct from `:MAX:' when `:MAX:' is positive).  Otherwise prompt with
quick completions and support `-N' deduction shorthand."
  (interactive (list current-prefix-arg))
  (grading--assert-gradable)
  (let* ((max-val (grading--parse-max-prop))
         (raw (cond
               ((numberp score) (number-to-string score))
               ((stringp score) score)
               (t (let ((candidates
                         (delq nil
                               (list (when (> max-val 0) (grading--num max-val))
                                     "0"
                                     (when (> max-val 1)
                                       (grading--num (/ max-val 2.0))))))
                        (prompt (if (> max-val 0)
                                    (format "Score (max %s, or -N to deduct): "
                                            (grading--num max-val))
                                  "Score: ")))
                    (completing-read prompt candidates nil nil)))))
         (parsed (grading--parse-score-input raw max-val)))
    (grading--apply-score parsed t)))

(defun grading-full-credit ()
  "Award full `:MAX:' points to the criterion at point."
  (interactive)
  (grading--assert-gradable)
  (let ((max-val (grading--parse-max-prop)))
    (unless (> max-val 0)
      (user-error "No positive :MAX: on this criterion; use grading-set-score"))
    (grading--apply-score (grading--num max-val) t)))

(defun grading-zero-credit ()
  "Award 0 points to the criterion at point."
  (interactive)
  (grading--assert-gradable)
  (grading--apply-score "0" t))

(defun grading-clear-score ()
  "Clear `:SCORE:' on the criterion at point."
  (interactive)
  (grading--assert-gradable)
  (grading--apply-score "" nil))

;;;; Navigation

(defun grading--reveal-and-report (&optional prefix)
  "Reveal the heading at point and echo its context summary.
When PREFIX is non-nil, prepend it to the echo message."
  (org-reveal)
  (org-fold-show-entry)
  (message "%s%s" (if prefix (concat prefix "  ") "") (grading--context-summary)))

(defun grading-next-criterion ()
  "Jump to the next gradable criterion heading."
  (interactive)
  (let ((orig (point))
        found)
    (while (and (not found) (outline-next-heading))
      (when (grading--criterion-p)
        (setq found t)))
    (if found
        (progn (grading--reveal-and-report) t)
      (goto-char orig)
      (message "No next criterion")
      nil)))

(defun grading-prev-criterion ()
  "Jump to the previous gradable criterion heading."
  (interactive)
  (let ((orig (point))
        found)
    (while (and (not found) (outline-previous-heading))
      (when (grading--criterion-p)
        (setq found t)))
    (if found
        (progn (grading--reveal-and-report) t)
      (goto-char orig)
      (message "No previous criterion")
      nil)))

(defun grading-next-ungraded ()
  "Jump to the next criterion that still needs a score, wrapping once."
  (interactive)
  (let ((orig (point))
        found wrapped)
    (while (and (not found) (outline-next-heading))
      (when (grading--criterion-needs-grade-p)
        (setq found t)))
    (unless found
      (setq wrapped t)
      (goto-char (point-min))
      (when (and (org-at-heading-p) (grading--criterion-needs-grade-p))
        (setq found t))
      (while (and (not found) (outline-next-heading))
        (when (grading--criterion-needs-grade-p)
          (setq found t))))
    (if found
        (progn (grading--reveal-and-report (when wrapped "(wrapped)")) t)
      (goto-char orig)
      (message "All criteria are graded!")
      nil)))

(defun grading--jump-same-item (direction)
  "Jump to the matching criterion, question, or student in DIRECTION (+1 or -1)."
  (unless (ignore-errors (org-back-to-heading t))
    (user-error "Point is not inside a heading"))
  (let* ((orig (point))
         (level (org-current-level))
         (qlevel (1+ grading-student-level))
         (id (org-entry-get nil "RUBRIC_ID"))
         (qname (when (= level qlevel) (org-get-heading t t t t)))
         (matcher
          (cond
           (id (lambda () (equal (org-entry-get nil "RUBRIC_ID") id)))
           (qname (lambda ()
                    (and (= (org-current-level) qlevel)
                         (equal (org-get-heading t t t t) qname))))
           ((= level grading-student-level)
            (lambda () (= (org-current-level) grading-student-level)))
           (t (user-error "Point is not on a criterion, question, or student heading"))))
         (step (if (> direction 0) #'outline-next-heading #'outline-previous-heading))
         found)
    (while (and (not found) (funcall step))
      (when (funcall matcher)
        (setq found t)))
    (if found
        (progn (grading--reveal-and-report) t)
      (goto-char orig)
      (message "No %s student with matching item"
               (if (> direction 0) "next" "previous"))
      nil)))

(defun grading-next-student-same-criterion ()
  "Jump to the same criterion, question, or student heading on the next student."
  (interactive)
  (grading--jump-same-item 1))

(defun grading-prev-student-same-criterion ()
  "Jump to the same criterion, question, or student heading on the previous student."
  (interactive)
  (grading--jump-same-item -1))

(defun grading--maybe-advance ()
  "Advance point according to `grading-advance-direction'."
  (if (eq grading-advance-direction 'student-criterion)
      (grading-next-student-same-criterion)
    (grading-next-criterion)))

(defun grading-open-rubric ()
  "Open the active master rubric file in another window."
  (interactive)
  (find-file-other-window (grading--rubric-file)))

;;;; Comments & reusable comment bank

(defun grading-leave-comments ()
  "Move to the end of the current entry's body to add comments."
  (interactive)
  (unless (ignore-errors (org-back-to-heading t))
    (user-error "Point is not inside a heading"))
  (org-fold-show-entry)
  (let* ((end (save-excursion (outline-next-heading) (point)))
         (start (progn (org-end-of-meta-data t) (point)))
         (body (if (< start end) (buffer-substring-no-properties start end) "")))
    (if (string-blank-p body)
        (progn
          (goto-char start)
          (cond
           ((not (bolp)) (insert "\n"))
           ((= start end) (open-line 1))))
      (goto-char end)
      (skip-chars-backward " \t\n")
      (insert "\n")))
  (when (and (fboundp 'meow-insert-mode)
             (not (bound-and-true-p meow-insert-mode)))
    (meow-insert-mode 1)))

(defun grading--collect-comments (rubric-id)
  "Return unique comments used under RUBRIC-ID, ordered by descending frequency.
Includes any non-empty body under the matching criterion in
`grading-rubric-file' as canned suggestions."
  (let ((counts (make-hash-table :test #'equal)))
    (save-excursion
      (save-restriction
        (widen)
        (org-map-entries
         (lambda ()
           (when (equal (org-entry-get nil "RUBRIC_ID") rubric-id)
             (let ((body (grading--entry-body)))
               (unless (string-empty-p body)
                 (puthash body (1+ (gethash body counts 0)) counts)))))
         nil)))
    (let ((rubric-file (grading--rubric-file)))
      (when (file-exists-p rubric-file)
        (grading--call-in-org-file
         rubric-file
         (lambda ()
           (org-map-entries
            (lambda ()
              (when (equal (org-entry-get nil "RUBRIC_ID") rubric-id)
                (let ((body (grading--entry-body)))
                  (when (and (not (string-empty-p body))
                             (not (gethash body counts)))
                    (puthash body 0 counts)))))
            nil)))))
    (let (items)
      (maphash (lambda (text count) (push (cons text count) items)) counts)
      (mapcar #'car
              (sort items (lambda (a b)
                            (if (= (cdr a) (cdr b))
                                (string< (car a) (car b))
                              (> (cdr a) (cdr b)))))))))

(defun grading-insert-comment (&optional comment)
  "Insert COMMENT into the current criterion body using the comment bank.
Offers previously used comments for the same `:RUBRIC_ID:' (plus any
canned comment body from `grading-rubric-file') via `completing-read'."
  (interactive)
  (let* ((id (grading--assert-criterion))
         (choice (string-trim
                  (or comment
                      (completing-read (format "Comment (%s): " id)
                                       (grading--collect-comments id)
                                       nil nil))))
         (existing (grading--entry-body)))
    (cond
     ((string-empty-p choice)
      (message "No comment inserted"))
     ((and (not (string-empty-p existing))
           (member choice (split-string existing "\n" t)))
      (message "Comment already present"))
     (t
      (save-excursion
        (org-back-to-heading t)
        (let* ((end (save-excursion (outline-next-heading) (point)))
               (start (progn (org-end-of-meta-data t) (point)))
               (body (if (< start end) (buffer-substring-no-properties start end) "")))
          (if (string-blank-p body)
              (progn
                (goto-char start)
                (when (not (bolp)) (insert "\n"))
                (insert choice "\n"))
            (goto-char end)
            (skip-chars-backward " \t\n")
            (insert "\n" choice "\n"))))
      (message "Inserted comment on %s" id)))))

;;;; Toggles, transient menu & minor mode

(defun grading-toggle-auto-advance ()
  "Toggle `grading-auto-advance'."
  (interactive)
  (setq grading-auto-advance (not grading-auto-advance))
  (message "Grading auto-advance: %s" (if grading-auto-advance "ON" "OFF")))

(defun grading-toggle-advance-direction ()
  "Toggle `grading-advance-direction' between criterion and student-criterion."
  (interactive)
  (setq grading-advance-direction
        (if (eq grading-advance-direction 'criterion)
            'student-criterion
          'criterion))
  (message "Grading advance direction: %s" grading-advance-direction))

(defun grading--menu-header ()
  "Return the header string for `grading-menu'."
  (format "Grader: %s   [advance: %s (%s)]"
          (grading--context-summary)
          (if grading-auto-advance "on" "off")
          (if (eq grading-advance-direction 'criterion) "criterion" "next-student")))

(transient-define-prefix grading-menu ()
  "One-keystroke grading session menu."
  [:description grading--menu-header
                ["Score"
                 ("f" "Full credit" grading-full-credit :transient t)
                 ("z" "Zero credit" grading-zero-credit :transient t)
                 ("s" "Set score / -N" grading-set-score :transient t)
                 ("x" "Clear score" grading-clear-score :transient t)]
                ["Navigate"
                 ("n" "Next criterion" grading-next-criterion :transient t)
                 ("p" "Prev criterion" grading-prev-criterion :transient t)
                 ("u" "Next ungraded" grading-next-ungraded :transient t)
                 ("N" "Same item (next student)" grading-next-student-same-criterion :transient t)
                 ("P" "Same item (prev student)" grading-prev-student-same-criterion :transient t)]
                ["Comments"
                 ("c" "Comment bank" grading-insert-comment :transient t)
                 ("i" "Edit comment" grading-leave-comments)]
                ["Options & Tools"
                 ("t" "Toggle auto-advance" grading-toggle-auto-advance :transient t)
                 ("d" "Toggle advance dir" grading-toggle-advance-direction :transient t)
                 ("o" "Refresh overlays" grading-refresh-overlays :transient t)
                 ("S" "Sync rubric" grading-sync-rubric :transient t)
                 ("+" "Add rubric item" grading-add-rubric-item :transient t)
                 ("R" "Open rubric" grading-open-rubric)
                 ("a" "Add student" grading-add-student)
                 ("A" "Import roster" grading-add-roster)
                 ("B" "Report blocks" grading-insert-report-blocks)
                 ("H" "Histogram (Gnuplot)" grading-distribution-histogram)
                 ("C" "Export CSV" grading-export-csv)
                 ("e" "Export student" grading-export-student)
                 ("E" "Export all" grading-export-all-students)
                 ("q" "Done" transient-quit-one)
                 ("RET" "Done" transient-quit-one)]])

(defvar org-grader-mode-prefix-map (make-sparse-keymap)
  "Prefix keymap for `org-grader-mode'.")

(dolist (binding `(("." . ,#'grading-menu)
                   ("G" . ,#'grading-menu)
                   ("g" . ,#'grading-menu)
                   ("a" . ,#'grading-add-student)
                   ("A" . ,#'grading-add-roster)
                   ("B" . ,#'grading-insert-report-blocks)
                   ("H" . ,#'grading-distribution-histogram)
                   ("c" . ,#'grading-insert-comment)
                   ("C" . ,#'grading-export-csv)
                   ("e" . ,#'grading-export-student)
                   ("E" . ,#'grading-export-all-students)
                   ("f" . ,#'grading-full-credit)
                   ("i" . ,#'grading-leave-comments)
                   ("n" . ,#'grading-next-criterion)
                   ("N" . ,#'grading-next-student-same-criterion)
                   ("o" . ,#'grading-refresh-overlays)
                   ("p" . ,#'grading-prev-criterion)
                   ("P" . ,#'grading-prev-student-same-criterion)
                   ("R" . ,#'grading-open-rubric)
                   ("s" . ,#'grading-set-score)
                   ("S" . ,#'grading-sync-rubric)
                   ("+" . ,#'grading-add-rubric-item)
                   ("u" . ,#'grading-next-ungraded)
                   ("x" . ,#'grading-clear-score)
                   ("z" . ,#'grading-zero-credit)))
  (keymap-set org-grader-mode-prefix-map (car binding) (cdr binding)))

(defvar org-grader-mode-map (make-sparse-keymap)
  "Keymap for `org-grader-mode'.")
(keymap-set org-grader-mode-map "C-c a" org-grader-mode-prefix-map)

(define-minor-mode org-grader-mode
  "Minor mode with keybindings for Org-mode rubric grading."
  :init-value nil
  :lighter " Grader"
  :keymap org-grader-mode-map
  :global nil
  (if org-grader-mode
      (progn
        (when (or (boundp 'meow-keypad-leader-dispatch)
                  (boundp 'meow-keymap-alist))
          (let* ((raw-leader (or (and (boundp 'meow-keypad-leader-dispatch)
                                      (default-value 'meow-keypad-leader-dispatch))
                                 (and (boundp 'meow-keymap-alist)
                                      (alist-get 'leader (default-value 'meow-keymap-alist)))))
                 (base-keymap (cond ((keymapp raw-leader) raw-leader)
                                    ((and (symbolp raw-leader) (boundp raw-leader))
                                     (symbol-value raw-leader))
                                    (t (make-sparse-keymap))))
                 (overlay-map (make-sparse-keymap))
                 (local-leader (make-composed-keymap overlay-map base-keymap)))
            (keymap-set overlay-map "a" org-grader-mode-prefix-map)
            (if (and (boundp 'meow-keypad-leader-dispatch)
                     (default-value 'meow-keypad-leader-dispatch))
                (setq-local meow-keypad-leader-dispatch local-leader)
              (when (boundp 'meow-keymap-alist)
                (setq-local meow-keymap-alist
                            (cons `(leader . ,local-leader)
                                  (assq-delete-all 'leader
                                                   (copy-alist (default-value 'meow-keymap-alist)))))))))
        (when grading-show-score-overlays
          (grading-refresh-overlays)))
    (grading--clear-overlays)
    (kill-local-variable 'meow-keypad-leader-dispatch)
    (kill-local-variable 'meow-keymap-alist)))
;; END_GEMINI

(provide 'init-grading)
;;; init-grading.el ends here
