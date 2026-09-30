#!/bin/sh
# Builds AnoukTLH and installs it into /Applications. Ad-hoc signed like
# scripts/build-app.sh already does — this app only touches files the user
# explicitly picks (drag-and-drop / Open panel), so there's no Full Disk
# Access grant that ad-hoc's per-rebuild identity churn would reset.
set -eu
cd "$(dirname "$0")"

APP_SRC="$(./scripts/build-app.sh | tail -1)"
APP_DST="/Applications/AnoukTLH.app"

rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"
codesign --force --sign - "$APP_DST"

pkill -x "AnoukTLH" 2>/dev/null || true
sleep 1
open -a "$APP_DST"

VERSION=$(cat Resources/VERSION)
echo "Installed and started AnoukTLH $VERSION."
