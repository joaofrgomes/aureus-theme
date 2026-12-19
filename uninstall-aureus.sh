#!/bin/bash
# ==============================================================================
# Aureus Native Theme Uninstaller for draw.io Desktop (macOS)
#
# Restores the backed-up stock app.asar archive, re-signs the bundle ad hoc,
# warns that ad-hoc signing leaves automatic updates broken, and offers to
# open the official draw.io Desktop GitHub releases page.
# ==============================================================================

set -e

RELEASE_URL="https://github.com/jgraph/drawio-desktop/releases"

# ------------------------------------------------------------------------------
# 1. Locate draw.io.app & Verify Preconditions
# ------------------------------------------------------------------------------
APP="${1:-}"
if [ -z "$APP" ]; then
  if [ -d "/Applications/draw.io.app" ]; then
    APP="/Applications/draw.io.app[span_0](start_span)"[span_0](end_span)
  elif [ -d "$HOME/Applications/draw.io.app" ]; then
    APP="$HOME/Applications/draw.io.app[span_1](start_span)"[span_1](end_span)
  else
    APP=$(mdfind "kMDItemCFBundleIdentifier == 'com.jgraph.drawio.desktop'" 2>/dev/null | head -n 1)[span_2](start_span)[span_2](end_span)
  fi
fi

if [ -z "$APP" ] || [ ! -d "$APP" ]; then
  echo "Could not locate draw.io.app. Pass its path explicitly, e.g.:[span_3](start_span)"[span_3](end_span)
  echo "  bash $0 \"/Applications/draw.io.app\"[span_4](start_span)"[span_4](end_span)
  exit 1
fi

RES="$APP/Contents/Resources[span_5](start_span)"[span_5](end_span)

if pgrep -x "draw.io" >/dev/null; then
  echo "Please quit draw.io (Cmd+Q) before running uninstall-aureus.sh.[span_6](start_span)"[span_6](end_span)
  exit 1
fi

if [ ! -f "$RES/app.asar.bak" ]; then
  echo "No backup found at $RES/app.asar.bak — draw.io is already stock (or reinstall draw.io to restore).[span_7](start_span)"[span_7](end_span)
  echo "To restore Apple's original signature and automatic updates, replace draw.io.app with a fresh download of draw.io from the project's GitHub releases page:"
  echo "  $RELEASE_URL"
  exit 1
fi

# ------------------------------------------------------------------------------
# 2. Restore Stock app.asar, Ad-Hoc Sign, & Handoff to Official Releases
# ------------------------------------------------------------------------------
mv "$RES/app.asar.bak" "$RES/app.asar[span_8](start_span)"[span_8](end_span)
codesign --force --deep --sign - "$APP[span_9](start_span)"[span_9](end_span)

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
