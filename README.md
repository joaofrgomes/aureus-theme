# Aureus — Native-looking macOS Theme for draw.io Desktop

**Aureus** transforms **draw.io Desktop**'s brand new Fusion interface into a native-looking macOS app experience. Built on top of Fusion's layout engine, it brings authentic Apple SF Pro typography and SF Symbols interface widgets, clothoidal curve rounded elements, macOS overlay scrollbars, live system accent colour synchronisation, inactive-window graphite desaturation, and OS-aware sidebar layouts from **macOS Big Sur through Golden Gate**.

> **Experimental & Unsupported Notice:** Aureus is an experimental, unsupported UI/UX demonstration that patches `app.asar` and applies an ad-hoc code signature (`codesign --force --deep --sign -`). This breaks **Squirrel.Mac** automatic updates—and **running `uninstall-aureus.sh` does not restore Apple's original Developer ID signature or automatic update path**. To return to an official, auto-updating build, delete `draw.io.app` and install a fresh release from [draw.io Desktop releases](https://github.com/jgraph/drawio-desktop/releases). Please verify any issues on an unpatched, fresh install before reporting them upstream.

---

## Requirements

- **macOS:** Big Sur (macOS 11) through Golden Gate (macOS 27+).
- **draw.io Desktop:** **v32.8.8** required (installed in `/Applications/draw.io.app`, `~/Applications/draw.io.app`, or any custom path passed to the installer). *Earlier releases (such as `v32.8.0`) used different minified Theme menu identifiers in `app.min.js`, and earlier internal builds were designed to match them; while the regex-based patcher is built to accommodate minor drift, `v32.8.8` is the tested and supported version.*
- **Apple SF Symbols App (or SF Pro Fonts):** Required so Chromium/Electron can render Private Use Area (PUA) SF Symbols glyphs (chevrons, disclosure triangles, steppers, and checkmarks) in CSS `content` rules. Download and install Apple's free **[SF Symbols](https://apple.com)** app (or the **[SF Pro](https://apple.com)** font package) if glyphs appear as missing-character boxes.

---

## Key Features

- **First-Class Native Theme Integration:** Registers **Aureus** alongside **Fusion**, **Simple**, **Classic**, **Atlas**, **Minimal**, and **Sketch** in draw.io's native “Extras > Theme” menu, plus adds an interactive **Theme** switcher pill to both Fusion and Aureus' “…” menu header.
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

   By default, both scripts check `/Applications/draw.io.app`, then `~/Applications/draw.io.app`, and finally fall back to `mdfind` for `com.jgraph.drawio.desktop`. If `draw.io.app` is installed in a custom location, pass its path as the first argument (quoting paths with spaces):

   ```bash
   bash install-aureus.sh "/Volumes/YourDrive/Applications/draw.io.app"
   ```

   > **Re-running after a draw.io update:** `install-aureus.sh` only creates `app.asar.bak` when it does not already exist. If you update draw.io and want a fresh stock backup before re-patching, remove `Contents/Resources/app.asar.bak` from that bundle first.

The installer automatically backs up your stock `app.asar` to `app.asar.bak`, injects Aureus-gated **Page** and **Arrange my diagram** toggles into the native **View** menu (wiring debounced `appMenu` updates in `ElectronApp.js`), injects Aureus with valid SHA-256 ASAR integrity hashes, and ad-hoc signs the bundle. It also injects Aureus into other themes that expose a theme switcher and makes a light modification to Fusion to add the theme switcher. At runtime, `aureus.js` also enforces right-side rail visibility (`ensureRailVisible()`) while Aureus is active, by restoring `simpleRail` in `.drawio-config` if it was previously disabled in Fusion.

### Uninstalling

Quit **draw.io** (`Cmd + Q`) and run:

```bash
bash uninstall-aureus.sh
```

To uninstall from a custom bundle location, pass the same path argument:

```bash
bash uninstall-aureus.sh "/Volumes/YourDrive/Applications/draw.io.app"
```

> **Important – Not a full signature rollback:** `uninstall-aureus.sh` restores the backed-up `app.asar` contents, **but re-signs the app bundle ad hoc** (`codesign --force --deep --sign -`). Automatic updates via Squirrel.Mac will remain broken on that bundle—delete the app and reinstall from official releases to restore stock signing and updates.

---

## Configuration & Overrides

