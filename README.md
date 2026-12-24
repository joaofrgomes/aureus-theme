# Aureus – Native-looking macOS Theme for draw.io Desktop

**Aureus** transforms **draw.io Desktop**'s brand new Fusion interface into a native-looking macOS app experience. Built on top of Fusion's layout engine, it brings authentic Apple SF Pro typography and SF Symbols interface widgets, clothoidal curve rounded elements, macOS overlay scrollbars, live system accent colour synchronisation, inactive-window graphite desaturation, and OS-aware sidebar layouts from **macOS Big Sur through Golden Gate**.

> **Experimental & Unsupported Notice:** Aureus is an experimental, unsupported UI/UX demonstration that patches `app.asar` and applies an ad-hoc code signature (`codesign --force --deep --sign -`). This breaks **Squirrel.Mac** automatic updates on the patched bundle. Before modifying your app, `install-aureus.sh` creates a full-bundle `.zip` backup of your original Apple-signed `draw.io.app`, which `uninstall-aureus.sh` can verify and restore. Please verify any issues on an unpatched, fresh install before reporting them upstream.

---

## Requirements

- **macOS:** Big Sur (macOS 11) through Golden Gate (macOS 27+).
- **draw.io Desktop:** Tested against **v32.8.8–v33.0.6** (installed in `/Applications/draw.io.app`, `~/Applications/draw.io.app`, or any custom path passed to the installer). *Earlier releases (such as `v32.8.0`) used different minified Theme menu identifiers in `app.min.js`, and newer unverified releases may require adjustments.*
- **Apple SF Symbols App (or SF Pro Fonts):** Required so Chromium/Electron can render Private Use Area (PUA) SF Symbols glyphs (chevrons, disclosure triangles, steppers, and checkmarks) in CSS `content` rules. Install Apple's **SF Symbols** app or **SF Pro** fonts from Apple's developer documentation if glyphs appear as missing-character boxes.

---

## Key Features

- **First-Class Native Theme Integration:** Registers **Aureus** alongside **Fusion**, **Simple**, **Classic**, **Atlas**, **Minimal**, and **Sketch** in draw.io's native "Extras > Theme" menu, plus adds an interactive **Theme** switcher pill to both Fusion and Aureus' "…" menu header.
- **Research-Backed UX & Theme Switcher Refinements:** Expands the Fusion badge/header affordance into a broader theme switcher (targeting SimpleModern and legacy themes where applicable), keeps the right-side icon rail visible as a persistent spatial cue for desktop/full-screen workflows (with toolbar sidebar toggles still covering smaller displays), and injects Aureus-gated **Page** and **Arrange my diagram** toggles into the native **View** menu (with debounced `appMenu` refreshes on panel-host changes). Clicking **View > Page** when it is already open and active deliberately closes only the sidebar while keeping the side rail intact.
- **OS & Sidebar Preference Awareness:**
  - **macOS Tahoe (macOS 26 / Darwin 25):** Renders floating `16px` continuous-curve (`superellipse(1.5)`) sidebars with multi-layered Liquid Glass specular rims by default, automatically flattening if `NSSplitViewItemSidebarDefaultsToFloatingAppearance` is set to `false`.
  - **macOS Golden Gate (macOS 27+ / Darwin 26+) & Big Sur–Sequoia (macOS 11–15):** Renders edge-to-edge flush sidebars with crisp `1px` hairline dividers by default, automatically floating on Golden Gate if `NSSplitViewItemSidebarDefaultsToFloatingAppearance` is set to `true`.
