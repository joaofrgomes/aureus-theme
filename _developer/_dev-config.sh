#!/bin/bash
# ==============================================================================
# DEV / TESTING ONLY — DEV/DEMO Target Pinning, Sync Policy, & Recovery Handoff
#
# Lives in _developer/. Manages _developer/.aureus-dev.conf so developers can:
#   1. Pin or clear AUREUS_TARGET_APP_DEMO / AUREUS_TARGET_APP_DEV.
#   2. Toggle AUREUS_DEV_GUARD_ACK (0/1).
#   3. Configure AUREUS_PATCH_CORE_SYNC_MODE (safe / always_from_installer / pinned_cache).
#   4. Hand off non-destructive core recovery & installer repair to _dev-setup.sh.
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SETUP_SCRIPT="$SCRIPT_DIR/_dev-setup.sh"
SUPPORT_DIR="$SCRIPT_DIR/_dev-support"
FULL_BACKUP_DIR="$SUPPORT_DIR/full-drawio-backups"
ASAR_BACKUP_DIR="$SUPPORT_DIR/app-asar-backups"
CONF_DEFAULT="$SCRIPT_DIR/.aureus-dev(default).conf"
CONF_LIVE="$SCRIPT_DIR/.aureus-dev.conf"
STOCK_ASAR="$ASAR_BACKUP_DIR/app.asar.stock"

RECOVERED_THIS_RUN=0
RECOVERED_MODE=""
RECOVERED_ARTIFACT=""

UI_BOLD=""
UI_DIM=""
UI_RESET=""

_init_ui() {
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != "dumb" ] && command -v tput >/dev/null 2>&1; then
    UI_BOLD=$(tput bold 2>/dev/null || true)
    UI_DIM=$(tput dim 2>/dev/null || true)
    UI_RESET=$(tput sgr0 2>/dev/null || true)
  else
    UI_BOLD=""
    UI_DIM=""
    UI_RESET=""
  fi
}

_bold_if() {
  local val="$1" active="$2"
  if [ "$val" = "$active" ]; then
    printf '%s%s%s' "$UI_BOLD" "$val" "$UI_RESET"
  else
    printf '%s' "$val"
  fi
}

_print_path_pair() {
  local label="$1" value="$2"
  if [ -n "$value" ]; then
    printf '  %-16s %s\n' "$label" "$(basename "$value")"
    printf '%s%s/%s\n' "$UI_DIM" "$(dirname "$value")" "$UI_RESET"
  else
    printf '  %-16s %s<unset>%s\n' "$label" "$UI_DIM" "$UI_RESET"
  fi
}

set_conf_key_safe() {
  local key="$1" val="$2" file="$3" only_if_blank="$4" quote_val="${5:-1}" tmp_file
  tmp_file="${file}.$$.tmp"
  /usr/bin/python3 - "$key" "$val" "$file" "$tmp_file" "$only_if_blank" "$quote_val" << 'PY'
import os, re, sys

key, val, src, dst, only_if_blank, quote_val = sys.argv[1:7]
escaped = val.replace("\\", "\\\\").replace('"', '\\"')
pattern = re.compile(rf"^{re.escape(key)}=(.*)$")
blank_re = re.compile(r'^\s*(""|[^#\s]*\s*)$')

with open(src, "r", encoding="utf-8") as f:
    lines = f.readlines()

def fmt_val(v: str) -> str:
    return f'"{escaped}"' if quote_val == "1" else v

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
            out.append(f'{key}={fmt_val(val)}{eol}')
            replaced = True
            continue
    out.append(line)

if not replaced and only_if_blank != "1":
    out.append(f'{key}={fmt_val(val)}\n')

with open(dst, "w", encoding="utf-8") as f:
    f.writelines(out)
os.replace(dst, src)
PY
}

is_valid_live_config() {
  local file="$1" key
  [ -f "$file" ] || return 1
  bash -n "$file" >/dev/null 2>&1 || return 1
  for key in \
    AUREUS_TARGET_APP_DEV \
    AUREUS_TARGET_APP_DEMO \
    AUREUS_FULL_BACKUP_ZIP \
    AUREUS_STOCK_ASAR \
    AUREUS_DEV_GUARD_ACK \
    AUREUS_PATCH_CORE_SYNC_MODE
  do
    grep -qE "^${key}=" "$file" || return 1
  done
  return 0
}

_is_live_config_stock_default() {
  [ -f "$CONF_LIVE" ] && [ -f "$CONF_DEFAULT" ] || return 1
  cmp -s "$CONF_LIVE" "$CONF_DEFAULT"
}

validate_app_bundle() {
  local p="$1"
  [ -n "$p" ] && [ -d "$p" ] && [ -f "$p/Contents/Resources/app.asar" ]
}

