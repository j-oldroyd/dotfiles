;;; init-grading.el --- Configuration for grading workflow -*- no-byte-compile: t; lexical-binding: t; -*-

;;; Commentary:

;; Customizations that support grading in Org mode.  This is mostly
;; Claude-produced code at this point.

;;; Code:
(require 'cl-lib)
(require 'subr-x)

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
      (grading--insert-at-subtree-end entry))))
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
             (if orphans (format ", %d orphaned" (length orphans)) ""))))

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

(defun grading-set-score (score)
  "Set :SCORE: property for rubric item."
  (interactive (list (completing-read "Score: "
                                      `(,(org-entry-get nil "MAX"))
                                      nil nil)))
  (org-set-property "SCORE" score))

(defun grading-leave-comments ()
  "Move into body of the rubric item to leave comments."
  (interactive)
  (org-end-of-meta-data t)
  (open-line 1)
  (unless meow-insert-mode
    (meow-insert-mode)))

(defvar-keymap org-grader-mode-prefix-map
  :doc "Prefix keymap for `org-grader-mode'."
  "a" #'grading-add-student
  "e" #'grading-export-student
  "i" #'grading-leave-comments
  "n" #'org-next-visible-heading
  "s" #'grading-set-score)

(defvar-keymap org-grader-mode-map
  :doc "Keymap for `org-grader-mode'."
  "C-c a" org-grader-mode-prefix-map)

(define-minor-mode org-grader-mode
  "Minor mode with keybindings for Org-mode rubric grading."
  :init-value nil
  :lighter " Grader"
  :keymap org-grader-mode-map
  :global nil
  (if org-grader-mode
      (let* ((raw-leader (or (default-value 'meow-keypad-leader-dispatch)
                             (alist-get 'leader (default-value 'meow-keymap-alist))))
             (base-keymap (cond ((keymapp raw-leader) raw-leader)
                                ((and (symbolp raw-leader) (boundp raw-leader))
                                 (symbol-value raw-leader))
                                (t (make-sparse-keymap))))
             (overlay-map (make-sparse-keymap))
             (local-leader (make-composed-keymap overlay-map base-keymap)))
        (keymap-set overlay-map "a" org-grader-mode-prefix-map)
        (if (default-value 'meow-keypad-leader-dispatch)
            (setq-local meow-keypad-leader-dispatch local-leader)
          (setq-local meow-keymap-alist
                      (cons `(leader . ,local-leader)
                            (assq-delete-all 'leader
                                             (copy-alist (default-value 'meow-keymap-alist)))))))
    (kill-local-variable 'meow-keypad-leader-dispatch)
    (kill-local-variable 'meow-keymap-alist)))

(provide 'init-grading)
;;; init-grading.el ends here
