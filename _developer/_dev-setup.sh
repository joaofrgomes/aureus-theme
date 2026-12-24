#!/bin/bash
# ==============================================================================
# DEV / TESTING ONLY — First-Time Setup, Recovery, & Core Sync Engine
#
# For personal and educational purposes only. Unsupported by the author and
# NOT affiliated with or supported by draw.io Ltd. Ad-hoc signing is NOT a
# substitute for registered developer signing and breaks automatic in-app
# update installs (check via draw.io > Check for updates; download releases
# manually from https://github.com/jgraph/drawio-desktop/releases). This
# notice does not constitute legal advice; review draw.io Ltd's license,
# trademark, and asset terms before forking or redistributing builds of
# draw.io-desktop including or using this project in part or in full.
#
# Lives in _developer/. Manages _developer/.aureus-dev(default).conf and
# .aureus-dev.conf (Modes 1–3 healing, corrupt-config quarantine, and narrow
# path scanning) and _developer/_dev-support/:
#   _dev-support/
#   ├── _aureus-patch-core-scripts/
#   │   └── aureus-patch-core.sh (stock, variants)
#   ├── app-asar-backups/
#   │   └── aureus-app.asar.stock
#   └── full-drawio-backups/
#       └── draw.io-<platform>-<version>_(Apple-signed)_backup-<timestamp>.zip
#
# Tested against draw.io Desktop versions 32.8.8-33.0.6; later versions may
# be unsupported until verified.
# ==============================================================================

set -e
set -E
trap 'rc=$?; echo "ERROR: _dev-setup.sh failed at line ${LINENO} (exit ${rc}): ${BASH_COMMAND}" >&2' ERR

RELEASE_URL="https://github.com/jgraph/drawio-desktop/releases"
REPO_URL="https://github.com/joaofrgomes/aureus-theme"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CONF_DEFAULT="$SCRIPT_DIR/.aureus-dev(default).conf"
CONF_LIVE="$SCRIPT_DIR/.aureus-dev.conf"
SUPPORT_DIR="$SCRIPT_DIR/_dev-support"
CORE_DIR="$SUPPORT_DIR/_aureus-patch-core-scripts"
ASAR_BACKUP_DIR="$SUPPORT_DIR/app-asar-backups"
FULL_BACKUP_DIR="$SUPPORT_DIR/full-drawio-backups"
STOCK_ASAR="$ASAR_BACKUP_DIR/aureus-app.asar.stock"

ensure_support_dirs() {
  mkdir -p "$CORE_DIR" "$ASAR_BACKUP_DIR" "$FULL_BACKUP_DIR"
}

is_uchg_locked() {
  local target="$1"
  [ -e "$target" ] || return 1
  if command -v stat >/dev/null 2>&1; then
    local flags
    flags=$(stat -f '%Sf' "$target" 2>/dev/null || true)
    case ",$flags," in
      *,uchg,*) return 0 ;;
    esac
  fi
  if command -v ls >/dev/null 2>&1; then
    local line
    line=$(ls -ldO "$target" 2>/dev/null || true)
    case "$line" in
      *" uchg"*|*" uchg,"*) return 0 ;;
    esac
  fi
  return 1
}

ensure_default_writable_or_warn() {
  if is_uchg_locked "$CONF_DEFAULT"; then
    echo "ERROR: $CONF_DEFAULT is locked with uchg; cannot overwrite during Mode 1 heal." >&2
    echo "Unlock intentionally with: chflags nouchg \"$CONF_DEFAULT\"" >&2
    return 1
  fi
  return 0
}

