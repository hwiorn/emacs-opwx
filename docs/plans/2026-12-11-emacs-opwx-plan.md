# Implementation Plan: emacs-opwx

- **Goal:** Modernize and complete `emacs-dired-openwith` into `emacs-opwx` (`Author: Tim Lee <hwiorn@gmail.com>`), a pure-Elisp, cross-platform (macOS, Linux with Flatpak/AppImage/Docker, Windows), non-blocking external file opener for all Emacs buffers with `completing-read` + rich `*opwx-apps*` tabulated-list UI, hybrid persistent/OS default management, caching, and `find-file` (`opwx-mode`) integration.
- **Tech Stack:** GNU Emacs Lisp (`lexical-binding: t`, `Emacs >= 28.1`, `cl-lib`, `seq`, `subr-x`, `json`, `tabulated-list`, `ert`).
- **Contract:** [2026-12-11-emacs-opwx.allium](file:///Users/gglee/emacs-dired-openwith/docs/requirements/2026-12-11-emacs-opwx.allium)

## File Map

| File | Responsibility |
|---|---|
| `opwx-core.el` | `opwx-app` struct, target resolution, persistent config/cache, async process runner, detached launcher |
| `opwx-backend.el` | OS backend interface, dispatch, candidate ranking, hybrid default resolution |
| `opwx-macos.el` | macOS `lsregister` parser, `mdls`/`file`, `open`, `duti` async default setter |
| `opwx-linux.el` | Pure-Elisp `.desktop` parser, Exec expansion, Flatpak, AppImage, Docker profiles, `xdg-open`/`xdg-mime` |
| `opwx-windows.el` | PowerShell JSON registry discovery, `w32-shell-execute`, Explorer/terminal, default-apps UI |
| `opwx-ui.el` | `completing-read` picker + `*opwx-apps*` `tabulated-list-mode` with full context actions |
| `opwx-mode.el` | `opwx-mode` (`find-file` handler interception + bypass helper) |
| `opwx-dired.el` | Optional `opwx-dired-mode` keybindings |
| `opwx.el` | Main package entrypoint, public autoloaded commands, package metadata |
| `test/test-helper.el` | ERT load-path & fixture helpers |
| `test/opwx-test.el` | Comprehensive ERT unit tests (core, cache, defaults, macOS/Linux/Windows parsers & launchers, UI, `opwx-mode`) |
| `README.md` | Full usage, configuration, keybindings, and platform documentation |

## Execution Order (TDD: RED -> GREEN -> REFACTOR)

1. **Core, Cache, Defaults & Backend Dispatch:** Write failing ERT tests for `opwx-core` & `opwx-backend` -> implement `opwx-core.el` and `opwx-backend.el` -> verify green.
2. **OS Backends (macOS, Linux + Flatpak/AppImage/Docker, Windows):** Write failing ERT tests for all 3 backend parsers, Exec expansion, Docker argv mounting, AppImage/Flatpak discovery, macOS `lsregister` multi-claim parsing, Windows JSON registry parsing -> implement `opwx-macos.el`, `opwx-linux.el`, `opwx-windows.el` -> verify green.
3. **UI (`completing-read` + `*opwx-apps*`), `opwx-mode`, `opwx-dired`, `opwx.el`:** Write failing ERT tests for tabulated-list context actions (add, edit, delete, set/unset default, jump, filter), `opwx-mode` find-file interception, and main commands -> implement `opwx-ui.el`, `opwx-mode.el`, `opwx-dired.el`, `opwx.el` -> verify green.
4. **Cleanup & Docs:** Remove legacy `dired-openwith*.el`, `opener/*`, `list-desktop.ps1`, `Cask` (or update), write `README.md`.
5. **Verification & Review:** Run full `emacs --batch` ERT suite + strict byte-compilation (`byte-compile-error-on-warn t`) across all `.el` files, then run 3-lens completion review.
