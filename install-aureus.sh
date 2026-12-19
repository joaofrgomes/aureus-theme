#!/bin/bash
# ==============================================================================
# Aureus Native Theme Installer for draw.io Desktop (macOS)
#
# Extracts draw.io's app.asar archive, injects aureus.css and aureus.js,
# registers "Aureus" alongside "Fusion" in the native Theme menu, injects
# Aureus-gated "Page" and "Organise my Diagram" toggles into the View menu
# and wires debounced macOS appMenu refreshes in ElectronApp.js, hooks
# Electron's main process for launch-time OS/sidebar-preference detection,
# AppleShowScrollBars detection, and live macOS accent-color syncing,
# rebuilds app.asar with SHA-256 integrity hashes, and re-signs the bundle.
# ==============================================================================

set -e

RELEASE_URL="https://github.com/jgraph/drawio-desktop/releases"

is_stock_bundle() {
  local bundle="$1"
  [ -d "$bundle" ] || return 1
  codesign --verify --deep --strict "$bundle" 2>/dev/null &&
    ! codesign -dv "$bundle" 2>&1 | grep -q 'Signature=adhoc'
}

# ------------------------------------------------------------------------------
# 1. Locate draw.io.app & Verify Preconditions
# ------------------------------------------------------------------------------
APP="${1:-}"
if [ -z "$APP" ]; then
  if [ -d "/Applications/draw.io.app" ]; then
    APP="/Applications/draw.io.app"
  elif [ -d "$HOME/Applications/draw.io.app" ]; then
    APP="$HOME/Applications/draw.io.app"
  else
    APP=$(mdfind "kMDItemCFBundleIdentifier == 'com.jgraph.drawio.desktop'" 2>/dev/null | head -n 1)
  fi
fi

if [ -z "$APP" ] || [ ! -d "$APP" ]; then
  echo "Could not locate draw.io.app. Pass its path explicitly, e.g.:"
  echo "  bash $0 \"/Volumes/YourDrive/Applications/draw.io.app\""
  exit 1
fi

RES="$APP/Contents/Resources"
TMP="/tmp/drawio-aureus-patch"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

if pgrep -x "draw.io" >/dev/null; then
  echo "Please quit draw.io (Cmd+Q) before running install-aureus.sh."
  exit 1
fi

if [ ! -f "$SCRIPT_DIR/aureus.css" ] || [ ! -f "$SCRIPT_DIR/aureus.js" ]; then
  echo "Missing aureus.css or aureus.js in $SCRIPT_DIR"
  exit 1
fi

echo "Target app: $APP"
echo "WARNING: THIS MODIFIES DRAW.IO.APP AND BREAKS APPLE SIGNING AND AUTOMATIC UPDATES ON THE INSTALLED COPY."
echo "If you choose Option 2 (zipped backup), the uninstaller will prefer that archive to restore the original bundle."
echo "If you only keep Option 1 (app.asar.bak), the uninstaller cannot restore Apple's signature or automatic updates;"
echo "getting them back later requires a fresh download of draw.io from the project's GitHub releases page:"
echo "  $RELEASE_URL"

if [ -t 0 ]; then
  read -r -p "Continue patching and ad-hoc signing $APP? [y/N] " reply
  case "$reply" in
    [Yy]*) ;;
    *) echo "Aborted."; exit 1 ;;
  esac
fi

# Offer a choice between an internal app.asar backup or a zipped full-bundle archive
APP_KB=$(du -sk "$APP" 2>/dev/null | awk '{print $1}')
APP_KB="${APP_KB:-0}"
ASAR_KB=$(du -sk "$RES/app.asar" 2>/dev/null | awk '{print $1}')
ASAR_KB="${ASAR_KB:-0}"

ASAR_MB=$(( (ASAR_KB + 512) / 1024 ))
if [ ! -f "$RES/app.asar.bak" ] && [ -f "$RES/app.asar" ]; then
  OPTION2_KB=$(( APP_KB + ASAR_KB ))
else
  OPTION2_KB="$APP_KB"
fi
OPTION2_MB=$(( (OPTION2_KB + 512) / 1024 ))

