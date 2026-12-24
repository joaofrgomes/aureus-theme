#!/bin/bash
# ==============================================================================
# Aureus Native Theme Uninstaller for draw.io Desktop (macOS)
#
# Universal uninstaller:
#   1. Dev-tools aware: if _developer/.aureus-dev.conf is present, reads
#      AUREUS_TARGET_APP_DEMO / AUREUS_TARGET_APP_DEV to label targets in the
#      picker and warn before restoring over a pinned DEV target.
#   2. Discovers all writable draw.io.app target candidates (instead of
#      silently grabbing /Applications/draw.io.app) and surfaces a numbered
#      picker when multiple bundles exist.
#   3. Discovers compatible backup archives across ~/Downloads, ~/Desktop,
#      _dev-support and _dev-support/full-drawio-backups (when present), and
#      Spotlight (including read-only and Time Machine volumes) using filename
#      platform filtering:
#        draw.io-<platform>-<version>_(Apple-signed)_backup-<timestamp>.zip
#      where <platform> is arm64 (Apple Silicon), x64 (Intel), or universal
#      (Universal).
#   4. Surfaces multiple backup matches via a numbered picker so users can spot
#      old versions or duplicates without silent auto-selection.
#   5. If the app bundle is missing and a backup exists, offers a 3-way
#      destination prompt (1: /Applications, 2: custom folder, 3: quit) with
#      a best-effort GitHub release check.
#   6. If no compatible backup is found, offers a 3-way recovery menu (1: pick
#      .zip or folder, 2: releases URL, 3: quit).
#   7. Enforces two-stage validation (filename/platform gate before extraction,
#      Apple signature, Info.plist version/slice check, and mismatch warnings
#      after staging in /tmp) without ever deleting backup archives.
# ==============================================================================

set -e

RELEASE_URL="https://github.com/jgraph/drawio-desktop/releases"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DEV_DIR="$SCRIPT_DIR/_developer"
CONF_LIVE="$DEV_DIR/.aureus-dev.conf"

# ------------------------------------------------------------------------------
# 0. Optional Dev-Config Awareness (read-only)
# ------------------------------------------------------------------------------
AUREUS_TARGET_APP_DEV=""
AUREUS_TARGET_APP_DEMO=""
DEV_CONF_ACTIVE=0
if [ -f "$CONF_LIVE" ] && bash -n "$CONF_LIVE" >/dev/null 2>&1; then
  # shellcheck disable=SC1090
  . "$CONF_LIVE"
  DEV_CONF_ACTIVE=1
fi

_resolve_path() {
  local p="$1"
  [ -n "$p" ] || return 0
  if [ -d "$p" ]; then
    (cd "$p" 2>/dev/null && pwd -P) || printf '%s' "$p"
  else
    printf '%s' "$p"
  fi
}

DEV_TARGET_REAL=$(_resolve_path "${AUREUS_TARGET_APP_DEV:-}")
DEMO_TARGET_REAL=$(_resolve_path "${AUREUS_TARGET_APP_DEMO:-}")

print_uninstaller_header() {
  {
    echo ""
    echo "============ Aureus theme uninstaller v1.1 (14) for draw.io desktop ============"
    echo ""
  } >&2
}

# ------------------------------------------------------------------------------
# 1. Signing, Metadata, & Target/Archive Discovery Helpers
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

host_arch_tag() {
  case "$(uname -m)" in
    arm64) printf 'arm64' ;;
    x86_64) printf 'x64' ;;
    *) printf 'unknown' ;;
  esac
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

is_excluded_target_bundle() {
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

print_omissions() {
  echo "Left untouched: backup archive(s) were not deleted."
  echo "Left untouched: Aureus files were not deleted (remove manually if desired):"
  echo "  $SCRIPT_DIR"
}

parse_backup_filename_isa() {
  local name
  name=$(basename "$1")
  case "$name" in
    draw.io-arm64-*_\(Apple-signed\)_backup-*.zip) printf 'arm64'; return 0 ;;
    draw.io-x64-*_\(Apple-signed\)_backup-*.zip) printf 'x64'; return 0 ;;
    draw.io-universal-*_\(Apple-signed\)_backup-*.zip) printf 'universal'; return 0 ;;
    *) return 1 ;;
  esac
}

