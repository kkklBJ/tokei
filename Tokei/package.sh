#!/bin/bash
# 构建并打包成 .app + .dmg(无需 Xcode,仅 SwiftPM)。
set -e
cd "$(dirname "$0")"

VERSION="$(sed -nE 's/.*releaseTag = "v([^"]+)".*/\1/p' Sources/Tokei/Updater.swift | head -n 1)"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "无法从 Updater.swift 读取版本号" >&2
    exit 1
fi

# 本地版把修订时间单独写入 Info.plist，更新检查保留上游基线。
# 允许测试和可复现打包显式指定日期。
BUILD_DATE="${TOKEI_BUILD_DATE:-$(date '+%Y.%m.%d')}"
if [[ ! "$BUILD_DATE" =~ ^[0-9]{4}\.[0-9]{2}\.[0-9]{2}$ ]]; then
    echo "构建日期格式无效，应为 YYYY.MM.DD: $BUILD_DATE" >&2
    exit 1
fi

# 本地验证时显式设置 TOKEI_LOCAL_BUILD=1，避免更新到尚未包含本地修复的线上包。
case "${TOKEI_LOCAL_BUILD:-0}" in
    0) LOCAL_BUILD=false ;;
    1) LOCAL_BUILD=true ;;
    *) echo "TOKEI_LOCAL_BUILD 必须是 0 或 1" >&2; exit 1 ;;
esac

# Command Line Tools 27 的 SwiftUI SDK 会引用 SwiftUIMacros.StateMacro，
# 但部分 CLT 安装并未包含对应插件。此时使用同一工具链自带的 26.x SDK。
if [[ -z "${SDKROOT:-}" ]]; then
    DEVELOPER_PATH="$(xcode-select -p 2>/dev/null || true)"
    DEFAULT_SDK="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
    SWIFTUI_CORE_MODULES="$DEFAULT_SDK/System/Library/Frameworks/SwiftUICore.framework/Versions/A/Modules"
    SWIFTUI_MACROS_PLUGIN="$DEVELOPER_PATH/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib"

    if [[ "$DEVELOPER_PATH" == */CommandLineTools ]] \
        && [[ -d "$SWIFTUI_CORE_MODULES" ]] \
        && grep -Rqs 'type: "StateMacro"' "$SWIFTUI_CORE_MODULES" \
        && [[ ! -f "$SWIFTUI_MACROS_PLUGIN" ]]; then
        COMPATIBLE_SDK="$DEVELOPER_PATH/SDKs/MacOSX26.sdk"
        if [[ ! -d "$COMPATIBLE_SDK" ]]; then
            echo "当前 Command Line Tools 缺少 SwiftUIMacros，请安装完整 Xcode 后重试" >&2
            exit 1
        fi
        export SDKROOT="$COMPATIBLE_SDK"
        echo "Command Line Tools 缺少 SwiftUIMacros，使用兼容 SDK: $SDKROOT"
    fi
fi

BUILD_NUMBER="$VERSION"
if [[ "$LOCAL_BUILD" == true ]]; then
    BUILD_NUMBER="$BUILD_DATE"
fi
BUILD_DATE="$BUILD_DATE $(date '+%H:%M')"

# 通用二进制：Apple 芯片和 Intel 各编一份再用 lipo 合成（issue #13）。
# 不走 `--arch arm64 --arch x86_64`：那条路要完整 Xcode 的 xcbuild，
# 只装 Command Line Tools 的机器编不了。本地只想快点验证时可设 TOKEI_ARCHS=arm64。
ARCHS="${TOKEI_ARCHS:-arm64 x86_64}"
BUILD_JOBS="${TOKEI_BUILD_JOBS:-2}"
[[ "$BUILD_JOBS" =~ ^[1-9][0-9]*$ ]] || { echo "TOKEI_BUILD_JOBS 必须是正整数" >&2; exit 1; }
for arch in $ARCHS; do
    case "$arch" in
        arm64|x86_64) ;;
        *) echo "TOKEI_ARCHS 只支持 arm64 / x86_64: $arch" >&2; exit 1 ;;
    esac
    swift build -c release --arch "$arch" --jobs "$BUILD_JOBS"
done

APP="Jack's Tokei.app"
PROJ_DIR="$(dirname "$(pwd)")"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"

