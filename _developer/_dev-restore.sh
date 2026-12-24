#!/bin/bash
# ==============================================================================
# DEV / TESTING ONLY — Unified Restore Utility
#
# Offers two recovery modes for AUREUS_TARGET_APP_DEV:
#   1) Fast ASAR-only revert from versioned app.asar.stock-<version> (keeps
#      ad-hoc signing; consistent 1/2/q recovery prompt when interactive and
#      not --fast; checks ASAR/config/bundle version alignment)
#   2) Full Apple-signed restore (version- & architecture-aware handoff to
#      ../uninstall-aureus.sh; intentionally exempt from config-schema gating
#      so stock recovery never blocks on a mangled .aureus-dev.conf)
#
# Supports --fast / AUREUS_DEV_FAST=1 to default to ASAR revert without prompts.
# ==============================================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SUPPORT_DIR="$SCRIPT_DIR/_dev-support"
FULL_BACKUP_DIR="$SUPPORT_DIR/full-drawio-backups"
ASAR_BACKUP_DIR="$SUPPORT_DIR/app-asar-backups"
CONF_DEFAULT="$SCRIPT_DIR/.aureus-dev(default).conf"
CONF_LIVE="$SCRIPT_DIR/.aureus-dev.conf"
CONFIG_SCRIPT="$SCRIPT_DIR/_dev-config.sh"
UNINSTALL_SCRIPT="$REPO_ROOT/uninstall-aureus.sh"
ALLOW_MISSING_DEFAULT="${ALLOW_MISSING_DEFAULT:-0}"

FAST=0
MODE=""
for arg in "$@"; do
  case "$arg" in
    --fast) FAST=1 ;;
    --*)
      echo "Unknown option: $arg" >&2
      exit 1
      ;;
    *) [ -z "$MODE" ] && MODE="$arg" ;;
  esac
done
[ "${AUREUS_DEV_FAST:-0}" = "1" ] && FAST=1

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

check_conf_schema() {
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
      echo "WARNING: Missing required key ${key} in $conf_file (config is truncated or mangled)." >&2
      missing=1
    fi
  done
  return "$missing"
}

load_and_check_conf() {
  CONF_SCHEMA_OK=1
  CONF_SYNTAX_OK=1
  AUREUS_TARGET_APP_DEV=""
  AUREUS_TARGET_APP_DEMO=""
  AUREUS_FULL_BACKUP_ZIP=""
  AUREUS_STOCK_ASAR=""
  AUREUS_STOCK_ASAR_VERSION=""
  AUREUS_DEV_GUARD_ACK="0"
  AUREUS_PATCH_CORE_SYNC_MODE="safe"

  local has_default=0 has_live=0
  [ -f "$CONF_DEFAULT" ] && has_default=1
  [ -f "$CONF_LIVE" ] && has_live=1

  if [ "$has_default" -eq 0 ] && [ "$has_live" -eq 0 ]; then
    echo "WARNING [Mode 3]: Both .aureus-dev.conf and .aureus-dev(default).conf are missing in _developer/." >&2
    CONF_SYNTAX_OK=0
    CONF_SCHEMA_OK=0
  elif [ "$has_live" -eq 0 ]; then
    if is_oobe_state "$SCRIPT_DIR" "$REPO_ROOT"; then
      echo "WARNING: First-run setup not completed yet (.aureus-dev.conf missing)." >&2
    else
      echo "WARNING [Mode 2]: _developer/.aureus-dev.conf is missing (.aureus-dev(default).conf exists)." >&2
    fi
    CONF_SYNTAX_OK=0
    CONF_SCHEMA_OK=0
  elif ! bash -n "$CONF_LIVE" >/dev/null 2>&1; then
    echo "WARNING [Corrupt]: _developer/.aureus-dev.conf has a syntax error and cannot be sourced." >&2
    CONF_SYNTAX_OK=0
    CONF_SCHEMA_OK=0
  else
    if ! check_conf_schema "$CONF_LIVE"; then
      CONF_SCHEMA_OK=0
    fi
  fi

  if [ "$has_default" -eq 0 ] && [ "$ALLOW_MISSING_DEFAULT" != "1" ]; then
    echo "WARNING [Mode 1]: _developer/.aureus-dev(default).conf is missing; redundancy is degraded." >&2
  fi

  if [ "$CONF_SYNTAX_OK" -eq 1 ]; then
    # shellcheck disable=SC1090
    . "$CONF_LIVE"
  fi

  CONF_HEALTHY=0
  if [ "$CONF_SYNTAX_OK" -eq 1 ] && [ "$CONF_SCHEMA_OK" -eq 1 ]; then
    CONF_HEALTHY=1
  fi
}