sync_core_scripts() {
  local refresh_stock="${1:-0}"
  local live_core="$CORE_DIR/aureus-patch-core.sh"
  local stock_core="$CORE_DIR/aureus-patch-core-stock.sh"
  local candidates_file="$CORE_DIR/app-candidates.sh"
  local installer_script
  installer_script="$(cd "$SCRIPT_DIR/.." && pwd)/install-aureus.sh"

  mkdir -p "$CORE_DIR"
  [ -f "$installer_script" ] || { echo "ERROR: install-aureus.sh not found" >&2; return 1; }

  python3 - "$installer_script" "$live_core" "$candidates_file" <<'INNER'
import re, sys
from pathlib import Path

text = Path(sys.argv[1]).read_text()

def extract_between_markers(src_text: str, start_m: str, end_m: str) -> str:
    s = src_text.find(start_m)
    if s == -1:
        raise SystemExit(f"Missing marker: {start_m}")
    s += len(start_m)
    e = src_text.find(end_m, s)
    if e == -1:
        raise SystemExit(f"Missing marker: {end_m}")
    return src_text[s:e].strip()

def extract_fn_balanced(src_text: str, name: str) -> str:
    m = re.search(rf'(?m)^{re.escape(name)}\(\)\s*\{{', src_text)
    if not m:
        raise SystemExit(f"Missing function: {name}")
    start = m.start()
    depth = 0
    in_single = in_double = esc = False
    for idx in range(m.end() - 1, len(src_text)):
        ch = src_text[idx]
        if esc:
            esc = False
            continue
        if ch == "\\":
            esc = True
            continue
        if ch == "'" and not in_double:
            in_single = not in_single
        elif ch == '"' and not in_single:
            in_double = not in_double
        elif not in_single and not in_double:
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    return src_text[start:idx + 1]
    raise SystemExit(f"Unclosed function: {name}")

candidates_body = "\n\n".join(
    extract_fn_balanced(text, n)
    for n in (
        "platform_label",
        "detect_bundle_volume",
        "is_mount_readonly_for_path",
        "is_excluded_install_bundle",
        "collect_app_candidates",
        "pick_app_candidate",
    )
)
Path(sys.argv[3]).write_text("#!/bin/bash\n\n" + candidates_body + "\n")

patch_body = extract_between_markers(text, "# === PATCH_CORE_START ===", "# === PATCH_CORE_END ===")
Path(sys.argv[2]).write_text(
    "#!/bin/bash\n# AUREUS_CORE_LOADER\n"
    'CANDIDATES_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/app-candidates.sh"\n'
    'if ! declare -F collect_app_candidates >/dev/null 2>&1 && [ -f "$CANDIDATES_FILE" ]; then . "$CANDIDATES_FILE"; fi\n\n'
    + patch_body + "\n"
)
INNER

  chmod +x "$live_core" "$candidates_file"
  if [ "$refresh_stock" -eq 1 ] || [ ! -f "$stock_core" ]; then
    cp "$live_core" "$stock_core"
  fi
  bash -n "$live_core" && bash -n "$candidates_file"
}

heal_core_scripts() {
  local phase="${1:-HEALING}"
  local live_core="$CORE_DIR/aureus-patch-core.sh"
  local candidates_file="$CORE_DIR/app-candidates.sh"
  if [ ! -s "$live_core" ] || [ ! -s "$candidates_file" ]; then
    if [ "$phase" = "OOBE" ]; then
      echo "OOBE: Syncing core patch scripts from install-aureus.sh..." >&2
    else
      echo "HEALING: Restoring core patch scripts from install-aureus.sh..." >&2
    fi
    sync_core_scripts 0
  fi
}

MODE=""
POSITIONAL_ARGS=()
for arg in "$@"; do
  case "$arg" in
    --heal-config|--repair)
      MODE="--heal-config"
      ;;
    --restore-stock-asar)
      MODE="--restore-stock-asar"
      ;;
    --sync-core)
      MODE="--sync-core"
      ;;
    *)
      POSITIONAL_ARGS+=("$arg")
      ;;
  esac
done
EXPLICIT_APP="${POSITIONAL_ARGS[0]:-}"

ensure_support_dirs

