#!/bin/bash
# ==============================================================================
# Aureus Native Theme Uninstaller for draw.io Desktop (macOS)
#
# Prefers restoring the full, originally signed draw.io.app bundle from a
# zipped stock backup (draw.io-stock-*.zip in ~/Downloads or ~/Desktop),
# after verifying it passes strict code-signing and is not ad-hoc signed.
# Falls back to restoring the backed-up app.asar.bak and ad-hoc signing if
# no verified stock zip archive is present, then provides guidance for a
# fresh download from the official draw.io Desktop GitHub releases page.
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
  echo "  bash $0 \"/Applications/draw.io.app\""
  exit 1
fi

RES="$APP/Contents/Resources"

if pgrep -x "draw.io" >/dev/null; then
  echo "Please quit draw.io (Cmd+Q) before running uninstall-aureus.sh."
  exit 1
fi

# ------------------------------------------------------------------------------
# 2. Prefer Verified Zipped Full-Bundle Backup (Option 2) Before app.asar.bak
# ------------------------------------------------------------------------------
ZIP_CANDIDATE=$(ls -t "$HOME/Downloads"/draw.io-stock-*.zip "$HOME/Desktop"/draw.io-stock-*.zip 2>/dev/null | head -n 1 || true)

if [ -n "$ZIP_CANDIDATE" ] && [ -f "$ZIP_CANDIDATE" ]; then
  echo "Found stock archive: $ZIP_CANDIDATE"
  STAGE_DIR="/tmp/drawio-aureus-restore-$$"
  rm -rf "$STAGE_DIR"
  mkdir -p "$STAGE_DIR"
  ditto -x -k "$ZIP_CANDIDATE" "$STAGE_DIR"
  RESTORED_APP=$(find "$STAGE_DIR" -maxdepth 2 -name "draw.io.app" -type d | head -n 1)

  if [ -z "$RESTORED_APP" ]; then
    echo "Could not find draw.io.app inside $ZIP_CANDIDATE; falling back to app.asar.bak."
    rm -rf "$STAGE_DIR"
  elif ! is_stock_bundle "$RESTORED_APP"; then
    echo "Warning: $ZIP_CANDIDATE is not a verified stock/Apple-signed bundle (it may be an older patched build)."
    echo "Refusing to claim Apple's signature or automatic updates are preserved; falling back to app.asar.bak."
    rm -rf "$STAGE_DIR"
  else
    rm -rf "$APP"
    ditto "$RESTORED_APP" "$APP"
    rm -rf "$STAGE_DIR"
    echo "Restored original signed bundle from $ZIP_CANDIDATE into $APP."
    echo "Apple's signature and automatic updates are preserved."
    exit 0
  fi
fi

# ------------------------------------------------------------------------------
# 3. Fallback: Restore Stock app.asar, Ad-Hoc Sign, & Handoff to Releases
# ------------------------------------------------------------------------------
if [ ! -f "$RES/app.asar.bak" ]; then
  echo "No backup found at $RES/app.asar.bak — draw.io is already stock (or reinstall draw.io to restore)."
  echo "To restore Apple's original signature and automatic updates, replace draw.io.app with a fresh download of draw.io from the project's GitHub releases page:"
  echo "  $RELEASE_URL"
  exit 1
fi

mv "$RES/app.asar.bak" "$RES/app.asar"
codesign --force --deep --sign - "$APP"

echo "Aureus ASAR patch removed in $APP (bundle remains ad-hoc signed)."
echo "Note: Aureus's ad-hoc signing permanently breaks automatic updates."
echo "To restore Apple's original signature and automatic updates, replace draw.io.app with a fresh download of draw.io from the project's GitHub releases page:"
echo "  $RELEASE_URL"

if [ -t 0 ] && command -v open >/dev/null 2>&1; then
  read -r -p "Open the official releases page in your browser now? [y/N] " reply
  case "$reply" in
    [Yy]*) open "$RELEASE_URL" ;;
  esac
fi