parse_backup_version() {
  local name
  name=$(basename "$1")
  printf '%s' "$name" | sed -n 's/^draw\.io-[^-]*-\([^_]*\)_(Apple-signed)_backup-.*\.zip$/\1/p'
}

parse_backup_timestamp() {
  local name
  name=$(basename "$1")
  printf '%s' "$name" | sed -n 's/^draw\.io-.*_(Apple-signed)_backup-\(.*\)\.zip$/\1/p'
}

detect_target_bundle_version() {
  local app="$1" ver
  [ -d "$app" ] || return 1
  ver=$(defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null || true)
  ver=$(printf '%s' "$ver" | tr -c 'A-Za-z0-9._-' '_' | sed 's/^_//; s/_$//')
  [ -n "$ver" ] && printf '%s' "$ver"
}

detect_target_bundle_isa() {
  local app="$1" archs has_arm64=0 has_x64=0
  [ -d "$app" ] || return 1
  archs=$(read_bundle_slices "$app" || true)
  case " $archs " in *" arm64 "*) has_arm64=1 ;; esac
  case " $archs " in *" x86_64 "*) has_x64=1 ;; esac
  if [ "$has_arm64" -eq 1 ] && [ "$has_x64" -eq 1 ]; then printf 'universal'
  elif [ "$has_arm64" -eq 1 ]; then printf 'arm64'
  elif [ "$has_x64" -eq 1 ]; then printf 'x64'
  else host_arch_tag
  fi
}

collect_target_app_candidates() {
  local explicit="$1"
  local raw=() item

  if [ -n "$explicit" ]; then
    raw+=("$explicit")
  else
    [ -n "$DEMO_TARGET_REAL" ] && [ -d "$DEMO_TARGET_REAL" ] && raw+=("$DEMO_TARGET_REAL")
    [ -n "$DEV_TARGET_REAL" ] && [ -d "$DEV_TARGET_REAL" ] && raw+=("$DEV_TARGET_REAL")
    [ -d "/Applications/draw.io.app" ] && raw+=("/Applications/draw.io.app")
    [ -d "$HOME/Applications/draw.io.app" ] && raw+=("$HOME/Applications/draw.io.app")
    if command -v mdfind >/dev/null 2>&1; then
      while IFS= read -r item; do
        [ -n "$item" ] && raw+=("$item")
      done < <(mdfind "kMDItemCFBundleIdentifier == 'com.jgraph.drawio.desktop'" 2>/dev/null || true)
    fi
  fi

  local seen="" realp
  for item in "${raw[@]}"; do
    [ -d "$item" ] || continue
    realp=$(cd "$item" 2>/dev/null && pwd -P || printf '%s' "$item")
    case "$seen" in
      *"|${realp}|"*) continue ;;
    esac
    seen="${seen}|${realp}|"
    is_excluded_target_bundle "$realp" && continue
    if [ -z "$explicit" ] && is_apple_signed_bundle "$realp"; then
      continue
    fi
    printf '%s\n' "$realp"
  done
}

pick_target_app_candidate() {
  local candidates=("$@")
  local count="${#candidates[@]}"

  if [ "$count" -eq 0 ]; then
    return 1
  elif [ "$count" -eq 1 ]; then
    printf '%s' "${candidates[0]}"
    return 0
  fi

  if [ ! -t 0 ]; then
    printf '%s' "${candidates[0]}"
    return 0
  fi

  {
    echo "Multiple draw.io.app bundles found. Choose which TARGET to restore/uninstall:"
    local i=1 c ver isa plat vol sig tag
    for c in "${candidates[@]}"; do
      ver=$(detect_target_bundle_version "$c" || printf 'unknown')
      isa=$(detect_target_bundle_isa "$c" || printf 'unknown')
      plat=$(platform_label "$isa")
      vol=$(detect_bundle_volume "$c")
      if is_apple_signed_bundle "$c"; then
        sig="Apple-signed"
      else
        sig="patched/ad-hoc"
      fi
      tag=""
      if [ "${DEV_CONF_ACTIVE:-0}" -eq 1 ]; then
        [ -n "$DEMO_TARGET_REAL" ] && [ "$c" = "$DEMO_TARGET_REAL" ] && tag="${tag} [DEMO PIN]"
        [ -n "$DEV_TARGET_REAL" ] && [ "$c" = "$DEV_TARGET_REAL" ] && tag="${tag} [DEV PIN]"
      fi
      printf '  %d) v%s (%s, %s) — %s%s\n' "$i" "$ver" "$plat" "$sig" "$vol" "$tag"
      printf '     %s\n' "$c"
      i=$((i + 1))
    done
    echo "  0/q) Cancel / Quit"
  } >&2

  local sel
  while true; do
    read -r -p "Select target [1-${count}/0/q]: " sel
    case "$sel" in
      ""|0|q|Q) return 1 ;;
      *[!0-9]*) echo "Invalid selection." >&2 ;;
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