_restore_isa() {
  local app="$1" exe archs
  exe=$(defaults read "$app/Contents/Info" CFBundleExecutable 2>/dev/null || echo "draw.io")
  archs=$(lipo -archs "$app/Contents/MacOS/$exe" 2>/dev/null || true)
  case " $archs " in
    *" arm64 "*" x86_64 "*) printf 'universal' ;;
    *" arm64 "*) printf 'arm64' ;;
    *" x86_64 "*) printf 'x64' ;;
    *) uname -m ;;
  esac
}

_restore_ver() {
  local app="$1" ver
  ver=$(defaults read "$app/Contents/Info" CFBundleShortVersionString 2>/dev/null || true)
  ver=$(printf '%s' "$ver" | tr -c 'A-Za-z0-9._-' '_' | sed 's/^_//; s/_$//')
  printf '%s' "${ver:-unknown}"
}

_extract_asar_ver() {
  local asar_path="$1" base
  base=$(basename "$asar_path")
  case "$base" in
    app.asar.stock-*) printf '%s' "${base#app.asar.stock-}" ;;
    *) printf '' ;;
  esac
}

resolve_stock_asar_for_restore() {
  local app="$1" ver versioned plain
  ver=$(_restore_ver "$app")
  versioned="$ASAR_BACKUP_DIR/app.asar.stock-${ver}"
  plain="$ASAR_BACKUP_DIR/app.asar.stock"

  if [ -n "$ver" ] && [ "$ver" != "unknown" ] && [ -s "$versioned" ]; then
    printf '%s' "$versioned"
    return 0
  fi
  if [ -n "${AUREUS_STOCK_ASAR:-}" ] && [ -s "$AUREUS_STOCK_ASAR" ]; then
    echo "WARNING: Using AUREUS_STOCK_ASAR fallback (no app.asar.stock-${ver} for $app)." >&2
    printf '%s' "$AUREUS_STOCK_ASAR"
    return 0
  fi
  if [ -s "$plain" ]; then
    echo "WARNING: Using unversioned app.asar.stock fallback for $app." >&2
    printf '%s' "$plain"
    return 0
  fi
  return 1
}

verify_stock_asar_alignment() {
  local app="$1" asar_path="$2" app_ver asar_ver conf_ver mismatch=0
  app_ver=$(_restore_ver "$app")
  asar_ver=$(_extract_asar_ver "$asar_path")
  conf_ver="${AUREUS_STOCK_ASAR_VERSION:-}"

  if [ -n "$conf_ver" ] && [ -n "$asar_ver" ] && [ "$conf_ver" != "$asar_ver" ]; then
    echo "WARNING: Config version mismatch — AUREUS_STOCK_ASAR_VERSION=${conf_ver} vs $(basename "$asar_path") (v${asar_ver})." >&2
    mismatch=1
  fi
  if [ "$app_ver" != "unknown" ] && [ -n "$asar_ver" ] && [ "$app_ver" != "$asar_ver" ]; then
    echo "WARNING: Bundle/ASAR version mismatch — target bundle is v${app_ver}, stock ASAR is v${asar_ver}." >&2
    mismatch=1
  fi

  if [ "$mismatch" -eq 1 ]; then
    if [ "$FAST" -eq 1 ] || [ ! -t 0 ]; then
      echo "ERROR: Refusing mismatched ASAR restore in fast/non-interactive mode." >&2
      return 1
    fi
    read -r -p "Restore mismatched stock ASAR anyway? [y/N] " _align_reply
    case "$_align_reply" in
      [yY]|[yY][eE][sS]) return 0 ;;
      *) echo "Aborted."; return 1 ;;
    esac
  fi
  return 0
}

load_and_check_conf

if pgrep -x "draw.io" >/dev/null; then
  echo "Please quit draw.io (Cmd+Q) before running _dev-restore.sh."
  exit 1
fi

if [ -z "$MODE" ]; then
  if [ "$FAST" -eq 1 ]; then
    MODE="asar"
  else
    echo "Choose restore mode for DEV target: ${AUREUS_TARGET_APP_DEV:-<unset>}"
    if [ "$CONF_HEALTHY" -eq 1 ]; then
      echo "  1) Fast ASAR-only revert"
      echo "     (app.asar.stock-<version>, ad-hoc signed)"
    else
      echo "  1) Recover .aureus-dev.conf (1/2/q) & revert ASAR"
    fi
    echo "  2) Full Apple-signed restore"
    echo "     (version/platform-aware, hands off to ../uninstall-aureus.sh)"
    echo "  q) Cancel"
    read -r -p "Select [1/2/q]: " MODE
  fi
