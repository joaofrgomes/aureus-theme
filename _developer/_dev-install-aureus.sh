#!/bin/bash
# ==============================================================================
# DEV / TESTING ONLY — Non-Interactive ASAR Patcher for Theme Development
#
# Lives in _developer/. Reads AUREUS_TARGET_APP_DEV from
# _developer/.aureus-dev.conf, loads the cached core from
# _developer/_dev-support/_aureus-patch-core-scripts/aureus-patch-core.sh
# (read-only), enforces version + platform matching against app.asar.stock-<ver>
# and AUREUS_FULL_BACKUP_ZIP, and ad-hoc signs the DEV bundle. Supports --fast /
# AUREUS_DEV_FAST=1 to fail fast instead of prompting/recovering on recovery
# gates.[span_5](start_span)[span_5](end_span)
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
INSTALLER_SCRIPT="$REPO_ROOT/install-aureus.sh"
SUPPORT_DIR="$SCRIPT_DIR/_dev-support"
FULL_BACKUP_DIR="$SUPPORT_DIR/full-drawio-backups"
ASAR_BACKUP_DIR="$SUPPORT_DIR/app-asar-backups"
CORE_DIR="$SUPPORT_DIR/_aureus-patch-core-scripts"
LIVE_CORE="$CORE_DIR/aureus-patch-core.sh"
STOCK_CORE="$CORE_DIR/aureus-patch-core-stock.sh"
CONF_DEFAULT="$SCRIPT_DIR/.aureus-dev(default).conf"
CONF_LIVE="$SCRIPT_DIR/.aureus-dev.conf"
CONFIG_SCRIPT="$SCRIPT_DIR/_dev-config.sh"
ALLOW_MISSING_DEFAULT="${ALLOW_MISSING_DEFAULT:-0}"
TMP="/tmp/drawio-aureus-dev-patch"

FAST=0
for arg in "$@"; do
  case "$arg" in
    --fast) FAST=1 ;;
  esac
done
[ "${AUREUS_DEV_FAST:-0}" = "1" ] && FAST=1

cleanup_dev_install() {
  rm -rf "$TMP"
}
trap cleanup_dev_install EXIT

_dir_is_missing_or_empty() {
  local d="$1"
  [ -e "$d" ] || return 0
  [ -d "$d" ] || return 1
  local entries
  entries=$(find "$d" -mindepth 1 -maxdepth 1 ! -name '.gitkeep' 2>/dev/null | head -n 1)
  [ -z "$entries" ]
}

is_oobe_state() {
  local dev_dir="$1"
  local repo_root="$2"
  local conf_default="$dev_dir/.aureus-dev(default).conf"
  local conf_live="$dev_dir/.aureus-dev.conf"
  local support_dir="$dev_dir/_dev-support"

  [ -e "$conf_live" ] && return 1
  [ -f "$conf_default" ] && bash -n "$conf_default" >/dev/null 2>&1 || return 1

  local f
  for f in \
    "$dev_dir/_dev-config.sh" \
    "$dev_dir/_dev-restore.sh" \
    "$dev_dir/_dev-install-aureus.sh" \
    "$repo_root/install-aureus.sh" \
    "$repo_root/uninstall-aureus.sh"
  do
    [ -f "$f" ] || return 1
  done

  if [ ! -e "$support_dir" ]; then
    return 0
  fi
  [ -d "$support_dir" ] || return 1

  _dir_is_missing_or_empty "$support_dir/_aureus-patch-core-scripts" &&
    _dir_is_missing_or_empty "$support_dir/app-asar-backups" &&
    _dir_is_missing_or_empty "$support_dir/full-drawio-backups"
}

read_bundle_version() {
  local app="$1" ver
  [ -d "$app" ] || return 1
  ver=$(defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null || true)
  ver=$(printf '%s' "$ver" | tr -c 'A-Za-z0-9._-' '_' | sed 's/^_//; s/_$//')
  [ -n "$ver" ] && printf '%s' "$ver"
}