fetch_latest_drawio_version() {
  command -v curl >/dev/null 2>&1 || return 1
  local raw tag
  raw=$(curl -fsSL --max-time 3 \
    "https://api.github.com/repos/jgraph/drawio-desktop/releases/latest" \
    2>/dev/null) || return 1
  tag=$(printf '%s' "$raw" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' | head -n 1)
  [ -n "$tag" ] && printf '%s' "$tag"
}

is_older_version() {
  local v1="$1" v2="$2"
  [ -n "$v1" ] && [ -n "$v2" ] || return 1
  [ "$v1" = "$v2" ] && return 1
  /usr/bin/python3 - "$v1" "$v2" <<'PY'
import re, sys

def parse(v):
    return [int(x) for x in re.findall(r'\d+', v)]

a, b = parse(sys.argv[1]), parse(sys.argv[2])
sys.exit(0 if a < b else 1)
PY
}

read_bundle_slices() {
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

is_filename_compatible_with_host() {
  local file_isa="$1" host_isa="$2"
  case "$host_isa" in
    arm64) [ "$file_isa" = "arm64" ] || [ "$file_isa" = "universal" ] ;;
    x64)   [ "$file_isa" = "x64" ]   || [ "$file_isa" = "universal" ] ;;
    *)     [ -n "$file_isa" ] ;;
  esac
}

collect_backup_candidates() {
  local host_isa
  host_isa=$(host_arch_tag)
  local dirs=(
    "$HOME/Downloads"
    "$HOME/Desktop"
  )
  if [ -d "$SCRIPT_DIR/_developer/_dev-support" ]; then
    dirs+=("$SCRIPT_DIR/_developer/_dev-support")
  fi
  if [ -d "$SCRIPT_DIR/_developer/_dev-support/full-drawio-backups" ]; then
    dirs+=("$SCRIPT_DIR/_developer/_dev-support/full-drawio-backups")
  fi
  local raw=() item d

  for d in "${dirs[@]}"; do
    [ -d "$d" ] || continue
    for item in "$d"/draw.io-*_\(Apple-signed\)_backup-*.zip; do
      [ -f "$item" ] && raw+=("$item")
    done
  done

  if command -v mdfind >/dev/null 2>&1; then
    while IFS= read -r item; do
      case "$(basename "$item")" in
        draw.io-*_\(Apple-signed\)_backup-*.zip)
          [ -f "$item" ] && raw+=("$item")
          ;;
      esac
    done < <(mdfind -name "_(Apple-signed)_backup-" 2>/dev/null || true)
  fi

  local seen="" realp file_isa
  for item in "${raw[@]}"; do
    [ -f "$item" ] || continue
    realp=$(cd "$(dirname "$item")" 2>/dev/null && pwd -P)/$(basename "$item")
    case "$seen" in
      *"|${realp}|"*) continue ;;
    esac
    seen="${seen}|${realp}|"
    file_isa=$(parse_backup_filename_isa "$realp" || true)
    [ -n "$file_isa" ] || continue
    is_filename_compatible_with_host "$file_isa" "$host_isa" || continue
    printf '%s\n' "$realp"
  done
}