if [ "$MODE" = "--sync-core" ]; then
  sync_core_scripts 1
  echo "SYNCED_CORE: $CORE_DIR/aureus-patch-core.sh"
  exit 0
fi

is_apple_signed_bundle() {
  local bundle="$1"
  [ -d "$bundle" ] || return 1
  codesign --verify --deep --strict "$bundle" 2>/dev/null || return 1
  local info
  info=$(codesign -dvvv "$bundle" 2>&1) || return 1
  if printf '%s\n' "$info" | grep -q 'Signature=adhoc'; then
    return 1
  fi
  printf '%s\n' "$info" | grep -qE 'Authority=(Apple |Developer ID Application:)'
}

is_valid_asar_file() {
  local asar_file="$1"
  [ -f "$asar_file" ] && [ -s "$asar_file" ] || return 1
  /usr/bin/python3 - "$asar_file" <<'PY'
import json, struct, sys
p = sys.argv[1]
try:
    with open(p, "rb") as f:
        hdr = f.read(16)
        if len(hdr) < 16:
            sys.exit(1)
        _, json_pickle_size, _, json_len = struct.unpack("<4I", hdr)
        if json_len <= 0 or json_pickle_size < json_len + 4:
            sys.exit(1)
        raw_json = f.read(json_len)
        if len(raw_json) < json_len:
            sys.exit(1)
        data = json.loads(raw_json.decode("utf-8"))
        if not isinstance(data, dict) or "files" not in data:
            sys.exit(1)
except Exception:
    sys.exit(1)
sys.exit(0)
PY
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
  case " $archs " in *" arm64 "*) has_arm64=1 ;; esac
  case " $archs " in *" x86_64 "*) has_x64=1 ;; esac
  if [ "$has_arm64" -eq 1 ] && [ "$has_x64" -eq 1 ]; then printf 'universal'
  elif [ "$has_arm64" -eq 1 ]; then printf 'arm64'
  elif [ "$has_x64" -eq 1 ]; then printf 'x64'
  else
    case "$(uname -m)" in
      arm64) printf 'arm64' ;;
      x86_64) printf 'x64' ;;
      *) printf 'unknown' ;;
    esac
  fi
}

