#!/bin/bash
set -e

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

if [ ! -f "$RES/app.asar.bak" ]; then
  echo "No backup found at $RES/app.asar.bak — draw.io is already stock (or reinstall draw.io to restore)."
  exit 1
fi

mv "$RES/app.asar.bak" "$RES/app.asar"
codesign --force --deep --sign - "$APP"
echo "Aureus uninstalled and stock draw.io restored cleanly in $APP!"