prioritize_candidates_for_target() {
  local target_isa="${1:-}" target_ver="${2:-}"
  shift 2
  local candidates=("$@")
  [ "${#candidates[@]}" -eq 0 ] && return 0

  /usr/bin/python3 - "$target_isa" "$target_ver" "${candidates[@]}" <<'PY'
import os, re, sys

target_isa = sys.argv[1]
target_ver = sys.argv[2]
paths = sys.argv[3:]

pat = re.compile(r'^draw\.io-([^-]+)-([^_]+)_\(Apple-signed\)_backup-(.+)\.zip$')

def key_fn(p):
    name = os.path.basename(p)
    m = pat.match(name)
    isa = m.group(1) if m else ''
    ver = m.group(2) if m else ''
    ts = m.group(3) if m else ''
    try:
        mtime = os.path.getmtime(p)
    except OSError:
        mtime = 0.0
    tier = (
        3 if (target_isa and target_ver and isa == target_isa and ver == target_ver) else
        2 if (target_ver and ver == target_ver) else
        1 if (target_isa and isa == target_isa) else
        0
    )
    return (tier, ts, mtime, name)

for p in sorted(paths, key=key_fn, reverse=True):
    print(p)
PY
}

pick_backup_candidate() {
  local candidates=("$@")
  local count="${#candidates[@]}"

  if [ "$count" -eq 0 ]; then
    return 1
  elif [ "$count" -eq 1 ]; then
    printf '%s' "${candidates[0]}"
    return 0
  fi

  if [ ! -t 0 ]; then
    printf '%s' "${candidates[0]}"
    return 0
  fi

  {
    echo "Multiple compatible backup archives found (check versions/duplicates):"
    local i=1 c ver isa label ts dir_p base_p
    for c in "${candidates[@]}"; do
      isa=$(parse_backup_filename_isa "$c" || printf '?')
      label=$(platform_label "$isa")
      ver=$(parse_backup_version "$c")
      [ -n "$ver" ] || ver="unknown"
      ts=$(parse_backup_timestamp "$c")
      [ -n "$ts" ] || ts="unknown"
      dir_p=$(dirname "$c")
      base_p=$(basename "$c")
      printf '  %d) v%s (%s) — %s\n     %s\n     %s\n' "$i" "$ver" "$label" "$ts" "$dir_p" "$base_p"
      i=$((i + 1))
    done
    echo "  0/q) Open recovery menu"
  } >&2

  local sel
  while true; do
    read -r -p "Select backup [1-${count}/0/q]: " sel
    case "$sel" in
      0|q|Q) return 1 ;;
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

find_newest_zip_in_dir() {
  local dir="$1"
  local host_isa
  host_isa=$(host_arch_tag)
  local item file_isa
  local matches=()

  for item in "$dir"/draw.io-*_\(Apple-signed\)_backup-*.zip; do
    [ -f "$item" ] || continue
    file_isa=$(parse_backup_filename_isa "$item" || true)
    [ -n "$file_isa" ] || continue
    if is_filename_compatible_with_host "$file_isa" "$host_isa"; then
      matches+=("$item")
    fi
  done

  [ "${#matches[@]}" -eq 0 ] && return 0

  /usr/bin/python3 - "${matches[@]}" <<'PY' | head -n 1
import os, re, sys

def sort_key(path):
    name = os.path.basename(path)
    m = re.search(r'_\(Apple-signed\)_backup-(.+)\.zip$', name)
    ts = m.group(1) if m else ''
    try:
        mtime = os.path.getmtime(path)
    except OSError:
        mtime = 0.0
    return (ts, mtime, name)

for p in sorted(sys.argv[1:], key=sort_key, reverse=True):
    print(p)
PY
}