- **System Floating Sidebar Preference (Tahoe & Golden Gate):** Evaluated on launch via `NSSplitViewItemSidebarDefaultsToFloatingAppearance` (checks `com.jgraph.drawio.desktop` first, then `-g` / `NSGlobalDomain`).
- **System Scrollbar Visibility (`AppleShowScrollBars`):** Checked via `defaults` (app domain first, then `-g` / `NSGlobalDomain`) and pushed live to `window.__setAureusShowScrollBars` so the diagram canvas scrollbars, corner spacing, and floating pill offsets update immediately when set to *Always*.
- **draw.io JSON Configuration:** Set `"aureusEra": "tahoe"` or `"aureusEra": "goldengate"` inside draw.io's Configuration JSON (`Extras > Configuration...`) to pin a specific sidebar layout regardless of OS version. *(Note: on unmodified official builds, only CSS rules scoped to `body.geEditor.geSimpleModern` can be carried through Configuration's custom CSS fields; JS hooks and OS-bridging features are not supported without patching.)*

---

## Further Extensibility & Creating Custom Themes

Under the hood, Aureus includes a theme-injection engine built on top of draw.io's **Fusion** (`geSimpleModern`) architecture, making it straightforward to fork or adapt into experimental local builds:

- **Isolated CSS Scope:** All styling rules are gated under `body.geEditor.geSimpleModern.geAureus` and drive draw.io's native semantic tokens (`--sm-surface`, `--sm-accent`, `--sm-border`, `--sm-text`, etc.) via `light-dark()`, so swapping the palette or corner radii requires zero changes to core editor markup.
- **Reusable ASAR Patcher (`install-aureus.sh`):** The installer cleanly extracts `app.asar`, registers custom theme entries in draw.io's native Theme menu, injects Aureus-gated View-menu toggles and `appMenu` refresh hooks, injects your stylesheet and runtime script, and recomputes Electron's SHA-256 block integrity hashes automatically.
- **Modular Era & Platform Hooks (`aureus.js`):** The runtime separates OS/preference detection (`geAureusTahoe` / `geAureusGoldenGate`), system accent synchronisation, and custom scrollbar/menu behaviours into self-contained blocks that can be extended for additional OS targets or platform-specific layouts.

---

## Status & Maintenance

`v1.0-build10` is published as an experimental snapshot—an exercise in art direction, typography and UX research, and AI-assisted prototyping. It is not supported for production use or upstream bug reports, and no ongoing maintenance schedule is promised. Forks, experiments, and upstream adoption of any ideas or patterns are warmly encouraged under the **MIT License**.

---

## Roadmap

- **Refinements for Legacy macOS UI:** Further tune interface elements for **macOS Sequoia** and earlier releases by adding more OS-specific eras.
- **Experimental / Fork-Only Theme Engine:** Explore decoupling the injection and OS-bridging layer from Aureus for local forks—noting that **unmodified official builds cannot support external theme folders or custom JS plugins** after external plugins were removed in `31.1.4` and given current CSP restrictions.

---

## Related Projects (Cancelled)

- ~~**Fusion Menu Highlight Corner Fix**~~ — *Cancelled.* A standalone patch for draw.io Desktop's default **Fusion** theme that was ready to ship to fix clipped/square row highlight corners inside `.geSmMenu` popup menus. Cancelled because the issue was **fixed upstream** in `v32.8.8`.

---

## Licence

Released under the [MIT License](LICENSE).

---

*Aureus is an independent community theme/patch and is not affiliated with, endorsed by, or sponsored by draw.io Ltd. `draw.io` and `diagrams.net` are trademarks of draw.io Ltd.*

*Art direction, typography & UX research by João Gomes / @joaofrgomes, adapted from the work of the draw.io and Apple teams, coded with Google Gemini.*

![For draw.io Desktop](https://img.shields.io/badge/For%20draw.io%20Desktop-v32.8.8-24292e?style=flat-square) ![macOS](https://img.shields.io/badge/Platform-macOS%2011%E2%80%9327-24292e?style=flat-square&logo=apple&logoColor=white) ![License: MIT](https://img.shields.io/badge/Licence-MIT-24292e?style=flat-square) ![Coded with Google Gemini](https://img.shields.io/badge/Coded%20with-Google%20Gemini-24292e?style=flat-square&logo=googlegemini&logoColor=white)