is_excluded_install_bundle() {
  local app="$1"
  [ -d "$app" ] || return 0
  case "$app" in
    */AppTranslocation/*|*/.Spotlight-V100/*|*/Backups.backupdb/*|*.sparsebundle/*|*.backupbundle/*)
      return 0 ;;
  esac
  [ -w "$app" ] || return 0
  if command -v mount >/dev/null 2>&1; then
    local resolved_dir mount_opts
    resolved_dir=$(cd "$app" 2>/dev/null && pwd -P || printf '%s' "$app")
    mount_opts=$(mount | awk -v p="$resolved_dir" '
      $3 != "" && index(p, $3) == 1 && length($3) > best_len {
        best_len = length($3); opts = $0
      }
      END { print opts }
    ')
    case "$mount_opts" in
      *"(read-only"*|*,"read-only"*|*"ro,"*|*"ro)"*) return 0 ;;
    esac
  fi
  return 1
}

collect_app_candidates() {
  local explicit="$1" raw=() item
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
    case "$seen" in *"|${realp}|"*) continue ;; esac
    seen="${seen}|${realp}|"
    is_excluded_install_bundle "$realp" && continue
    printf '%s\n' "$realp"
  done
}

pick_app_candidate() {
  local candidates=("$@") count="${#candidates[@]}"
  [ "$count" -eq 0 ] && return 1
  if [ "$count" -eq 1 ] || [ ! -t 0 ]; then
    printf '%s' "${candidates[0]}"; return 0
  fi
  {
    echo "Multiple draw.io bundles found. Choose target for dev setup:"
    local i=1 ver c
    for c in "${candidates[@]}"; do
      ver=$(read_app_version "$c")
      printf '  %d) v%s\n     %s\n' "$i" "$ver" "$c"
      i=$((i + 1))
    done
    echo "  q) Cancel"
  } >&2
  local sel
  while true; do
    read -r -p "Select [1-${count}/q]: " sel >&2
    case "$sel" in
      0|q|Q) return 1 ;;
      ''|*[!0-9]*) echo "Invalid selection." >&2 ;;
      *) [ "$sel" -ge 1 ] && [ "$sel" -le "$count" ] && {
           printf '%s' "${candidates[$((sel - 1))]}"; return 0; }
         echo "Invalid selection." >&2 ;;
    esac
  done
}

scrub_live_to_default() {
  local src="$1" dst="$2"
  awk '
    /^[[:space:]]*(#|$)/ { print; next }
    /^AUREUS_DEV_GUARD_ACK=/ { print "AUREUS_DEV_GUARD_ACK=0"; next }
    /^[A-Za-z0-9_]+=(0|1|true|false)[[:space:]]*([#].*)?$/ {
      match($0, /^[A-Za-z0-9_]+=/)
      prefix = substr($0, RSTART, RLENGTH)
      comment = ""
      if (match($0, /[[:space:]]+#.*$/)) comment = substr($0, RSTART)
      print prefix "0" comment
      next
    }
    /^[A-Za-z0-9_]+=/ {
      match($0, /^[A-Za-z0-9_]+=/)
      prefix = substr($0, RSTART, RLENGTH)
      comment = ""
      if (match($0, /[[:space:]]+#.*$/)) comment = substr($0, RSTART)
      print prefix comment
      next
    }
    { print }
  ' "$src" > "$dst"
}

quarantine_corrupt_live() {
  local ts broken
  ts=$(date +%Y%m%d-%H%M%S)
  broken="${CONF_LIVE}.broken.${ts}"
  mv "$CONF_LIVE" "$broken"
  grep -E '^(AUREUS_[A-Z0-9_]+=|#)' "$broken" > "${broken}.salvage.txt" 2>/dev/null || true
  echo "Quarantined corrupt .aureus-dev.conf -> $broken" >&2
}

set_conf_key_safe() {
  local key="$1" val="$2" file="$3" only_if_blank="$4" tmp_file
  tmp_file="${file}.$$.tmp"
  /usr/bin/python3 - "$key" "$val" "$file" "$tmp_file" "$only_if_blank" << 'PY'
import os, re, sys

key, val, src, dst, only_if_blank = sys.argv[1:6]
escaped = val.replace("\\", "\\\\").replace('"', '\\"')
pattern = re.compile(rf"^{re.escape(key)}=(.*)$")
blank_re = re.compile(r'^\s*(""|[^#\s]*\s*)$')

with open(src, "r", encoding="utf-8") as f:
    lines = f.readlines()

out = []
replaced = False
for line in lines:
    stripped_nl = line.rstrip("\r\n")
    eol = line[len(stripped_nl):]
    m = pattern.match(stripped_nl)
    if m:
        rhs = m.group(1)
        is_blank = rhs.strip() in ("", '""', "''") or blank_re.match(rhs) is not None
        if only_if_blank != "1" or is_blank:
            out.append(f'{key}="{escaped}"{eol}')
            replaced = True
            continue
    out.append(line)

if not replaced and only_if_blank != "1":
    out.append(f'{key}="{escaped}"\n')

with open(dst, "w", encoding="utf-8") as f:
    f.writelines(out)
os.replace(dst, src)
PY
}

find_candidate_backup_zip() {
  local d item
  for d in "$FULL_BACKUP_DIR" "$HOME/Downloads" "$HOME/Desktop"; do
    [ -d "$d" ] || continue
    for item in "$d"/draw.io-*_\(Apple-signed\)_backup-*.zip; do
      [ -f "$item" ] && { printf '%s' "$item"; return 0; }
    done
  done
  return 1
}

extract_stock_asar_from_zip() {
  local zip_path="$1"
  local stage_dir="/tmp/drawio-aureus-heal-$$"
  rm -rf "$stage_dir"
  mkdir -p "$stage_dir" "$ASAR_BACKUP_DIR"

  if ! ditto -x -k "$zip_path" "$stage_dir" 2>/dev/null; then
    rm -rf "$stage_dir"
    return 1
  fi

  local restored_app src_asar
  restored_app=$(find "$stage_dir" -maxdepth 2 -name "draw.io.app" -type d | head -n 1)
  if [ -z "$restored_app" ] || ! is_apple_signed_bundle "$restored_app"; then
    rm -rf "$stage_dir"
    return 1
  fi

  src_asar="$restored_app/Contents/Resources/app.asar"
  if ! is_valid_asar_file "$src_asar"; then
    rm -rf "$stage_dir"
    return 1
  fi

  if [ -e "$STOCK_ASAR" ]; then
    local ts
    ts=$(date +%Y%m%d-%H%M%S)
    mv "$STOCK_ASAR" "${STOCK_ASAR}.corrupt.${ts}"
    echo "Quarantined suspect stock ASAR -> ${STOCK_ASAR}.corrupt.${ts}" >&2
  fi

  cp "$src_asar" "$STOCK_ASAR"
  rm -rf "$stage_dir"
  echo "Extracted stock app.asar from $(basename "$zip_path") -> $STOCK_ASAR" >&2
  return 0
}

heal_asar_and_zip_crosslinks() {
  local has_orphan_asar=0 stock_asar_valid=0 found_zip="" p

  if [ -d "$ASAR_BACKUP_DIR" ]; then
    for p in "$ASAR_BACKUP_DIR"/app.asar.backup-* "$ASAR_BACKUP_DIR"/aureus-app.asar.stock; do
      if [ -f "$p" ]; then
        has_orphan_asar=1
      fi
    done
  fi

  if [ -f "$STOCK_ASAR" ]; then
    if is_valid_asar_file "$STOCK_ASAR"; then
      stock_asar_valid=1
    else
      local ts
      ts=$(date +%Y%m%d-%H%M%S)
      mv "$STOCK_ASAR" "${STOCK_ASAR}.corrupt.${ts}"
      echo "Quarantined corrupt stock ASAR -> ${STOCK_ASAR}.corrupt.${ts}" >&2
      stock_asar_valid=0
    fi
  fi

  found_zip=$(find_candidate_backup_zip || true)

  if [ "$has_orphan_asar" -eq 1 ] && [ -n "$found_zip" ]; then
    mkdir -p "$FULL_BACKUP_DIR"
    local staged_zip="$FULL_BACKUP_DIR/$(basename "$found_zip")"
    if [ "$found_zip" != "$staged_zip" ] && [ ! -f "$staged_zip" ]; then
      cp "$found_zip" "$staged_zip"
      echo "Adopted full-bundle backup into $staged_zip" >&2
    fi
    [ -f "$CONF_LIVE" ] && set_conf_key_safe "AUREUS_FULL_BACKUP_ZIP" "$staged_zip" "$CONF_LIVE" "1"
    found_zip="$staged_zip"
  fi

  if [ "$stock_asar_valid" -eq 0 ] && [ -n "$found_zip" ]; then
    extract_stock_asar_from_zip "$found_zip" || true
  fi
}

scan_and_fill_paths() {
  [ -f "$CONF_LIVE" ] || return 0
  local found_app="" found_asar="" found_zip="" p
  for p in "/Applications/draw.io.app" "$HOME/Applications/draw.io.app"; do
    [ -d "$p" ] && { found_app="$p"; break; }
  done
  if [ -f "$STOCK_ASAR" ] && is_valid_asar_file "$STOCK_ASAR"; then
    found_asar="$STOCK_ASAR"
  fi
  for p in "$FULL_BACKUP_DIR"/draw.io-*_\(Apple-signed\)_backup-*.zip; do
    [ -f "$p" ] && { found_zip="$p"; break; }
  done

  [ -n "$found_app" ] && set_conf_key_safe "AUREUS_TARGET_APP_DEV" "$found_app" "$CONF_LIVE" "1"
  [ -n "$found_asar" ] && set_conf_key_safe "AUREUS_STOCK_ASAR" "$found_asar" "$CONF_LIVE" "1" || true
  [ -n "$found_zip" ] && set_conf_key_safe "AUREUS_FULL_BACKUP_ZIP" "$found_zip" "$CONF_LIVE" "1" || true
}

heal_configs() {
  local has_default=0 has_live=0 live_valid=0 was_corrupt=0 core_phase="HEALING"
  [ -f "$CONF_DEFAULT" ] && has_default=1
  if [ -f "$CONF_LIVE" ]; then
    has_live=1
    if bash -n "$CONF_LIVE" >/dev/null 2>&1; then
      live_valid=1
    fi
  fi

  if [ "$has_live" -eq 1 ] && [ "$live_valid" -eq 0 ]; then
    quarantine_corrupt_live
    has_live=0
    was_corrupt=1
  fi

  if [ "$has_default" -eq 0 ] && [ "$has_live" -eq 0 ]; then
    echo "ERROR [Mode 3]: Neither .aureus-dev(default).conf nor a valid .aureus-dev.conf exists." >&2
    echo "Restore .aureus-dev(default).conf from $REPO_URL and re-run ./_developer/_dev-setup.sh." >&2
    return 1
  fi

  if [ "$has_live" -eq 0 ] && [ "$has_default" -eq 1 ]; then
    cp "$CONF_DEFAULT" "$CONF_LIVE"
    set_conf_key_safe "AUREUS_DEV_GUARD_ACK" "0" "$CONF_LIVE" "0"
    set_conf_key_safe "AUREUS_PATCH_CORE_SYNC_MODE" "safe" "$CONF_LIVE" "1"
    heal_asar_and_zip_crosslinks
    scan_and_fill_paths
    if [ "$was_corrupt" -eq 1 ]; then
      echo "Healed [Mode 2]: Re-seeded .aureus-dev.conf from .aureus-dev(default).conf (ACK=0)." >&2
    else
      core_phase="OOBE"
      echo "OOBE: Seeded .aureus-dev.conf from .aureus-dev(default).conf (ACK=0)." >&2
    fi
  elif [ "$has_default" -eq 0 ] && [ "$has_live" -eq 1 ]; then
    ensure_default_writable_or_warn || return 1
    scrub_live_to_default "$CONF_LIVE" "$CONF_DEFAULT"
    echo "Healed [Mode 1]: Regenerated .aureus-dev(default).conf from .aureus-dev.conf (ACK=0)." >&2
  else
    heal_asar_and_zip_crosslinks
    scan_and_fill_paths
  fi

  heal_core_scripts "$core_phase"
}

if pgrep -x "draw.io" >/dev/null; then
  echo "Please quit draw.io (Cmd+Q) before running _dev-setup.sh."
  exit 1
fi

heal_configs

if [ "$MODE" = "--heal-config" ]; then
  exit 0
fi

if [ "$MODE" = "--restore-stock-asar" ]; then
  AUREUS_FULL_BACKUP_ZIP=""
  if [ -f "$CONF_LIVE" ] && bash -n "$CONF_LIVE" >/dev/null 2>&1; then
    # shellcheck disable=SC1090
    . "$CONF_LIVE"
  fi
  src_zip="${AUREUS_FULL_BACKUP_ZIP:-}"
  if [ -z "$src_zip" ] || [ ! -f "$src_zip" ]; then
    src_zip=$(find_candidate_backup_zip || true)
  fi
  if [ -z "$src_zip" ] || [ ! -f "$src_zip" ]; then
    echo "ERROR: No compatible full-bundle backup .zip found to rebuild aureus-app.asar.stock." >&2
    exit 1
  fi
  extract_stock_asar_from_zip "$src_zip" || exit 1
  exit 0
fi

APP_CANDIDATES=()
while IFS= read -r line; do
  [ -n "$line" ] && APP_CANDIDATES+=("$line")
done < <(collect_app_candidates "$EXPLICIT_APP")

APP=$(pick_app_candidate "${APP_CANDIDATES[@]}" || true)
[ -n "$APP" ] && [ -d "$APP" ] || {
  echo "Could not locate a writable draw.io.app bundle."
  exit 1
}

RES="$APP/Contents/Resources"
[ -f "$RES/app.asar" ] || { echo "Missing $RES/app.asar"; exit 1; }

if [ -f "$RES/.aureus-patched" ]; then
  echo "NOTE: $APP appears already patched; skipping pristine baseline capture." >&2
  exit 0
fi

if ! is_apple_signed_bundle "$APP"; then
  echo "Refusing dev baseline capture: not an Apple-signed bundle at"
  echo "  $APP"
  echo "Download a fresh official release from $RELEASE_URL."
  exit 1
fi

echo "WARNING: Unsupported by the author; NOT affiliated with or supported"
echo "by draw.io Ltd. Ad-hoc signing is NOT a substitute for registered"
echo "developer signing and breaks in-app update installs"
echo "(check via draw.io > Check for updates; download releases manually from"
echo "$RELEASE_URL)."
echo "This notice does not constitute legal advice; review draw.io Ltd's license,"
echo "trademark, and asset terms before forking or redistributing builds of"
echo "draw.io-desktop including or using this project in part or in full."

APP_VERSION=$(read_app_version "$APP")
ISA=$(detect_bundle_isa "$APP")
STAMP=$(date +%Y%m%d-%H%M%S)
ensure_support_dirs
BACKUP_ZIP="$FULL_BACKUP_DIR/draw.io-${ISA}-${APP_VERSION}_(Apple-signed)_backup-${STAMP}.zip"

echo "DEV / TESTING ONLY: Capturing Apple-signed baseline before patching."
echo "  Full archive: $BACKUP_ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$BACKUP_ZIP"
cp "$RES/app.asar" "$STOCK_ASAR"

PRESERVED_DEMO=""
PRESERVED_SYNC_MODE="safe"
if [ -f "$CONF_LIVE" ] && bash -n "$CONF_LIVE" >/dev/null 2>&1; then
  AUREUS_TARGET_APP_DEMO=""
  AUREUS_PATCH_CORE_SYNC_MODE="safe"
  # shellcheck disable=SC1090
  . "$CONF_LIVE"
  PRESERVED_DEMO="${AUREUS_TARGET_APP_DEMO:-}"
  PRESERVED_SYNC_MODE="${AUREUS_PATCH_CORE_SYNC_MODE:-safe}"
fi

CONF_TMP="$CONF_LIVE.$$.tmp"
cat >"$CONF_TMP" <<EOF
# Aureus Developer Support Configuration (generated by _dev-setup.sh)
AUREUS_TARGET_APP_DEV="$APP"
AUREUS_TARGET_APP_DEMO="$PRESERVED_DEMO"
AUREUS_FULL_BACKUP_ZIP="$BACKUP_ZIP"
AUREUS_STOCK_ASAR="$STOCK_ASAR"
AUREUS_DEV_GUARD_ACK=0
AUREUS_PATCH_CORE_SYNC_MODE="$PRESERVED_SYNC_MODE"
EOF
mv "$CONF_TMP" "$CONF_LIVE"

heal_core_scripts "HEALING"
echo "Baseline captured (NOT patched yet). Run _dev-install-aureus.sh to apply."