# ------------------------------------------------------------------------------
# 2. Two-Stage Backup Verification & Recovery Prompts
# ------------------------------------------------------------------------------
verify_and_restore_zip() {
  local zip_path="$1"
  local target_app="$2"
  local host_isa host_label file_isa file_ver
  host_isa=$(host_arch_tag)
  host_label=$(platform_label "$host_isa")

  if [ ! -f "$zip_path" ]; then
    echo "Invalid file: archive does not exist:"
    echo "  $zip_path"
    return 2
  fi

  file_isa=$(parse_backup_filename_isa "$zip_path" || true)
  file_ver=$(parse_backup_version "$zip_path" || true)
  if [ -z "$file_isa" ]; then
    echo "Invalid file name: $(basename "$zip_path")"
    echo "Expected: draw.io-<platform>-<version>_(Apple-signed)_backup-<timestamp>.zip"
    echo "Do not rename Aureus backup archives. Please provide a backup compatible"
    echo "with your Mac or download a fresh copy from the official draw.io repository."
    return 2
  fi

  if [ "$host_isa" = "arm64" ] && [ "$file_isa" = "x64" ]; then
    echo "Backup filename indicates an Intel build, which is incompatible with"
    echo "your Apple Silicon Mac. Please provide a compatible backup or download a"
    echo "fresh copy from the official draw.io repository."
    return 2
  fi

  if [ "$host_isa" = "x64" ] && [ "$file_isa" = "arm64" ]; then
    echo "Backup filename indicates an Apple Silicon build, which is incompatible"
    echo "with your Intel Mac. Please provide a compatible backup or download a"
    echo "fresh copy from the official draw.io repository."
    return 2
  fi

  local stage_dir="/tmp/drawio-aureus-restore-$$"
  rm -rf "$stage_dir"
  mkdir -p "$stage_dir"
  trap 'rm -rf "$stage_dir"' RETURN

  if ! ditto -x -k "$zip_path" "$stage_dir" 2>/dev/null; then
    echo "Invalid file contents: could not extract archive:"
    echo "  $zip_path"
    return 1
  fi

  local restored_app
  restored_app=$(find "$stage_dir" -maxdepth 2 -name "draw.io.app" -type d | head -n 1)
  if [ -z "$restored_app" ] || ! is_apple_signed_bundle "$restored_app"; then
    echo "Invalid file contents: archive does not contain a verified Apple-signed"
    echo "draw.io.app bundle:"
    echo "  $zip_path"
    return 1
  fi

  local slices has_arm64=0 has_x64=0 actual_isa="unknown" actual_ver=""
  slices=$(read_bundle_slices "$restored_app" || true)
  case " $slices " in
    *" arm64 "*) has_arm64=1 ;;
  esac
  case " $slices " in
    *" x86_64 "*) has_x64=1 ;;
  esac
  if [ "$has_arm64" -eq 1 ] && [ "$has_x64" -eq 1 ]; then actual_isa="universal"
  elif [ "$has_arm64" -eq 1 ]; then actual_isa="arm64"
  elif [ "$has_x64" -eq 1 ]; then actual_isa="x64"
  fi

  if [ "$host_isa" = "arm64" ]; then
    if [ "$has_arm64" -ne 1 ]; then
      echo "Invalid file contents: backup app bundle is an Intel executable,"
      echo "which renders it incompatible with your Apple Silicon Mac. Please"
      echo "provide a compatible backup or download a fresh copy from draw.io."
      return 1
    fi
    if [ "$file_isa" = "universal" ] && [ "$has_x64" -ne 1 ]; then
      echo "Note: $(basename "$zip_path") is labeled Universal, but its"
      echo "executable only has an Apple Silicon slice; restoring for your Mac."
    fi
  elif [ "$host_isa" = "x64" ]; then
    if [ "$has_x64" -ne 1 ]; then
      echo "Invalid file contents: backup app bundle is an Apple Silicon"
      echo "executable, which renders it incompatible with your Intel Mac. Please"
      echo "provide a compatible backup or download a fresh copy from draw.io."
      return 1
    fi
    if [ "$file_isa" = "universal" ] && [ "$has_arm64" -ne 1 ]; then
      echo "Warning: $(basename "$zip_path") is labeled Universal, but it is"
      echo "an Intel-only build (missing the Apple Silicon slice)."
      if [ -t 0 ]; then
        read -r -p "Restore on your ${host_label} Mac anyway? [y/N] " reply
        case "$reply" in
          [Yy]*) ;;
          *)
            echo "Aborted restoration; archive and app were left untouched."
            return 1
            ;;
        esac
      fi
    fi
  fi

  actual_ver=$(detect_target_bundle_version "$restored_app" || true)
  local mismatch=0
  if [ -n "$file_ver" ] && [ -n "$actual_ver" ] && [ "$file_ver" != "$actual_ver" ]; then
    echo "WARNING: Archive filename claims v${file_ver}, but staged bundle Info.plist is v${actual_ver}." >&2
    mismatch=1
  fi
  if [ "$file_isa" != "$actual_isa" ] && [ "$file_isa" != "universal" ] && [ "$actual_isa" != "unknown" ]; then
    echo "WARNING: Archive filename claims ${file_isa}, but staged bundle binary is ${actual_isa}." >&2
    mismatch=1
  fi
  if [ -d "$target_app" ] && [ -n "$actual_ver" ]; then
    local target_ver
    target_ver=$(detect_target_bundle_version "$target_app" || true)
    if [ -n "$target_ver" ] && [ "$target_ver" != "$actual_ver" ]; then
      echo "WARNING: Staged bundle is v${actual_ver}, which differs from existing target v${target_ver}." >&2
      mismatch=1
    fi
  fi

  if [ "$mismatch" -eq 1 ]; then
    if [ ! -t 0 ]; then
      echo "ERROR: Refusing non-interactive restore on archive/bundle mismatch." >&2
      return 1
    fi
    printf 'Restore staged bundle (v%s, %s) into %s anyway? [y/N] ' "${actual_ver:-unknown}" "$actual_isa" "$target_app" >&2
    read -r _mm_reply
    case "$_mm_reply" in
      [Yy]|[Yy][eE][sS]) ;;
      *)
        echo "Aborted restoration; archive and app were left untouched."
        return 1
        ;;
    esac
  fi

  rm -rf "$target_app"
  mkdir -p "$(dirname "$target_app")"
  ditto "$restored_app" "$target_app"
  return 0
}

