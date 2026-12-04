#!/bin/zsh
set -euo pipefail
PROJECT_DIR="${0:A:h:h}"
APP="$PROJECT_DIR/outputs/YasinJr.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$PROJECT_DIR/work/swift-cache"
swiftc -swift-version 5 -O -target arm64-apple-macos26.0 \
  -module-cache-path "$PROJECT_DIR/work/swift-cache" \
  "$PROJECT_DIR"/Sources/*.swift -o "$APP/Contents/MacOS/YasinJr"
cp "$PROJECT_DIR/Info.plist" "$APP/Contents/Info.plist"
if [[ -f "$PROJECT_DIR/Resources/YasinJr.icns" ]]; then cp "$PROJECT_DIR/Resources/YasinJr.icns" "$APP/Contents/Resources/"; fi
"$PROJECT_DIR/scripts/sign.sh" "$APP"
echo "Built $APP"
