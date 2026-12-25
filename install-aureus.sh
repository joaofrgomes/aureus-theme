#!/bin/bash
# ==============================================================================
# Aureus Native Theme Installer (Release / Demo) for draw.io Desktop (macOS)
#
# Tested against draw.io desktop versions 32.8.8-33.0.6;
# later versions may be unsupported until verified.
#
# EXPERIMENTAL & UNSUPPORTED: This theme patch is an experimental demo,
# and is currently unsupported by the author, and NOT affiliated with
# or supported by draw.io Ltd. The draw.io desktop app is signed ad-hoc upon
# installation of this patch, which breaks in-app update installs.
#
# USE THIS DEMO AT YOUR OWN RISK and, if you decide to continuously run draw.io
# desktop while using it, you MUST manually check for updates within the app
# itself via the "draw.io > Check for updates" menu (which notifies you of said
# updates if draw.io is not blocked from connecting to the update server, but
# permanently fails to install them due to ad-hoc signing) and download updates
# manually from https://github.com/jgraph/drawio-desktop/releases.
# Alternatively, you can also manually check for updates by periodically
# visiting that page.
#
# After installing draw.io updates, reinstall the theme if you wish to test
# it with unofficially supported versions; any bug reports are welcome, but no
# guarantee of support or response is given by the author.
#
# Requires a verified Apple-signed original app bundle and creates a
# full-bundle zipped backup archive
# (draw.io-<platform>-<version>_(Apple-signed)_backup-<timestamp>.zip) in the
# chosen backup folder BEFORE patching, so uninstall-aureus.sh can restore
# Apple's signature and automatic updates.
#
# If you wish to customise this theme or develop your own, you may use the
# developer-oriented version of this installer available in the source code
# at this project's GitHub repository.
#
# This notice does not constitute legal advice; review draw.io Ltd's license,
# trademark, and asset terms before forking or redistributing builds including
# or using this project in part or in full.
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DEV_DIR="$SCRIPT_DIR/_developer"
CONF_DEFAULT="$DEV_DIR/.aureus-dev(default).conf"
CONF_LIVE="$DEV_DIR/.aureus-dev.conf"
_SKIP_DEMO_PIN=0
_DEV_GUARD_ACTIVE=0

resolve_real_path() {
  local p="$1"
  [ -n "$p" ] || return 1
  if [ -d "$p" ]; then
    (cd "$p" 2>/dev/null && pwd -P) || printf '%s' "$p"
  else
    printf '%s' "$p"
  fi
}

pin_demo_target_if_empty() {
  local chosen_app="$1"
  [ "${_SKIP_DEMO_PIN:-0}" = "1" ] && return 0
  [ -n "$chosen_app" ] || return 0
  [ -f "$CONF_LIVE" ] || return 0
  [ -z "${AUREUS_TARGET_APP_DEMO:-}" ] || return 0
  bash -n "$CONF_LIVE" >/dev/null 2>&1 || return 0

  local tmp_file="${CONF_LIVE}.$$.tmp"
  /usr/bin/python3 - "$CONF_LIVE" "$tmp_file" "$chosen_app" <<'PY' || return 0
import os, re, sys

conf_path, tmp_path, app_path = sys.argv[1:4]
escaped = app_path.replace("\\", "\\\\").replace('"', '\\"')
pattern = re.compile(r"^AUREUS_TARGET_APP_DEMO=(.*)$")

with open(conf_path, "r", encoding="utf-8") as f:
    lines = f.readlines()

out = []
replaced = False
for line in lines:
    stripped = line.rstrip("\r\n")
    eol = line[len(stripped):]
    m = pattern.match(stripped)
    if m:
        rhs = m.group(1).strip()
        if rhs in ("", '""', "''"):
            out.append(f'AUREUS_TARGET_APP_DEMO="{escaped}"{eol}')
            replaced = True
            continue
    out.append(line)

if not replaced:
    out.append(f'AUREUS_TARGET_APP_DEMO="{escaped}"\n')

with open(tmp_path, "w", encoding="utf-8") as f:
    f.writelines(out)
os.replace(tmp_path, conf_path)
PY
}

