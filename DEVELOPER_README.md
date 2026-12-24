# Aureus Developer Guide & Spec

## Quick Start

Start with `_developer/_dev-setup.sh` to prepare the dev directories, backups, and initial artifacts, then use `_developer/_dev-config.sh` to pin your target and run `_developer/_dev-install-aureus.sh`.

The dev tooling builds on top of the main installer rather than replacing it – extracting from it and depending on it. You can work in those two tracks in **isolation** (purely testing with the dev tools) or in **parallel** (staging deployments, seeding testers, or keeping a side-by-side baseline for comparison).

Think of the layout as a three-tier stack:
- **Top tier (support & recovery files)**: Snapshots, offloaded blocks, quarantined archives, backups, salvage extracts, and timestamped naming conventions (*quasi-metadata*).
- **Middle tier (dev tooling)**: `_dev-setup.sh`, `_dev-config.sh`, and `_dev-install-aureus.sh` – peer scripts that extract from, configure, and coordinate with the main installer – along with the hidden config files (`.aureus-dev.conf` and `.aureus-dev(default).conf`) stored beside them.
- **Base tier (assets & installers)**: JS/CSS theme assets and the self-contained `install-aureus.sh` and `uninstall-aureus.sh` scripts.

Built for modularity to keep drift low, syncing and recovery are non-destructive where possible – and guarded with snapshots, offloads, and quarantine moves when a write is unavoidable. Both the custom code (the author's, or yours as a tester, contributor or forker) and the original `draw.io` baseline are archived whenever automated actions are performed so recovery stays practical, requiring just a single command or a few standard filesystem operations to get back to a working app even if an experimental theme breaks it, and to the official release update track from the draw.io team.

1. **Bootstrap**: Run `_developer/_dev-setup.sh`.
2. **Pin & verify**: Run `_developer/_dev-config.sh`, lock the dev `draw.io.app` target (`3`), and confirm `AUREUS_STOCK_ASAR` is in place.
3. **Install for dev**: Run `_developer/_dev-install-aureus.sh` against your pinned target.
4. **Recover**: Revert the live core (`7`) or rebuild the stock ASAR (`10`) instead of editing production files by hand.

### Pitfalls to Watch
- **Pinned targets mask discovery bugs**: `AUREUS_TARGET_APP_DEMO` and `AUREUS_TARGET_APP_DEV` override bundle detection; clear or re-pin after moving `.app` copies.
- **`AUREUS_DEV_GUARD_ACK=1` silences guard prompts**: Flip it back to `0` (`4`) when you want warnings visible.
- **Dev-target segregation in `install-aureus.sh`**: Patching a bundle assigned to `AUREUS_TARGET_APP_DEV` is blocked unless `AUREUS_ALLOW_DEV_OVERRIDE=1` is set in an interactive shell and you type `override` (which also skips auto-pinning `AUREUS_TARGET_APP_DEMO`).
- **Clean-bundle exclusion in `uninstall-aureus.sh`**: Clean, Apple-signed bundles are excluded during candidate discovery; passing an explicit path still warns and requires confirmation.
- **Sync policy vs. local edits**: `always_from_installer` is one-way and can overwrite uncommitted changes in `aureus-patch-core.sh` after snapshotting.
- **Rewriting `install-aureus.sh`**: Option `8` (`Repair installer`) modifies `PATCH_CORE` in place; check the offloaded block first.

### Side-by-Side Versions (Developer Note)
- **Single active instance**: `draw.io` Desktop does not reliably support running two different versions at the same time on macOS (shared `CFBundleIdentifier` `com.jgraph.drawio.desktop`, single-instance behavior, and shared profile/storage state). Run only one version at a time.
- **No bundle-rename workaround in scripts**: Appending versions to `.app` names (e.g., `draw.io-32.8.8.app`) is intentionally unsupported by discovery/pinning (`install-aureus.sh`, `uninstall-aureus.sh`, `_dev-config.sh`, `_dev-setup.sh`).
- **Switching versions cleanly**: Quit `draw.io` (`Cmd+Q`) before switching targets, running `_dev-setup.sh`, or updating pins in `_dev-config.sh`.

---

## Practical Workflows

### Clean Dev Setup & Pinning
1. Run `_dev-setup.sh` to stage harness files and baseline backups.
2. Run `_dev-config.sh` to seed `.aureus-dev.conf` if needed.
3. Select `3` (`Lock dev app`) to bind `AUREUS_TARGET_APP_DEV` and pick up `AUREUS_STOCK_ASAR` if present.
4. Check the landing status block, then run `_dev-install-aureus.sh`.

### Testing a Theme Patch or Custom Core
1. Check sync mode (`5`) so you know whether a later sync will overwrite work.
2. Select `9` (`Load custom core`) to snapshot the live core and load the variant.
3. Test and diff; if it breaks, select `7` (`Revert live core`) to roll back while keeping the snapshot.

### Resolving Drift Between `install-aureus.sh` and the Live Core
- **Live core stale or broken**: Set mode (`5`) and run `6` (`Sync live core`), or revert (`7`).
- **`PATCH_CORE` block damaged in `install-aureus.sh`**: Run `8` (`Repair installer`) after confirming, then inspect the offloaded block.

### Recovering a Bad ASAR Baseline
1. Confirm `aureus-app.asar.stock` is suspect or corrupted.
2. Run `10` (`Rebuild stock ASAR`) to quarantine the suspect archive and rebuild from backup.

### Demo & Guard Checks
- Pin `AUREUS_TARGET_APP_DEMO` (`1`) for isolated repros; clear (`2`) to re-test discovery and guards.
- Toggle `AUREUS_DEV_GUARD_ACK` (`4`) back to `0` when you want guard prompts back.

---

## Troubleshooting & Safety Checks

- **Corrupt `.aureus-dev.conf`**: `ensure_live_config` checks syntax with `bash -n` and quarantines bad files as `.aureus-dev.conf.broken.<ts>` plus a `.salvage.txt` extract.
- **Before deleting artifacts**: Review snapshots, offloaded `PATCH_CORE` blocks, and quarantined ASAR files to separate installer regressions from local edits.
- **Escalation**: Call `_dev-setup.sh` directly when you need flags, paths, or dry-run checks beyond the menu prompts.

---

## Technical Reference (Spec)

### Architecture & Priority Order
- **`_developer/_dev-setup.sh`**: Foundational bootstrap and recovery engine. Prepares support directories, stages artifacts, keeps backup anchors for app/core restoration, and runs snapshots, quarantines, offloads, and baseline repairs.
- **`_developer/_dev-config.sh`**: Interactive menu and CLI wrapper managing `_developer/.aureus-dev.conf` (seeding, `bash -n` validation, quarantine) and delegating mutations to `_dev-setup.sh`.
- **`_developer/_dev-install-aureus.sh`**: Dev-mode installer honoring `AUREUS_TARGET_APP_DEV` and `AUREUS_STOCK_ASAR`.
- **`install-aureus.sh`**: Self-contained installer carrying the embedded `PATCH_CORE` block and single launch header.
- **`uninstall-aureus.sh`**: Self-contained uninstaller with Apple-signed candidate filtering, dev-config pin gating, and two-stage backup verification.

### How the Patcher Works (Base Architecture)

Under the hood, Aureus is a theme-injection engine built on top of draw.io's **Fusion** (`geSimpleModern`) architecture. Both `install-aureus.sh` and the extracted `aureus-patch-core.sh` run the same pipeline:

- **Isolated CSS Scope (`aureus.css`):** All styling rules are gated under `body.geEditor.geSimpleModern.geAureus` and drive draw.io's native semantic tokens (`--sm-surface`, `--sm-accent`, `--sm-border`, `--sm-text`, etc.) via `light-dark()`, so swapping palettes, typography, or corner radii requires zero changes to core editor markup.
- **Reusable ASAR Patcher (`PATCH_CORE`):** Extracts `app.asar`, registers custom theme entries in draw.io's native Theme menu, injects Aureus-gated View-menu toggles and debounced `appMenu` refresh hooks in `ElectronApp.js`, injects `aureus.css` and `aureus.js`, and recomputes Electron's SHA-256 block integrity hashes automatically.
- **Modular Era & Platform Hooks (`aureus.js`):** Separates OS/preference detection (`geAureusTahoe` / `geAureusGoldenGate`), live system accent synchronisation, and custom scrollbar/menu behaviours into self-contained blocks that can be extended for additional OS targets or platform-specific layouts.
- **Ad-Hoc Signing & Gatekeeper:** After repacking `app.asar`, the scripts run `codesign --force --deep --sign -` without stripping `com.apple.quarantine`. Because the bundle was downloaded from the internet and subsequently modified and signed ad-hoc, macOS may flag it as "damaged" or insecure by default after patching or rebooting. This also happens when the patcher is applied to a freshly downloaded `draw.io.app` that has not yet been opened and verified by macOS. If you wish, **AT YOUR OWN RISK**, to keep using the patched build, launch a stock copy once first to confirm baseline verification, run `xattr -cr /path/to/draw.io.app`, or override it in System Settings, while keeping in mind that the ad-hoc seal itself persists on disk.

### Baselines & Config Files
- **Live core (`aureus-patch-core.sh`)**: Active theme-patching core extracted from, aligned with, or swapped against `install-aureus.sh`.
- **Stock ASAR (`_developer/_dev-support/app-asar-backups/aureus-app.asar.stock`)**: Clean Electron `app.asar` baseline.
- **Config files**: `_developer/.aureus-dev(default).conf` (template) and `_developer/.aureus-dev.conf` (active local config).

### Configuration Keys & Sync Policy
- **`AUREUS_TARGET_APP_DEMO`**: Pins demo/test runs to a `draw.io.app` bundle, bypassing discovery and dev guards.
- **`AUREUS_TARGET_APP_DEV`**: Locks `_dev-install-aureus.sh` to one `draw.io.app` bundle and disables fallback scans.
- **`AUREUS_ALLOW_DEV_OVERRIDE`**: Interactive override gate (`1`) required alongside `override` confirmation to patch an `AUREUS_TARGET_APP_DEV` bundle via `install-aureus.sh`.
- **`AUREUS_DEV_GUARD_ACK`**: `0` or `1` acknowledgement flag for guard warnings.
- **`AUREUS_STOCK_ASAR`**: Baseline stock ASAR path (populated during dev-app lock when present).
- **`AUREUS_FULL_BACKUP_ZIP`**: Full-bundle backup archive used when rebuilding baselines.
- **`AUREUS_PATCH_CORE_SYNC_MODE`**:
  - `safe`: Snapshot first; avoid clobbering local work.
  - `always_from_installer`: Snapshot first; overwrite from `install-aureus.sh` (directional; does not merge local edits upstream).
  - `pinned_cache`: Prefer the local cached `aureus-patch-core.sh`.

### Artifact Lifecycle & Man Page Mapping
- **Writes**: Options `1`–`5` and CLI flags (`--set-demo`, `--clear-demo`, `--set-dev`, `--ack`, `--reset-ack`, `--sync-mode`) update `.aureus-dev.conf` in place via `set_conf_key_safe`.
- **Core & ASAR mutations**: `--sync-core`, `--restore-core-stock`, `--restore-core-from`, `--repair-installer-from-stock`, and `--restore-stock-asar` delegate to `_dev-setup.sh` with snapshots, offloads, or quarantine moves before replacement.
- **CLI help summary**: Keep `print_config_help()` static – role split (`_dev-setup.sh` owns setup, backups, and restores; `_dev-config.sh` edits config and delegates), primary safety rule (snapshot/inspect before `always_from_installer` or repair), and a pointer to `DEVELOPER_README.md`.

### Licence

Released under the [MIT License](LICENSE).

---

*Aureus is an independent community theme/patch and is not affiliated with, endorsed by, or sponsored by draw.io Ltd. `draw.io` and `diagrams.net` are trademarks of draw.io Ltd.*

*Art direction, typography & UX research by João Gomes / @joaofrgomes, adapted from the work of the draw.io and Apple teams, coded with Google Gemini.*

![For draw.io Desktop](https://img.shields.io/badge/For%20draw.io%20Desktop-v32.8.8%E2%80%93v33.0.6-24292e?style=flat-square) ![macOS](https://img.shields.io/badge/Platform-macOS%2011%E2%80%9327-24292e?style=flat-square&logo=apple&logoColor=white) ![License: MIT](https://img.shields.io/badge/Licence-MIT-24292e?style=flat-square) ![Coded with Google Gemini](https://img.shields.io/badge/Coded%20with-Google%20Gemini-24292e?style=flat-square&logo=googlegemini&logoColor=white)