is_readonly_or_dmg_bundle() {
  local app="$1"
  [ -d "$app" ] || return 0
  case "$app" in
    */AppTranslocation/*|*/.Spotlight-V100/*|*/Backups.backupdb/*|*.sparsebundle/*|*.backupbundle/*|*.dmg/*)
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

_normalize_firmlink_path() {
  local p="$1"
  case "$p" in
    "/Volumes/Macintosh HD/Applications/"*)
      printf '/Applications/%s' "${p#/Volumes/Macintosh HD/Applications/}"
      ;;
    "/Volumes/Data/Applications/"*)
      printf '/Applications/%s' "${p#/Volumes/Data/Applications/}"
      ;;
    "/Volumes/Macintosh HD/Users/"*)
      printf '/Users/%s' "${p#/Volumes/Macintosh HD/Users/}"
      ;;
    "/Volumes/Data/Users/"*)
      printf '/Users/%s' "${p#/Volumes/Data/Users/}"
      ;;
    *)
      printf '%s' "$p"
      ;;
  esac
}

_normalize_bundle_path() {
  local p="$1" resolved=""
  [ -n "$p" ] || return 0
  if [ -d "$p" ]; then
    resolved=$(cd "$p" 2>/dev/null && pwd -P || printf '%s' "$p")
  else
    resolved="$p"
  fi
  _normalize_firmlink_path "${resolved%/}"
}

validate_dev_demo_segregation() {
  local dev_app="$1" demo_app="$2"
  [ -n "$dev_app" ] && [ -n "$demo_app" ] || return 0

  local dev_real demo_real
  dev_real=$(_normalize_bundle_path "$dev_app")
  demo_real=$(_normalize_bundle_path "$demo_app")
  [ "$dev_real" = "$demo_real" ] || return 0

  {
    echo "ERROR: AUREUS_TARGET_APP_DEV and AUREUS_TARGET_APP_DEMO cannot point to the same bundle:"
    echo "  $dev_real"
    echo "Sharing one bundle breaks Apple-baseline isolation and ad-hoc/stock restore guarantees."
  } >&2

  if [ "${AUREUS_ALLOW_DEV_OVERRIDE:-0}" = "1" ] && [ -t 0 ]; then
    echo "OVERRIDE WARNING: Forcing identical DEV and DEMO targets is strongly discouraged." >&2
    local confirm
    read -r -p "Type 'override' to allow the collision anyway (anything else cancels): " confirm
    if [ "$confirm" = "override" ]; then
      return 0
    fi
    echo "Cancelled; target unchanged." >&2
    return 1
  fi

  echo "Assign distinct draw.io.app bundles to DEV and DEMO, or set AUREUS_ALLOW_DEV_OVERRIDE=1 interactively to override." >&2
  return 1
}

get_app_bundle_version() {
  local app_path="$1"
  local ver="" build=""

  if command -v defaults >/dev/null 2>&1; then
    ver=$(defaults read "$app_path/Contents/Info" CFBundleShortVersionString 2>/dev/null || true)
    build=$(defaults read "$app_path/Contents/Info" CFBundleVersion 2>/dev/null || true)
  fi
  ver=$(printf '%s' "$ver" | tr -c 'A-Za-z0-9._-' '_' | sed 's/^_//; s/_$//')
  build=$(printf '%s' "$build" | tr -c 'A-Za-z0-9._-' '_' | sed 's/^_//; s/_$//')

  if [ -z "$ver" ] && [ -f "$app_path/Contents/Info.plist" ] && command -v /usr/bin/python3 >/dev/null 2>&1; then
    ver=$(/usr/bin/python3 - "$app_path/Contents/Info.plist" << 'PY' 2>/dev/null || true
import plistlib, sys
try:
    with open(sys.argv[1], "rb") as f:
        d = plistlib.load(f)
    v = str(d.get("CFBundleShortVersionString") or "").strip()
    b = str(d.get("CFBundleVersion") or "").strip()
    if v and b and b != v:
        print(f"{v}|{b}")
    elif v:
        print(v)
except Exception:
    pass
PY
)
    case "$ver" in
      *"|"*)
        build="${ver#*|}"
        ver="${ver%%|*}"
        ;;
    esac
  fi

  if [ -n "$ver" ] && [ -n "$build" ] && [ "$build" != "$ver" ]; then
    printf '%s (%s)' "$ver" "$build"
  elif [ -n "$ver" ]; then
    printf '%s' "$ver"
  else
    printf 'unknown'
  fi
}

get_app_bundle_version_slug() {
  local app_path="$1" ver=""
  if command -v defaults >/dev/null 2>&1; then
    ver=$(defaults read "$app_path/Contents/Info" CFBundleShortVersionString 2>/dev/null || true)
  fi
  ver=$(printf '%s' "$ver" | tr -c 'A-Za-z0-9._-' '_' | sed 's/^_//; s/_$//')
  [ -n "$ver" ] && printf '%s' "$ver" || printf 'unknown'
}

extract_asar_version_slug() {
  local asar_path="$1" base=""
  base=$(basename "$asar_path")
  case "$base" in
    app.asar.stock-*) printf '%s' "${base#app.asar.stock-}" ;;
    *) printf '' ;;
  esac
}

resolve_stock_asar_for_app() {
  local app="$1" ver versioned p
  if [ -n "$app" ] && [ -d "$app" ]; then
    ver=$(get_app_bundle_version_slug "$app")
    versioned="$ASAR_BACKUP_DIR/app.asar.stock-${ver}"
    [ -s "$versioned" ] && { printf '%s' "$versioned"; return 0; }
  fi
  if [ -d "$ASAR_BACKUP_DIR" ]; then
    for p in "$ASAR_BACKUP_DIR"/app.asar.stock-*; do
      [ -f "$p" ] && [ -s "$p" ] && { printf '%s' "$p"; return 0; }
    done
  fi
  [ -s "$STOCK_ASAR" ] && { printf '%s' "$STOCK_ASAR"; return 0; }
  return 1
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

detect_bundle_isa() {
  local app="$1"
  local exe_name exe_path archs has_arm64=0 has_x64=0
  exe_name=$(defaults read "$app/Contents/Info" CFBundleExecutable 2>/dev/null || true)
  [ -n "$exe_name" ] || exe_name="draw.io"
  exe_path="$app/Contents/MacOS/$exe_name"
  if [ -f "$exe_path" ]; then
    if command -v lipo >/dev/null 2>&1; then
      archs=$(lipo -archs "$exe_path" 2>/dev/null || true)
    else
      archs=$(file -b "$exe_path" 2>/dev/null || true)
    fi
  fi
  case " ${archs:-} " in *" arm64 "*) has_arm64=1 ;; esac
  case " ${archs:-} " in *" x86_64 "*) has_x64=1 ;; esac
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

discover_dev_bundle_candidates() {
  local -a raw_candidates=()
  local p="" resolved="" norm_path="" dev_ino="" asar_ino="" key="" search_root=""
  local seen_keys=$'\n'

  raw_candidates=(
    "/Applications/draw.io.app"
    "$HOME/Applications/draw.io.app"
  )

  for search_root in "/Applications" "$HOME/Applications"; do
    if [ -d "$search_root" ]; then
      while IFS= read -r p; do
        [ -n "$p" ] && raw_candidates+=("$p")
      done < <(find "$search_root" -maxdepth 2 -name "draw.io.app" -type d 2>/dev/null || true)
    fi
  done

  if [ -d "/Volumes" ]; then
    for search_root in /Volumes/*; do
      [ -d "$search_root" ] || continue
      while IFS= read -r p; do
        [ -n "$p" ] && raw_candidates+=("$p")
      done < <(find "$search_root" -maxdepth 3 -name "draw.io.app" -type d 2>/dev/null || true)
    done
  fi

  for p in "${raw_candidates[@]}"; do
    validate_app_bundle "$p" || continue
    resolved=$(cd "$p" 2>/dev/null && pwd -P || printf '%s' "$p")
    is_readonly_or_dmg_bundle "$resolved" && continue
    norm_path=$(_normalize_firmlink_path "$resolved")
    dev_ino=$(stat -f '%d:%i' "$resolved" 2>/dev/null || true)
    asar_ino=$(stat -f '%d:%i' "$resolved/Contents/Resources/app.asar" 2>/dev/null || true)
    if [ -n "$dev_ino" ] && [ -n "$asar_ino" ]; then
      key="${dev_ino}|${asar_ino}"
    else
      key="path:${norm_path}"
    fi
    case "$seen_keys" in
      *$'\n'"$key"$'\n'*) continue ;;
    esac
    seen_keys="${seen_keys}${key}"$'\n'
    printf '%s\n' "$resolved"
  done
}

collect_backup_signatures() {
  [ -d "$FULL_BACKUP_DIR" ] || return 0
  local zip_path base rest isa ver
  for zip_path in "$FULL_BACKUP_DIR"/draw.io-*_\(Apple-signed\)_backup-*.zip; do
    [ -f "$zip_path" ] || continue
    base=$(basename "$zip_path")
    rest="${base#draw.io-}"
    isa="${rest%%-*}"
    rest="${rest#*-}"
    ver="${rest%%_\(Apple-signed\)_backup-*}"
    [ -n "$isa" ] && [ -n "$ver" ] && printf '%s|%s\n' "$isa" "$ver"
  done | sort -u
}

backup_live_config_artifact() {
  local kind="$1" ts out tmp_hdr
  ts=$(date +%Y%m%d-%H%M%S)
  case "$kind" in
    broken)   out="$SCRIPT_DIR/aureus-dev.conf.broken-${ts}.conf" ;;
    snapshot) out="$SCRIPT_DIR/aureus-dev.conf.snapshot-${ts}.conf" ;;
    *)
      printf 'ERROR: Unknown config backup kind: %s\n' "$kind" >&2
      return 1
      ;;
  esac

  tmp_hdr="${out}.$$.tmp"
  {
    printf '# ==============================================================================\n'
    if [ "$kind" = "broken" ]; then
      printf '# QUARANTINED CONFIG SNAPSHOT (NOT auto-sourced by Aureus scripts)\n'
      printf '# Reason: Failed schema/syntax validation\n'
      printf '# Action: Inspect for filesystem corruption, bad edits, or script regressions;\n'
      printf '#         salvage custom flags/workflows into .aureus-dev.conf if valid.\n'
    else
      printf '# READABLE PREFERENCE SNAPSHOT (NOT auto-sourced by Aureus scripts)\n'
      printf '# Reason: Explicit Smart Reset (Option 11)\n'
      printf '# Action: Readable copy of prior preferences; salvage custom flags/workflows\n'
      printf '#         into .aureus-dev.conf or reconfigure in _dev-config.sh.\n'
    fi
    printf '# Original: %s\n' "$CONF_LIVE"
    printf '# Saved in: %s\n' "$SCRIPT_DIR"
    printf '# Timestamp: %s\n' "$ts"
    printf '# ==============================================================================\n\n'
    cat "$CONF_LIVE"
  } > "$tmp_hdr"

  mv "$tmp_hdr" "$out"
  rm -f "$CONF_LIVE"

  printf 'Saved %s config -> %s\n' "$kind" "$out" >&2
  printf '%s\n' "$out"
}

scan_and_seed_baseline_paths() {
  local found_asar="" found_zip="" p current_dev="" asar_ver=""
  local asar_dir="$ASAR_BACKUP_DIR"
  local zip_dir="$FULL_BACKUP_DIR"

  if [ -f "$CONF_LIVE" ] && bash -n "$CONF_LIVE" >/dev/null 2>&1; then
    AUREUS_TARGET_APP_DEV=""
    # shellcheck disable=SC1090
    . "$CONF_LIVE"
    current_dev="${AUREUS_TARGET_APP_DEV:-}"
  fi

  found_asar=$(resolve_stock_asar_for_app "$current_dev" || true)

  if [ -d "$zip_dir" ]; then
    for p in "$zip_dir"/draw.io-*_\(Apple-signed\)_backup-*.zip; do
      if [ -f "$p" ] && [ -s "$p" ]; then
        found_zip="$p"
        break
      fi
    done
  fi

  if [ -n "$found_asar" ]; then
    set_conf_key_safe "AUREUS_STOCK_ASAR" "$found_asar" "$CONF_LIVE" "0" "1"
    asar_ver=$(extract_asar_version_slug "$found_asar")
    [ -n "$asar_ver" ] && set_conf_key_safe "AUREUS_STOCK_ASAR_VERSION" "$asar_ver" "$CONF_LIVE" "0" "1"
    printf 'SCAN: Seeded stock ASAR -> %s\n' "$found_asar" >&2
  elif [ -d "$asar_dir" ]; then
    printf 'SCAN: No valid stock ASAR found in %s (left unset).\n' "$asar_dir" >&2
  fi

  if [ -n "$found_zip" ]; then
    set_conf_key_safe "AUREUS_FULL_BACKUP_ZIP" "$found_zip" "$CONF_LIVE" "0" "1"
    printf 'SCAN: Seeded full backup zip -> %s\n' "$found_zip" >&2
  else
    printf 'SCAN: No full backup zip found in %s (left unset).\n' "$zip_dir" >&2
  fi
}

_render_candidate_list() {
  local default_idx="$1"
  shift
  local -a list=("$@")
  local -a sigs=()
  if declare -p BACKUP_SIGS >/dev/null 2>&1; then
    sigs=("${BACKUP_SIGS[@]}")
  fi
  local idx=1 p ver_disp ver_slug isa vol marker sig
  for p in "${list[@]}"; do
    ver_disp=$(get_app_bundle_version "$p")
    ver_slug=$(get_app_bundle_version_slug "$p")
    isa=$(detect_bundle_isa "$p")
    vol=$(detect_bundle_volume "$p")
    marker=""
    [ "$idx" -eq "$default_idx" ] && marker=" [DEFAULT]"
    sig="${isa}|${ver_slug}"
    if [ "${#sigs[@]}" -gt 0 ] && printf '%s\n' "${sigs[@]}" | grep -qxF "$sig"; then
      marker="${marker} [BACKUP MATCH]"
    fi
    printf '  %d) v%s (%s) — %s%s\n' "$idx" "$ver_disp" "$isa" "$vol" "$marker" >&2
    printf '     %s\n' "$p" >&2
    idx=$((idx + 1))
  done
}

select_and_pin_dev_bundle_interactive() {
  local context_label="$1"
  local -a all_candidates=() matched_candidates=() active_candidates=() BACKUP_SIGS=()
  local line="" p="" ver_slug="" ver_disp="" isa="" vol="" sig="" choice="" default_idx=1 i=0 hidden_count=0 show_all=0 seeded_asar="" asar_ver=""

  while IFS= read -r line; do
    [ -n "$line" ] && all_candidates+=("$line")
  done < <(discover_dev_bundle_candidates)

  if [ "${#all_candidates[@]}" -eq 0 ]; then
    printf 'WARNING [%s]: No valid writable draw.io.app bundles found; AUREUS_TARGET_APP_DEV remains unset.\n' "$context_label" >&2
    return 1
  fi

  if [ ! -t 0 ]; then
    printf 'WARNING [%s]: Non-interactive mode — refusing to auto-pin AUREUS_TARGET_APP_DEV without confirmation.\n' "$context_label" >&2
    return 1
  fi

  while IFS= read -r line; do
    [ -n "$line" ] && BACKUP_SIGS+=("$line")
  done < <(collect_backup_signatures)

  for p in "${all_candidates[@]}"; do
    ver_slug=$(get_app_bundle_version_slug "$p")
    isa=$(detect_bundle_isa "$p")
    sig="${isa}|${ver_slug}"
    if [ "${#BACKUP_SIGS[@]}" -gt 0 ] && printf '%s\n' "${BACKUP_SIGS[@]}" | grep -qxF "$sig"; then
      matched_candidates+=("$p")
    fi
  done

  if [ "${#matched_candidates[@]}" -gt 0 ]; then
    active_candidates=("${matched_candidates[@]}")
    hidden_count=$((${#all_candidates[@]} - ${#matched_candidates[@]}))
  else
    active_candidates=("${all_candidates[@]}")
    hidden_count=0
  fi

  if [ "${#all_candidates[@]}" -eq 1 ] && [ "$hidden_count" -eq 0 ]; then
    p="${all_candidates[0]}"
    ver_disp=$(get_app_bundle_version "$p")
    isa=$(detect_bundle_isa "$p")
    vol=$(detect_bundle_volume "$p")
    {
      printf '\nWARNING [%s]: Detected 1 writable draw.io.app bundle:\n' "$context_label"
      printf '  1) v%s (%s) — %s [DEFAULT]\n' "$ver_disp" "$isa" "$vol"
      printf '     %s\n' "$p"
      printf '  Auto-pinning modifies AUREUS_TARGET_APP_DEV (may not match your prior custom pin).\n'
    } >&2
    read -r -p "Pin this bundle to AUREUS_TARGET_APP_DEV? [y/N/Enter=N]: " choice
    case "$choice" in
      y|Y|yes|YES) ;;
      *) printf 'Skipped auto-pinning AUREUS_TARGET_APP_DEV.\n' >&2; return 1 ;;
    esac
  else
    while true; do
      default_idx=1
      for i in "${!active_candidates[@]}"; do
        if [ "${active_candidates[$i]}" = "/Applications/draw.io.app" ]; then
          default_idx=$((i + 1))
          break
        fi
      done

      printf '\nWARNING [%s]: Select DEV target bundle:\n' "$context_label" >&2
      if [ "$show_all" -eq 0 ] && [ "$hidden_count" -gt 0 ]; then
        printf '  Matched %d bundle(s) to existing backups; %d non-matching candidate(s) hidden.\n' \
          "${#active_candidates[@]}" "$hidden_count" >&2
      fi
      _render_candidate_list "$default_idx" "${active_candidates[@]}"

      if [ "$show_all" -eq 0 ] && [ "$hidden_count" -gt 0 ]; then
        read -r -p "Select [1-${#active_candidates[@]}/Enter=${default_idx}/a=show all/m/q]: " choice
      else
        read -r -p "Select [1-${#active_candidates[@]}/Enter=${default_idx}/m/q]: " choice
      fi

      if [ -z "$choice" ]; then
        p="${active_candidates[$((default_idx - 1))]}"
        break
      fi
      case "$choice" in
        a|A)
          if [ "$show_all" -eq 0 ] && [ "$hidden_count" -gt 0 ]; then
            active_candidates=("${all_candidates[@]}")
            show_all=1
            continue
          fi
          printf 'No hidden candidates to reveal.\n' >&2 ;;
        m|M) return 2 ;;
        q|Q) return 1 ;;
        *[!0-9]*) printf 'Invalid selection. Enter 1-%d, Enter for default, m, or q.\n' "${#active_candidates[@]}" >&2 ;;
        *)
          if [ "$choice" -ge 1 ] && [ "$choice" -le "${#active_candidates[@]}" ]; then
            p="${active_candidates[$((choice - 1))]}"
            break
          fi
          printf 'Invalid selection. Enter 1-%d, Enter for default, m, or q.\n' "${#active_candidates[@]}" >&2 ;;
      esac
    done
  fi

  [ -f "$CONF_LIVE" ] || cp "$CONF_DEFAULT" "$CONF_LIVE"
  load_live_config_vars
  validate_dev_demo_segregation "$p" "${AUREUS_TARGET_APP_DEMO:-}" || return 1
  set_conf_key_safe "AUREUS_TARGET_APP_DEV" "$p" "$CONF_LIVE" "0" "1"
  seeded_asar=$(resolve_stock_asar_for_app "$p" || true)
  if [ -n "$seeded_asar" ]; then
    set_conf_key_safe "AUREUS_STOCK_ASAR" "$seeded_asar" "$CONF_LIVE" "0" "1"
    asar_ver=$(extract_asar_version_slug "$seeded_asar")
    [ -n "$asar_ver" ] && set_conf_key_safe "AUREUS_STOCK_ASAR_VERSION" "$asar_ver" "$CONF_LIVE" "0" "1"
  fi
  ver_disp=$(get_app_bundle_version "$p")
  isa=$(detect_bundle_isa "$p")
  printf 'Pinned AUREUS_TARGET_APP_DEV=%s (v%s, %s)\n' "$p" "$ver_disp" "$isa" >&2
  return 0
}

_repopulate_conf_smart() {
  local context_label="$1"
  local sel_rc=0

  set_conf_key_safe "AUREUS_DEV_GUARD_ACK" "0" "$CONF_LIVE" "0" "0"
  set_conf_key_safe "AUREUS_PATCH_CORE_SYNC_MODE" "safe" "$CONF_LIVE" "0" "1"
  scan_and_seed_baseline_paths

  load_live_config_vars
  if [ -n "$AUREUS_TARGET_APP_DEV" ] && validate_app_bundle "$AUREUS_TARGET_APP_DEV"; then
    return 0
  fi

  set +e
  select_and_pin_dev_bundle_interactive "$context_label"
  sel_rc=$?
  set -e
  return "$sel_rc"
}

_announce_config_reset() {
  local mode="$1" artifact="${2:-}"
  {
    printf '\n'
    case "$mode" in
      broken)
        printf 'RECOVERY: .aureus-dev.conf was invalid/mangled and has been quarantined to:\n'
        printf '  %s\n' "$artifact"
        printf 'RECOVERY: Rebuilt %s from template with smart-populated baselines/defaults.\n' "$CONF_LIVE"
        ;;
      snapshot)
        printf 'SMART RESET: Saved a readable copy of your prior preferences to:\n'
        printf '  %s\n' "$artifact"
        printf 'SMART RESET: Rebuilt %s from template with smart-populated baselines/defaults.\n' "$CONF_LIVE"
        ;;
      stock_verified)
        printf 'SMART RESET: Verified and smart-populated defaults in %s.\n' "$CONF_LIVE"
        ;;
      *)
        printf 'RECOVERY: Initialized %s from template with smart-populated baselines/defaults.\n' "$CONF_LIVE"
        ;;
    esac
    printf 'SAVED IN: %s\n' "$SCRIPT_DIR"
  } >&2
}

_prompt_menu_or_quit_after_recovery() {
  [ -t 0 ] || return 1
  local reply
  read -r -p "Open the config menu (saved in ${SCRIPT_DIR}) to review values now, or quit? [M/q]: " reply >&2
  case "$reply" in
    q|Q|quit|QUIT) return 1 ;;
    *) return 0 ;;
  esac
}

smart_reset_live_config() {
  if [ ! -f "$CONF_DEFAULT" ]; then
    echo "ERROR [Mode 3]: .aureus-dev(default).conf missing; cannot perform smart reset." >&2
    return 1
  fi

  if [ -e "$CONF_LIVE" ]; then
    if _is_live_config_stock_default; then
      _repopulate_conf_smart "SMART RESET" || true
      RECOVERED_THIS_RUN=1
      RECOVERED_MODE="stock_verified"
      RECOVERED_ARTIFACT=""
      _announce_config_reset "stock_verified" ""
      return 0
    fi

    local snapshot
    snapshot=$(backup_live_config_artifact "snapshot")
    cp "$CONF_DEFAULT" "$CONF_LIVE"
    _repopulate_conf_smart "SMART RESET" || true
    RECOVERED_THIS_RUN=1
    RECOVERED_MODE="snapshot"
    RECOVERED_ARTIFACT="$snapshot"
    _announce_config_reset "snapshot" "$snapshot"
  else
    cp "$CONF_DEFAULT" "$CONF_LIVE"
    _repopulate_conf_smart "SMART RESET" || true
    RECOVERED_THIS_RUN=1
    RECOVERED_MODE="seeded"
    RECOVERED_ARTIFACT=""
    _announce_config_reset "seeded" ""
  fi
}

ensure_live_config() {
  local has_default=0 has_live=0 live_valid=0 quarantined=""
  [ -f "$CONF_DEFAULT" ] && has_default=1
  if [ -f "$CONF_LIVE" ]; then
    has_live=1
    is_valid_live_config "$CONF_LIVE" && live_valid=1
  fi
  if [ "$has_live" -eq 1 ] && [ "$live_valid" -eq 0 ]; then
    quarantined=$(backup_live_config_artifact "broken")
    has_live=0
  fi
  if [ "$has_live" -eq 0 ]; then
    if [ "$has_default" -eq 1 ]; then
      cp "$CONF_DEFAULT" "$CONF_LIVE"
      _repopulate_conf_smart "RECOVERY" || true
      RECOVERED_THIS_RUN=1
      if [ -n "$quarantined" ]; then
        RECOVERED_MODE="broken"
        RECOVERED_ARTIFACT="$quarantined"
        _announce_config_reset "broken" "$quarantined"
      else
        RECOVERED_MODE="seeded"
        RECOVERED_ARTIFACT=""
        _announce_config_reset "seeded" ""
      fi
    else
      echo "WARNING [Mode 3]: .aureus-dev(default).conf missing; created minimal .aureus-dev.conf in $SCRIPT_DIR." >&2
      cat >"$CONF_LIVE" <<EOF
# Aureus Developer Support Configuration (created by _dev-config.sh)
AUREUS_TARGET_APP_DEV=""
AUREUS_TARGET_APP_DEMO=""
AUREUS_FULL_BACKUP_ZIP=""
AUREUS_STOCK_ASAR=""
AUREUS_STOCK_ASAR_VERSION=""
AUREUS_DEV_GUARD_ACK=0
AUREUS_PATCH_CORE_SYNC_MODE="safe"
EOF
      _repopulate_conf_smart "RECOVERY" || true
      RECOVERED_THIS_RUN=1
      RECOVERED_MODE="seeded"
      RECOVERED_ARTIFACT=""
      _announce_config_reset "seeded" ""
    fi
  fi
}

load_live_config_vars() {
  AUREUS_TARGET_APP_DEV=""
  AUREUS_TARGET_APP_DEMO=""
  AUREUS_STOCK_ASAR=""
  AUREUS_STOCK_ASAR_VERSION=""
  AUREUS_FULL_BACKUP_ZIP=""
  AUREUS_DEV_GUARD_ACK="0"
  AUREUS_PATCH_CORE_SYNC_MODE="safe"

  if is_valid_live_config "$CONF_LIVE"; then
    # shellcheck disable=SC1090
    . "$CONF_LIVE"
  fi
}

print_status() {
  load_live_config_vars
  _init_ui

  local dev_ver="" demo_ver="" asar_ver=""
  printf '\n  %sConfig%s: %s\n' "$UI_BOLD" "$UI_RESET" "$CONF_LIVE"
  _print_path_pair "DEV target:" "$AUREUS_TARGET_APP_DEV"
  if [ -n "$AUREUS_TARGET_APP_DEV" ] && [ -d "$AUREUS_TARGET_APP_DEV" ]; then
    dev_ver=$(get_app_bundle_version_slug "$AUREUS_TARGET_APP_DEV")
    printf '  %-16s %s\n' "DEV version:" "$(get_app_bundle_version "$AUREUS_TARGET_APP_DEV")"
  fi
  _print_path_pair "DEMO target:" "$AUREUS_TARGET_APP_DEMO"
  if [ -n "$AUREUS_TARGET_APP_DEMO" ] && [ -d "$AUREUS_TARGET_APP_DEMO" ]; then
    demo_ver=$(get_app_bundle_version_slug "$AUREUS_TARGET_APP_DEMO")
    printf '  %-16s %s\n' "DEMO version:" "$(get_app_bundle_version "$AUREUS_TARGET_APP_DEMO")"
  fi
  _print_path_pair "Stock ASAR:" "$AUREUS_STOCK_ASAR"
  if [ -n "$AUREUS_STOCK_ASAR" ]; then
    asar_ver="${AUREUS_STOCK_ASAR_VERSION:-$(extract_asar_version_slug "$AUREUS_STOCK_ASAR")}"
    if [ -n "$dev_ver" ] && [ -n "$asar_ver" ] && [ "$dev_ver" != "$asar_ver" ]; then
      printf '  %-16s MISMATCH (ASAR v%s vs DEV v%s)\n' "Version check:" "$asar_ver" "$dev_ver"
    elif [ -n "$asar_ver" ]; then
      printf '  %-16s v%s (matched)\n' "ASAR version:" "$asar_ver"
    fi
    if [ -n "$demo_ver" ] && [ -n "$asar_ver" ] && [ "$demo_ver" != "$asar_ver" ]; then
      printf '  %-16s NOTE (ASAR v%s vs DEMO v%s)\n' "DEMO check:" "$asar_ver" "$demo_ver"
    fi
  fi
  _print_path_pair "Full backup zip:" "$AUREUS_FULL_BACKUP_ZIP"
  printf '  %-16s %s | %-16s %s\n' \
    "Guard ACK:" "${AUREUS_DEV_GUARD_ACK:-0}" \
    "Sync mode:" "${AUREUS_PATCH_CORE_SYNC_MODE:-safe}"
}

print_config_menu() {
  local ack mode ack_0 ack_1 m_safe m_inst m_cache

  load_live_config_vars
  _init_ui

  ack="${AUREUS_DEV_GUARD_ACK:-0}"
  mode="${AUREUS_PATCH_CORE_SYNC_MODE:-safe}"

  ack_0=$(_bold_if "0" "$ack")
  ack_1=$(_bold_if "1" "$ack")
  m_safe=$(_bold_if "safe" "$mode")
  m_inst=$(_bold_if "always_from_installer" "$mode")
  m_cache=$(_bold_if "pinned_cache" "$mode")

  printf '\n'
  printf '  ── Targets & Guard ───────────────────────────────────────────────────────\n'
  printf '   1) Pin demo app          Set demo target (bypasses dev guard)\n'
  printf '   2) Clear demo app        Return to discovery & dev guard\n'
  printf '   3) Lock dev app          Strict dev target (no fallback scan)\n'
  printf '   4) Toggle warning ACK    Flip patch-warning acknowledgement (%s <-> %s)\n' "$ack_0" "$ack_1"
  printf '\n'
  printf '  ── Patch Core Sync & Rollback ────────────────────────────────────────────\n'
  printf '   5) Set sync mode         %s | %s | %s\n' "$m_safe" "$m_inst" "$m_cache"
  printf '   6) Sync live core        Pull from installer via --sync-core\n'
  printf '   7) Revert live core      Restore from stock (snapshots live first)\n'
  printf '   8) Repair installer      Patch install-aureus.sh from stock (quarantines old)\n'
  printf '   9) Load custom core      Restore live from variant (snapshots live first)\n'
  printf '\n'
  printf '  ── Baselines & Help ──────────────────────────────────────────────────────\n'
  printf '  10) Rebuild stock ASAR    Re-extract from full-bundle backup zip\n'
  printf '  11) Smart reset           Snapshot (if non-default), rebuild, & smart-populate\n'
  printf '   h) Help / man reference  Detailed behavior, side effects, and file paths\n'
  printf '   q) Done\n'
  printf '\n'
}

print_config_help() {
  {
    cat <<'EOF'
NAME
  _dev-config.sh - DEV/DEMO target pinning, sync policy, and recovery handoff
EOF
  } | {
    if [ -t 1 ] && command -v less >/dev/null 2>&1; then
      LESS="${LESS:--R}" less -R
    else
      cat
    fi
  }
}

prompt_app_path() {
  local prompt_msg="$1" picked=""
  if command -v osascript >/dev/null 2>&1; then
    picked=$(osascript -e "POSIX path of (choose file of type {\"app\"} with prompt \"$prompt_msg\")" 2>/dev/null || true)
  fi
  if [ -n "$picked" ]; then
    case "$picked" in
      *":/"*) picked="${picked%%:/}" ;;
    esac
    picked="${picked%/}"
  fi
  if [ -z "$picked" ] || ! validate_app_bundle "$picked"; then
    local manual=""
    read -r -p "Enter full path to draw.io.app: " manual
    manual="${manual%/}"
    [ -n "$manual" ] && picked="$manual"
  fi
  printf '%s' "$picked"
}

case "${1:-}" in
  --smart-reset|--heal-config|--repair-config) smart_reset_live_config; exit 0 ;;
  -h|--help|help) print_config_help; exit 0 ;;
  --status) ensure_live_config; print_status; exit 0 ;;
  --clear-demo)
    ensure_live_config
    set_conf_key_safe "AUREUS_TARGET_APP_DEMO" "" "$CONF_LIVE" "0" "1"
    echo "Cleared AUREUS_TARGET_APP_DEMO (DEMO scripts return to automatic mode)."
    exit 0 ;;
  --set-demo)
    ensure_live_config
    target="${2:-}"
    validate_app_bundle "$target" || { echo "ERROR: Invalid draw.io.app bundle: $target" >&2; exit 1; }
    load_live_config_vars
    validate_dev_demo_segregation "${AUREUS_TARGET_APP_DEV:-}" "$target" || exit 1
    set_conf_key_safe "AUREUS_TARGET_APP_DEMO" "$target" "$CONF_LIVE" "0" "1"
    echo "Pinned AUREUS_TARGET_APP_DEMO=$target"
    exit 0 ;;
  --set-dev)
    ensure_live_config
    target="${2:-}"
    validate_app_bundle "$target" || { echo "ERROR: Invalid draw.io.app bundle: $target" >&2; exit 1; }
    load_live_config_vars
    validate_dev_demo_segregation "$target" "${AUREUS_TARGET_APP_DEMO:-}" || exit 1
    set_conf_key_safe "AUREUS_TARGET_APP_DEV" "$target" "$CONF_LIVE" "0" "1"
    seeded_asar=$(resolve_stock_asar_for_app "$target" || true)
    if [ -n "$seeded_asar" ]; then
      set_conf_key_safe "AUREUS_STOCK_ASAR" "$seeded_asar" "$CONF_LIVE" "0" "1"
      asar_ver=$(extract_asar_version_slug "$seeded_asar")
      [ -n "$asar_ver" ] && set_conf_key_safe "AUREUS_STOCK_ASAR_VERSION" "$asar_ver" "$CONF_LIVE" "0" "1"
    fi
    echo "Pinned AUREUS_TARGET_APP_DEV=$target (version: $(get_app_bundle_version "$target"))"
    exit 0 ;;
  --pick-dev)
    ensure_live_config
    select_and_pin_dev_bundle_interactive "CLI"
    exit $? ;;
  --ack)
    ensure_live_config
    set_conf_key_safe "AUREUS_DEV_GUARD_ACK" "1" "$CONF_LIVE" "0" "0"
    echo "Set AUREUS_DEV_GUARD_ACK=1."
    exit 0 ;;
  --reset-ack)
    ensure_live_config
    set_conf_key_safe "AUREUS_DEV_GUARD_ACK" "0" "$CONF_LIVE" "0" "0"
    echo "Reset AUREUS_DEV_GUARD_ACK=0."
    exit 0 ;;
  --sync-mode)
    ensure_live_config
    case "${2:-}" in
      safe|always_from_installer|pinned_cache)
        set_conf_key_safe "AUREUS_PATCH_CORE_SYNC_MODE" "$2" "$CONF_LIVE" "0" "1"
        echo "Set AUREUS_PATCH_CORE_SYNC_MODE=$2" ;;
      *) echo "ERROR: Invalid sync mode (safe|always_from_installer|pinned_cache)" >&2; exit 1 ;;
    esac
    exit 0 ;;
  --sync-core) ensure_live_config; exec bash "$SETUP_SCRIPT" --sync-core ;;
  --restore-core-stock) ensure_live_config; exec bash "$SETUP_SCRIPT" --restore-core-stock ;;
  --restore-core-from) ensure_live_config; exec bash "$SETUP_SCRIPT" --restore-core-from "${2:-}" ;;
  --repair-installer-from-stock) ensure_live_config; exec bash "$SETUP_SCRIPT" --repair-installer-from-stock ;;
  --restore-stock-asar) ensure_live_config; exec bash "$SETUP_SCRIPT" --restore-stock-asar ;;
esac

ensure_live_config
[ -t 0 ] || { print_status; exit 0; }
if [ "${RECOVERED_THIS_RUN:-0}" -eq 1 ]; then
  _prompt_menu_or_quit_after_recovery || exit 0
fi

while true; do
  print_status
  print_config_menu
  read -r -p "Select [1-11/h/q]: " choice
  case "$choice" in
    1)
      picked=$(prompt_app_path "Choose the draw.io.app copy for DEMO script testing:")
      if validate_app_bundle "$picked"; then
        load_live_config_vars
        validate_dev_demo_segregation "${AUREUS_TARGET_APP_DEV:-}" "$picked" && \
          set_conf_key_safe "AUREUS_TARGET_APP_DEMO" "$picked" "$CONF_LIVE" "0" "1" || true
      else
        echo "Invalid or missing draw.io.app bundle: ${picked:-<empty>}" >&2
      fi ;;
    2) set_conf_key_safe "AUREUS_TARGET_APP_DEMO" "" "$CONF_LIVE" "0" "1" ;;
    3)
      picked=$(prompt_app_path "Choose the draw.io.app bundle for _dev-install-aureus.sh (DEV):")
      if validate_app_bundle "$picked"; then
        load_live_config_vars
        validate_dev_demo_segregation "$picked" "${AUREUS_TARGET_APP_DEMO:-}" && \
          set_conf_key_safe "AUREUS_TARGET_APP_DEV" "$picked" "$CONF_LIVE" "0" "1" || true
      else
        echo "Invalid or missing draw.io.app bundle: ${picked:-<empty>}" >&2
      fi ;;
    4)
      load_live_config_vars
      [ "${AUREUS_DEV_GUARD_ACK:-0}" = "1" ] && set_conf_key_safe "AUREUS_DEV_GUARD_ACK" "0" "$CONF_LIVE" "0" "0" || set_conf_key_safe "AUREUS_DEV_GUARD_ACK" "1" "$CONF_LIVE" "0" "0" ;;
    5)
      read -r -p "Select [a=safe/b=always_from_installer/c=pinned_cache]: " m
      case "$m" in
        a) set_conf_key_safe "AUREUS_PATCH_CORE_SYNC_MODE" "safe" "$CONF_LIVE" "0" "1" ;;
        b) set_conf_key_safe "AUREUS_PATCH_CORE_SYNC_MODE" "always_from_installer" "$CONF_LIVE" "0" "1" ;;
        c) set_conf_key_safe "AUREUS_PATCH_CORE_SYNC_MODE" "pinned_cache" "$CONF_LIVE" "0" "1" ;;
      esac ;;
    6) bash "$SETUP_SCRIPT" --sync-core ;;
    7) read -r -p "Continue? [y/N] " ok; case "$ok" in [yY]*) bash "$SETUP_SCRIPT" --restore-core-stock ;; esac ;;
    8) read -r -p "Continue? [y/N] " ok; case "$ok" in [yY]*) bash "$SETUP_SCRIPT" --repair-installer-from-stock ;; esac ;;
    9) bash "$SETUP_SCRIPT" --restore-core-from ;;
    10) read -r -p "Continue? [y/N] " ok; case "$ok" in [yY]*) bash "$SETUP_SCRIPT" --restore-stock-asar ;; esac ;;
    11) read -r -p "Continue? [y/N] " ok; case "$ok" in [yY]*) smart_reset_live_config ;; esac ;;
    h|H|\?) print_config_help ;;
    0|q|Q|"") exit 0 ;;
    *) echo "Invalid selection." ;;
  esac
done
