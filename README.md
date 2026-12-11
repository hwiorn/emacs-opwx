# emacs-opwx

**`emacs-opwx`** (`openwith-x`) is a pure Emacs Lisp, cross-platform external application launcher and file-association manager for Emacs. It works from **any buffer** (regular file buffers, Dired marked/cursor files, paths at point, or directories) across **macOS**, **Linux** (XDG Desktop, Flatpak, AppImage, Docker), and **Windows**.

- **Author:** Tim Lee `<hwiorn@gmail.com>`
- **Requires:** GNU Emacs 28.1+

## Screenshots

### Interactive Application Manager (`M-x opwx-apps`)
![opwx-apps tabulated-list UI](docs/images/opwx-apps.png)

### Grouped `completing-read` Picker (`M-x opwx-open-with`)
![opwx completing-read UI](docs/images/opwx-completing-read.png)

## Features

- **Universal Target Resolution:** Works outside Dired — automatically targets Dired marked/cursor files, `buffer-file-name`, filename at point, or `default-directory`.
- **Non-blocking Async Discovery & Persistent Cache:** Loads cached apps immediately from disk (`opwx-cache-file`) and refreshes OS app registries asynchronously in the background so Emacs never freezes.
- **Application Thumbnail Icons & Two-Tier Caching (`opwx-icon`):** Renders cached app thumbnail icons in both `completing-read` (via `affixation-function`, compatible with Vertico/Marginalia/default) and `*opwx-apps*` (`tabulated-list-mode`). Extracts thumbnails asynchronously with bounded concurrency into `~/.emacs.d/opwx/icons/` PNG cache + in-memory image cache, with automatic text fallback in terminal Emacs (`-nw`).
- **Dual Candidate Selection UI:**
  - `completing-read` (default, compatible with Vertico / Ivy / Helm) with grouped sections (`Default`, `Recommended`, `Actions`, `All Applications`).
  - Full-featured `*opwx-apps*` `tabulated-list-mode` buffer (`M-x opwx-apps`) with rich context actions (open, set/unset default, add/edit/delete custom & Docker entries, jump to `.desktop`/app path or target directory, copy command/path, filter, async refresh).
- **Hybrid Default Program Management:**
  - Persistent `opwx` defaults (`opwx-set-default` / `opwx-unset-default`) work immediately on all operating systems.
  - Async OS-level default assignment (`opwx-set-os-default`): `xdg-mime default` on Linux, `duti` on macOS, Windows Default Apps UI on Windows.
- **Cross-Platform Pure Elisp Core:**
  - **macOS:** LaunchServices (`lsregister -dump`), Spotlight (`mdls`), `file --mime-type -b`, `open -a`, `duti`.
  - **Linux:** Pure-Elisp `.desktop` parser (KDE/GNOME/Nautilus/Dolphin/XFCE), full Freedesktop `Exec` field-code expansion (`%f %F %u %U %c %k %%`), **Flatpak**, **AppImage**, and **Docker** host-directory bind-mounting.
  - **Windows:** Async PowerShell JSON registry discovery, `w32-shell-execute`, Windows Terminal / PowerShell / Explorer integration.
- **`find-file` Integration (`opwx-mode`):** Automatically opens matching files (via `opwx-associations` or your persistent `opwx` defaults) in external apps when visiting them with `find-file`, with `opwx-find-file-in-emacs` to bypass anytime.
- **TRAMP Remote File Support (`opwx-tramp`):** Seamlessly open remote files over TRAMP (`/ssh:...`, `/scp:...`, `/docker:...`, etc.) via local mirroring with automatic/manual sync-back (`:local-copy`), remote execution (`:remote-exec`), or interactive prompt (`:ask`), plus SSH terminal launch for remote directories.

## Installation & Setup

```sh
git clone https://github.com/hwiorn/emacs-opwx.git
```

```elisp
(add-to-list 'load-path "/path/to/emacs-opwx")
(require 'opwx)

;; Optional: automatically open configured files externally on `find-file'
(setq opwx-associations
      '(("\\.\\(mp4\\|mkv\\|avi\\)\\'" ("mpv" "%F"))
        ("\\.pdf\\'" :default)))
(opwx-mode 1)

;; Optional: TRAMP remote opening strategy (:local-copy, :remote-exec, or :ask)
(setq opwx-tramp-strategy :local-copy
      opwx-tramp-auto-sync t)