pick_restore_destination_when_missing() {
  local backup_ver="${1:-}"
  local latest_ver="${2:-}"

  if [ ! -t 0 ]; then
    printf '/Applications/draw.io.app'
    return 0
  fi

  {
    echo "draw.io.app was not found, but a compatible backup archive is available."
    echo "Where would you like to restore it?"
    echo "  1) Restore into /Applications/draw.io.app"
    echo "  2) Choose a custom folder (opens macOS folder picker)"
    echo "  3) Quit"
    if [ -n "$latest_ver" ] && [ -n "$backup_ver" ] \
      && is_older_version "$backup_ver" "$latest_ver"; then
      echo "Update available: v${latest_ver} is newer than your v${backup_ver} backup."
      echo "You can download a fresh copy from:"
      echo "  $RELEASE_URL"
    else
      echo "You can also download a fresh copy from:"
      echo "  $RELEASE_URL"
    fi
  } >&2

  local dest_choice picked
  while true; do
    read -r -p "Select [1/2/3]: " dest_choice
    case "$dest_choice" in
      1) printf '/Applications/draw.io.app'; return 0 ;;
      2)
        if command -v osascript >/dev/null 2>&1; then
          picked=$(osascript -e 'POSIX path of (choose folder with prompt "Choose the folder to restore draw.io.app into:")' 2>/dev/null || true)
          picked="${picked%/}"
          if [ -n "$picked" ] && [ -d "$picked" ]; then
            printf '%s/draw.io.app' "$picked"
            return 0
          fi
          echo "No folder selected." >&2
        else
          echo "osascript unavailable; cannot open macOS folder picker." >&2
        fi
        ;;
      3) return 1 ;;
      *) echo "Invalid choice. Please enter 1, 2, or 3." >&2 ;;
    esac
  done
}

pick_backup_via_macos() {
  if ! command -v osascript >/dev/null 2>&1; then
    echo "osascript unavailable; cannot open macOS file/folder picker." >&2
    return 1
  fi

  local kind_choice picked
  {
    echo "Pick by:"
    echo "  1) .zip backup file"
    echo "  2) Folder containing backup .zip"
  } >&2
  read -r -p "Select [1/2]: " kind_choice

  case "$kind_choice" in
    2)
      picked=$(osascript -e 'POSIX path of (choose folder with prompt "Choose the folder containing your draw.io backup archive:")' 2>/dev/null || true)
      ;;
    ""|1)
      picked=$(osascript -e 'POSIX path of (choose file of type {"zip"} with prompt "Choose your draw.io backup .zip archive:")' 2>/dev/null || true)
      ;;
    *)
      echo "Invalid selection." >&2
      return 1
      ;;
  esac

  picked="${picked%/}"
  [ -n "$picked" ] || return 1
  printf '%s' "$picked"
}

