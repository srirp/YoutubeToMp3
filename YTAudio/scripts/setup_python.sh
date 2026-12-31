#!/bin/bash
# One-time setup: downloads the BeeWare Python 3.13 iOS runtime and installs
# yt-dlp + certifi into app_packages/. Re-run it to update yt-dlp.
set -euo pipefail
cd "$(dirname "$0")/.."

SUPPORT_URL="https://github.com/beeware/Python-Apple-support/releases/download/3.13-b20/Python-3.13-iOS-support.b20.tar.gz"

if [ ! -d Python.xcframework ]; then
  tmp="$(mktemp -d)"
  curl -fL "$SUPPORT_URL" -o "$tmp/support.tar.gz"
  mkdir "$tmp/x" && tar xzf "$tmp/support.tar.gz" -C "$tmp/x"
  cp -R "$tmp/x/Python.xcframework" .
  rm -rf "$tmp"
fi

rm -rf app_packages && mkdir app_packages
python3 -m pip install --quiet --upgrade --target app_packages yt-dlp certifi
rm -rf app_packages/bin app_packages/share
find app_packages -name "__pycache__" -type d -prune -exec rm -rf {} +
echo "Done. Now: xcodegen generate (if needed) and build in Xcode."