BACKUP_DIR="$HOME/Downloads"
[ -d "$BACKUP_DIR" ] || BACKUP_DIR="$HOME/Desktop"

BACKUP_CHOICE="1"
if is_stock_bundle "$APP"; then
  echo "Backup options before patching (note: patching still ad-hoc signs $APP and breaks automatic updates):"
  echo "  1) Internal support file \"app.asar\" backed up inside of the app bundle itself (occupies less disk space, ~${ASAR_MB} MB, but full removal and support for automatic updates requires download from $RELEASE_URL)"
  echo "  2) Full draw.io.app zipped to $BACKUP_DIR plus app.asar.bak fallback (requires ~${OPTION2_MB} MB disk space for a local, untouched archive you can unzip and recover from)"

  if [ -t 0 ]; then
    read -r -p "Choose backup option [1/2] (default 1): " choice
    case "$choice" in
      2) BACKUP_CHOICE="2" ;;
      *) BACKUP_CHOICE="1" ;;
    esac
  fi
else
  echo "Note: $APP is not a verified stock/Apple-signed bundle (it may already be patched or ad-hoc signed)."
  echo "Skipping full-bundle stock zip creation so a patched bundle is never saved as a stock archive."
fi

# Preserve a pristine backup of stock app.asar for clean uninstalls and re-runs
if [ "$BACKUP_CHOICE" = "2" ]; then
  STAMP=$(date +%Y%m%d-%H%M%S)
  BACKUP_ZIP="$BACKUP_DIR/draw.io-stock-$STAMP.zip"
  echo "Creating zipped backup at $BACKUP_ZIP (needs ~${OPTION2_MB} MB)..."
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$BACKUP_ZIP"
  ZIP_KB=$(du -sk "$BACKUP_ZIP" 2>/dev/null | awk '{print $1}')
  ZIP_MB=$(( (${ZIP_KB:-0} + 512) / 1024 ))
  echo "Saved stock backup archive: $BACKUP_ZIP (~${ZIP_MB} MB)"
  if [ ! -f "$RES/app.asar.bak" ] && [ -f "$RES/app.asar" ]; then
    cp "$RES/app.asar" "$RES/app.asar.bak"
    echo "Also saved app.asar.bak so uninstall-aureus.sh can still revert the bundle."
  fi
elif [ ! -f "$RES/app.asar.bak" ] && [ -f "$RES/app.asar" ]; then
  cp "$RES/app.asar" "$RES/app.asar.bak"
  echo "Backed up stock app.asar -> app.asar.bak"
fi

# ------------------------------------------------------------------------------
# 2. Unpack, Patch, & Repack app.asar
# ------------------------------------------------------------------------------
rm -rf "$TMP"
/usr/bin/python3 - "$RES/app.asar.bak" "$RES/app.asar" "$TMP" "$SCRIPT_DIR" << 'PY'
import hashlib, json, os, re, shutil, struct, sys, time

asar_in, asar_out, tmp_dir, script_dir = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
BLOCK_SIZE = 4 * 1024 * 1024  # Electron standard 4 MB integrity block size