recovery_menu_loop() {
  local target_app="$1"

  if [ ! -t 0 ]; then
    echo "No compatible backup found in ~/Downloads, ~/Desktop, or _dev-support,"
    echo "and no interactive terminal is available. You can download a fresh copy from:"
    echo "  $RELEASE_URL"
    return 1
  fi

  while true; do
    echo ""
    echo "No compatible backup archive for your platform was found in"
    echo "~/Downloads, ~/Desktop, or _dev-support."
    echo "  1) Pick the backup saved elsewhere (.zip file or folder)"
    echo "  2) Download a fresh copy from the official draw.io repository"
    echo "  3) Quit"
    read -r -p "Select [1/2/3]: " choice

    case "$choice" in
      1)
        local picked candidate
        picked=$(pick_backup_via_macos || true)
        if [ -z "$picked" ]; then
          echo "No file or folder selected."
          continue
        fi

        if [ -d "$picked" ]; then
          candidate=$(find_newest_zip_in_dir "$picked" || true)
          if [ -z "$candidate" ]; then
            echo "Invalid file name: no compatible backup archive found in:"
            echo "  $picked"
            continue
          fi
        else
          candidate="$picked"
        fi

        if verify_and_restore_zip "$candidate" "$target_app"; then
          echo "Restored original signed app bundle into:"
          echo "  $target_app"
          echo "Apple's signature and automatic updates are preserved."
          return 0
        fi
        ;;
      2)
        echo "You can download a fresh signed copy of draw.io from:"
        echo "  $RELEASE_URL"
        if command -v open >/dev/null 2>&1; then
          read -r -p "Open the official releases page in your browser? [y/N] " open_reply
          case "$open_reply" in
            [Yy]*) open "$RELEASE_URL" ;;
          esac
        fi
        return 1
        ;;
      3)
        return 1
        ;;
      *)
        echo "Invalid choice. Please enter 1, 2, or 3."
        ;;
    esac
  done
}

# ------------------------------------------------------------------------------
# 3. Locate Target draw.io.app & Check Preconditions
# ------------------------------------------------------------------------------
print_uninstaller_header

if pgrep -x "draw.io" >/dev/null; then
  echo "Please quit draw.io (Cmd+Q) before running uninstall-aureus.sh."
  exit 1
fi

APP_ARG="${1:-}"
TARGET_CANDIDATES=()
while IFS= read -r app_line; do
  [ -n "$app_line" ] && TARGET_CANDIDATES+=("$app_line")
done < <(collect_target_app_candidates "$APP_ARG")

if [ "${#TARGET_CANDIDATES[@]}" -eq 0 ]; then
  TARGET_APP="${APP_ARG:-/Applications/draw.io.app}"
else
  TARGET_APP=$(pick_target_app_candidate "${TARGET_CANDIDATES[@]}" || true)
  if [ -z "$TARGET_APP" ]; then
    echo "Aborted."
    print_omissions
    exit 1
  fi
fi

TARGET_REAL=$(_resolve_path "$TARGET_APP")
if [ -n "$APP_ARG" ] && [ -d "$TARGET_APP" ] && is_apple_signed_bundle "$TARGET_APP"; then
  echo "WARNING: Explicit target is already Apple-signed (clean baseline):"
  echo "  $TARGET_APP"
  if [ -t 0 ]; then
    read -r -p "Overwrite this Apple-signed bundle anyway? [y/N] " _clean_ok
    case "$_clean_ok" in
      [Yy]*) ;;
      *) echo "Aborted."; print_omissions; exit 1 ;;
    esac
  else
    echo "Refusing non-interactive restore over an already Apple-signed bundle." >&2
    print_omissions
    exit 1
  fi
fi

if [ "${DEV_CONF_ACTIVE:-0}" -eq 1 ] && [ -n "$DEV_TARGET_REAL" ] && [ "$TARGET_REAL" = "$DEV_TARGET_REAL" ] && [ -t 0 ]; then
  echo "WARNING: Selected target matches your pinned DEV app (AUREUS_TARGET_APP_DEV):"
  echo "  $TARGET_APP"
  read -r -p "Restore/overwrite your pinned DEV target anyway? [y/N] " _dev_ok
  case "$_dev_ok" in
    [Yy]*) ;;
    *) echo "Aborted."; print_omissions; exit 1 ;;
  esac