read_bundle_isa() {
  local app="$1" exe_name exe_path archs has_arm64=0 has_x64=0
  [ -d "$app" ] || return 1
  exe_name=$(defaults read "$app/Contents/Info" CFBundleExecutable 2>/dev/null || true)
  [ -n "$exe_name" ] || exe_name="draw.io"
  exe_path="$app/Contents/MacOS/$exe_name"
  [ -f "$exe_path" ] || return 1

  if command -v lipo >/dev/null 2>&1; then
    archs=$(lipo -archs "$exe_path" 2>/dev/null || true)
  else
    archs=$(file -b "$exe_path" 2>/dev/null || true)
  fi
  case " $archs " in *" arm64 "*) has_arm64=1 ;; esac
  case " $archs " in *" x86_64 "*) has_x64=1 ;; esac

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

parse_stock_asar_version() {
  local asar_path="$1" base
  base=$(basename "$asar_path")
  case "$base" in
    app.asar.stock-*) printf '%s' "${base#app.asar.stock-}" ;;
    *) printf '' ;;
  esac
}

parse_backup_zip_isa() {
  local zip_path="$1" base
  base=$(basename "$zip_path")
  printf '%s' "$base" | sed -n 's/^draw\.io-\([^-]*\)-.*_(Apple-signed)_backup-.*\.zip$/\1/p'
}

parse_backup_zip_version() {
  local zip_path="$1" base
  base=$(basename "$zip_path")
  printf '%s' "$base" | sed -n 's/^draw\.io-[^-]*-\([^_]*\)_(Apple-signed)_backup-.*\.zip$/\1/p'
}

is_isa_compatible() {
  local bundle_isa="$1" zip_isa="$2"
  [ -n "$bundle_isa" ] && [ -n "$zip_isa" ] || return 0
  if [ "$bundle_isa" = "$zip_isa" ]; then
    return 0
  fi
  if [ "$zip_isa" = "universal" ] && { [ "$bundle_isa" = "arm64" ] || [ "$bundle_isa" = "x64" ]; }; then
    return 0
  fi
  return 1
}

AUTO_HEAL_ATTEMPTED=0
MENU_RECHECK_USED=0

choose_conf_recovery_action() {
  local reason="$1"
  if [ "$AUTO_HEAL_ATTEMPTED" -eq 1 ]; then
    echo "ERROR: Recovery already attempted for $CONF_LIVE; refusing to loop." >&2
    return 1
  fi
  if [ "$FAST" -eq 1 ] || [ ! -t 0 ] || [ ! -r "$CONFIG_SCRIPT" ]; then
    echo "ERROR: $reason (fast/non-interactive mode: no automatic mutation)." >&2
    return 1
  fi

  echo "CONFIG ISSUE: $reason" >&2
  echo "  1) Auto-heal now (_dev-config.sh --smart-reset)" >&2
  echo "  2) Open _dev-config.sh menu" >&2
  echo "  q) Quit" >&2
  read -r -p "Select [1/2/q]: " _rec_choice
  case "$_rec_choice" in
    1)
      AUTO_HEAL_ATTEMPTED=1
      bash "$CONFIG_SCRIPT" --smart-reset
      return 0
      ;;
    2)
      if [ "$MENU_RECHECK_USED" -eq 1 ]; then
        echo "ERROR: Config menu already opened once this run." >&2
        return 1
      fi
      MENU_RECHECK_USED=1
      bash "$CONFIG_SCRIPT"
      return 0
      ;;
    *)
      echo "Aborted." >&2
      return 1
      ;;
  esac
}

require_pinned_dev_bundle_or_reconcile() {
  local app_path="$1"
  local caller_name="$2"
  local dev_dir="$3"
  local conf_live="$dev_dir/.aureus-dev.conf"

  [ -n "$app_path" ] && [ -d "$app_path" ] && return 0

  if [ -z "$app_path" ]; then
    echo "ERROR: Pinned DEV draw.io.app bundle (AUREUS_TARGET_APP_DEV) is unset (<empty>)." >&2
    echo "  Config: $conf_live" >&2
  else
    echo "ERROR: Pinned DEV draw.io.app bundle (AUREUS_TARGET_APP_DEV) is missing or moved:" >&2
    echo "  $app_path" >&2
  fi

  if [ "$FAST" -eq 0 ] && [ -t 0 ] && [ -r "$CONFIG_SCRIPT" ]; then
    echo "  1) Detect & confirm/pick draw.io.app bundle (_dev-config.sh --pick-dev)" >&2
    echo "  2) Open _dev-config.sh menu" >&2
    echo "  q) Quit" >&2
    read -r -p "Select [1/2/q]: " _pin_choice
    case "$_pin_choice" in
      1)
        set +e
        bash "$CONFIG_SCRIPT" --pick-dev
        pick_rc=$?
        set -e
        [ "$pick_rc" -eq 0 ] && return 2
        return 1
        ;;
      2)
        set +e
        bash "$CONFIG_SCRIPT"
        cfg_rc=$?
        set -e
        [ "$cfg_rc" -eq 0 ] && return 2
        return 1
        ;;
      *)
        return 1
        ;;
    esac
  fi
  return 1
}