mark_dev_guard_acked() {
  local conf_file="$1"
  local tmp_file="${conf_file}.$$.tmp"
  /usr/bin/python3 - "$conf_file" "$tmp_file" <<'PY'
import os, sys

conf_path, tmp_path = sys.argv[1], sys.argv[2]
with open(conf_path, "r", encoding="utf-8") as f:
    lines = f.read().splitlines()

updated = False
out = []
for line in lines:
    if line.startswith("AUREUS_DEV_GUARD_ACK="):
        out.append("AUREUS_DEV_GUARD_ACK=1")
        updated = True
    else:
        out.append(line)

if not updated:
    out.append("AUREUS_DEV_GUARD_ACK=1")

with open(tmp_path, "w", encoding="utf-8") as f:
    f.write("\n".join(out) + "\n")
os.replace(tmp_path, conf_path)
PY
}

print_patcher_header() {
  {
    echo ""
    echo "============== Aureus theme patcher v1.1 (16) for draw.io desktop =============="
    echo ""
  } >&2
}

print_target_banner() {
  local heading="$1" app_path="$2" ver="$3" plat="$4"
  {
    echo "$heading"
    echo "$app_path"
    echo "Version: $ver; Platform: $plat"
    echo ""
  } >&2
}

print_release_guard() {
  echo "WARNING: This installer patches and ad-hoc signs draw.io.app,"
  echo "replacing its Apple signature and breaking in-app update installs"
  echo "(check via draw.io > Check for updates and download releases manually"
  echo "from $RELEASE_URL)."
  echo ""
}

# ==============================================================================
# DEV-ONLY GUARD (AUTO-BYPASSED WHEN NO .aureus-dev.conf IS PRESENT)
#
# Active when _developer/.aureus-dev.conf is present:
#   1. Validates config syntax.
#   2. Prompts once per baseline until AUREUS_DEV_GUARD_ACK=1 is persisted.
# ==============================================================================
AUREUS_TARGET_APP_DEV=""
AUREUS_TARGET_APP_DEMO=""
AUREUS_FULL_BACKUP_ZIP=""
AUREUS_STOCK_ASAR=""
AUREUS_DEV_GUARD_ACK="0"

print_patcher_header

if [ -f "$CONF_LIVE" ]; then
  if ! bash -n "$CONF_LIVE" >/dev/null 2>&1; then
    echo "Dev guard: _developer/.aureus-dev.conf has a syntax error." >&2
    echo "Run ./_developer/_dev-setup.sh --heal-config to quarantine and rebuild it." >&2
    exit 1
  fi

  # shellcheck disable=SC1090
  . "$CONF_LIVE"
  _DEV_GUARD_ACTIVE=1

  if [ "${AUREUS_DEV_GUARD_ACK:-0}" != "1" ]; then
    echo "WARNING: This installer patches and ad-hoc signs draw.io.app,"
    echo "replacing its Apple signature. If you are a developer, running this"
    echo "script before or between dev runs can disrupt your dev baseline"
    echo "until you restore a clean Apple-signed bundle."
    echo ""
    echo "Press Enter to quit (recommended for developers)."
    echo "Are you a tester wanting to try the Aureus theme demo anyway?"
    read -r -p "Type 'test' + Enter to continue and install: " _aureus_override
    case "$_aureus_override" in
      test)
        mark_dev_guard_acked "$CONF_LIVE"
        ;;
      *)
        echo "Aborted."
        exit 1
        ;;
    esac
  fi
elif [ -f "$CONF_DEFAULT" ]; then
  echo "NOTE: Found _developer/.aureus-dev(default).conf without .aureus-dev.conf; bypassing dev guard." >&2
fi

RELEASE_URL="https://github.com/jgraph/drawio-desktop/releases"
TMP="/tmp/drawio-aureus-patch"
STOCK_ASAR_TMP=""

cleanup_install() {
  [ -n "$STOCK_ASAR_TMP" ] && rm -f "$STOCK_ASAR_TMP"
  rm -rf "$TMP"
}
trap cleanup_install EXIT

# ------------------------------------------------------------------------------
# 1. Signing, Metadata, & Bundle Discovery Helpers
# ------------------------------------------------------------------------------
is_apple_signed_bundle() {
  local bundle="$1"
  [ -d "$bundle" ] || return 1
  codesign --verify --deep --strict "$bundle" 2>/dev/null || return 1
  local info
  info=$(codesign -dvvv "$bundle" 2>&1) || return 1
  echo "$info" | grep -q 'Signature=adhoc' && return 1
  echo "$info" | grep -qE 'Authority=(Apple |Developer ID Application:)'
}

