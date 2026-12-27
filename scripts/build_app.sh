#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="HomeNetWatch"
BUNDLE_ID="com.smileplus.HomeNetWatch"
INSTALL_APP="/Applications/${APP_NAME}.app"
BUILD_TMP="${PROJECT_DIR}/.build/bundle"

cd "$PROJECT_DIR"

echo "==> 1. Building release binary (arm64)..."
swift build -c release

BIN_PATH="${PROJECT_DIR}/.build/release/${APP_NAME}"
if [ ! -f "$BIN_PATH" ]; then
  echo "ERROR: Binary not found at $BIN_PATH"
  exit 1
fi

echo "==> 2. Generating AppIcon.icns..."
rm -rf "$BUILD_TMP"
mkdir -p "$BUILD_TMP/AppIcon.iconset"
swift "${PROJECT_DIR}/scripts/make_icon.swift" "$BUILD_TMP/icon_1024.png"

for sz in 16 32 128 256 512; do
  sips -z $sz $sz "$BUILD_TMP/icon_1024.png" --out "$BUILD_TMP/AppIcon.iconset/icon_${sz}x${sz}.png" >/dev/null
  dbl=$((sz * 2))
  sips -z $dbl $dbl "$BUILD_TMP/icon_1024.png" --out "$BUILD_TMP/AppIcon.iconset/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$BUILD_TMP/AppIcon.iconset" -o "$BUILD_TMP/AppIcon.icns"

echo "==> 3. Assembling ${APP_NAME}.app..."
APP_STAGE="${BUILD_TMP}/${APP_NAME}.app"
mkdir -p "${APP_STAGE}/Contents/MacOS" "${APP_STAGE}/Contents/Resources"
cp "$BIN_PATH" "${APP_STAGE}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_STAGE}/Contents/MacOS/${APP_NAME}"
cp "$BUILD_TMP/AppIcon.icns" "${APP_STAGE}/Contents/Resources/AppIcon.icns"

cat > "${APP_STAGE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>家庭网络巡检</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.3.3</string>
    <key>CFBundleVersion</key>
    <string>10</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>用于监测家庭局域网内主路由与副路由连通性、ARP 状态及接入设备信号强度。</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "==> 4. Signing ad-hoc..."
codesign --force --deep --sign - "${APP_STAGE}"

echo "==> 5. Installing to ${INSTALL_APP}..."
pkill -x "${APP_NAME}" 2>/dev/null || true
sleep 0.5
rm -rf "${INSTALL_APP}"
cp -R "${APP_STAGE}" "${INSTALL_APP}"

echo "==> 6. Configuring LaunchAgent (auto-start on login)..."
LAUNCH_AGENTS="${HOME}/Library/LaunchAgents"
mkdir -p "${LAUNCH_AGENTS}"
cat > "${LAUNCH_AGENTS}/${BUNDLE_ID}.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${BUNDLE_ID}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${INSTALL_APP}/Contents/MacOS/${APP_NAME}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <false/>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
EOF

echo "==> DONE! Installed at ${INSTALL_APP}"