require_valid_conf_schema() {
  local conf_file="$1"
  local missing=0 key
  for key in \
    AUREUS_TARGET_APP_DEV \
    AUREUS_TARGET_APP_DEMO \
    AUREUS_FULL_BACKUP_ZIP \
    AUREUS_STOCK_ASAR \
    AUREUS_DEV_GUARD_ACK \
    AUREUS_PATCH_CORE_SYNC_MODE
  do
    if ! grep -qE "^${key}=" "$conf_file"; then
      echo "ERROR: Missing required key ${key} in $conf_file (config is truncated or mangled)." >&2
      missing=1
    fi
  done
  if [ "$missing" -eq 1 ]; then
    echo "Refusing to proceed on mangled config; custom settings may be lost." >&2
    return 1
  fi
  return 0
}

is_valid_core_script() {
  local core_file="$1"
  [ -f "$core_file" ] && [ -r "$core_file" ] && [ -s "$core_file" ] || return 1
  bash -n "$core_file" >/dev/null 2>&1 || return 1
  grep -q 'AUREUS_CORE_LOADER' "$core_file" || return 1
  grep -q 'run_aureus_asar_patch()' "$core_file"
}

ensure_stock_core_or_prompt() {
  is_valid_core_script "$STOCK_CORE" && return 0

  local has_live=0 has_installer=0
  is_valid_core_script "$LIVE_CORE" && has_live=1
  [ -f "$INSTALLER_SCRIPT" ] && [ -r "$INSTALLER_SCRIPT" ] && has_installer=1

  echo "WARNING: Stock patch core backup is missing or invalid: $STOCK_CORE" >&2

  if [ "$FAST" -eq 1 ] || [ ! -t 0 ] || [ ! -x "$SCRIPT_DIR/_dev-setup.sh" ]; then
    echo "  Skipping stock core recovery (fast/non-interactive mode)." >&2
    return 0
  fi

  if [ "$has_live" -eq 0 ] && [ "$has_installer" -eq 0 ]; then
    echo "  No valid live core or ../install-aureus.sh available to seed stock backup." >&2
    return 0
  fi

  echo "Seed aureus-patch-core-stock.sh via _dev-setup.sh from:" >&2
  local opt_live="" opt_inst=""
  if [ "$has_live" -eq 1 ]; then
    echo "  1) Live aureus-patch-core.sh (current cached core)" >&2
    opt_live="1"
  fi
  if [ "$has_installer" -eq 1 ]; then
    echo "  2) ../install-aureus.sh (extract fresh core block)" >&2
    opt_inst="2"
  fi
  echo "  s) Skip / continue without stock backup" >&2

  local reply
  read -r -p "Select [${opt_live:+$opt_live/}${opt_inst:+$opt_inst/}s]: " reply
  case "$reply" in
    1)
      [ "$has_live" -eq 1 ] || { echo "Live core is not valid." >&2; return 0; }
      "$SCRIPT_DIR/_dev-setup.sh" --seed-stock-core-from-live
      ;;
    2)
      [ "$has_installer" -eq 1 ] || { echo "install-aureus.sh is not readable." >&2; return 0; }
      "$SCRIPT_DIR/_dev-setup.sh" --seed-stock-core-from-installer
      ;;
    *)
      echo "Left $STOCK_CORE untouched." >&2
      ;;
  esac
}