read_app_version() {
  local app="$1"
  local ver
  ver=$(defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null || true)
  ver=$(printf '%s' "$ver" | tr -c 'A-Za-z0-9._-' '_' | sed 's/^_//; s/_$//')
  [ -n "$ver" ] && printf '%s' "$ver" || printf 'unknown'
}

read_bundle_archs() {
  local app="$1"
  local exe_name exe_path archs
  exe_name=$(defaults read "$app/Contents/Info" CFBundleExecutable 2>/dev/null || true)
  [ -n "$exe_name" ] || exe_name="draw.io"
  exe_path="$app/Contents/MacOS/$exe_name"
  [ -f "$exe_path" ] || return 1

  if command -v lipo >/dev/null 2>&1; then
    archs=$(lipo -archs "$exe_path" 2>/dev/null || true)
  else
    archs=$(file -b "$exe_path" 2>/dev/null || true)
  fi
  printf '%s' "$archs"
}

detect_bundle_isa() {
  local app="$1"
  local archs has_arm64=0 has_x64=0
  archs=$(read_bundle_archs "$app" || true)

  case " $archs " in
    *" arm64 "*) has_arm64=1 ;;
  esac
  case " $archs " in
    *" x86_64 "*) has_x64=1 ;;
  esac

  if [ "$has_arm64" -eq 1 ] && [ "$has_x64" -eq 1 ]; then
    printf 'universal'
  elif [ "$has_arm64" -eq 1 ]; then
    printf 'arm64'
  elif [ "$has_x64" -eq 1 ]; then
    printf 'x64'
  else
    case "$(uname -m)" in
      arm64) printf 'arm64' ;;
      x86_64) printf 'x64' ;;
      *) printf 'unknown' ;;
    esac
  fi
}

platform_label() {
  case "$1" in
    arm64) printf 'Apple Silicon' ;;
    x64|x86_64) printf 'Intel' ;;
    universal) printf 'Universal' ;;
    *) printf '%s' "$1" ;;
  esac
}

