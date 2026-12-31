#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# 把已签名的 BetterFocusIDE.app 打成带卷图标的 UDZO 镜像。
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="BetterFocusIDE"
BUILD_CONFIGURATION="${BUILD_CONFIGURATION:-release}"
APP_DIR=".build/${BUILD_CONFIGURATION}/${APP_NAME}.app"
VERSION="${VERSION:-}"
if [ -z "$VERSION" ]; then
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
fi
OUT_DIR="${OUT_DIR:-dist}"
DMG_PATH="${OUT_DIR}/${APP_NAME}-${VERSION}.dmg"
ICON="Resources/AppIcon-NotchCard.icns"
MOUNT="$(mktemp -d /tmp/BetterFocusIDE-dmg.XXXXXX)"
RW_DMG="$(mktemp -t BetterFocusIDE-rw).dmg"

cleanup() {
  if [ -d "$MOUNT" ]; then
    hdiutil detach "$MOUNT" -quiet >/dev/null 2>&1 || true
    rmdir "$MOUNT" >/dev/null 2>&1 || true
  fi
  rm -f "$RW_DMG"
}
trap cleanup EXIT

if [ ! -d "$APP_DIR" ]; then
  echo "missing $APP_DIR; run BUILD_CONFIGURATION=${BUILD_CONFIGURATION} ./build.sh first" >&2
  exit 1
fi
codesign --verify --deep --strict "$APP_DIR"

if [ -d "/Volumes/${APP_NAME}" ]; then
  hdiutil detach "/Volumes/${APP_NAME}" -quiet || hdiutil detach "/Volumes/${APP_NAME}" -force
fi

mkdir -p "$OUT_DIR"
rm -f "$DMG_PATH" "$RW_DMG"

hdiutil create -volname "$APP_NAME" -fs HFS+ -format UDRW -ov "$RW_DMG" -size 256m
hdiutil attach "$RW_DMG" -mountpoint "$MOUNT" -nobrowse -quiet
cp -R "$APP_DIR" "$MOUNT/"
ln -s /Applications "$MOUNT/Applications"
cp "$ICON" "$MOUNT/.VolumeIcon.icns"
SetFile -a V "$MOUNT/.VolumeIcon.icns"
SetFile -a C "$MOUNT"
hdiutil detach "$MOUNT" -quiet

hdiutil attach "$RW_DMG" -mountpoint "$MOUNT" -nobrowse -readonly -quiet
if [ ! -f "$MOUNT/.VolumeIcon.icns" ]; then
  echo "volume icon missing after remount" >&2
  exit 1
fi
hdiutil detach "$MOUNT" -quiet

hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG_PATH"

swift -e 'import AppKit
let args = CommandLine.arguments
guard args.count == 3, let icon = NSImage(contentsOfFile: args[1]) else { exit(1) }
if !NSWorkspace.shared.setIcon(icon, forFile: args[2], options: []) { exit(1) }
' "$ICON" "$DMG_PATH"

echo "$DMG_PATH"