try:
    # --- Extract ASAR header and file tree ---
    with open(asar_in, "rb") as f:
        _, json_pickle_size, _, json_len = struct.unpack("<4I", f.read(16))
        header = json.loads(f.read(json_len).decode("utf-8"))
        data_offset = 8 + json_pickle_size

        def extract_node(node, out_path):
            if "files" in node:
                os.makedirs(out_path, exist_ok=True)
                for name, child in node["files"].items():
                    extract_node(child, os.path.join(out_path, name))
            elif "offset" in node:
                os.makedirs(os.path.dirname(out_path), exist_ok=True)
                f.seek(data_offset + int(node["offset"]))
                with open(out_path, "wb") as out:
                    out.write(f.read(int(node["size"])))

        extract_node(header, tmp_dir)

    # --- Locate webapp root and copy Aureus stylesheet & runtime script ---
    html_file = None
    for root, _, files in os.walk(tmp_dir):
        if "index.html" in files:
            html_file = os.path.join(root, "index.html")
            break
    if not html_file:
        sys.exit("Error: index.html not found inside app.asar")

    asset_dir = os.path.dirname(html_file)
    shutil.copyfile(os.path.join(script_dir, "aureus.css"), os.path.join(asset_dir, "aureus.css"))

    install_id = str(int(time.time() * 1000))
    with open(os.path.join(script_dir, "aureus.js"), "r", encoding="utf-8") as f:
        aureus_js = f.read().replace("__AUREUS_INSTALL_ID__", install_id)
    about_sync_code = """
(function() {
  let rafPending = false;
  const syncAbout = () => {
    rafPending = false;
    const b = document.body;
    const aureusOn = !!(b && b.classList.contains('geAureus') && b.classList.contains('geSimpleModern') && !b.classList.contains('geClassic') && localStorage.getItem('.aureus-theme') !== '0');
    document.querySelectorAll('.geDialog .geSmAbout .geSmAboutTheme > .geSmBadge').forEach((badge) => {
      if (badge.children.length > 0) return;
      const txt = (badge.textContent || '').trim();
      if (aureusOn && txt === 'Fusion') {
        if (!badge.dataset.aureusOrigText) badge.dataset.aureusOrigText = txt;
        badge.textContent = 'Aureus';
      } else if (!aureusOn && badge.dataset.aureusOrigText === 'Fusion' && txt === 'Aureus') {
        badge.textContent = badge.dataset.aureusOrigText;
        delete badge.dataset.aureusOrigText;
      }
    });
  };
  const scheduleSync = () => {
    if (!rafPending) {
      rafPending = true;
      requestAnimationFrame(syncAbout);
    }
  };
  const obs = new MutationObserver(scheduleSync);
  const startObs = () => {
    if (document.body) {
      obs.observe(document.body, { childList: true, subtree: true });
      syncAbout();
    }
  };
  if (document.body) startObs();
  else window.addEventListener('DOMContentLoaded', startObs);
})();
"""
    if "__aureusAboutSync" not in aureus_js:
        aureus_js = aureus_js + "\n/* __aureusAboutSync */\n" + about_sync_code
    with open(os.path.join(asset_dir, "aureus.js"), "w", encoding="utf-8") as f:
        f.write(aureus_js)

    # --- Inject <link> and <script> tags into index.html ---
    with open(html_file, "r", encoding="utf-8") as f:
        h = f.read()
    h = re.sub(r'<link[^>]*href="aureus\.css"[^>]*>\s*', "", h)
    h = re.sub(r'<script[^>]*src="aureus\.js"[^>]*></script>\s*', "", h)
    head_end = h.rfind("</head>")
    h = h[:head_end] + '<link rel="stylesheet" href="aureus.css">\n' + h[head_end:]
    main_script = h.find('<script src="js/main.js"></script>')
    h = h[:main_script] + '<script src="aureus.js"></script>\n' + h[main_script:]
    with open(html_file, "w", encoding="utf-8") as f:
        f.write(h)

    # --- Register "Aureus" alongside "Fusion" in draw.io's native Theme menu ---
    app_min_path = os.path.join(asset_dir, "js", "app.min.js")
    with open(app_min_path, "r", encoding="utf-8") as f:
        app_js = f.read()

    head_re = re.compile(r'(this\.put\("theme",new Menu\([^)]*function\([^)]*\)\{)')
    if not head_re.search(app_js):
        sys.exit("Error: Could not find theme menu header in app.min.js")
    app_js = head_re.sub(r"window.__aureusEditorUi=c;\1", app_js, count=1)

    sep_re = re.compile(
        r'([A-Za-z0-9_$]+)=([A-Za-z0-9_$]+)\.addItem\(Editor\.getFusionThemeTitle\(\),null,function\(\)\{c\.setCurrentTheme\("fusion"\)\},([A-Za-z0-9_$]+)\),'
        r'Editor\.isFusionTheme\(([A-Za-z0-9_$]+)\)&&\s*\(([A-Za-z0-9_$]+)\.addCheckmark\(\1,Editor\.checkmarkImage\),([A-Za-z0-9_$]+)=!0\)\),'
        r'\2\.addSeparator\(\3\)\)'
    )
    m = sep_re.search(app_js)
    if not m:
        sys.exit("Error: Could not find theme separator anchor in app.min.js")
    item_var, menu_var, arg_var, theme_var, flag_var = (
        m.group(1), m.group(2), m.group(3), m.group(4), m.group(6)
    )
    aureus_inj = (
        f'{item_var}={menu_var}.addItem(Editor.getFusionThemeTitle(),null,'
        f'function(){{localStorage.setItem(".aureus-theme","0");document.querySelectorAll(".geAureusThemePill").forEach(function(el){{delete el.dataset.aureusState;}});c.setCurrentTheme("fusion");window.__aureusScheduleAppMenuUpdate&&window.__aureusScheduleAppMenuUpdate()}},{arg_var}),'
        f'Editor.isFusionTheme({theme_var})&&localStorage.getItem(".aureus-theme")=="0"&&'
        f'({menu_var}.addCheckmark({item_var},Editor.checkmarkImage),{flag_var}=!0)),'
        f'{item_var}={menu_var}.addItem("Aureus",null,'
        f'function(){{localStorage.setItem(".aureus-theme","1");document.querySelectorAll(".geAureusThemePill").forEach(function(el){{delete el.dataset.aureusState;}});try{{var r=localStorage.getItem(".drawio-config");var g=r?JSON.parse(r):{{}};if(g&&typeof g==="object"){{g.simpleRail=true;localStorage.setItem(".drawio-config",JSON.stringify(g));}}}}catch(_){{}}c.setCurrentTheme("fusion");window.__aureusScheduleAppMenuUpdate&&window.__aureusScheduleAppMenuUpdate()}},{arg_var}),'
        f'Editor.isFusionTheme({theme_var})&&localStorage.getItem(".aureus-theme")!="0"&&'
        f'({menu_var}.addCheckmark({item_var},Editor.checkmarkImage),{flag_var}=!0),'
        f'{menu_var}.addSeparator({arg_var}))'
    )
    app_js = sep_re.sub(aureus_inj, app_js, count=1)

    # --- Inject Aureus-gated "Page" and "Organise my Diagram" rows into Menus.prototype.createAppMenus ---
    view_hook_target = "menu.funct.call(this, popupMenu, parent);"
    view_helper_iife = """(function(ui, popupMenu, parent) {
      if (ui == null) ui = window.__aureusEditorUi;
      if (ui == null || popupMenu == null) return;
      if (localStorage.getItem(".aureus-theme") == "0") return;
      try {
        var container = parent || (popupMenu.table && popupMenu.table.tBodies && popupMenu.table.tBodies[0]);
        var firstExisting = container && container.firstChild ? container.firstChild : null;
        var addedRows = [];

        var hosts = (typeof ui.getPanelHosts === "function") ? ui.getPanelHosts(true) : [];
        var arrangeHost = null;
        for (var hi = 0; hi < hosts.length; hi++) {
          if (hosts[hi] && hosts[hi].id === "arrange") { arrangeHost = hosts[hi]; break; }
        }
        var arrangeAvailable = arrangeHost != null && (!arrangeHost.isAvailable || arrangeHost.isAvailable(ui));
        if (arrangeAvailable) {
          var arrangeLabel = (typeof mxResources !== "undefined" && mxResources.get) ? (mxResources.get("arrangeMyDiagram") || "Arrange my diagram") : "Arrange my diagram";
          var isArrangeActive = ui.currentPanelHost === "arrange";
          var arrangeRow = popupMenu.addItem(arrangeLabel, null, function() {
            if (ui.currentPanelHost === "arrange") {
              ui.hideLayoutPanel && ui.hideLayoutPanel();
              ui.showPanelHost && ui.showPanelHost("format");
            } else if (typeof ui.showPanelHost === "function") {
              ui.showPanelHost("arrange");
            } else {
              var cl = ui.actions && ui.actions.get && ui.actions.get("chooseLayout");
              cl && cl.funct && cl.funct();
            }
          }, parent);
          if (arrangeRow != null) {
            arrangeRow.appMenuKey = "aureusArrangePanel";
            arrangeRow.appMenuToggle = true;
            arrangeRow.setAttribute("aria-checked", String(isArrangeActive));
            addedRows.push(arrangeRow);
          }
        }

        var pageLabel = (typeof mxResources !== "undefined" && mxResources.get) ? (mxResources.get("page") || "Page") : "Page";
        var formatVisible = (typeof ui.isFormatPanelVisible === "function") ? !!ui.isFormatPanelVisible() : true;
        var isPagePanelActive = (ui.currentPanelHost === "format") && formatVisible;
        var pageRow = popupMenu.addItem(pageLabel, null, function() {
          var visible = (typeof ui.isFormatPanelVisible === "function") ? !!ui.isFormatPanelVisible() : true;
          if (ui.currentPanelHost === "format" && visible) {
            if (typeof ui.setToolRailEnabled === "function") {
              ui.setToolRailEnabled(true);
            }
            if (typeof ui.toggleFormatPanel === "function") {
              ui.toggleFormatPanel(false);
            } else if (typeof ui.toggleSimpleFormatPanel === "function") {
              ui.toggleSimpleFormatPanel();
            }
            var restoreRail = function() {
              try {
                var rail = document.querySelector(".geSmRailBar");
                if (rail) {
                  delete rail.dataset.aureusRailCollapsed;
                  rail.style.removeProperty("display");
                }
                if (typeof ui.setToolRailEnabled === "function") ui.setToolRailEnabled(true);
                if (typeof ui.updateToolRail === "function") ui.updateToolRail();
              } catch (_) {}
            };
            if (typeof queueMicrotask === "function") {
              queueMicrotask(restoreRail);
            }
            setTimeout(restoreRail, 0);
          } else {
            if (typeof ui.showPanelHost === "function") {
              ui.showPanelHost("format");
            }
            if (!visible) {
              if (typeof ui.toggleSimpleFormatPanel === "function") {
                ui.toggleSimpleFormatPanel();
              } else if (typeof ui.toggleFormatPanel === "function") {
                ui.toggleFormatPanel(true);
              }
            }
          }
        }, parent);
        if (pageRow != null) {
          pageRow.appMenuKey = "aureusPagePanel";
          pageRow.appMenuToggle = true;
          pageRow.setAttribute("aria-checked", String(isPagePanelActive));
          addedRows.unshift(pageRow);
        }

        if (container && firstExisting) {
          for (var ri = 0; ri < addedRows.length; ri++) {
            var row = addedRows[ri];
            var rowParent = row.parentNode || container;
            if (rowParent === container && row !== firstExisting) {
              container.insertBefore(row, firstExisting);
            }
          }
        }
      } catch (_) {}
    })(this.editorUi || this.ui, popupMenu, parent);"""

    electron_app_path = os.path.join(asset_dir, "js", "diagramly", "ElectronApp.js")
    if os.path.exists(electron_app_path):
        with open(electron_app_path, "r", encoding="utf-8") as f:
            ea_js = f.read()

        if view_hook_target in ea_js and "__aureusViewMenuInjected" not in ea_js:
            ea_js = ea_js.replace(
                view_hook_target,
                view_hook_target + "\n\t\t\t\t\t/* __aureusViewMenuInjected */ if (name == 'view') { " + view_helper_iife + " }",
                1
            )

        schedule_anchor = "App.prototype.scheduleAppMenuUpdate = function()"
        if schedule_anchor in ea_js and "__aureusScheduleAppMenuUpdate" not in ea_js:
            ea_js = ea_js.replace(
                schedule_anchor,
                "window.__aureusScheduleAppMenuUpdate = mxUtils.bind(this, function() {\n"
                "\t\tif (typeof this.scheduleAppMenuUpdate === 'function') this.scheduleAppMenuUpdate();\n"
                "\t});\n"
                "\tif (this.editorUi && !this.editorUi.__aureusPanelHostMenuHooked && typeof this.editorUi.addListener === 'function') {\n"
                "\t\tthis.editorUi.__aureusPanelHostMenuHooked = true;\n"
                "\t\tthis.editorUi.addListener('panelHostChanged', mxUtils.bind(this, function() {\n"
                "\t\t\tif (typeof this.scheduleAppMenuUpdate === 'function') this.scheduleAppMenuUpdate();\n"
                "\t\t}));\n"
                "\t}\n\t" + schedule_anchor,
                1
            )

        with open(electron_app_path, "w", encoding="utf-8") as f:
            f.write(ea_js)

    with open(app_min_path, "w", encoding="utf-8") as f:
        f.write(app_js)

    # --- Hook Electron main process for OS/sidebar era, scrollbars, & live accent sync ---
    main_path = os.path.join(tmp_dir, "src", "main", "electron.js")
    with open(main_path, "r", encoding="utf-8") as f:
        main_js = f.read()

    if "import os from 'os';" not in main_js:
        main_js = "import os from 'os';\n" + main_js

    if "execFile" not in main_js:
        main_js = "import { execFile } from 'child_process';\n" + main_js

    import_re = re.compile(
        r"(nativeTheme,\s*)(ipcMain,\s*app,\s*BrowserWindow\}\s*from\s*'electron';)"
    )
    if not import_re.search(main_js):
        sys.exit("Error: Could not find Electron import list in src/main/electron.js")
    main_js = import_re.sub(r"\1systemPreferences, \2", main_js, count=1)
    ipc_hook = "ipcMain.on('openDevTools', (e) =>"
    push_helper = """let lastPushedAccent = null;

  // Reads NSSplitViewItemSidebarDefaultsToFloatingAppearance (app domain first, then NSGlobalDomain)
  const readSidebarPlist = (cb) => {
    const parseBool = (s) => {
      const v = String(s || '').trim().toLowerCase();
      if (v === '1' || v === 'true' || v === 'yes') return true;
      if (v === '0' || v === 'false' || v === 'no') return false;
      return null;
    };
    execFile('defaults', ['read', 'com.jgraph.drawio.desktop', 'NSSplitViewItemSidebarDefaultsToFloatingAppearance'], (errApp, outApp) => {
      const appVal = errApp ? null : parseBool(outApp);
      if (appVal !== null) return cb(appVal);
      execFile('defaults', ['read', '-g', 'NSSplitViewItemSidebarDefaultsToFloatingAppearance'], (errGlob, outGlob) => {
        cb(errGlob ? null : parseBool(outGlob));
      });
    });
  };

  // Reads AppleShowScrollBars (app domain first, then NSGlobalDomain)
  const readShowScrollBars = (cb) => {
    const parseMode = (s) => {
      const v = String(s || '').trim().toLowerCase();
      if (v === 'always') return 'always';
      if (v === 'whenscrolling') return 'when-scrolling';
      if (v === 'automatic') return 'automatic';
      return null;
    };
    execFile('defaults', ['read', 'com.jgraph.drawio.desktop', 'AppleShowScrollBars'], (errApp, outApp) => {
      const appVal = errApp ? null : parseMode(outApp);
      if (appVal) return cb(appVal);
      execFile('defaults', ['read', '-g', 'AppleShowScrollBars'], (errGlob, outGlob) => {
        cb((errGlob ? null : parseMode(outGlob)) || 'automatic');
      });
    });
  };

  // Resolves layout era once at launch:
  //   - Darwin <= 24 (Big Sur - Sequoia): always flat ('goldengate')
  //   - Darwin 25 (Tahoe): floating ('tahoe') unless overridden to false
  //   - Darwin 26+ (Golden Gate): flat ('goldengate') unless overridden to true
  const resolveSystemEra = (cb) => {
    const major = parseInt((os.release() || '0').split('.')[0], 10) || 0;
    if (major < 25) return cb('goldengate');
    const osDefault = major === 25 ? 'tahoe' : 'goldengate';
    readSidebarPlist((floatingPref) => {
      if (floatingPref === true) return cb('tahoe');
      if (floatingPref === false) return cb('goldengate');
      cb(osDefault);
    });
  };

  const pushEraToWindow = (win) => {
    if (process.platform !== 'darwin') return;
    resolveSystemEra((era) => {
      try {
        if (win && win.webContents && !win.webContents.isDestroyed()) {
          win.webContents.executeJavaScript(`window.__setAureusSystemEra && window.__setAureusSystemEra(${JSON.stringify(era)});`).catch(() => {});
        }
      } catch (_) {}
    });
  };

  const pushShowScrollBarsToWindow = (win) => {
    if (process.platform !== 'darwin') return;
    readShowScrollBars((mode) => {
      try {
        if (win && win.webContents && !win.webContents.isDestroyed()) {
          win.webContents.executeJavaScript(`window.__setAureusShowScrollBars && window.__setAureusShowScrollBars(${JSON.stringify(mode)});`).catch(() => {});
        }
      } catch (_) {}
    });
  };

  // Pushes macOS accent color live (Multicolor falls back to Aureus amber)
  const syncAllWindowsAccent = (force = false) => {
    if (process.platform !== 'darwin') return;
    execFile('defaults', ['read', '-g', 'AppleAccentColor'], (err, stdout) => {
      const val = err ? '' : String(stdout || '').trim();
      const c = (val !== '' && systemPreferences.getAccentColor) ? systemPreferences.getAccentColor() : '';
      if (!force && c === lastPushedAccent) return;
      lastPushedAccent = c;
      BrowserWindow.getAllWindows().forEach((w) => {
        try {
          if (w.webContents && !w.webContents.isDestroyed()) {
            w.webContents.executeJavaScript(`window.__setAureusSystemAccent && window.__setAureusSystemAccent(${JSON.stringify(c)});`).catch(() => {});
          }
        } catch (_) {}
      });
    });
  };

  app.on('browser-window-created', (_e, win) => {
    win.webContents.on('dom-ready', () => {
      pushEraToWindow(win);
      pushShowScrollBarsToWindow(win);
      syncAllWindowsAccent(true);
    });
    win.webContents.on('did-finish-load', () => {
      pushEraToWindow(win);
      pushShowScrollBarsToWindow(win);
      syncAllWindowsAccent(true);
    });
  });
  app.on('browser-window-focus', (_e, win) => {
    if (win) pushShowScrollBarsToWindow(win);
    syncAllWindowsAccent(false);
  });
  systemPreferences.on?.('accent-color-changed', () => syncAllWindowsAccent(true));
  """ + ipc_hook

    if ipc_hook not in main_js:
        sys.exit("Error: Could not find openDevTools hook in src/main/electron.js")
    main_js = main_js.replace(ipc_hook, push_helper, 1)
    with open(main_path, "w", encoding="utf-8") as f:
        f.write(main_js)

    # --- Rebuild app.asar with Electron SHA-256 block integrity hashes ---
    blobs = []
    state = {"offset": 0}

    def build_tree(dir_path):
        files = {}
        for name in sorted(os.listdir(dir_path)):
            full = os.path.join(dir_path, name)
            if os.path.isdir(full) and not os.path.islink(full):
                files[name] = build_tree(full)
            else:
                with open(full, "rb") as f:
                    data = f.read()
                size = len(data)
                blocks = (
                    [hashlib.sha256(data[i:i + BLOCK_SIZE]).hexdigest() for i in range(0, max(1, size), BLOCK_SIZE)]
                    if size else [hashlib.sha256(b"").hexdigest()]
                )
                files[name] = {
                    "size": size,
                    "offset": str(state["offset"]),
                    "integrity": {
                        "algorithm": "SHA256",
                        "hash": hashlib.sha256(data).hexdigest(),
                        "blockSize": BLOCK_SIZE,
                        "blocks": blocks
                    }
                }
                blobs.append(data)
                state["offset"] += size
        return {"files": files}

    tree = build_tree(tmp_dir)
    json_bytes = json.dumps(tree, separators=(",", ":")).encode("utf-8")
    pad_len = (4 - (len(json_bytes) % 4)) % 4
    padded_json = json_bytes + (b"\x00" * pad_len)
    out_pickle_size = 8 + len(padded_json)

    with open(asar_out, "wb") as out:
        out.write(struct.pack("<4I", 4, out_pickle_size, out_pickle_size - 4, len(json_bytes)))
        out.write(padded_json)
        for b in blobs:
            out.write(b)
finally:
    shutil.rmtree(tmp_dir, ignore_errors=True)
PY

# ------------------------------------------------------------------------------
# 3. Ad-hoc Code-Sign Modified Application Bundle
# ------------------------------------------------------------------------------
codesign --force --deep --sign - "$APP"
echo "Aureus theme installed cleanly into $APP!"
