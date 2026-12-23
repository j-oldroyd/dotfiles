# Academic Workflows & Constraints

## 1. LaTeX & Mathematical Document Authoring

Files: `lisp/init-latex.el`, `auctex-styles/zref-clever.el`, `lisp/init-docs.el`, `post-init.el`

- **AUCTeX first**: AUCTeX compatibility is essential for notes, exams, and research papers.
- **Inline math delimiter convention**: The config enforces `\(` `\)` everywhere rather than `$...$`:
  - `TeX-electric-math` is `(cons "\\(" "")`
  - `cdlatex-use-dollar-to-ensure-math` is `nil`
  - Meow defines the `?m` `inline-math` thing as `("\\(" . "\\)")`
  - Do not switch math delimiters back to `$...$`.
- **CDLaTeX + YASnippet TAB integration**: `lisp/init-latex.el` embeds karthink's `cdlatex-in-yas-field` / `yas-next-field-or-cdlatex` bridge on `cdlatex-tab` and `yas-keymap`, alongside `my/yas-try-expanding-auto-snippets` on `post-command-hook` and `my/org-latex-yas` (enabling `latex-mode` snippets in `org-mode`). Modify `yasnippet`, `cdlatex`, or `org-mode` `<tab>` bindings with extreme care so snippet jumps and CDLaTeX expansion do not break.
  - Personal YASnippets live outside this repo (e.g., under `var/snippets/`); provide snippet text to the user rather than creating a tracked `snippets/` directory unless asked. For `org-mode` heading/drawer snippets, set `# expand-env: ((yas-indent-line 'fixed) (yas-also-auto-indent-first-line nil))` (overriding `post-init.el`) and prefer empty tab-stops (`$1`, `$2`) or inline backtick Elisp over non-empty default placeholders so `TAB` advances cleanly through `cdlatex-in-yas-field`.
- **RefTeX & `zref-clever`**: `reftex-ref-style-default-list` enables `"Default"` and `"Zref-clever"` (`\zcref` on `?z`, `\zcpageref` on `?Z`), backed by the private style hook in `auctex-styles/zref-clever.el`.
- **PDF Tools & SyncTeX**:
  - AUCTeX views PDFs in `PDF Tools` with SyncTeX enabled (`TeX-source-correlate-mode t`) and reverts PDF buffers automatically via `TeX-after-compilation-finished-functions`.
  - `pdf-view-mode` uses `pdf-view-roll-minor-mode`, disables `global-hl-line-mode` locally, and is excluded from `display-line-numbers-mode` via `bugfix-display-line-numbers--turn-on`.
  - On macOS (`darwin`), `preview-gs-command` points to `/opt/homebrew/bin/gs`.
- **Writing environment & TeX windows**:
  - `text-mode` enables `olivetti-mode` (body width `92`), `visual-line-mode`, `adaptive-wrap-prefix-mode` (with `auto-fill-mode -1` and `adaptive-wrap-extra-indent 2`), and `writegood-mode`; `global-jinx-mode` provides spell checking via `libenchant`.
  - TeX help/error/output buffers open in a right-side window (`window-width . 0.4`) via `display-buffer-alist`, and `my/TeX-error-delete-window` cleans up error windows when dismissed.
- **Computation, exercises & slides**:
  - `sage-shell-mode` provides SageTeX commands on `C-c s ...` and `C-c C-z` in `LaTeX-mode-map`.
  - `my/get-exercise-labels` in `post-init.el` scans XSIM `ID=...` exercise labels for snippets.
  - `latexdiff` is enabled for diffing TeX drafts; `wvwcslides` is registered in `org-latex-classes` (`lisp/init-org.el`).

---

## 2. Teaching, Course Tracking & Grading

Files: `lisp/init-courses.el`, `lisp/init-org.el`, `lisp/init-grading.el`

### Course Management (`lisp/init-courses.el`)

