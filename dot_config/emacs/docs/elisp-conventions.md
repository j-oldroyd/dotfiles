# Emacs Lisp Conventions

## Module File Structure & File-Local Variables

All files in `lisp/` follow the standard Emacs Lisp file layout:

```elisp
;;; init-<name>.el --- Short description -*- no-byte-compile: t; lexical-binding: t; -*-

;;; Commentary:

;; Purpose and context for this module.

;;; Code:

...

(provide 'init-<name>)
;;; init-<name>.el ends here
```

- **Why `no-byte-compile: t`**: Top-level config files (`pre-early-init.el`, `post-early-init.el`, `pre-init.el`, `post-init.el`) and `lisp/init-*.el` set `no-byte-compile: t`. This pairs with `compile-angel` in `post-init.el`: third-party packages are byte/native-compiled automatically while init/config files avoid stale `.elc` files and `use-package` macro-expansion issues.
- **AUCTeX style files**: Files in `auctex-styles/` (such as `auctex-styles/zref-clever.el`) use `lexical-binding: t` without `no-byte-compile: t`.

---

## Naming, Docstrings & AI Attribution

- **Config-wide helpers & variables**: Prefix custom functions and variables with `my/` and place `defcustom` options in group `'my-config` (defined in `lisp/init-custom.el`).
- **Dedicated feature namespaces**: Self-contained features may define their own `defgroup` and package prefix—for example, `lisp/init-grading.el` uses `defgroup 'grading`, `grading-` for public commands/options, and `grading--` for internal helpers.
- **Docstrings & prose**:
  - First line must be a complete sentence summarizing the function/variable.
  - Refer to parameter names in ALL CAPS.
  - Use double spaces after sentences (`sentence-end-double-space` is `t` in `post-init.el`).
- **AI attribution markers**: Wrap AI-written or substantially rewritten Elisp blocks with `;; BEGIN_<AGENT>` and `;; END_<AGENT>` (for example, `;; BEGIN_GEMINI` / `;; END_GEMINI`), matching the existing `BEGIN_CLAUDE` and `BEGIN_GEMINI` markers in `post-init.el`, `lisp/init-custom.el`, `lisp/init-meow.el`, `lisp/init-org.el`, `lisp/init-notes.el`, `lisp/init-mail.el`, and `lisp/init-latex.el`.
- **Teaching explanations**: When introducing non-trivial Elisp (advice, hooks, keymap composition, macros, Org/AUCTeX internals), explain concisely in your reply how and why it works so the user can understand and maintain it.

---

## `use-package` & Elpaca Patterns

`pre-init.el` enables `elpaca-use-package-mode`, so `:ensure t` is the default behavior unless overridden.

- **Built-in Emacs libraries**: Always specify `:ensure nil` (e.g., `autorevert`, `recentf`, `savehist`, `saveplace`, `project`, `outline`, `eglot`, `server`, `elec-pair`, `which-key`, `sgml-mode`, `emacs`, `reftex`, `org-latex-preview`, `bib-mode`, `text-mode`, `vertico-directory`, `corfu-popupinfo`).
- **Startup-critical Elpaca packages**: Use `:ensure (:wait t)` only when later init code immediately depends on the Elpaca-installed version instead of Emacs's built-in copy (e.g., `org` in `lisp/init-org.el`).
- **Externally installed / non-MELPA packages**: Packages installed via system package managers or direct VCS without (M)ELPA support (e.g., `mu4e`, `nano-mu4e`) must set `:ensure nil :elpaca nil` alongside `:load-path` or `:vc`.
- **Rate-limited hosts**: When an upstream recipe defaults to a host with rate-limit issues (like Codeberg for `undo-fu` and `undo-fu-session` in `post-init.el`), pin an explicit mirror recipe such as `:ensure (:host github :repo "emacsmirror/undo-fu")`.
- **Hooks vs. abnormal `-functions` hooks**: `use-package`'s `:hook` keyword automatically appends `-hook` to the target symbol. For abnormal hooks ending in `-functions` (such as `TeX-after-compilation-finished-functions`, `org-export-before-parsing-functions`, or `completion-at-point-functions`), register handlers explicitly with `add-hook` inside `:init` or `:config`.
- **Option & keymap idioms**:
  - Prefer `:custom` or `setopt` for `defcustom` variables, and `setq` for plain `defvar`s.
  - Prefer `keymap-set` (Emacs 29+) when binding keys. For keymaps that are actively iterated on or referenced by composed keymaps (like `org-grader-mode-prefix-map`), declare `(defvar <map> (make-sparse-keymap) ...)` and populate it in place via `keymap-set` rather than `defvar-keymap` alone, so reloading the file updates bindings immediately in a running Emacs session without requiring a restart.
