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
  (let ((file (expand-file-name grading-rubric-file))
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

(defun grading-sync-rubric ()
  "Propagate the master rubric to every student, preserving scores and feedback.
Criteria are matched by :RUBRIC_ID:.  New criteria are appended to the end of
the matching question.  Criteria that no longer exist in the master are left
alone and listed in the *grading-sync* buffer."
  (interactive)
  (let ((rubric (grading--rubric))
        (qlevel (1+ grading-student-level))
        markers orphans (updated 0) (added 0))
    (save-excursion
      (save-restriction
        (widen)
        ;; Collect question entries first, so edits don't disturb the scan.
        (org-map-entries
         (lambda ()
           (when (and (= (org-current-level) qlevel)
                      (assoc (org-get-heading t t t t) rubric))
             (push (grading--marker) markers))))
        (dolist (m (nreverse markers))
          (goto-char m)
          (let* ((qname (org-get-heading t t t t))
                 (student (grading--student-at-point))
                 (crits (cdr (assoc qname rubric)))
                 (existing (make-hash-table :test #'equal))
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
                  (goto-char m)
                  (grading--insert-at-subtree-end
                   (grading--criterion-string c (1+ qlevel)))
                  (cl-incf added))))
            (maphash (lambda (id _cm)
                       (unless (gethash id seen)
                         (push (format "%s / %s / %s" student qname id) orphans)))
                     existing)))))
    (when orphans
      (with-current-buffer (get-buffer-create "*grading-sync*")
        (erase-buffer)
        (insert "Criteria no longer in the master rubric (left untouched):\n")
        (dolist (o (nreverse orphans)) (insert "  " o "\n"))
        (display-buffer (current-buffer))))
    (message "Rubric sync: %d criteria updated, %d added%s"
             updated added
             (if orphans (format ", %d orphaned" (length orphans)) ""))
    (grading--maybe-refresh-overlays)))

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

(defun grading-outcome-summary ()
  "Class-wide totals per outcome, as rows suitable for an Org table."
  (let ((totals (make-hash-table :test #'equal))
        rows)
    (dolist (r (grading--records))
      (pcase-let ((`(,_ ,lo ,score ,mx) r))
        (let ((cell (gethash lo totals (list 0 0))))
          (puthash lo (list (+ (car cell) score) (+ (cadr cell) mx)) totals))))
    (maphash (lambda (lo cell)
               (push (list lo (car cell) (cadr cell)
                           (grading--pct (car cell) (cadr cell)))
                     rows))
             totals)
    (append '(("Outcome" "Score" "Max" "%") hline)
            (sort rows (lambda (a b) (string-version-lessp (car a) (car b)))))))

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

(defun grading-insert-outcome-summary ()
  "Insert the class-wide outcome summary as an Org table at point."
  (interactive)
  (insert (orgtbl-to-orgtbl (grading-outcome-summary) nil) "\n")
  (forward-line -1)
  (org-table-align))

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
           (let ((score (org-entry-get nil "SCORE"))
                 (mx (org-entry-get nil "MAX")))
             (push (list :title (org-get-heading t t t t)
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

(defun grading--export-feedback-file (file)
  "Export the Org FILE to PDF with ox-latex and return the PDF's path."
  (let ((buf (find-file-noselect file)))
    (unwind-protect
        (with-current-buffer buf
          (org-latex-export-to-pdf))
      (kill-buffer buf))))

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
    (dolist (data (nreverse students))
      (when (> (grading--ungraded-questions data) 0)
        (cl-incf incomplete))
      (grading--export-feedback-file
       (grading--write-feedback data title))
      (cl-incf done))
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
  "Open `grading-rubric-file' in another window."
  (interactive)
  (find-file-other-window (expand-file-name grading-rubric-file)))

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
    (let ((rubric-file (expand-file-name grading-rubric-file)))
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
    ("R" "Open rubric" grading-open-rubric)
    ("a" "Add student" grading-add-student)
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
                   ("c" . ,#'grading-insert-comment)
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