- Course files live under `course-directory` (`defcustom` in group `courses`, default `org/roam/courses` inside `my/cloud-storage`, with backward-compatibility alias `my/courses-directory`). `course-sync-agenda-files` keeps `org-agenda-files` populated with only **active** course files (`course-active-files`), excluding files inside `course-archive-subdirectory` (`"archive"`) and any course marked `:STATUS: archived`.
- `course-new` creates `<code-semester>.org` with top-level properties (`:CODE:`, `:SEMESTER:`, `:STATUS: active`, `:NOTES_DIR:`, `:GRADEBOOK_DIR:`, `:MEETING_DAYS:`, `:TERM_START:`, `:TERM_END:`, plus an Org-roam `:ID:` when inside `org-roam-directory`), `#+category: <CODE>`, `#+filetags: :course:teaching:`, dual buffer-local `#+TODO:` sequences (`TODO/NEXT/WAIT | DONE/CNCL` for GTD tasks alongside `PLAN/READY | TAUGHT/SKIP` for lectures, via `course-todo-keywords-header`), `#+COLUMNS:` (`course-columns-format` for `C-c C-x C-c` syllabus inspection), and top-level `* Learning Outcomes`, `* Announcements`, `* Deadlines`, `* Lectures`, and `* Revisions` sections, then refreshes `org-agenda-files`.
- **Lecture scheduling & pacing**:
  - `course-generate-schedule` prompts for term start/end dates, meeting days (e.g., `MWF`, `TR`, `TTh`, or weekday names), and optional extra holidays/breaks via Org's calendar picker (`org-read-date`, adding single `(d)`ays or `(r)`anges with `(u)`ndo/`(c)`lear, merged with reusable `course-semester-holidays`). It stores `:MEETING_DAYS:`, `:TERM_START:`, `:TERM_END:` (and `:HOLIDAYS:` when set) in the top property drawer and populates numbered level-2 entries under `* Lectures` (`** PLAN L01 —`, `SCHEDULED:` date, `:LECTURE_NUM:`, `:TEXTBOOK:`, `:LECTURE_NOTES:`, and subheadings `*** Plan`, `*** Covered`, `*** Questions & Misconceptions`, `*** Revisions :revise:`). Use `course-edit-holidays` anytime to update `:HOLIDAYS:` via the same calendar interface.
  - `course-shift-lectures` shifts the lecture at point (climbing from any subheading to level 2) and all subsequent un-taught (`PLAN`/`READY`, `course-movable-states`) lectures forward or backward by `N` meeting days along `:MEETING_DAYS:` and holidays. Headings tagged with `course-fixed-tags` (`:exam:`, `:fixed:`) or `:FIXED: t` keep their dates and are hopped over cleanly, time-of-day suffixes are preserved, and any lectures pushed past `:TERM_END:` trigger a warning.
