# Teaching & Personal LMS Roadmap

This task list tracks larger structural and workflow improvements for course planning, lecture tracking, and course-to-grading integration. Smaller bug fixes and quick ergonomic tweaks are kept separate from this backlog.

**Design constraints (from `AGENTS.md`)**:
- Keep course planning (`lisp/init-courses.el`) and grading (`lisp/init-grading.el`) in **separate modules** to preserve the FERPA data boundary, maintainability (`init-grading.el` is already ~2,000 lines), and standalone `emacs --batch` testability.
- Prefer built-in Emacs/Org features (`org-capture`, `org-agenda`, `org-colview`, `ox-md`, `ox-html`, `transient`) and already-installed packages (`org-roam`, `org-super-agenda`, `org-transclusion`, `org-msg`)—avoid new third-party dependencies unless clearly justified.
- Keep all personal paths, course directories, and student data out of tracked files (use `defcustom` in `lisp/init-custom.el` / `custom.el`, or per-course Org properties inside untracked course files).
- Preserve macOS (`darwin`) and Linux (`gnu/linux`) compatibility.

---

## Phase 1 — Module Extraction & Course Lifecycle

### [x] Task 1: Extract Course Planning into `lisp/init-courses.el`
Move course management out of `lisp/init-org.el` into a dedicated module so `init-org.el` stays focused on general Org/GTD/agenda plumbing while `init-grading.el` remains isolated.

- Create `lisp/init-courses.el` with standard headers (`no-byte-compile: t; lexical-binding: t;`) and `defgroup 'courses` (`course-` public prefix, `course--` internal helpers), mirroring `lisp/init-grading.el`.
- Load `init-courses` in `post-init.el` after `init-notes` (guaranteeing `org-roam-directory` is configured) and before `init-grading`.
- Move `my/courses-directory` (already a `defcustom`), `my/course-files`, `my/new-course`, `my/course-file`, `my/course-open`, `my/course-capture-notes-link`, `my/course--with-capture-cache`, `my/course--goto-revisions`, the `C-c c l` capture templates, and `C-c a C` out of `lisp/init-org.el` into `lisp/init-courses.el`, renaming to the `course-` / `course--` namespace (with compatibility aliases if desired).
- Add `course-archive-subdirectory` (e.g., `"archive"`) and **active vs. archived course filtering**:
  - `course-active-files` returns only active course `.org` files (excluding `archive/` or courses marked `:STATUS: archived`), used by capture prompts, `org-agenda-files`, and course agendas so past semesters do not slow down Org Agenda or clutter completion prompts.
  - `course-archive` moves a completed course file to `archive/` (or updates `:STATUS: archived`) and refreshes Org-roam / agenda file lists.
- Update `docs/architecture.md`, `docs/workflows.md`, and `docs/changelog.md`.

**Verification**: `emacs --batch` syntax check + pure-Elisp smoke test of `init-courses.el` and `init-org.el`, followed by live capture/agenda check after `chezmoi apply`.

---

## Phase 2 — Unified Course Schema & Lecture Planning

### [x] Task 2: Redesign the Course File Schema & Capture Flow
Replace the split `Class log` + `Follow-ups` datetrees with a unified lecture-centric structure where forward plans, actual coverage, student misconceptions, and revision notes live together per lecture.

- Extend `course-new` (already seeding `:CODE:`, `:SEMESTER:`, `:STATUS: active`, `:NOTES_DIR:`, `#+category:`, `#+filetags: :course:teaching:`, and `* Revisions`) to also add:
  - Optional `:GRADEBOOK_DIR:` property, buffer-local `#+TODO: PLAN(p) READY(r) | TAUGHT(t) SKIP(s)` (or compatible lecture states), and `#+COLUMNS:` for at-a-glance syllabus inspection (`C-c C-x C-c`).
  - Top-level `* Learning Outcomes` and `* Lectures` sections (replacing the separate `* Class log` and `* Follow-ups` datetrees).
- Standardize each lecture entry under `* Lectures`:
  - Heading with `SCHEDULED:` date, optional `:LECTURE_NUM:`, `:TEXTBOOK:`, and `:LECTURE_NOTES:` properties.
  - Lightweight subheadings (or structured body): `*** Plan`, `*** Covered`, `*** Questions & Misconceptions`, `*** Revisions :revise:`.
