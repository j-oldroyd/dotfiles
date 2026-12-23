# Architecture & Module Map

## Directory Layout & Path Variables

- **Chezmoi source directory**: `~/.local/share/chezmoi/dot_config/emacs`
- **Deployed Emacs config directory**: `~/.config/emacs/` (after running `chezmoi apply`)

There is an important distinction between the two Emacs directory variables:

- `minimal-emacs-user-directory`: Points to the config root (`~/.config/emacs/`). Used for config files, `lisp/`, and `auctex-styles/` (via `(expand-file-name "auctex-styles" minimal-emacs-user-directory)` in `lisp/init-latex.el`).
- `user-emacs-directory`: Redirected in `pre-early-init.el` to `(expand-file-name "var/" minimal-emacs-user-directory)` (`~/.config/emacs/var/`) to keep generated state out of the config root. Elpaca (`elpaca/`), `elpa/`, `.cache/treemacs-persist`, and `abbrev_defs` all live under `var/`.
- `my/init-directory`: Set in `post-init.el` to `(expand-file-name "lisp" "~/.config/emacs")` and added to `load-path`.

---

## Initialization & Load Order

### Startup Sequence

1. **`early-init.el`** (upstream `minimal-emacs.d` — do not edit)
   - Loads `pre-early-init.el`: sets `minimal-emacs-ui-features`, redirects `user-emacs-directory` to `var/`, and sets `minimal-emacs-package-initialize-and-refresh` to `nil` so `package.el` does not run.
   - Applies `minimal-emacs.d` GC, file-name-handler, and UI startup optimizations.
   - Loads `post-early-init.el`: sets `(prefer-coding-system 'utf-8-unix)` on `windows-nt` and `gnu/linux`.
2. **`init.el`** (upstream `minimal-emacs.d` — do not edit)
   - Loads `pre-init.el`: bootstraps Elpaca (`0.12`), enables `elpaca-no-symlink-mode` on Windows, activates `elpaca-use-package-mode`, and defines `my/cloud-storage` and `my/sync-directory`.
   - Applies `minimal-emacs.d` core defaults (scratch buffer, auth sources `~/.authinfo.gpg`, `enable-local-eval nil`, etc.).
   - Loads `post-init.el`.
   - Defines `tab-bar-transient` (`C-c C-t`) via built-in `transient`.
3. **`post-init.el`**
   - **`compile-angel` must stay at the very top**, before any other `use-package` declarations. The six top-level init files (`/init.el`, `/early-init.el`, `/pre-init.el`, `/post-init.el`, `/pre-early-init.el`, `/post-early-init.el`) are pushed onto `compile-angel-excluded-files`, and `(compile-angel-on-load-mode 1)` compiles loaded packages.
   - Core packages follow (auto-revert, recentf/savehist/saveplace, modeline, Corfu/Cape, Vertico/Orderless/Marginalia/Embark/Consult, undo-fu/vundo, `ef-themes`, `easysession`, folding via `kirigami`/`outline`/`outline-indent`/`treesit-fold`, formatting, `dumb-jump`, writing tools, `yasnippet`, Eglot, `treemacs`, `helpful`, Elisp helpers, `magit`, `flash`).
   - Loads `lisp/` modules individually with `require`.

### `custom-file` Sequence in `post-init.el`

Order is strict when loading `lisp/init-custom.el`:
1. `(require 'init-custom)` — defines `defcustom` declarations in group `my-config`.
2. `(when (file-exists-p custom-file) (load custom-file 'noerror 'nomessage))` — loads untracked machine-local values.
3. `(my/apply-custom-values)` — applies settings that depend on values populated by `custom.el` (such as `user-mail-address`).

### `lisp/` Module Load Order

`post-init.el` requires modules in this exact sequence:

`init-custom` → `init-meow` → `init-term` → `init-window` → `init-org` → `init-notes` → `init-mail` → `init-docs` → `init-latex` → `init-lean` → `init-grading`

---

## Module Map