- **Lazy loading**: Prefer `:commands`, `:bind`, `:hook`, `:mode`, or `:defer t`. Reserve `:demand t` for packages needed immediately at startup (`compile-angel`, `ef-themes`, `easysession`, `org-gtd`).
- **Core & existing packages first**: Check whether built-in Emacs features or already-installed packages solve the task before adding a new package. If an existing package or Emacs core module can cover it, explain the trade-offs and confirm before adding a dependency or changing established keybindings.

---

## Cross-Platform & Safety Patterns

- **OS & binary guards**: Gate OS-specific settings with `(eq system-type 'darwin)` or `(eq system-type 'gnu/linux)` (plus `windows-nt` where appropriate), and check optional CLI tools with `(executable-find "...")` before relying on them.
- **Buffer-type hazards**: Do not assume `display-line-numbers-mode` or `global-hl-line-mode` is safe everywhere. In `lisp/init-docs.el`, `bugfix-display-line-numbers--turn-on` inhibits line numbers in `image-mode`, `docview-mode`, and `pdf-view-mode`, and `pdf-view-mode` disables `global-hl-line-mode` locally because it clashes with `pdf-view-roll-minor-mode`. Similarly, `mu4e-view-mode` disables line numbers so inline images render cleanly.
- **No secrets or PII in tracked files**: Add new personal path/email/identity options as `defcustom` declarations in `lisp/init-custom.el` (`:group 'my-config`). Any configuration derived from those values belongs inside `my/apply-custom-values` so it runs after `custom-file` is loaded.
- **FERPA isolation**: Keep student grading and advising outputs strictly scoped to individual subtrees or untracked workspace files (`feedback/`, `rubrics.org`, `org/roam/`). Never write student names, scores, or feedback into tracked config files or cross-student outputs.

---

## Verification with `emacs --batch`

Run verification from `/Users/jesseoldroyd/.local/share/chezmoi/dot_config/emacs` after any `.el` edit:

1. **Syntax & balanced-parenthesis check** (safe for any file; parses forms without evaluating them):

```sh
emacs --batch --eval '(progn (with-temp-buffer (insert-file-contents "lisp/init-foo.el") (check-parens) (goto-char (point-min)) (condition-case nil (while t (read (current-buffer))) (end-of-file nil))) (message "Syntax OK"))'
```

2. **Pure-Elisp module smoke test** (for modules whose dependencies are built into Emacs, e.g., `lisp/init-grading.el`):

```sh
emacs --batch -Q -L lisp -l org -l init-grading --eval '(message "Loaded init-grading cleanly")'
```

3. **Avoid creating `.elc` artifacts in the repo**: Do **not** run `byte-compile-file` on files inside the chezmoi source tree. To inspect compiler warnings without touching the repo, copy the file to `/tmp` or use `byte-compile-from-buffer` in `--batch`.
4. **Live verification**: Batch checks verify syntax and pure-Elisp logic, not Elpaca package loading, UI rendering, or Meow/AUCTeX keymap interactions. After `chezmoi apply`, note when a change should be tested in a live Emacs session.