- **Live macOS Accent Colour & Focus States:** Syncs live with System Settings accent colours (defaulting to Aureus's signature warm amber `#ef8f23` when set to *Multicolor*), recolours canvas selection handles and SVG indicators, and desaturates controls to neutral graphite when the window loses focus.
- **Native macOS Controls & Menus:** Uses **SF Pro** typography and **SF Symbols** glyphs, capsule hover highlights, macOS blink-on-click (`NSMenu`) feedback, subdued parent menus, `38×16` pill switches, squircle checkboxes, and native desktop cursors.
- **macOS-Aware Canvas Overlay Scrollbars:** Replaces WebKit scrollbars on the diagram canvas with custom hover-latching overlay tracks that adapt live to `AppleShowScrollBars` (trackpad vs. discrete mouse wheel scrolling), keep persistent wells with a transparent non-overlapping lower-right corner and shifted page-selector/zoom pills (`20px` Retina / `10px` CSS clearance) when *Always* is enabled, and leave side-panel scrollbars and menus unaffected.
- **Menu Highlight Corner Fix:** Included in Aureus *(note: subsequently fixed upstream in draw.io Desktop `v32.8.8` for stock Fusion, so it's no longer unique to Aureus)*.

---

## Installation

1. Quit **draw.io** completely (`Cmd + Q`).
2. Open **Terminal** in the folder containing `install-aureus.sh`, `aureus.css`, and `aureus.js`.
3. Run the installer:

   ```bash
   bash install-aureus.sh
   ```

   By default, bundle discovery checks `/Applications/draw.io.app`, then `~/Applications/draw.io.app`, and falls back to `mdfind` for `com.jgraph.drawio.desktop` (excluding read-only volumes, Time Machine bundles, App Translocation copies, and already-patched bundles during discovery). If `draw.io.app` is installed in a custom location, pass its path as the first argument (quoting paths with spaces):

   ```bash
   bash install-aureus.sh "/Volumes/YourDrive/Applications/draw.io.app"
   ```

   > **Backup archive before patching:** Before modifying `app.asar`, `install-aureus.sh` verifies that the target bundle is Apple-signed and creates a full-bundle archive (`draw.io-<platform>-<version>_(Apple-signed)_backup-<timestamp>.zip`) in your chosen backup folder (`~/Downloads` by default, `~/Desktop`, or a folder picked via macOS). Keep this archive intact while using the Aureus DEMO.

In interactive shells, the installer prints its launch header once, confirms before creating the backup and patching, and displays release-guard warnings about ad-hoc signing and manual updates. It injects Aureus-gated **Page** and **Arrange my diagram** toggles into the native **View** menu (wiring debounced `appMenu` updates in `ElectronApp.js`), injects `aureus.css` and `aureus.js` with valid SHA-256 ASAR block hashes, and applies an ad-hoc signature (`codesign --force --deep --sign -`). At runtime, `aureus.js` also enforces right-side rail visibility while Aureus is active by restoring `simpleRail` in `.drawio-config` if it was previously disabled in Fusion.

> **macOS Gatekeeper "app is damaged" warning:** Ad-hoc signing persists across reboots, and the installer intentionally does **not** strip extended attributes from your bundle. This can happen **both** when a bundle still carries `com.apple.quarantine` and when the patcher is applied to a freshly downloaded `draw.io.app` that has never been opened and verified by macOS yet. That does **not** mean `app.asar` or draw.io Desktop as a whole are non-functional, only that macOS flags a modified, ad-hoc-signed (or unverified first-run) bundle as insecure by default. Launching a fresh stock copy once before patching can help confirm your baseline, and if you wish to keep using draw.io in its patched form, you can override it in **System Settings > Privacy & Security**, or clear quarantine explicitly with:
>
> ```bash
> xattr -cr /Applications/draw.io.app
> ```
>
> *(Replace the path if your bundle lives elsewhere.)*

### Uninstalling

Quit **draw.io** (`Cmd + Q`) and run:

```bash
bash uninstall-aureus.sh
```

To target a specific bundle path, pass it as an argument:

```bash
bash uninstall-aureus.sh "/Volumes/YourDrive/Applications/draw.io.app"
```

During discovery, `uninstall-aureus.sh` excludes read-only/Time Machine/App Translocation bundles and skips clean, Apple-signed bundles so you don't accidentally overwrite a valid baseline (passing an explicit path still warns and requires confirmation if it is already Apple-signed). It searches for compatible `_(Apple-signed)_backup-*.zip` archives across `~/Downloads`, `~/Desktop`, developer support folders when present (`_developer/_dev-support` and `_developer/_dev-support/full-drawio-backups`), and Spotlight (`mdfind`). It enforces two-stage verification – checking filename/architecture compatibility before extraction, then staging in `/tmp` to verify the Apple signature, binary slices, and version/platform mismatches – and never deletes your backup archives. It also checks the backup version against the latest GitHub release and prints a note if an update is available. If no compatible backup is available, you can pick a `.zip` or folder elsewhere or download a fresh official build from [draw.io Desktop releases](https://github.com/jgraph/drawio-desktop/releases).

> **Note on repository/developer workflows:** In a release-only layout without `_developer/`, `[DEMO PIN]` and `[DEV PIN]` picker tags and dev-guard prompts are hidden. When `_developer/.aureus-dev.conf` is present in a checkout, `install-aureus.sh` and `uninstall-aureus.sh` respect dev guards and target pins, while `_dev-install-aureus.sh` enforces `AUREUS_TARGET_APP_DEV` pinning and `AUREUS_STOCK_ASAR` baselines (`_developer/_dev-support/app-asar-backups/aureus-app.asar.stock`). See [DEVELOPER_README.md](DEVELOPER_README.md) for local theme development, snapshots, and recovery workflows.

---

## Configuration & Overrides

- **System Floating Sidebar Preference (Tahoe & Golden Gate):** Evaluated on launch via `NSSplitViewItemSidebarDefaultsToFloatingAppearance` (checks `com.jgraph.drawio.desktop` first, then `-g` / `NSGlobalDomain`).
- **System Scrollbar Visibility (`AppleShowScrollBars`):** Checked via `defaults` (app domain first, then `-g` / `NSGlobalDomain`) and pushed live to `window.__setAureusShowScrollBars` so the diagram canvas scrollbars, corner spacing, and floating pill offsets update immediately when set to *Always*.
- **draw.io JSON Configuration:** Set `"aureusEra": "tahoe"` or `"aureusEra": "goldengate"` inside draw.io's Configuration JSON (`Extras > Configuration...`) to pin a specific sidebar layout regardless of OS version. *(Note: on unmodified official builds, only CSS rules scoped to `body.geEditor.geSimpleModern` can be carried through Configuration's custom CSS fields; JS hooks and OS-bridging features are not supported without patching.)*

---

## Further Extensibility & Creating Custom Themes

If you downloaded the **source repository**, check out the `_developer/` folder (`_dev-setup.sh`, `_dev-config.sh`, `_dev-install-aureus.sh`, and `_dev-restore.sh`) and [DEVELOPER_README.md](DEVELOPER_README.md) for fast-iteration patching, baseline snapshots, and recovery workflows. If you grabbed a **public release** archive without `_developer/`, clone or download the full source from [github.com/joaofrgomes/aureus-theme](https://github.com/joaofrgomes/aureus-theme) to use the dev harness.

Under the hood, Aureus includes a theme-injection engine built on top of draw.io's **Fusion** (`geSimpleModern`) architecture, making it straightforward to fork or adapt into experimental local builds:

- **Isolated CSS Scope:** All styling rules are gated under `body.geEditor.geSimpleModern.geAureus` and drive draw.io's native semantic tokens (`--sm-surface`, `--sm-accent`, `--sm-border`, `--sm-text`, etc.) via `light-dark()`, so swapping the palette or corner radii requires zero changes to core editor markup.
- **Reusable ASAR Patcher (`install-aureus.sh`):** The installer cleanly extracts `app.asar`, registers custom theme entries in draw.io's native Theme menu, injects Aureus-gated View-menu toggles and `appMenu` refresh hooks, injects your stylesheet and runtime script, and recomputes Electron's SHA-256 block integrity hashes automatically.
- **Modular Era & Platform Hooks (`aureus.js`):** The runtime separates OS/preference detection (`geAureusTahoe` / `geAureusGoldenGate`), system accent synchronisation, and custom scrollbar/menu behaviours into self-contained blocks that can be extended for additional OS targets or platform-specific layouts.

---

## Status & Maintenance

`v1.1 (14)` is published as an experimental snapshot – an exercise in art direction, typography and UX research, and AI-assisted prototyping. It is not supported for production use or upstream bug reports, and no ongoing maintenance schedule is promised. Forks, experiments, and upstream adoption of any ideas or patterns are warmly encouraged under the **MIT License**.

---

## Roadmap

- **Refinements for Legacy macOS UI:** Further tune interface elements for **macOS Sequoia** and earlier releases by adding more OS-specific eras.
- **Developer Harness & Decoupled Theme Engine *(in progress)*:** The `_developer/` harness (`_dev-setup.sh`, `_dev-config.sh`, `_dev-install-aureus.sh`) already extracts and stages patches for local iteration. Remaining work focuses on broader OS-era coverage and upstream-safe packaging – noting that **unmodified official builds cannot support external theme folders or custom JS plugins** after external plugins were removed in `31.1.4` and given current CSP restrictions.

---

## Related Projects (Cancelled)

- ~~**Fusion Menu Highlight Corner Fix**~~ – *Cancelled.* A standalone patch for draw.io Desktop's default **Fusion** theme that was ready to ship to fix clipped/square row highlight corners inside `.geSmMenu` popup menus. Cancelled because the issue was **fixed upstream** in `v32.8.8`.

---

## Licence

Released under the [MIT License](LICENSE).

---

*Aureus is an independent community theme/patch and is not affiliated with, endorsed by, or sponsored by draw.io Ltd. `draw.io` and `diagrams.net` are trademarks of draw.io Ltd.*

*Art direction, typography & UX research by João Gomes / @joaofrgomes, adapted from the work of the draw.io and Apple teams, coded with Google Gemini.*

![For draw.io Desktop](https://img.shields.io/badge/For%20draw.io%20Desktop-v32.8.8%E2%80%93v33.0.6-24292e?style=flat-square) ![macOS](https://img.shields.io/badge/Platform-macOS%2011%E2%80%9327-24292e?style=flat-square&logo=apple&logoColor=white) ![License: MIT](https://img.shields.io/badge/Licence-MIT-24292e?style=flat-square) ![Coded with Google Gemini](https://img.shields.io/badge/Coded%20with-Google%20Gemini-24292e?style=flat-square&logo=googlegemini&logoColor=white)