detect_bundle_volume() {
  local app="$1"
  case "$app" in
    /Volumes/*)
      local rest="${app#/Volumes/}"
      printf '/Volumes/%s' "${rest%%/*}"
      ;;
    *)
      printf 'Startup Disk'
      ;;
  esac
}

is_mount_readonly_for_path() {
  local target_dir="$1"
  [ -n "$target_dir" ] && [ -d "$target_dir" ] || return 0
  command -v mount >/dev/null 2>&1 || return 1

  local resolved_dir mount_opts
  resolved_dir=$(cd "$target_dir" 2>/dev/null && pwd -P || printf '%s' "$target_dir")
  [ -n "$resolved_dir" ] || return 0

  mount_opts=$(mount | awk -v p="$resolved_dir" '
    $3 != "" && index(p, $3) == 1 && length($3) > best_len {
      best_len = length($3); opts = $0
    }
    END { print opts }
  ')
  case "$mount_opts" in
    *"(read-only"*|*,"read-only"*|*"ro,"*|*"ro)"*) return 0 ;;
  esac
  return 1
}

is_excluded_install_bundle() {
  local app="$1"
  [ -d "$app" ] || return 0

  case "$app" in
    */AppTranslocation/*|*/.Spotlight-V100/*|*/Backups.backupdb/*|*.sparsebundle/*|*.backupbundle/*|*.dmg/*)
      return 0
      ;;
  esac

  [ -w "$app" ] && [ -w "$(dirname "$app")" ] || return 0

  if command -v df >/dev/null 2>&1; then
    local mount_line
    mount_line=$(df -P "$app" 2>/dev/null | tail -n 1)
    case "$mount_line" in
      *" /Volumes/"*Time*Machine* ) return 0 ;;
    esac
  fi

  is_mount_readonly_for_path "$app" && return 0

  return 1
}

collect_app_candidates() {
  local explicit="$1"
  local raw=() item

  if [ -n "$explicit" ]; then
    raw+=("$explicit")
  else
    [ -d "/Applications/draw.io.app" ] && raw+=("/Applications/draw.io.app")
    [ -d "$HOME/Applications/draw.io.app" ] && raw+=("$HOME/Applications/draw.io.app")
    while IFS= read -r item; do
      [ -n "$item" ] && raw+=("$item")
    done < <(mdfind "kMDItemCFBundleIdentifier == 'com.jgraph.drawio.desktop'" 2>/dev/null || true)
  fi

  local seen="" realp
  for item in "${raw[@]}"; do
    [ -d "$item" ] || continue
    realp=$(cd "$item" 2>/dev/null && pwd -P || printf '%s' "$item")
    case "$seen" in
      *"|${realp}|"*) continue ;;
    esac
    seen="${seen}|${realp}|"
    if is_excluded_install_bundle "$realp"; then
      continue
    fi
    if [ -z "$explicit" ] && ! is_apple_signed_bundle "$realp"; then
      continue
    fi
    printf '%s\n' "$realp"
  done
}

pick_app_candidate() {
  local candidates=("$@")
  local count="${#candidates[@]}"

  if [ "$count" -eq 0 ]; then
    return 1
  fi

  if [ -n "${AUREUS_TARGET_APP_DEMO:-}" ]; then
    local pinned_real=""
    pinned_real=$(cd "$AUREUS_TARGET_APP_DEMO" 2>/dev/null && pwd -P || printf '%s' "$AUREUS_TARGET_APP_DEMO")
    if [ -d "$pinned_real" ] && ! is_excluded_install_bundle "$pinned_real" && is_apple_signed_bundle "$pinned_real"; then
      local pin_ver pin_plat
      pin_ver=$(read_app_version "$pinned_real")
      pin_plat=$(platform_label "$(detect_bundle_isa "$pinned_real")")
      if [ ! -t 0 ]; then
        print_target_banner "Pinned DEMO target found and selected:" "$pinned_real" "$pin_ver" "$pin_plat"
        printf '%s' "$pinned_real"
        return 0
      fi
      print_target_banner "Pinned DEMO target found:" "$pinned_real" "$pin_ver" "$pin_plat"
      local pin_choice
      read -r -p "Use pinned DEMO target? [Y/Enter=use, c=choose another, q/0=quit]: " pin_choice
      case "$pin_choice" in
        ""|y|Y|yes|YES)
          print_target_banner "Pinned DEMO target confirmed and selected:" "$pinned_real" "$pin_ver" "$pin_plat"
          printf '%s' "$pinned_real"
          return 0
          ;;
        0|q|Q|quit|QUIT)
          return 1
          ;;
        c|C|m|M)
          ;;
        *)
          echo "Invalid selection." >&2
          ;;
      esac
    else
      printf 'NOTE: Pinned AUREUS_TARGET_APP_DEMO is missing, read-only, or already patched; falling back to picker.\n' >&2
    fi
  fi

  if [ "$count" -eq 1 ] && [ -z "${AUREUS_TARGET_APP_DEMO:-}" ]; then
    local auto_app auto_ver auto_plat
    auto_app="${candidates[0]}"
    auto_ver=$(read_app_version "$auto_app")
    auto_plat=$(platform_label "$(detect_bundle_isa "$auto_app")")
    print_target_banner "Auto-selected target:" "$auto_app" "$auto_ver" "$auto_plat"
    printf '%s' "$auto_app"
    return 0
  fi

  if [ ! -t 0 ]; then
    local nonint_app nonint_ver nonint_plat
    nonint_app="${candidates[0]}"
    nonint_ver=$(read_app_version "$nonint_app")
    nonint_plat=$(platform_label "$(detect_bundle_isa "$nonint_app")")
    print_target_banner "Auto-selected target:" "$nonint_app" "$nonint_ver" "$nonint_plat"
    printf '%s' "$nonint_app"
    return 0
  fi

  {
    echo "Eligible Apple-signed draw.io bundles found. Choose which one to back up and patch:"
    local i=1 ver isa plat vol status c
    for c in "${candidates[@]}"; do
      ver=$(read_app_version "$c")
      isa=$(detect_bundle_isa "$c")
      plat=$(platform_label "$isa")
      vol=$(detect_bundle_volume "$c")
      status="writable"
      if [ ! -w "$c" ] || is_mount_readonly_for_path "$c"; then
        status="read-only"
      fi
      printf '  %d) v%s (%s, %s) — %s\n' "$i" "$ver" "$plat" "$status" "$vol"
      printf '     %s\n' "$c"
      i=$((i + 1))
    done
    echo "  0/q) Cancel / Quit"
  } >&2

  local sel
  while true; do
    read -r -p "Select [1-${count}/0/q/Enter=quit]: " sel
    case "$sel" in
      ""|0|q|Q) return 1 ;;
      ''|*[!0-9]*) echo "Invalid selection." >&2 ;;
      *)
        if [ "$sel" -ge 1 ] && [ "$sel" -le "$count" ]; then
          printf '%s' "${candidates[$((sel - 1))]}"
          return 0
        fi
        echo "Invalid selection." >&2
        ;;
    esac
  done
}

pick_backup_dir() {
  local default_dir="$HOME/Downloads"
  [ -d "$default_dir" ] || default_dir="$HOME/Desktop"

  if [ ! -t 0 ]; then
    printf '%s' "$default_dir"
    return 0
  fi

  {
    echo "Where should the backup archive of the Apple-signed app bundle be saved?"
    echo "  1) ~/Downloads (default)"
    echo "  2) ~/Desktop"
    echo "  3) Choose another folder (opens macOS folder picker)"
  } >&2
  read -r -p "Select [1/2/3]: " dir_choice

  case "$dir_choice" in
    2) printf '%s' "$HOME/Desktop" ;;
    3)
      if command -v osascript >/dev/null 2>&1; then
        local picked
        picked=$(osascript -e 'POSIX path of (choose folder with prompt "Choose where to save the draw.io backup archive:")' 2>/dev/null || true)
        picked="${picked%/}"
        if [ -n "$picked" ] && [ -d "$picked" ]; then
          printf '%s' "$picked"
        else
          echo "No folder selected; using $default_dir." >&2
          printf '%s' "$default_dir"
        fi
      else
        echo "osascript unavailable; using $default_dir." >&2
        printf '%s' "$default_dir"
      fi
      ;;
    ""|1) printf '%s' "$default_dir" ;;
    *)
      echo "Invalid choice; using $default_dir." >&2
      printf '%s' "$default_dir"
      ;;
  esac
}

# ------------------------------------------------------------------------------
# 2. Patch Core (Monolithic ASAR Unpack, Inject, & Repack)
# ------------------------------------------------------------------------------
# === PATCH_CORE_START ===
run_aureus_asar_patch() {
  local asar_in="$1" asar_out="$2" tmp_dir="$3" script_dir="$4"

  rm -rf "$tmp_dir"
  /usr/bin/python3 - "$asar_in" "$asar_out" "$tmp_dir" "$script_dir" << 'PY'
import hashlib, json, os, re, shutil, struct, sys, time

asar_in, asar_out, tmp_dir, script_dir = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
BLOCK_SIZE = 4 * 1024 * 1024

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

with open(html_file, "r", encoding="utf-8") as f:
    h = f.read()
h = re.sub(r'<link[^>]*href="aureus\.css"[^>]*>\s*', "", h)
h = re.sub(r'<script[^>]*src="aureus\.js"[^>]*></script>\s*', "", h)
head_end = h.rfind("</head>")
if head_end == -1:
    sys.exit("Error: </head> not found in index.html")
h = h[:head_end] + '<link rel="stylesheet" href="aureus.css">\n' + h[head_end:]
main_script = h.find('<script src="js/main.js"></script>')
if main_script == -1:
    sys.exit('Error: <script src="js/main.js"></script> not found in index.html')
h = h[:main_script] + '<script src="aureus.js"></script>\n' + h[main_script:]
with open(html_file, "w", encoding="utf-8") as f:
    f.write(h)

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

    var pagesHost = null;
    for (var pIdx = 0; pIdx < hosts.length; pIdx++) {
      if (hosts[pIdx] && hosts[pIdx].id === "pages") { pagesHost = hosts[pIdx]; break; }
    }
    var pagesAvailable = (pagesHost != null && (!pagesHost.isAvailable || pagesHost.isAvailable(ui))) ||
      typeof ui.showPanelHost === "function";
    if (pagesAvailable) {
      var pagesLabel = (typeof mxResources !== "undefined" && mxResources.get) ? (mxResources.get("pages") || "Pages") : "Pages";
      var dockedPages = document.querySelector(".geSmPageOverview.geSmPageOverviewDocked");
      var dockedPagesVisible = !!(dockedPages && dockedPages.offsetParent !== null);
      var isPagesActive = (ui.currentPanelHost === "pages") || dockedPagesVisible;
      var pagesRow = popupMenu.addItem(pagesLabel, null, function() {
        if (typeof ui.showPanelHost === "function") {
          ui.showPanelHost(ui.currentPanelHost === "pages" ? "format" : "pages");
        }
        if (typeof window.__aureusScheduleAppMenuUpdate === "function") {
          window.__aureusScheduleAppMenuUpdate();
        }
      }, parent);
      if (pagesRow != null) {
        pagesRow.appMenuToggle = true;
        pagesRow.setAttribute("aria-checked", String(isPagesActive));
        var tbody = (popupMenu.table && popupMenu.table.tBodies && popupMenu.table.tBodies[0]) || popupMenu.body || parent;
        if (tbody && pagesRow.parentNode === tbody) {
          var actionLabels = ["action", "ação"];
          if (typeof mxResources !== "undefined" && mxResources.get) {
            var resAction = mxResources.get("action");
            if (resAction) actionLabels.push(String(resAction).trim().toLowerCase());
          }
          var actionRow = null;
          for (var r = tbody.firstChild; r != null; r = r.nextSibling) {
            if (r === pagesRow || !r.cells || r.cells.length < 2) continue;
            var lbl = String((r.cells[1].textContent || "")).trim().toLowerCase();
            if (r.getAttribute("role") !== "separator" && actionLabels.indexOf(lbl) !== -1) {
              actionRow = r;
              break;
            }
          }
          if (actionRow) {
            var sep = actionRow.nextSibling;
            while (sep && sep.getAttribute && sep.getAttribute("role") !== "separator") {
              sep = sep.nextSibling;
            }
            if (sep && sep.parentNode === tbody) {
              tbody.insertBefore(pagesRow, sep);
            } else if (actionRow.nextSibling) {
              tbody.insertBefore(pagesRow, actionRow.nextSibling);
            }
          }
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
PY
}
# === PATCH_CORE_END ===

# ------------------------------------------------------------------------------
# 3. Locate draw.io.app & Verify Preconditions
# ------------------------------------------------------------------------------
APP_ARG="${1:-}"
APP_CANDIDATES=()
while IFS= read -r candidate_line; do
  [ -n "$candidate_line" ] && APP_CANDIDATES+=("$candidate_line")
done < <(collect_app_candidates "$APP_ARG")

APP=$(pick_app_candidate "${APP_CANDIDATES[@]}" || true)

if [ -z "$APP" ] || [ ! -d "$APP" ]; then
  echo "Could not locate a writable Apple-signed draw.io.app bundle (read-only volumes,"
  echo "Time Machine bundles, App Translocation copies, and already-patched copies are excluded)."
  echo "Please pass its path explicitly, e.g.:"
  echo "  bash $0 \"/Applications/draw.io.app\""
  exit 1
fi

if [ -f "$CONF_LIVE" ] && bash -n "$CONF_LIVE" >/dev/null 2>&1; then
  # shellcheck disable=SC1090
  . "$CONF_LIVE"
  if [ -n "${AUREUS_TARGET_APP_DEV:-}" ]; then
    _dev_real=$(resolve_real_path "$AUREUS_TARGET_APP_DEV")
    _app_real=$(resolve_real_path "$APP")
    if [ -n "$_dev_real" ] && [ "$_app_real" = "$_dev_real" ]; then
      {
        echo "ERROR: Target bundle is assigned to AUREUS_TARGET_APP_DEV (dev baseline):"
        echo "  $_app_real"
        echo "Consumer/demo installs must be segregated from the developer target."
      } >&2
      if [ "${AUREUS_ALLOW_DEV_OVERRIDE:-0}" = "1" ] && [ -t 0 ]; then
        echo "OVERRIDE WARNING: Patching the dev target will replace its Apple signature and break dev isolation." >&2
        read -r -p "Type 'override' to proceed anyway (anything else cancels): " _dev_override
        [ "$_dev_override" = "override" ] || { echo "Aborted." >&2; exit 1; }
        _SKIP_DEMO_PIN=1
      else
        echo "Set AUREUS_ALLOW_DEV_OVERRIDE=1 (interactive only) if you intentionally want to override." >&2
        exit 1
      fi
    fi
  fi
fi

RES="$APP/Contents/Resources"

if pgrep -x "draw.io" >/dev/null; then
  echo "Please quit draw.io (Cmd+Q) before running install-aureus.sh."
  exit 1
fi

if [ ! -f "$SCRIPT_DIR/aureus.css" ] || [ ! -f "$SCRIPT_DIR/aureus.js" ]; then
  echo "Missing aureus.css or aureus.js in:"
  echo "  $SCRIPT_DIR"
  exit 1
fi

if [ ! -f "$RES/app.asar" ]; then
  echo "Missing $RES/app.asar"
  exit 1
fi

if ! is_apple_signed_bundle "$APP"; then
  echo "Refusing release/trial install: not an Apple-signed bundle at"
  echo "  $APP"
  echo "Please install a fresh official draw.io release from $RELEASE_URL."
  exit 1
fi

if [ "${_DEV_GUARD_ACTIVE:-0}" -eq 0 ] || [ "${AUREUS_DEV_GUARD_ACK:-0}" = "1" ]; then
  print_release_guard
fi

BACKUP_DIR=$(pick_backup_dir)
mkdir -p "$BACKUP_DIR"

APP_VERSION=$(read_app_version "$APP")
ISA=$(detect_bundle_isa "$APP")
PLATFORM_DISPLAY=$(platform_label "$ISA")
STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_ZIP="$BACKUP_DIR/draw.io-${ISA}-${APP_VERSION}_(Apple-signed)_backup-${STAMP}.zip"
STOCK_ASAR_TMP="/tmp/drawio-aureus-stock-$$.asar"

APP_KB=$(du -sk "$APP" 2>/dev/null | awk '{print $1}')
APP_MB=$(( (${APP_KB:-0} + 512) / 1024 ))

echo "Target app: $APP (version $APP_VERSION, Platform: $PLATFORM_DISPLAY)"
echo "Tested draw.io versions: 32.8.8-33.0.6 (newer versions may be unsupported)."
echo "Experimental and unsupported (not by draw.io). Release/demo mode requires"
echo "a full-bundle backup archive (~${APP_MB} MB) before patching; restore from:"
echo "  $BACKUP_ZIP"
echo "  (DO NOT DELETE or RENAME this archive while using the Aureus theme demo.)"

if [ -t 0 ]; then
  read -r -p "Create backup and install Aureus into $APP? [y/N] " reply
  case "$reply" in
    [Yy]*) ;;
    *) echo "Aborted."; exit 1 ;;
  esac
fi

# ------------------------------------------------------------------------------
# 4. Backup Apple-Signed Bundle, Unpack, Patch, & Repack app.asar
# ------------------------------------------------------------------------------
echo "Creating backup archive of the Apple-signed original app bundle at:"
echo "  $BACKUP_ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$BACKUP_ZIP"
ZIP_KB=$(du -sk "$BACKUP_ZIP" 2>/dev/null | awk '{print $1}')
ZIP_MB=$(( (${ZIP_KB:-0} + 512) / 1024 ))
echo "Saved backup archive (~${ZIP_MB} MB):"
echo "  $BACKUP_ZIP"
echo "  (DO NOT DELETE or RENAME this file.)"

cp "$RES/app.asar" "$STOCK_ASAR_TMP"
run_aureus_asar_patch "$STOCK_ASAR_TMP" "$RES/app.asar" "$TMP" "$SCRIPT_DIR"

# ------------------------------------------------------------------------------
# 5. Ad-hoc Code-Sign Modified Application Bundle
# ------------------------------------------------------------------------------
codesign --force --deep --sign - "$APP"
pin_demo_target_if_empty "$APP" || true
echo "Aureus theme installed cleanly into $APP!"
echo "Full restore archive kept at:"
echo "  $BACKUP_ZIP"