load_patch_core_readonly() {
  local has_installer=0 core_valid=0 stock_valid=0
  [ -f "$INSTALLER_SCRIPT" ] && [ -r "$INSTALLER_SCRIPT" ] && has_installer=1
  is_valid_core_script "$LIVE_CORE" && core_valid=1
  is_valid_core_script "$STOCK_CORE" && stock_valid=1

  if [ "$core_valid" -eq 0 ]; then
    if [ "$has_installer" -eq 0 ] && [ "$stock_valid" -eq 0 ]; then
      echo "SEVERE FAIL [Condition 3]: ../install-aureus.sh is missing/unreadable and no valid aureus-patch-core.sh or aureus-patch-core-stock.sh exists." >&2
      echo "Re-download or re-extract the Aureus source archive to restore both." >&2
      exit 1
    elif [ "$has_installer" -eq 1 ]; then
      echo "SOFT FAIL [Condition 1]: $LIVE_CORE is missing, unreadable, or corrupt (possible I/O error, interrupted write, or manual change)." >&2
      echo "Run ./_developer/_dev-setup.sh --sync-core to recover." >&2
    else
      echo "MEDIUM FAIL [Condition 2]: ../install-aureus.sh is missing and $LIVE_CORE is invalid; stock core backup is available." >&2
      echo "Run ./_developer/_dev-setup.sh --restore-core-stock (DEMO testing remains unavailable)." >&2
    fi

    if [ "$FAST" -eq 0 ] && [ -t 0 ] && [ -x "$SCRIPT_DIR/_dev-setup.sh" ]; then
      read -r -p "Run _dev-setup.sh --sync-core now? [y/N] " _sync_reply
      case "$_sync_reply" in
        [yY]|[yY][eE][sS])
          "$SCRIPT_DIR/_dev-setup.sh" --sync-core
          is_valid_core_script "$LIVE_CORE" || exit 1
          ;;
        *)
          exit 1
          ;;
      esac
    else
      exit 1
    fi
  elif [ "$has_installer" -eq 0 ]; then
    echo "MEDIUM FAIL [Condition 2]: ../install-aureus.sh is missing; proceeding with cached $LIVE_CORE." >&2
    echo "DEMO testing is unavailable; losing cached core files will require a fresh source archive." >&2
  fi

  # shellcheck disable=SC1090
  AUREUS_CORE_LOADER=1 . "$LIVE_CORE"
}

resolve_stock_asar_for_dev() {
  local app="$1" ver versioned plain cfg_ver
  ver=$(read_bundle_version "$app" || true)
  versioned="$ASAR_BACKUP_DIR/app.asar.stock-${ver}"
  plain="$ASAR_BACKUP_DIR/app.asar.stock"

  if [ -n "$ver" ] && [ -s "$versioned" ]; then
    printf '%s' "$versioned"
    return 0
  fi

  if [ -n "${AUREUS_STOCK_ASAR:-}" ] && [ -s "$AUREUS_STOCK_ASAR" ]; then
    cfg_ver=$(parse_stock_asar_version "$AUREUS_STOCK_ASAR")
    if [ -z "$ver" ] || [ -z "$cfg_ver" ] || [ "$cfg_ver" = "$ver" ]; then
      printf '%s' "$AUREUS_STOCK_ASAR"
      return 0
    fi
  fi

  if [ -z "$ver" ] && [ -s "$plain" ]; then
    printf '%s' "$plain"
    return 0
  fi
  return 1
}

persist_stock_asar_version_if_present() {
  local asar_path="$1" expected_ver="${2:-}" ver=""
  [ -n "$asar_path" ] && [ -s "$asar_path" ] && [ -f "$CONF_LIVE" ] || return 0
  ver=$(parse_stock_asar_version "$asar_path")
  [ -n "$ver" ] || return 0
  if [ -n "$expected_ver" ] && [ "$ver" != "$expected_ver" ]; then
    return 0
  fi
  if grep -q '^AUREUS_STOCK_ASAR_VERSION=' "$CONF_LIVE"; then
    sed -i '' "s|^AUREUS_STOCK_ASAR_VERSION=.*|AUREUS_STOCK_ASAR_VERSION=\"${ver}\"|" "$CONF_LIVE"
  else
    printf 'AUREUS_STOCK_ASAR_VERSION="%s"\n' "$ver" >> "$CONF_LIVE"
  fi
}