| File | Responsibility | Core Packages & Symbols |
| :--- | :--- | :--- |
| `lisp/init-custom.el` | Untracked identity/path `defcustom`s and post-custom hookup | `my-config` group, `my/bibliography-file`, `my/mu4e-path`, `my/professional-email`, `my/semi-professional-email`, `my/personal-email`, `my/mail-names`, `my/apply-custom-values` |
| `lisp/init-meow.el` | Modal editing, custom leader map, window map, mode state defaults | `meow`, `meow-tree-sitter`, `my/meow-leader-map`, `my/window-map` |
| `lisp/init-term.el` | Terminal emulation (macOS only) | `ghostel`, `consult-ghostel`, `my/ghostel-send-C-k-and-kill` |
| `lisp/init-window.el` | Home-row window jumping and deletion | `ace-window` |
| `lisp/init-org.el` | Org core, GTD, agenda dashboards, course tracking, legacy grading, Org math/Babel | `org`, `org-modern`, `org-latex-preview`, `org-transclusion`, `org-gtd`, `org-edna`, `org-super-agenda`, `ob-sagemath`, `my/new-course`, `my/course-file`, `my/quail-skip-in-org-math`, legacy `my/org-grading-*` / `my/grading-*` |
| `lisp/init-notes.el` | Zettelkasten notes, dailies, bibliography, document notes | `org-roam`, `org-roam-ui`, `org-noter`, `djvu`, `bib-mode`, `citar`, `citar-org-roam`, `citar-embark`, `oc-csl`, `my/meeting-person-link`, `my/org-roam-update-metadata` |
| `lisp/init-mail.el` | Multi-account email, Org-authored HTML email, `format=flowed` | `mu4e`, `nano-mu4e`, `smtpmail`, `org-msg`, `messages-are-flowing`, `my/org-export-format-timestamps` |
| `lisp/init-docs.el` | PDF and EPUB viewing | `pdf-tools` (`pdf-view-roll-minor-mode`), `pdf-meta-edit`, `nov`, `bugfix-display-line-numbers--turn-on` |
| `lisp/init-latex.el` | Mathematical LaTeX authoring, snippets, SyncTeX, SageTeX | `auctex`, `reftex`, `cdlatex`, `yasnippet`, `latexdiff`, `sage-shell-mode`, `my/TeX-error-delete-window` |
| `lisp/init-lean.el` | Lean 4 theorem prover support | `lean4-mode` |
| `lisp/init-grading.el` | Rubric-based Org grading, LO assessment, isolated PDF feedback export, CSV export | `grading` group, `grading-menu`, `grading-sync-rubric`, `grading-add-rubric-item`, `grading-add-student`, `grading-add-roster`, `grading-outcome-summary`, `grading-item-analysis`, `grading-student-summary`, `grading-export-student`, `grading-export-all-students`, `grading-export-csv`, `org-grader-mode` |
| `auctex-styles/zref-clever.el` | Private AUCTeX style hook for `zref-clever` | `\zcref`, `\zcpageref`, `\zcsetup`, `\zcRefTypeSetup`, `\zcLanguageSetup` |

---

## Keybinding & Meow Architecture

### Meow Leader & Mode Setup (`lisp/init-meow.el`)

- **Custom leader map**: `meow-keypad-leader-dispatch` is set to `my/meow-leader-map`, and `(alist-get 'leader meow-keymap-alist)` is updated to `my/meow-leader-map`. Because `SPC` dispatches to `my/meow-leader-map` directly, `SPC <key>` **does not** fall back to `C-c <key>`.
- **Leader bindings (`SPC`)**:
  - `b` `consult-buffer`, `B` `ibuffer`, `e` `mu4e`, `i` `cape-prefix-map` (loaded after `cape`), `k` `"H-k"`, `p` `project-prefix-map`, `r` `consult-ripgrep`, `s` `isearch-forward`, `t` `ghostel-project`, `v` `magit-status`, `w` `my/window-map`, `0–9` `meow-digit-argument`, `/` `meow-keypad-describe-key` (overrides the earlier `"H-/"` entry), `?` `meow-cheatsheet`.
- **Window map (`SPC w`, `my/window-map`)**: Inherits from `window-prefix-map` and adds `h/j/k/l` (`windmove-*`) and `H/J/K/L` (`windmove-swap-states-*`).
- **Buffer-local leader overlay pattern**: `org-grader-mode` in `lisp/init-grading.el` layers buffer-local bindings onto the global leader using `make-composed-keymap` (binding `"a"` to `org-grader-mode-prefix-map`) and sets buffer-local `meow-keypad-leader-dispatch` (or `meow-keymap-alist`), cleaning them up with `kill-local-variable` when disabled.
- **Avoid Keypad modifier prefixes in `SPC` sub-keymaps**: Meow Keypad intercepts lowercase `g` (`meow-keypad-ctrl-meta-prefix`, `C-M-`), lowercase `m` (`meow-keypad-meta-prefix`, `M-`), and `SPC` (`meow-keypad-literal-prefix`) on every keystroke inside Keypad state. Never bind lowercase `g` or `m` as the primary key in any keymap dispatched under `SPC` (use safe keys such as `.` for transient menus or uppercase `G` instead).
- **Custom Meow things**:
  - `?a` → `angle` (`<` `>`)
  - `?m` → `inline-math` (`\(` `\)`)
- **Mode-specific default Meow states**:
  - `insert`: `Custom-mode`, `mu4e-main-mode`, `magit-status-mode`, `vundo-mode`
  - `motion`: `mu4e-view-mode`
  - `normal`: `magit-log-mode`
- **Notable Meow NORMAL keys**: `f` `flash-jump`, `F` `avy-goto-symbol-1`, `u`/`U` `undo-fu-only-undo`/`redo`, `V` `vundo`, `/` `consult-line`, `<tab>` `kirigami-toggle-fold`, `<backtab>` `my/kirigami-toggle-folds`, `|` `paredit-splice-sexp`, `@` `paredit-raise-sexp`.

### Claimed Global Keybindings & Prefixes

Check this list before introducing new bindings to avoid collisions:

- **`C-c` prefixes & commands**:
  - `C-c a`: `org-agenda` globally; overridden locally by `org-grader-mode-prefix-map` (`.`/`G`/`g` `grading-menu`, `f`/`z`/`s`/`x` scoring, `n`/`p`/`u`/`N`/`P` navigation, `i`/`c` comments, `a`/`A`/`+`/`S`/`R`/`o`/`B`/`C`/`e`/`E` rubric/report/export; under Meow's `SPC a`, use `.` or `G` for `grading-menu` because Keypad reserves lowercase `?g` for `C-M-`) when `org-grader-mode` is active.
  - `C-c b`: `org-switchb`
  - `C-c c`: `org-capture` globally (also `org-gtd-organize` in `org-gtd-clarify-mode-map`)
  - `C-c d`: `org-gtd` (`c`, `e`, `p`, `m`, `n`, `r`, `s`)
  - `C-c l`: `org-store-link`
  - `C-c M`: `mu4e`
  - `C-c n`: `org-roam` / `citar` (`l`, `f`, `g`, `i`, `c`, `j`, `b`, `u`)
  - `C-c p`: `cape-prefix-map`
  - `C-c s`: `easysession` globally (`sl`, `ss`, `sL`, `sr`, `sR`, `su`, `sd`); `sage-shell-sagetex` in `LaTeX-mode-map` (`c`, `C`, `r`, `R`, `l`, `L`)
  - `C-c z`: `kirigami` (`o`, `O`, `r`, `c`, `m`, `a`)
  - `C-c C-t`: `tab-bar-transient`
  - `C-c C-w g` / `C-c C-w r`: `writegood-grade-level` / `writegood-reading-ease`
  - `C-c M-x`, `C-c h`, `C-c k`, `C-c m`, `C-c i`: `consult` commands
  - `C-c M-i`: `format-all-buffer`
  - Mode-local `C-c`: `C-c C-g ...` in `org-msg-edit-mode-map`, `C-c C-z` in `LaTeX-mode-map` (`sage-shell-edit:pop-to-process-buffer`), `C-c .` in `org-agenda-mode-map` (`org-gtd-agenda-transient`), `C-c h` in `ghostel-semi-char-mode-map` (`consult-ghostel-history`).
- **`C-x` & `M-` bindings**:
  - `C-x g`: `magit-status`; `C-x m`: `ghostel` / `consult-ghostel`; `C-x t ...`: `treemacs` (and `C-x t b` `consult-buffer-other-tab`); `C-x b/4b/5b/tb/rb/pb` and `C-x M-:`: `consult`.
  - `M-0`: `treemacs-select-window`; `M-o` / `M-O`: `ace-window` / `ace-delete-window`; `M-$` / `C-M-$`: `jinx-correct` / `jinx-languages`; `M-g ...` / `M-s ...`: `consult` (`M-g g` is `pdf-view-goto-page` in `pdf-view-mode-map`).
- **Other global keys**:
  - `C-z` / `C-S-z`: `undo-fu-only-undo` / `undo-fu-only-redo` (`C-z` is unset from `suspend-frame`)
  - `C-.` / `C-;` / `C-h B`: `embark-act` / `embark-dwim` / `embark-bindings`
  - `<f5>` / `C-<f5>` / `M-<f5>`: `modus-themes-rotate` / `modus-themes-select` / `modus-themes-load-random`

---

## Known Architectural Quirks & Active Transitions

1. **Coexisting grading implementations**: `lisp/init-org.el` still contains older checkbox-based grading helpers (`my/org-grading-calculate-score`, `org-dblock-write:grading-score`, `my/org-grading-broadcast-item`, `my/grading-generate-summary-report`, `my/grading-distribution-histogram`, `my/grading-master-report`) alongside the newer rubric/property-based `lisp/init-grading.el`. Keep the legacy helpers intact unless asked to retire them.
2. **`org-todo-keywords` override**: `org-todo-keywords` is declared in `org`'s `:custom` block in `lisp/init-org.el`, then overridden by `org-gtd`'s `:custom` block (`TODO(T)`, `NEXT(N)`, `WAIT(W)`, `DONE(D)`, `CNCL(C)`). `org-gtd`'s states win at runtime.
3. **Cloud/sync paths split across files**: `my/cloud-storage` (`~/Google Drive`) and `my/sync-directory` (`~/Sync`) are defined in `pre-init.el` with macOS defaults, whereas `lisp/init-org.el` branches directly on `system-type` for `org-agenda-files`, `org-default-notes-file`, and `org-gtd-directory`.
4. **Open `FIXME` in `lisp/init-latex.el`**: `my/sage-shell-sagetex-tex-master-maybe` quotes `TeX-master` when it is a string, and there is a commented-out `:filter-return #'shell-quote-argument` advice with a `FIXME` note about double-quoting paths containing spaces.
5. **Linux mail context matcher in `lisp/init-mail.el`**: In the `gnu/linux` branch of `mu4e-contexts`, both `wvwc-mail` and `math-gmail` currently check `(string-prefix-p "/gmail" ...)` in `:match-func` while setting maildir variables under `/wvwc-mail/...` and `/math-gmail/...`—keep this in mind if troubleshooting Linux `mu4e` context matching.