- Upgrade `C-c c l` capture templates:
  - `la` (**Announcement**): `TODO` state, `SCHEDULED:` date, `:announce:` tag, and delivery checklist (`- [ ] In class`, `- [ ] Posted on LMS`) or channel property (`class | LMS | both | email`).
  - `ld` (**Deadline**): `TODO` with `DEADLINE:`, `:deadline:` tag, under `* Deadlines`.
  - `ll` (**Lecture log / note**): Targets an existing lecture heading (defaulting to today's or the most recent lecture via a custom capture target function) to append to `*** Covered` or `*** Questions & Misconceptions`, instead of creating a disconnected datetree branch.
  - `lr` (**Revision**): Captures a `:revise:` `TODO` item tagged with scope (`:now:` vs. `:next:` offering) either under a chosen lecture's `*** Revisions` or top-level `* Revisions`, with an optional safe link back to the external lecture note.

**Verification**: Batch unit tests for course file scaffolding and capture target resolution; live test of all `C-c c l` templates and `org-columns` view.

---

### [x] Task 3: Semester Lecture Schedule Generator & Pacing/Slip Tools
Eliminate manual date entry when setting up a semester and handle real-world schedule drift cleanly.

- Implement `course-generate-schedule`:
  - Prompts for semester start date, end date, meeting days (e.g., `MWF`, `TR`, or custom weekday selection), and holiday/break date ranges (optionally read from a reusable `course-semester-holidays` `defcustom` or Org calendar list).
  - Generates numbered `* Lectures` headings (`** PLAN L01 — ...`) with `SCHEDULED:` timestamps on every valid class meeting day, skipping holidays/breaks.
- Implement `course-shift-lectures`:
  - When a lecture slips or a class is cancelled, shifts the lecture at point and all subsequent un-taught (`PLAN`/`READY`) lectures forward or backward by `N` meeting days along the course's weekday/holiday schedule.
  - Respects fixed-date milestones (e.g., headings tagged `:exam:` or with `:FIXED: t`) by skipping over them rather than silently moving an exam date.
- Store meeting schedule metadata (`:MEETING_DAYS:`, `:TERM_START:`, `:TERM_END:`) in the course's top property drawer so shifting commands do not re-prompt.

**Verification**: Pure-Elisp `emacs --batch` tests covering MWF/TR generation, holiday skipping, forward/backward shifting, and `:FIXED:` exam preservation.

---

## Phase 3 — External Lecture Notes & Daily Teaching Ergonomics

### [ ] Task 4: External Lecture Notes Bridge (`:NOTES_DIR:`)
Support keeping LaTeX/Org/PDF lecture notes outside the course tracking file without broken `%a` links or manual path hunting.

- Support `:NOTES_DIR:` on each course file (accepting absolute paths or paths relative to `my/cloud-storage` for macOS/Linux portability).
- Implement `course-open-notes`:
  - On a lecture heading with `:LECTURE_NOTES:`, follows that link directly.
  - Otherwise prompts from files in the course's `:NOTES_DIR:` (via `completing-read`), opens the selected file, and optionally saves the link to `:LECTURE_NOTES:`.
- Implement **context-aware course detection** during capture:
  - When invoking `C-c c l ...` from inside a course file, default to that course automatically.
  - When invoking `C-c c l ...` from inside an AUCTeX `.tex` buffer, Org notes file, or `pdf-view-mode` buffer residing under an active course's `:NOTES_DIR:`, auto-select that course and populate `:LECTURE_NOTES:` / `:SOURCE:` with an accurate Org link (avoiding bogus links from `mu4e` or `*scratch*`).

**Verification**: Batch tests for path-to-course matching (including macOS/Linux path expansion and symlink normalization via `file-truename`); live capture tests from AUCTeX, `pdf-view-mode`, and `*scratch*`.

---

### [ ] Task 5: Pre-Class Briefing, Revisions Review & Announcement Export
Turn stored course notes into actionable daily and end-of-semester views using built-in Org Agenda, `org-super-agenda`, `ox-md`, and `org-msg`.

- **Pre-Class Briefing (`course-briefing`)**:
  - Prompts for an active course (defaulting to current course buffer) and displays a focused view showing:
    1. Open announcements (`TODO` + `:announce:`),
    2. Carryover `Questions & Misconceptions` from the most recent `TAUGHT` lecture,
    3. Today's / next `PLAN`/`READY` lecture plan and `:LECTURE_NOTES:` link,
    4. Upcoming course deadlines (next 14 days).
- **Revisions Review agenda (`C-c a R` or via course menu)**:
  - `org-super-agenda` view of all open `:revise:` items across active courses, grouped by course and separated into `:now:` (fix this term) vs. `:next:` (fix before next offering).
- **Announcement Export helpers**:
  - `course-copy-announcement`: Exports the announcement subtree at point via `ox-md` (or plain text / HTML) directly to the kill ring for pasting into the college LMS.
  - `course-email-announcement`: Opens a pre-populated `org-msg` compose buffer in `mu4e` from the announcement at point (optionally using a `:COURSE_LIST:` property in the course file if desired, keeping addresses out of tracked config).

**Verification**: Live verification of `course-briefing`, `org-super-agenda` revision view, LMS Markdown copy output, and `org-msg` draft creation.

---

### [ ] Task 6: Course Command Palette (`transient`) & Keybindings
Provide a cohesive entry point comparable to `grading-menu` in `lisp/init-grading.el`.

- Implement `course-menu` using built-in `transient`:
  - Navigation: Open course (`o`), Pre-class briefing (`b`), Open lecture notes (`n`).
  - Capture: Announcement (`a`), Deadline (`d`), Lecture log (`l`), Revision (`r`).
  - Schedule & Maintenance: Generate schedule (`G`), Shift lectures (`s`), Copy/Email announcement (`c`/`m`), Review revisions (`R`), New course (`N`), Archive course (`A`).
- Confirm keybinding placement before wiring into global or Meow maps (per `AGENTS.md`):
  - Check claimed keys in `docs/architecture.md` and avoid Meow Keypad reserved lowercase `g`/`m` keys in any `SPC`-dispatched submap.
  - Candidate bindings to evaluate with the user: `SPC c` (unused in `my/meow-leader-map`) and/or `C-c C` / buffer-local `course-mode` bindings.

**Verification**: Live verification in Meow NORMAL/MOTION states and standard `C-c` bindings; confirm zero collisions with `org-agenda`, `org-capture`, `org-gtd`, `org-roam`, and `org-grader-mode`.

---

## Phase 4 — Cross-Semester Rollover & FERPA-Safe Grading Integration

### [ ] Task 7: Semester Rollover & Shared Learning Outcomes (Course -> Grading)
Close the feedback loop across semesters and eliminate duplicate Learning Outcome metadata between course files and gradebooks while strictly maintaining FERPA isolation.

- **Semester Rollover (`course-rollover`)**:
  - Creates a new semester course file seeded from a previous offering of the same course:
    - Copies `* Learning Outcomes`,
    - Copies the ordered lecture topic titles (reset to `PLAN` with old dates/logs stripped, ready for `course-generate-schedule`),
    - Carries forward all unresolved `:revise:` items (especially `:next:` items) into a `* Rollover Revisions` prep checklist,
    - Never carries forward old announcements, deadlines, or student-adjacent notes.
- **Shared Learning Outcome Definitions (One-Way: Course -> Grading)**:
  - Establish a clean format under `* Learning Outcomes` in course files (or a per-course `outcomes.org` compatible with `org-transclusion`).
  - Add an opt-in lookup in `lisp/init-grading.el` (e.g., via an inherited `:OUTCOMES_FILE:` or `:COURSE_FILE:` property on a gradebook) so `grading-outcome-summary` and per-student PDF feedback reports automatically resolve `LO` descriptions without manually maintaining `grading-outcome-descriptions` in every gradebook.
  - Enforce strict one-way data flow: gradebooks may read static LO descriptions from course files, while course files never store or read student names, scores, or feedback.
- **Multi-Assignment Gradebook Scoping (`lisp/init-grading.el`)**:
  - Extend the `:RUBRIC_FILE:` subtree-scoping pattern already used in `grading-sync-rubric` to `grading--records`, `grading--all-student-data`, `grading-export-all-students`, and `grading-export-csv` so a single course `gradebook.org` with multiple level-1 assignments scopes summaries and exports cleanly to the active assignment.
  - Revisit the `FIXME` in `grading-insert-report-blocks` (`grading-items` table width) by adding an optional compact/separate-buffer item-analysis view or truncating/abbreviating long criterion titles.

**Verification**: `emacs --batch` tests verifying rollover output (no stale dates/logs leaked), LO description resolution from a fixture file, and strict per-student/per-assignment scoping in `init-grading.el`.