validate_dev_baseline_match() {
  local app="$1" stock_asar="$2" backup_zip="$3"
  local app_ver app_isa stock_ver zip_ver zip_isa mismatch=0

  app_ver=$(read_bundle_version "$app" || true)
  app_isa=$(read_bundle_isa "$app" || true)

  if [ -n "$stock_asar" ] && [ -s "$stock_asar" ]; then
    stock_ver=$(parse_stock_asar_version "$stock_asar")
    if [ -n "$app_ver" ] && [ -n "$stock_ver" ] && [ "$app_ver" != "$stock_ver" ]; then
      echo "ERROR: Stock ASAR version mismatch: target is v${app_ver}, but stock ASAR is v${stock_ver} ($stock_asar)." >&2
      mismatch=1
    fi
  else
    echo "ERROR: Missing matching stock ASAR for target v${app_ver:-unknown} ($app)." >&2
    mismatch=1
  fi

  if [ -n "$backup_zip" ] && [ -s "$backup_zip" ]; then
    zip_ver=$(parse_backup_zip_version "$backup_zip")
    zip_isa=$(parse_backup_zip_isa "$backup_zip")
    if [ -n "$app_ver" ] && [ -n "$zip_ver" ] && [ "$app_ver" != "$zip_ver" ]; then
      echo "ERROR: Backup archive version mismatch: target is v${app_ver}, but backup is v${zip_ver} ($backup_zip)." >&2
      mismatch=1
    fi
    if [ -n "$app_isa" ] && [ -n "$zip_isa" ] && ! is_isa_compatible "$app_isa" "$zip_isa"; then
      echo "ERROR: Backup archive platform mismatch: target is ${app_isa}, but backup is ${zip_isa} ($backup_zip)." >&2
      mismatch=1
    fi
  else
    echo "ERROR: Missing matching backup archive for target v${app_ver:-unknown} ($app)." >&2
    mismatch=1
  fi

  return "$mismatch"
}

# ------------------------------------------------------------------------------
# 1. Config & Precondition Checks (OOBE, Modes 1–3 + Attended 1/2/q Recovery)
# ------------------------------------------------------------------------------
PIN_RECHECK_USED=0

while true; do
  while true; do
    has_default=0
    has_live=0
    [ -f "$CONF_DEFAULT" ] && has_default=1
    [ -f "$CONF_LIVE" ] && has_live=1

    if [ "$has_default" -eq 0 ] && [ "$has_live" -eq 0 ]; then
      echo "ERROR [Mode 3]: Both .aureus-dev.conf and .aureus-dev(default).conf are missing in _developer/." >&2
      echo "Restore .aureus-dev(default).conf from https://github.com/joaofrgomes/aureus-theme, then run ./_developer/_dev-setup.sh." >&2
      exit 1
    fi

    if [ "$has_live" -eq 0 ]; then
      if is_oobe_state "$SCRIPT_DIR" "$REPO_ROOT"; then
        echo "First-run setup not completed yet. Run ./_developer/_dev-setup.sh (or _dev-config.sh to pin AUREUS_TARGET_APP_DEV)." >&2
        exit 1
      fi
      if choose_conf_recovery_action "Mode 2: _developer/.aureus-dev.conf is missing"; then
        continue
      fi
      exit 1
    fi

    if ! bash -n "$CONF_LIVE" >/dev/null 2>&1; then
      if choose_conf_recovery_action "Corrupt: _developer/.aureus-dev.conf has a syntax error"; then
        continue
      fi
      exit 1
    fi

    if ! require_valid_conf_schema "$CONF_LIVE"; then
      if choose_conf_recovery_action "Schema: _developer/.aureus-dev.conf is truncated or mangled"; then
        continue
      fi
      exit 1
    fi

    if [ "$has_default" -eq 0 ]; then
      echo "WARNING [Mode 1]: _developer/.aureus-dev(default).conf is missing; redundancy is degraded." >&2
      if [ "$ALLOW_MISSING_DEFAULT" != "1" ]; then
        if [ "$FAST" -eq 0 ] && [ -t 0 ]; then
          read -r -p "Proceed anyway? [y/N] " reply
          case "$reply" in
            [yY]|[yY][eE][sS]) ;;
            *)
              echo "Aborted. Run ./_developer/_dev-setup.sh to regenerate .aureus-dev(default).conf." >&2
              exit 1
              ;;
          esac
        else
          echo "Fast/non-interactive mode: refusing Mode 1 without ALLOW_MISSING_DEFAULT=1." >&2
          exit 1
        fi
      fi
    fi

    break
  done

  # shellcheck disable=SC1090
  . "$CONF_LIVE"

  set +e
  require_pinned_dev_bundle_or_reconcile "${AUREUS_TARGET_APP_DEV:-}" "_dev-install-aureus.sh" "$SCRIPT_DIR"
  pin_rc=$?
  set -e

  if [ "$pin_rc" -eq 0 ]; then
    break
  elif [ "$pin_rc" -eq 2 ] && [ "$PIN_RECHECK_USED" -eq 0 ]; then
    PIN_RECHECK_USED=1
    continue
  else
    exit 1
  fi