- `course-open` opens an active course file via `completing-read`, defaulting to the current course buffer or `course--last` (with prefix argument `C-u`, also includes archived courses via `course-files`).
- `course-archive` marks a completed course `:STATUS: archived`, moves it into `course-archive-subdirectory` (unless invoked with prefix argument `C-u` or `course-archive-subdirectory` is `nil`, in which case it archives in place), updates any visiting buffer cleanly, and refreshes `org-agenda-files` and the Org-roam database.
- **Unified `C-c c l` lecture capture templates** (registered idempotently from `course-capture-templates`, prompting once per capture via `course-file` with `course--with-capture-cache`):
  - `la` (**Announcement**): `TODO` with `SCHEDULED:`, `:announce:` tag, `:VIA:` channel (`both|class|LMS|email`), and delivery checklist (`- [ ] In class`, `- [ ] Posted on LMS`) under `* Announcements`.
  - `ld` (**Deadline**): `TODO` with `DEADLINE:` and `:deadline:` tag under `* Deadlines`.
  - `ll` (**Lecture log / note**): `item` template targeting an existing lecture under `* Lectures` via `course--capture-target-lecture-note` (defaulting to today's or the most recent scheduled lecture, or creating a fallback lecture entry if none exist) to append bullet notes directly into `*** Covered`, `*** Questions & Misconceptions`, or `*** Plan`.
  - `lr` (**Revision**): `TODO` tagged `:revise:now:` or `:revise:next:` with `:SOURCE:` populated by `course-capture-notes-link` (only when capturing from external lecture notes inside `:NOTES_DIR:` or matching `course-notes-file-regexp`), targeting either a chosen lecture's `*** Revisions :revise:` or `[Course-level] * Revisions` via `course--capture-target-revision`.
- `C-c a C` displays a 14-day agenda of active course deadlines (`course-active-files`).
- **In-lecture notes vs. Revisions workflow**:
  - **Lecture notes (`C-c c l l`)** keep what was actually `Covered` and classroom `Questions & Misconceptions` right alongside each lecture's `Plan`.
  - **Revisions (`C-c c l r`)** are actionable `TODO` edits to external lecture notes, slides, assignments, exams, or pacing, filed either under the relevant lecture's `*** Revisions :revise:` or top-level `* Revisions`, with `:SOURCE:` auto-linking back to the originating `.tex`/PDF file.
  - **Revision scopes**:
    - `:revise:now:` — Fixes for the **current semester** (typos in posted notes, homework errors, missing examples before next class). Promote to `NEXT` (`C-c C-t N`) to surface under **Teaching** in `C-c a d`; follow `:SOURCE:` with `C-c C-o` to edit and mark `DONE`.
    - `:revise:next:` — Structural or pacing improvements deferred to the **next offering** (topic reordering, new warm-up worksheets, exam/rubric redesigns). Stays out of daily views until course prep.
  - **Review queries**:
    - *Before class*: `M-x course-open` → review pending `TODO` items in `* Announcements` and `*** Questions & Misconceptions` from the most recent `TAUGHT` lecture.
    - *Weekly batch fixes (all courses)*: `C-c a M` with `revise+now` (TODO-only agenda match).
    - *Single-course debrief / pre-semester prep*: Inside a course file, `C-c / m` with `revise+next` (queued improvements for the next offering) or `C-c a M` with `revise+next` across all courses.

### Rubric-Based Grading & Assessment (`lisp/init-grading.el`)

- **Master rubric & syncing**: `grading--rubric-file` resolves an inherited `:RUBRIC_FILE:` property before falling back to `grading-rubric-file` (`rubrics.org`). `grading-sync-rubric` propagates criterion titles, tags, `:MAX:`, and newly added questions to student subtrees matched by `:RUBRIC_ID:`, preserving `:SCORE:` and feedback bodies (listing orphaned criteria in `*grading-sync*`). `grading-add-rubric-item` (`+`) appends a new criterion to the master rubric with an auto-generated ID (`grading-next-rubric-id`) and syncs immediately; `grading-add-student` and `grading-add-roster` (`A`, plain text or CSV) create student subtrees from the rubric (`grading-add-student-from-template` uses `grading-questions`).
- **Unscored items & `:MAX: 0` Miscellaneous**: Blank `:SCORE:` values count as `0` while still contributing `:MAX:` to question/exam totals, allowing `:MAX: 0` `"Miscellaneous"` items to award alternative-solution credit without inflating denominators. Question-level graded detection excludes completely ungraded questions from class summaries and avoids false export warnings.
- **Learning outcomes & assessment reports**: Outcome tags match `grading-outcome-regexp` (`^LO[0-9]+$`) and sort naturally via `string-version-lessp`. `grading-outcome-summary` reports student-level `N`, `Mean %`, `Median %`, and proficiency rate (`grading-proficiency-threshold`, default `75%`); `grading-item-analysis` and `grading-student-summary` provide per-criterion diagnostics and class statistics (`Mean`, `Median`, `SD`, `Min`, `Q1`, `Q3`, `Max`). `grading-distribution-histogram` (`H`) builds a FERPA-safe binned score-distribution table (`grading-histogram-bin-size`, default `5`) with both `#+PLOT:` and Gnuplot Babel headers; `grading-insert-report-blocks` (`B`) inserts refreshable Org dynamic blocks (`grading-outcomes`, `grading-summary`, `grading-items`, `grading-outcomes-by-student`, plus optional `grading-histogram` with `:bin-size`), and `grading-export-csv` (`C`) exports LMS-ready CSVs.
- **`org-grader-mode` & `grading-menu`**: Buffer-local minor mode binding `C-c a` and `SPC a` (via `make-composed-keymap` over Meow's leader) to fast scoring (`f` full, `z` zero, `s` score/`-N` deduct, `x` clear, with configurable `grading-auto-advance` and `grading-advance-direction`), vertical/ungraded/horizontal navigation (`n`/`p`/`u`/`N`/`P`), live heading score overlays (`o`, `grading-show-score-overlays`), comment editing & frequency-ranked comment bank (`i`/`c`), and the built-in `transient` palette `grading-menu` on `SPC a .` / `SPC a G` (and `C-c a g`; lowercase `g` is avoided under `SPC a` because Meow Keypad uses `?g` for `C-M-`).
- **Per-student PDF export**: `grading-export-student` and `grading-export-all-students` build isolated Org reports (overall comments, per-question/criterion scores and feedback with clean `N pts` formatting for zero-max items and unused zero-max items omitted, plus optional `grading-outcome-descriptions`) and export them to PDF via `ox-latex` under `grading-feedback-directory` (`feedback/`). `grading-export-all-students` checks for duplicate filename slugs before writing any files, and `grading-cleanup-export-files` (default `t`) removes intermediate `.org`/`.tex`/`.aux`/`.log`/`.out` files on successful PDF export.
- **FERPA constraint**: Per-student exports (`grading--student-data`) must read solely from that student's subtree so no other student's scores or comments can leak into another student's file. Never store real student data in tracked files.

---

## 3. Task Management, Service & Advising

Files: `lisp/init-org.el`, `lisp/init-notes.el`

- **GTD & mobile sync**: `org-gtd` v4 (`org-gtd-update-ack "4.0.0"`, `C-c d ...`) with `org-edna-mode` tracks tasks across `org-gtd-areas-of-focus`: `Home`, `Health`, `Family`, `Teaching`, `Research`, `Advising`, and `Service`. Files sync with mobile `beorg` (`~/Sync/beorg/gtd/` on macOS; `~/beorg/gtd/` on Linux).
- **Daily dashboard**: `C-c a d` opens an `org-super-agenda` daily view combining today's agenda (`Overdue`, `Scheduled`, `Due soon`) with `NEXT` actions grouped by `:teaching:`, `:research:`, `:service:`, and `:advising:`.
- **Meeting & advising minutes**: Org-roam dailies (`C-c n j`) include templates for `m` meeting, `r` research meeting, and `a` advising meeting. They link `:person:` nodes via `my/meeting-person-link` and include a `:letter:` subheading to record anecdotes for student recommendation letters.
- **Org math & Babel**:
  - `org-mode` enables `toggle-input-method` with `default-input-method "TeX"` for Unicode math symbols in prose, while `my/quail-skip-in-org-math` around `quail-input-method` bypasses Quail inside LaTeX fragments/environments so raw TeX syntax isn't mangled.
  - `org-latex-preview-mode` uses `dvisvgm` with live updates (requires Org ≥ 10 managed by Elpaca via `:ensure (:wait t)`).
  - Org Babel loads `octave`, `gnuplot`, `python`, `latex`, and `ob-sagemath` (`:session t` default for `sage`), with `org-confirm-babel-evaluate nil`.

---

## 4. Research, Notes & Proof Assistants

Files: `lisp/init-notes.el`, `lisp/init-lean.el`

- **Org-roam**: Stored in `(expand-file-name "org/roam" my/cloud-storage)` with capture templates `m` (`main`), `r` (`reference note`), `p` (`person`), `j` (`project hub`), and `a` (`article`), plus `org-roam-ui`. `my/org-roam-update-metadata` (`C-c n u`) updates reading status/progress/rating metadata, and `my/org-roam-auto-update-last-modified` refreshes `:LAST_MODIFIED:` on save inside `org-roam-directory`.
- **Bibliography & document notes**: Zotero + Better BibTeX exports to `my/bibliography-file` (`init-custom.el`), feeding `citar`, `citar-org-roam` (subdir `"references"`, template `"r"`), `citar-embark`, and `org-cite` with CSL styles (`~/Zotero/styles`). `org-noter` and `djvu` support document-attached notes.
- **Lean 4**: `lisp/init-lean.el` configures `lean4-mode` from `leanprover-community/lean4-mode` (there is a TODO in `post-init.el` to evaluate Nael as an alternative).

---

## 5. Email

Files: `lisp/init-mail.el`, `lisp/init-custom.el`

- **Client & transport**: `mu4e` (`C-c M`, `SPC e`), loaded externally via `my/mu4e-path` (`:ensure nil :elpaca nil`), syncs IMAP via `mbsync -a` and sends via `msmtp`.
- **Contexts & privacy**: Account addresses and recipient display names are configured via `init-custom.el` (`my/professional-email`, `my/semi-professional-email`, `my/personal-email`, `my/mail-names`). Contexts cover `gmail`, `wvwc-mail`, and `icloud` on `darwin`, and `wvwc-mail` / `math-gmail` on `gnu/linux`.
- **Org-authored mail**: `org-msg` converts Org compose buffers to `text`/`html` with `tex:dvisvgm`, custom CSS styling, `my/org-export-format-timestamps` (pretty dates without Org brackets in HTML exports), and `messages-are-flowing` to preserve `format=flowed`.