;; Optional: convenient keybindings in Dired
(add-hook 'dired-mode-hook #'opwx-dired-mode)
```

### Custom Apps & Opening Inside Emacs (`opwx-custom-apps`)

You can declaratively add custom external commands or **Emacs-internal handlers** (such as `pdf-view-mode`, `doc-view-mode`, `hexl-mode`, `eww-open-file`, or custom lambdas) so they appear alongside OS apps and can even be set as persistent defaults:

```elisp
(setq opwx-custom-apps
      '((:name "Emacs PDF View" :mode pdf-view-mode :types (".pdf"))
        (:name "Emacs Hexl"     :mode hexl-mode     :types (".*"))
        (:name "Emacs EWW"      :fn eww-open-file   :types (".html" ".htm"))
        (:name "Zathura"        :command ("zathura" "%F") :types (".pdf"))))
```

### Linux: AppImage & Docker Profiles

```elisp
;; Scan additional directories for executable *.AppImage files
(setq opwx-linux-appimage-directories
      '("~/Applications" "~/.local/bin" "~/AppImages"))

;; Define containerized Docker applications (host directory is auto-mounted)
(setq opwx-linux-docker-apps
      '((:name "LibreOffice (Docker)"
         :image "linuxserver/libreoffice:latest"
         :mount "/workspace"
         :types (".docx" ".xlsx" ".pptx")
         :gui t
         :command ("libreoffice"))))
```

## Commands

| Command | Description |
|---|---|
| `opwx-open` | Open target file(s) with persistent `opwx` default or OS default |
| `opwx-open-with` | Choose candidate app (`completing-read` or `*opwx-apps*` per `opwx-ui-style`) |
| `opwx-apps` | Open the interactive `*opwx-apps*` buffer |
| `opwx-open-with-command` | Open target file(s) with an arbitrary shell command |
| `opwx-set-default` | Set persistent `opwx` default for target file type |
| `opwx-unset-default` | Remove persistent `opwx` default for target file type |
| `opwx-set-os-default` | Set OS-level default application asynchronously |
| `opwx-open-directory` | Open target directory in OS file manager |
| `opwx-open-terminal` | Open target directory in external terminal |
| `opwx-trash` | Move target file(s) (single or multi-file) to OS Trash / Recycle Bin |
| `opwx-trash-undo` | Restore the most recently trashed file batch from OS Trash |
| `opwx-run-in-docker` | Run script file(s) (`.py`/`.js`/`.ts`/`.rb`/`.sh`/`.go` etc.) in Docker |
| `opwx-refresh-cache` | Refresh OS application cache asynchronously |
| `opwx-icon-clear-cache` | Clear in-memory and disk application thumbnail PNG cache |
| `opwx-mode` | Toggle `find-file` external-open interception |
| `opwx-find-file-in-emacs` | Visit a file in Emacs bypassing `opwx-mode` |
| `opwx-tramp-sync-back` | Upload modified local TRAMP mirror(s) back to remote |
| `opwx-tramp-cleanup` | Stop TRAMP file watchers and delete local mirror cache |

## `*opwx-apps*` Buffer Keybindings (Emacs vs Evil)

`*opwx-apps*` automatically adapts to **Emacs mode** (or Evil `emacs` state via `C-z`) and **Evil mode** (`normal`/`motion` state, preserving `j`/`k`/`gg`/`G`/`/`). Customize `opwx-apps-evil-initial-state` (`normal`, `motion`, or `emacs`).

| Action | Emacs mode | Evil (`normal` / `motion`) |
|---|---|---|
| Navigate / Search | `n` / `p` / `C-s` | `j` / `k` / `gg` / `G` / `/` |
| Open target file(s) with app at point | `RET` / `o` | `RET` / `o` |
| Set app at point as persistent `opwx` default | `d` | `d` |
| Set app at point as OS default (async) | `D` | `D` |
| Unset persistent `opwx` default | `u` | `u` |
| Add custom app / Docker app / Emacs handler | `a` / `A` / `E` | `a` / `A` / `E` |
| Edit app entry at point | `e` | `e` |
| Delete custom app entry at point | `k` / `x` | `x` / `X` |
| Jump to `.desktop` file or app directory | `j` / `f` | `gf` / `go` |
| Jump to target file's directory in Dired | `J` | `gd` / `gJ` |
| Copy app path or command | `w` | `y` / `Y` |
| Open target directory in terminal / file manager | `t` / `F` | `t` / `F` |
| Move target file(s) to OS Trash / Undo Trash | `T` / `U` | `T` / `U` |
| Filter apps / Clear filter | `/` / `c` | `f` / `c` |
| Sync modified TRAMP local mirror(s) back | `S` | `S` |
| Refresh application cache asynchronously | `g` | `gr` |
| Quit window | `q` | `q` / `ZQ` |

## Testing & Verification

```sh
make test
make compile
make clean
```
