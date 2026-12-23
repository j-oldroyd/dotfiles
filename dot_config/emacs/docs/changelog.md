# Configuration Changelog

Chronological log of notable changes made to this Emacs configuration—what changed, why, and key new commands or options. For current-state reference, see [workflows.md](workflows.md) and [architecture.md](architecture.md).

---

## 2026-12-23

### Unified Course Schema, Lecture Capture & Schedule Shifting (`lisp/init-courses.el`)
- **Lecture-centric course schema**: Extended `course-new` to seed `:GRADEBOOK_DIR:`, `:MEETING_DAYS:`, `:TERM_START:`, `:TERM_END:`, dual `#+TODO:` lines (`course-todo-keywords-header`: GTD `TODO/NEXT/WAIT | DONE/CNCL` plus lecture `PLAN/READY | TAUGHT/SKIP`), `#+COLUMNS:` (`course-columns-format`), and `* Learning Outcomes` / `* Lectures` top-level sections (replacing the split `* Class log` and `* Follow-ups` datetrees).
- **Upgraded `C-c c l` capture templates**:
  - `la` now includes a delivery checklist (`- [ ] In class`, `- [ ] Posted on LMS`) alongside `:VIA:`.
  - `ll` switched to an `item` template using `course--capture-target-lecture-note`, defaulting to today's or the most recent scheduled lecture (`course--default-lecture`) to append directly into `*** Covered`, `*** Questions & Misconceptions`, or `*** Plan` (auto-creating a fallback lecture entry if `* Lectures` is empty).
  - `lr` now uses `course--capture-target-revision` so `:revise:now:`/`:revise:next:` items can be filed under either a chosen lecture's `*** Revisions :revise:` or `[Course-level] * Revisions`.