fi

BACKUP_CANDIDATES=()
while IFS= read -r zip_line; do
  [ -n "$zip_line" ] && BACKUP_CANDIDATES+=("$zip_line")
done < <(collect_backup_candidates)

if [ "${#BACKUP_CANDIDATES[@]}" -gt 1 ] && [ -d "$TARGET_APP" ]; then
  TARGET_ISA=$(detect_target_bundle_isa "$TARGET_APP" || true)
  TARGET_VER=$(detect_target_bundle_version "$TARGET_APP" || true)
  PRIORITIZED_CANDIDATES=()
  while IFS= read -r zip_line; do
    [ -n "$zip_line" ] && PRIORITIZED_CANDIDATES+=("$zip_line")
  done < <(prioritize_candidates_for_target "$TARGET_ISA" "$TARGET_VER" "${BACKUP_CANDIDATES[@]}")
  if [ "${#PRIORITIZED_CANDIDATES[@]}" -gt 0 ]; then
    BACKUP_CANDIDATES=("${PRIORITIZED_CANDIDATES[@]}")
  fi
fi

ZIP_CANDIDATE=$(pick_backup_candidate "${BACKUP_CANDIDATES[@]}" || true)

# ------------------------------------------------------------------------------
# 4. Restore Flow (Missing Bundle, Verified Zip, & Recovery Menu)
# ------------------------------------------------------------------------------
if [ ! -d "$TARGET_APP" ]; then
  if [ -n "$ZIP_CANDIDATE" ] && [ -f "$ZIP_CANDIDATE" ]; then
    BACKUP_VER=$(parse_backup_version "$ZIP_CANDIDATE")
    LATEST_VER=$(fetch_latest_drawio_version || true)
    DEST_APP=$(pick_restore_destination_when_missing "$BACKUP_VER" "$LATEST_VER" || true)
    if [ -z "$DEST_APP" ]; then
      echo "Aborted."
      print_omissions
      exit 1
    fi

    if verify_and_restore_zip "$ZIP_CANDIDATE" "$DEST_APP"; then
      echo "Reinstalled original signed app bundle into:"
      echo "  $DEST_APP"
      echo "Apple's signature and automatic updates are preserved."
      print_omissions
      exit 0
    fi
  fi

  if recovery_menu_loop "$TARGET_APP"; then
    print_omissions
    exit 0
  fi

  print_omissions
  exit 1
fi

if [ -n "$ZIP_CANDIDATE" ] && [ -f "$ZIP_CANDIDATE" ]; then
  BACKUP_VER=$(parse_backup_version "$ZIP_CANDIDATE")
  LATEST_VER=$(fetch_latest_drawio_version || true)
  if [ -n "$LATEST_VER" ] && [ -n "$BACKUP_VER" ] \
    && is_older_version "$BACKUP_VER" "$LATEST_VER"; then
    echo "Note: backup is v${BACKUP_VER}; latest release is v${LATEST_VER}."
    echo "You can download a fresh copy from:"
    echo "  $RELEASE_URL"
  fi

  echo "Found backup archive of the original signed app bundle:"
  echo "  $ZIP_CANDIDATE"
  if verify_and_restore_zip "$ZIP_CANDIDATE" "$TARGET_APP"; then
    echo "Restored original signed app bundle into:"
    echo "  $TARGET_APP"
    echo "Apple's signature and automatic updates are preserved."
    print_omissions
    exit 0
  fi
fi

if recovery_menu_loop "$TARGET_APP"; then
  print_omissions
  exit 0
fi

# ------------------------------------------------------------------------------
# 5. No Verified Backup Restored — Official Release Handoff
# ------------------------------------------------------------------------------
echo "No verified backup archive was restored."
echo "To restore Apple's signature and automatic updates, please replace"
echo "$TARGET_APP with a fresh copy from:"
echo "  $RELEASE_URL"
print_omissions

if [ -t 0 ] && command -v open >/dev/null 2>&1; then
  read -r -p "Open the official releases page in your browser? [y/N] " reply
  case "$reply" in
    [Yy]*) open "$RELEASE_URL" ;;
  esac
fi
exit 1