fi

case "$MODE" in
  1|asar)
    if [ "$CONF_HEALTHY" -eq 0 ]; then
      if choose_conf_recovery_action ".aureus-dev.conf is missing, corrupt, or mangled"; then
        load_and_check_conf
      fi
      if [ "$CONF_HEALTHY" -eq 0 ]; then
        echo "ERROR: Cannot run ASAR-only revert while $CONF_LIVE is missing, corrupt, or mangled." >&2
        exit 1
      fi
    fi

    PIN_RECHECK_USED=0
    while true; do
      set +e
      require_pinned_dev_bundle_or_reconcile "${AUREUS_TARGET_APP_DEV:-}" "_dev-restore.sh" "$SCRIPT_DIR"
      pin_rc=$?
      set -e
      if [ "$pin_rc" -eq 0 ]; then
        break
      elif [ "$pin_rc" -eq 2 ] && [ "$PIN_RECHECK_USED" -eq 0 ]; then
        PIN_RECHECK_USED=1
        load_and_check_conf
        continue
      else
        exit 1
      fi
    done

    STOCK_ASAR_PATH=$(resolve_stock_asar_for_restore "$AUREUS_TARGET_APP_DEV" || true)
    if [ -z "$STOCK_ASAR_PATH" ] || [ ! -s "$STOCK_ASAR_PATH" ]; then
      echo "ERROR: Stock ASAR backup is missing or empty. Run ./_developer/_dev-setup.sh first." >&2
      exit 1
    fi
    verify_stock_asar_alignment "$AUREUS_TARGET_APP_DEV" "$STOCK_ASAR_PATH" || exit 1
    RES="$AUREUS_TARGET_APP_DEV/Contents/Resources"
    cp "$STOCK_ASAR_PATH" "$RES/app.asar"
    codesign --force --deep --sign - "$AUREUS_TARGET_APP_DEV"
    echo "Reverted $RES/app.asar from $(basename "$STOCK_ASAR_PATH") (ad-hoc signed)."
    ;;
  2|full|super)
    if [ ! -f "$UNINSTALL_SCRIPT" ]; then
      echo "ERROR: Could not find $UNINSTALL_SCRIPT" >&2
      exit 1
    fi
    TARGET_APP="${AUREUS_TARGET_APP_DEV:-}"
    if [ "$CONF_HEALTHY" -eq 0 ]; then
      echo "WARNING: $CONF_LIVE is missing, corrupt, or mangled; bypassing config gate for full stock recovery." >&2
    fi
    if [ -z "$TARGET_APP" ] || [ ! -d "$TARGET_APP" ]; then
      if [ "$FAST" -eq 0 ] && [ -t 0 ] && [ -r "$CONFIG_SCRIPT" ]; then
        echo "WARNING: DEV target missing/unset; launching _dev-config.sh --pick-dev..." >&2
        set +e
        bash "$CONFIG_SCRIPT" --pick-dev
        pick_rc=$?
        set -e
        if [ "$pick_rc" -eq 0 ]; then
          load_and_check_conf
          TARGET_APP="${AUREUS_TARGET_APP_DEV:-}"
        fi
      fi
    fi
    if [ -z "$TARGET_APP" ] || [ ! -d "$TARGET_APP" ]; then
      TARGET_APP="/Applications/draw.io.app"
      echo "WARNING: Using fallback target $TARGET_APP for full Apple-signed restore." >&2
    fi
    if [ -d "$TARGET_APP" ]; then
      ISA=$(_restore_isa "$TARGET_APP")
      VER=$(_restore_ver "$TARGET_APP")
      EXACT_COUNT=$(ls "$FULL_BACKUP_DIR"/draw.io-"${ISA}"-"${VER}"_\(Apple-signed\)_backup-*.zip 2>/dev/null | wc -l | tr -d ' ')
      echo "Restore check: target=$TARGET_APP (isa=${ISA}, version=${VER}, exact_backups=${EXACT_COUNT})" >&2
      if [ "$EXACT_COUNT" -eq 0 ]; then
        echo "WARNING: No exact (${ISA}, v${VER}) backup found in $FULL_BACKUP_DIR; uninstall-aureus.sh will try closest fallback." >&2
      fi
    fi
    echo "Handing off to ../uninstall-aureus.sh for full Apple-signed restore..."
    bash "$UNINSTALL_SCRIPT" "$TARGET_APP"
    ;;
  0|q|Q|cancel|"")
    echo "Aborted."
    exit 0
    ;;
  *)
    echo "Invalid selection: $MODE" >&2
    exit 1
    ;;
esac