- **Schedule generation & lecture shifting**:
  - Added `course-semester-holidays`, `course-fixed-tags` (`("exam" "fixed")`), `course-movable-states` (`("PLAN" "READY")`), and pure calendar/weekday/holiday helpers (`course--parse-meeting-days`, `course--parse-holiday-spec`, `course--step-meeting-day`).
  - Added `course-generate-schedule` to populate numbered `* Lectures` headings (`** PLAN L01 —` with `SCHEDULED:` timestamps and standardized subheadings) across MWF/TR/custom schedules while skipping holidays/breaks (selected interactively through Org's `org-read-date` calendar interface via `course--read-holidays-calendar`, with `(d)`ay, `(r)`ange, `(u)`ndo, `(c)`lear) and persisting schedule metadata in the top property drawer; added `course-edit-holidays` to edit `:HOLIDAYS:` via the same calendar picker.
  - Added `course-shift-lectures` to shift the lecture at point and subsequent un-taught (`PLAN`/`READY`) lectures forward or backward by `N` meeting days while preserving time-of-day suffixes, hopping over holidays and `:exam:`/`:FIXED: t` milestones, and warning when lectures overflow `:TERM_END:`.

### Extract Course Planning Module & Course Archiving (`lisp/init-courses.el`, `lisp/init-org.el`, `post-init.el`)
- **Dedicated `init-courses` module**: Moved all course-tracking code, `C-c c l` capture templates, and `C-c a C` course deadlines agenda out of `lisp/init-org.el` into `lisp/init-courses.el` (`defgroup 'courses`, `course-`/`course--` namespace), keeping `init-org.el` focused on general Org/GTD plumbing and preserving isolation from `init-grading.el`. Wired `(require 'init-courses)` in `post-init.el` after `init-notes` and before `init-grading`.
- **Backward-compatibility aliases**: Added obsolete aliases for `my/courses-directory` → `course-directory` (preserving any pre-existing `custom.el` value), `my/course-notes-file-regexp`, `my/course-files`, `my/new-course`, `my/course-file`, `my/course-open`, `my/course-capture-notes-link`, and `my/course--goto-revisions`.
- **Active vs. archived lifecycle**:
  - Added `course-archive-subdirectory` (`"archive"`), `course-files` (optional `include-archived`), `course-active-files`, `course-archived-files`, and `course-sync-agenda-files` so only active course files are registered in `org-agenda-files`, offered in capture prompts, and scanned by `C-c a C` (excluding both `archive/` and files marked `:STATUS: archived`, while treating legacy files without `:STATUS:` as active).
  - Added `course-archive` to mark a course `:STATUS: archived`, move it into `course-archive-subdirectory` (or archive in place with `C-u` / `nil` subdirectory), update any visiting buffer cleanly, and refresh `org-agenda-files` and Org-roam DB entries.
  - Updated `course-open` to accept a `C-u` prefix argument to also browse archived courses.

### Course Capture & Tracking Quick Fixes (`lisp/init-org.el`, `lisp/init-notes.el`)
- **Leak-free course selection & guards (`lisp/init-org.el`)**:
  - Converted `my/courses-directory` to a `defcustom` (`:group 'my-config`), guarded `org-agenda-files` registration and `C-c a C` via `my/course-files`, and switched `my/new-course` to `file-in-directory-p` for safe Org-roam directory detection.
  - Replaced `org-capture-after-finalize-hook` cache clearing with `:around` advice `my/course--with-capture-cache` on `org-capture` using dynamic binding (`my/course--in-capture`, `my/course--current`), so aborting with `C-g` mid-capture never leaks stale course selection.
  - Added `my/course-open` to open a course file directly via completion (defaulting to the current course buffer or `my/course-last`).
- **Course metadata & `C-c c l` capture improvements (`lisp/init-org.el`)**:
  - Updated `my/new-course` to seed top-level properties (`:CODE:`, `:SEMESTER:`, `:STATUS: active`, `:NOTES_DIR:`, plus Org-roam `:ID:`), `#+category: <CODE>`, `#+filetags: :course:teaching:` (so `NEXT` tasks group under `Teaching` in `C-c a d`), and a top-level `* Revisions` section.
  - Updated `la` (Announcement) to use `TODO`, `SCHEDULED:`, and `:VIA: both|class|LMS|email`; fixed `lf` (Follow-ups) to use a single root heading with `%?`; added `lr` (Revision) targeting top-level `* Revisions` via `my/course--goto-revisions` (avoiding collisions with nested `Revisions` subheadings and creating `* Revisions` in older course files).
  - Added `my/course-capture-notes-link` (`my/course-notes-file-regexp`) so `ll` (`:LECTURE_NOTES:`) and `lr` (`:SOURCE:`) only record capture links when invoked from external lecture notes (files inside `:NOTES_DIR:` when set, or matching notes extensions outside `my/courses-directory` and Emacs config).
- **Adjacent cleanups (`lisp/init-org.el`, `lisp/init-notes.el`)**:
  - Removed the shadowed `org-todo-keywords` `:custom` entry in `lisp/init-org.el` (already controlled by `org-gtd`) and derived Google Drive paths in `org-agenda-files` from `my/cloud-storage`.
  - Fixed `my/org-capture-multi-select`'s docstring default separator (`":"`) and the `;; END_GEMINI` marker typo in `lisp/init-notes.el`.

### Retire Legacy Grading Helpers & Port Gnuplot Histogram (`lisp/init-org.el`, `lisp/init-grading.el`)
- Removed the 6 legacy checkbox-based grading functions from `lisp/init-org.el` (`my/org-grading-calculate-score`, `org-dblock-write:grading-score`, `my/org-grading-broadcast-item`, `my/grading-generate-summary-report`, `my/grading-distribution-histogram`, `my/grading-master-report`), leaving course tracking (`my/new-course`, `my/course-file`) untouched.
- Ported the binned Gnuplot histogram to `lisp/init-grading.el` using `grading--all-student-data`, `grading--criteria-of`, `grading--question-graded-p`, and `grading--sum` (graded students only, no PII in the output table):
  - Added `grading-histogram-bin-size` (default `5`), `grading--normalize-bin-size`, and `grading-distribution-histogram-rows` (supports integer, fractional, and negative scores via `floor`).
  - Added `org-dblock-write:grading-histogram` (accepts optional `:bin-size`).
  - Added `grading-distribution-histogram` (bound to `H` in `grading-menu` and `org-grader-mode-prefix-map`), emitting a `*Grade Distribution*` buffer with `default-directory` set to the gradebook's directory, both `#+PLOT:` and `#+BEGIN_SRC gnuplot` blocks writing `<gradebook>-dist.png`, and a safe empty-gradebook message.

---

## 2026-12-19

### Grading Assessment & Sync Pass (`lisp/init-grading.el`)
- **Per-assignment rubric resolution**: Added `grading--rubric-file`, checking an inherited `:RUBRIC_FILE:` property before falling back to `grading-rubric-file`. Used across rubric loading, syncing, opening, comment bank lookup, and live item addition.
- **Sync new questions**: Upgraded `grading-sync-rubric` to scan student subtrees (skipping non-student headings like `Assessment Summary`), append newly added master-rubric questions to every student, and scope syncing to the enclosing assignment subtree when `:RUBRIC_FILE:` is inherited.
- **Live add-and-sync & roster import**:
  - `grading-add-rubric-item` (`+`): Prompts for criterion title, tags, and `:MAX:`, appends it to the master rubric with an auto-generated `:RUBRIC_ID:` via `grading-next-rubric-id`, saves, runs `grading-sync-rubric`, and jumps point to the new criterion for the current student.
  - `grading-add-roster` (`A`): Idempotently imports student names from plain-text lists (ignoring blanks and `#` comments) or `.csv` files (first column, handling quoted `"Last, First"` and skipping common header rows).
- **Assessment best-practice summaries**:
  - Upgraded `grading-outcome-summary` to compute per-student outcome percentages first and report `N`, `Mean %`, `Median %`, and `Proficient (>=75%)` (customizable via `grading-proficiency-threshold`), adding a `Description` column when `grading-outcome-descriptions` is non-nil.
  - Added `grading-item-analysis` (`Question | Criterion | LO | Max | N | Mean | Median | % Full | % Zero`, leaving `% Full`/`% Zero` blank on `:MAX: 0` items).
  - Added `grading-student-summary` (per-student question scores, `Total`, `Max`, `%`, plus class `Mean`, `Median`, `SD`, `Min`, `Q1`, `Q3`, `Max` rows over graded entries).
  - Added Org dynamic blocks (`grading-outcomes`, `grading-outcomes-by-student`, `grading-summary`, `grading-items`) and `grading-insert-report-blocks` (`B`) for in-place `C-c C-c` refreshing.
  - Added `grading-export-csv` (`C`) for RFC-4180 CSV export of totals, per-question scores, and LO percentages.
- **PDF export polish**: Added `grading-cleanup-export-files` (default `t`) so `grading--export-feedback-file` deletes intermediate `.org`/`.tex`/`.aux`/`.log`/`.out` files after successful PDF generation (preserving them on failure), and added `i/N` progress messages in `grading-export-all-students`.

### Grading Speed Pass & Meow Keypad Fix (`lisp/init-grading.el`)
- **Fast point entry**: Added `grading-full-credit` (`f`), `grading-zero-credit` (`z`), `grading-clear-score` (`x`), and upgraded `grading-set-score` (`s`) with quick completions (`MAX`, `0`, `MAX/2`), numeric prefix arguments without prompts, `-N` deduction shorthand (clamped at `0` when `:MAX: > 0`), validation, and over-max confirmation.
- **Auto-advance**: Added `grading-auto-advance` (default `t`) and `grading-advance-direction` (`'criterion` vs. `'student-criterion`) with live toggles (`t` / `d` in `grading-menu`) for student-by-student or horizontal grading.
- **Navigation**: Added `grading-next-criterion` (`n`), `grading-prev-criterion` (`p`), `grading-next-ungraded` (`u`, skipping zero-max items and questions already graded via a scored zero-max `Miscellaneous` item), horizontal `grading-next-student-same-criterion` / `grading-prev-student-same-criterion` (`N` / `P`), and `grading-open-rubric` (`R`).
- **Live score overlays**: Added non-destructive `after-string` heading badges (`grading-show-score-overlays`, `grading-refresh-overlays` `o`) showing running student, question, and criterion scores in `org-grader-mode` and clearing on mode exit.
- **Comments & reusable comment bank**: Fixed `grading-leave-comments` (`i`) to append cleanly at the end of existing comment bodies (and open a clean line on empty entries), and added `grading-insert-comment` (`c`) pulling frequency-ranked comments from the same `:RUBRIC_ID:` across the gradebook plus canned bodies from the master rubric.
- **One-keystroke `transient` menu & Meow keypad fix**: Added `grading-menu` using built-in `transient`. Bound it on `.` (`SPC a .`) and `G` (`SPC a G`)—plus `g` for `C-c a g`—because Meow Keypad intercepts lowercase `g` as `meow-keypad-ctrl-meta-prefix` (`C-M-`). Switched `org-grader-mode-prefix-map` and `org-grader-mode-map` to in-place `keymap-set` updates so reloading `init-grading.el` refreshes bindings immediately.

### Unscored Criteria & `:MAX: 0` Miscellaneous Handling (`lisp/init-grading.el`)
- Updated `grading--sum` and `grading--outcome-rows` to treat blank `:SCORE:` as `0` while always counting `:MAX:` toward totals, supporting `:MAX: 0` `"Miscellaneous"` items for alternative solutions.
- Added question-level graded detection (`grading--question-graded-p`, `grading--records`, `grading--ungraded-questions`) so completely ungraded questions are excluded from class summaries and unused `Miscellaneous` items do not trigger false export warnings.
- Improved PDF rendering in `grading--score-string` and `grading--feedback-org`: zero-max scores format as `N pts` (never `10/0`), unused zero-max items with no score or comment are omitted, and ungraded questions are clearly labeled.

### Grading Correctness Pass (`lisp/init-grading.el`)
- Fixed `grading--criterion-string` to initialize `:SCORE:` empty (so ungraded detection works) and fixed `grading-add-student` to climb to the enclosing assignment heading (`1- grading-student-level`) and insert at `grading-student-level`.
- Widened `grading--records` and switched outcome sorting to `string-version-lessp` so `LO10` sorts after `LO2`.
- Added pre-export duplicate-slug FERPA guard (`grading--student-slug` + `seen-slugs` check in `grading-export-all-students`), `:group 'grading` on export `defcustom`s, and docstring cleanups.

---

## 2026-12-16

### Rubric ID Helper & YASnippet (`lisp/init-grading.el`)
- Added `grading--slugify` and `grading-next-rubric-id` to auto-number unique `:RUBRIC_ID:` values from the enclosing level-1 question heading (incrementing past the highest existing suffix so deleted IDs are never reused), paired with an external auto-expanding `;ri` YASnippet for `org-mode`.