done

DEV_VER=$(read_bundle_version "$AUREUS_TARGET_APP_DEV" || true)
DEV_ISA=$(read_bundle_isa "$AUREUS_TARGET_APP_DEV" || true)
STOCK_ASAR=$(resolve_stock_asar_for_dev "$AUREUS_TARGET_APP_DEV" || true)
FULL_BACKUP_ZIP="${AUREUS_FULL_BACKUP_ZIP:-}"

if ! validate_dev_baseline_match "$AUREUS_TARGET_APP_DEV" "$STOCK_ASAR" "$FULL_BACKUP_ZIP"; then
  echo "DEV baseline is missing or does not match target v${DEV_VER:-unknown} (${DEV_ISA:-unknown})." >&2

  if [ "$FAST" -eq 0 ] && [ -t 0 ] && [ -x "$SCRIPT_DIR/_dev-setup.sh" ]; then
    read -r -p "Run _dev-setup.sh against $AUREUS_TARGET_APP_DEV to capture a matching baseline? [y/N] " _setup_reply
    case "$_setup_reply" in
      [yY]|[yY][eE][sS])
        "$SCRIPT_DIR/_dev-setup.sh" "$AUREUS_TARGET_APP_DEV"
        # shellcheck disable=SC1090
        . "$CONF_LIVE"
        DEV_VER=$(read_bundle_version "$AUREUS_TARGET_APP_DEV" || true)
        DEV_ISA=$(read_bundle_isa "$AUREUS_TARGET_APP_DEV" || true)
        STOCK_ASAR=$(resolve_stock_asar_for_dev "$AUREUS_TARGET_APP_DEV" || true)
        FULL_BACKUP_ZIP="${AUREUS_FULL_BACKUP_ZIP:-}"
        validate_dev_baseline_match "$AUREUS_TARGET_APP_DEV" "$STOCK_ASAR" "$FULL_BACKUP_ZIP" || {
          echo "Baseline still does not match target after _dev-setup.sh; aborting." >&2
          exit 1
        }
        ;;
      *)
        exit 1
        ;;
    esac
  else
    exit 1
  fi
fi

persist_stock_asar_version_if_present "$STOCK_ASAR" "$DEV_VER"

if pgrep -x "draw.io" >/dev/null; then
  echo "Please quit draw.io (Cmd+Q) before running _dev-install-aureus.sh."
  exit 1
fi

if [ ! -f "$REPO_ROOT/aureus.css" ] || [ ! -f "$REPO_ROOT/aureus.js" ]; then
  echo "Missing aureus.css or aureus.js in:"
  echo "  $REPO_ROOT"
  exit 1
fi

RES="$AUREUS_TARGET_APP_DEV/Contents/Resources"
[ -f "$RES/app.asar" ] || { echo "Missing $RES/app.asar"; exit 1; }

# ------------------------------------------------------------------------------
# 2. Load Patch Core (Read-Only from _dev-support/_aureus-patch-core-scripts/)
# ------------------------------------------------------------------------------
ensure_stock_core_or_prompt
load_patch_core_readonly

# ------------------------------------------------------------------------------
# 3. Patch Execution & Ad-Hoc Signing
# ------------------------------------------------------------------------------
echo "WARNING: Unsupported by the author; NOT affiliated with draw.io Ltd."
run_aureus_asar_patch "$STOCK_ASAR" "$RES/app.asar" "$TMP" "$REPO_ROOT"
codesign --force --deep --sign - "$AUREUS_TARGET_APP_DEV"
echo "Aureus DEV ASAR patch applied to $AUREUS_TARGET_APP_DEV (v${DEV_VER:-unknown}, ${DEV_ISA:-unknown})."
echo "Tip: use _developer/_dev-config.sh to switch targets or sync policy."