# 二进制
merge_arches() {
    local product="$1" output="$2" slices=() arch
    for arch in $ARCHS; do
        slices+=("$(swift build -c release --arch "$arch" --show-bin-path)/$product")
    done
    lipo -create "${slices[@]}" -output "$output"
    for arch in $ARCHS; do
        lipo "$output" -verify_arch "$arch" || { echo "$product 缺少 $arch" >&2; exit 1; }
    done
}
merge_arches Tokei "$APP/Contents/MacOS/Tokei"
merge_arches TokeiGrokBotHelper "$APP/Contents/Helpers/TokeiGrokBotHelper"
chmod 755 "$APP/Contents/MacOS/Tokei" "$APP/Contents/Helpers/TokeiGrokBotHelper"

# 打包 Python 脚本和配置到 Resources
cp "$PROJ_DIR/usage.30s.py" "$APP/Contents/Resources/"
cp "$PROJ_DIR/doubaowork-quota.js" "$APP/Contents/Resources/"
[ -f "$PROJ_DIR/pricing.json" ] && cp "$PROJ_DIR/pricing.json" "$APP/Contents/Resources/"
[ -f "$PROJ_DIR/pricing_overrides.json" ] && cp "$PROJ_DIR/pricing_overrides.json" "$APP/Contents/Resources/"
[ -f "AppIcon.icns" ] && cp "AppIcon.icns" "$APP/Contents/Resources/"
[ -d "Sources/Tokei/Resources/sit" ] && cp -R "Sources/Tokei/Resources/sit" "$APP/Contents/Resources/"
[ -f "Sources/Tokei/Resources/github-mark.png" ] && cp "Sources/Tokei/Resources/github-mark.png" "$APP/Contents/Resources/"
# 界面词表：中文是源语言（代码里的原文就是 key），其他语言各一份 <lang>.lproj
for lproj in Localization/*.lproj; do
    [ -d "$lproj" ] && cp -R "$lproj" "$APP/Contents/Resources/"
done

cp "$PROJ_DIR/LICENSE" "$PROJ_DIR/LICENSE-ZSTD" "$APP/Contents/Resources/"

# Info.plist
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Jack's Tokei</string>
    <key>CFBundleDisplayName</key><string>Jack's Tokei</string>
    <key>CFBundleIdentifier</key><string>com.kkklbj.jackstokei</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>TokeiBuildDate</key><string>${BUILD_DATE}</string>
    <key>TokeiLocalBuild</key><${LOCAL_BUILD}/>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleExecutable</key><string>Tokei</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
    <key>CFBundleLocalizations</key>
    <array><string>zh-Hans</string><string>en</string><string>fr</string><string>ja</string><string>ko</string></array>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# A stable local signing identity keeps macOS Keychain ACLs valid across
# rebuilds. Prefer Developer ID, then Apple Development; CI can force ad-hoc
# signing with TOKEI_CODESIGN_IDENTITY=-.
# 注意：自动探测只服务本地开发。release.sh 固定传 TOKEI_CODESIGN_IDENTITY=-,
# 发布产物不会带上构建机上的个人证书。
CODESIGN_IDENTITY="${TOKEI_CODESIGN_IDENTITY:-auto}"
if [ "$CODESIGN_IDENTITY" = "auto" ]; then
    CODESIGN_IDENTITY=""
    if command -v security &>/dev/null; then
        IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
        CODESIGN_IDENTITY="$(echo "$IDENTITIES" \
            | sed -nE 's/^[[:space:]]*[0-9]+\) [0-9A-F]+ "(Developer ID Application:[^"]+)".*/\1/p' \
            | head -n 1)"
        if [ -z "$CODESIGN_IDENTITY" ]; then
            CODESIGN_IDENTITY="$(echo "$IDENTITIES" \
                | sed -nE 's/^[[:space:]]*[0-9]+\) [0-9A-F]+ "(Apple Development:[^"]+)".*/\1/p' \
                | head -n 1)"
        fi
    fi
    [ -n "$CODESIGN_IDENTITY" ] || CODESIGN_IDENTITY="-"
fi

if [ "$CODESIGN_IDENTITY" = "-" ]; then
    echo "未找到稳定签名证书，使用 ad-hoc 签名；后续重编译可能需要重新保存 Provider 密钥"
else
    echo "使用代码签名: $CODESIGN_IDENTITY"
fi
codesign --force --deep --sign "$CODESIGN_IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
xattr -cr "$APP" 2>/dev/null || true
echo "Built: $(pwd)/$APP"

DMG="Jacks-Tokei.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/$APP"
ln -s /Applications "$STAGE/Applications"
cp "$PROJ_DIR/INSTALL.md" "$STAGE/"
hdiutil create -volname "Jack's Tokei" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
hdiutil verify "$DMG"
shasum -a 256 "$DMG" > "$DMG.sha256"
bash generate_update_metadata.sh "$VERSION" "$DMG" latest.json
