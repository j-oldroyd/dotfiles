# Agent Guidelines for Jesse's Emacs Configuration

## Project Overview & Context

This repository holds a personal GNU Emacs (31+) configuration tailored for a mathematics professor at a small liberal arts college (SLAC). Daily workflows center on teaching (LaTeX notes, assignments, exams, course tracking, rubric-based grading, and learning-outcome assessment), student advising, faculty/committee service, academic email, and focused mathematics research.

Core stack:
- **Base & packaging**: `minimal-emacs.d` (`early-init.el`, `init.el`), Elpaca (`elpaca-use-package-mode`), and `compile-angel`.
- **Modal editing & UI**: Meow + `meow-tree-sitter`, Vertico, Orderless, Marginalia, Embark, Consult, Corfu + Cape, `ef-themes`.
- **Academic authoring**: AUCTeX, CDLaTeX + YASnippet, RefTeX (`zref-clever`), PDF Tools + SyncTeX, `sage-shell-mode`, `lean4-mode`.
- **Notes, tasks & mail**: Org mode, `org-gtd`, `org-roam`, Citar + `org-cite`, `mu4e` + `org-msg`.
- **Deployment**: Tracked via chezmoi at `~/.local/share/chezmoi/dot_config/emacs` and deployed to `~/.config/emacs/`.

---

## Hard Rules (Always Follow)

1. **Do not edit `early-init.el` or `init.el`**: Both are upstream `minimal-emacs.d` files. Put changes in `pre-early-init.el`, `post-early-init.el`, `pre-init.el`, `post-init.el`, `lisp/init-*.el`, or `auctex-styles/*.el`.
2. **Use Elpaca, not `package.el`**: `minimal-emacs-package-initialize-and-refresh` is `nil`.
   - Built-in Emacs libraries must use `:ensure nil`.
   - Externally installed packages not on (M)ELPA (e.g., `mu4e`, `nano-mu4e`) must use `:ensure nil :elpaca nil` with `:load-path` or `:vc`.
3. **Keep `config.org` untouched unless asked**: Treat `AGENTS.md` and `docs/*.md` as the agent guidelines and reference documentation; leave `config.org` as the user's personal notes.
4. **Protect privacy & secrets**: Never hardcode personal email addresses, machine-specific user paths, or credentials in tracked files.
   - Declare personal configuration variables via `defcustom` in `lisp/init-custom.el` (`:group 'my-config`).
   - Actual values live in untracked `custom.el`. Settings that depend on those values belong in `my/apply-custom-values`.
   - Credentials belong in `~/.authinfo.gpg`.
5. **Enforce FERPA & student data isolation**: In grading, advising, and course code (`lisp/init-grading.el`, `lisp/init-courses.el`, `lisp/init-org.el`, `lisp/init-notes.el`), never leak one student's scores, feedback, or PII into another student's report, tracked repository files, or shared buffers/logs. Per-student exports must read exclusively from that student's subtree.
6. **Preserve macOS (`darwin`) and Linux/WSL (`gnu/linux`) compatibility**: Guard OS-specific tools, paths, and packages (`ghostel`, `/opt/homebrew/bin/gs`, `msmtp`, `gls`, Syncthing/Google Drive paths) with `(eq system-type 'darwin)` / `(eq system-type 'gnu/linux)` or `executable-find`.
7. **Account for chezmoi deployment**: Edits here only take effect in `~/.config/emacs/` after `chezmoi apply`. When adding new non-Emacs repository files, remind the user if they should be excluded from deployment via `~/.local/share/chezmoi/.chezmoiignore` (using target paths such as `.config/emacs/AGENTS.md` and `.config/emacs/docs/**`).

---

## Collaboration & Verification Habits

- **Wrap AI-written Elisp in attribution comments**: Enclose AI-authored or substantially rewritten Elisp blocks with `;; BEGIN_<AGENT>` and `;; END_<AGENT>` (e.g., `;; BEGIN_GEMINI` / `;; END_GEMINI`), matching the existing `BEGIN_CLAUDE` / `BEGIN_GEMINI` markers in the codebase.
- **Explain non-trivial Elisp concisely**: When writing or modifying non-obvious Elisp (advice, hooks, keymaps, macros, Org/AUCTeX internals), briefly explain how and why it works so the user can learn from and maintain it.
- **Prefer Emacs core & existing packages**: Before adding a new package or altering Meow/Emacs keybindings, check whether Emacs built-ins or an already-configured package can accomplish the task. Only propose trade-offs when the task can be solved with existing packages or Emacs core modules, or when changing established keybindings—confirm before introducing a new dependency or overriding bindings.
- **Verify edits with `emacs --batch`**: Before finishing any `.el` change, run syntax/balanced-parenthesis checks (and pure-Elisp smoke tests where feasible) via `emacs --batch`, without leaving stray `.elc` files in the repo. See [elisp-conventions.md](docs/elisp-conventions.md) for the exact commands.
- **Log substantial changes in `docs/changelog.md`**: After meaningful feature, workflow, or keybinding changes, append a concise dated entry to [docs/changelog.md](docs/changelog.md) and keep [docs/workflows.md](docs/workflows.md) and [docs/architecture.md](docs/architecture.md) in sync.
- **Author clean, attributed Git commits**: After verification passes and documentation is updated, commit task changes using a concise, descriptive message ending with an `Assisted-by: <Agent> (<Model>)` trailer (e.g., `Assisted-by: Antigravity (Gemini)`). Stage only the specific files touched for the current task (never `git add -A`, since `.git` lives in the parent chezmoi repository), and never push unless explicitly asked.

---

## Reference Documentation (Read on Demand)

- [docs/architecture.md](docs/architecture.md): Read when modifying init order, module wiring, paths (`var/` vs config root), Meow/global keybindings, or debugging cross-module interactions.
- [docs/elisp-conventions.md](docs/elisp-conventions.md): Read before writing or editing `.el` files for file headers, `use-package`/Elpaca idioms, cross-platform patterns, and `emacs --batch` verification commands.
- [docs/workflows.md](docs/workflows.md): Read when working on domain features—AUCTeX/CDLaTeX/PDF Tools, Org-mode/GTD, rubric grading, Org-roam/Citar, Lean 4, or `mu4e`/`org-msg`.
- [docs/changelog.md](docs/changelog.md): Chronological log of notable configuration changes, rationale, and new commands/options.
