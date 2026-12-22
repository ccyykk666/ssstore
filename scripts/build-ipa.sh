#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v xcodegen >/dev/null; then
  echo "请先安装 XcodeGen：brew install xcodegen" >&2
  exit 1
fi

# CI selects relevant checks separately; this script only builds and packages.
bash scripts/prepare-devicekit.sh
python3 scripts/prepare-performance-devicekit.py
python3 scripts/prepare-kbsync.py
bash scripts/prepare-applepackage.sh
xcodegen generate
mkdir -p ssstore.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
cp Vendor/Asspp/Asspp.xcworkspace/xcshareddata/swiftpm/Package.resolved \
  ssstore.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
build_settings=(CODE_SIGNING_ALLOWED=NO)
if [[ -n "${SSSTORE_XCODE_CACHE_DIR:-}" ]]; then
  mkdir -p "$SSSTORE_XCODE_CACHE_DIR"
  cache_directory="$(cd "$SSSTORE_XCODE_CACHE_DIR" && pwd)"
  build_settings+=(
    COMPILATION_CACHE_ENABLE_CACHING=YES
    COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES
    "COMPILATION_CACHE_CAS_PATH=$cache_directory"
  )
fi
xcodebuild -project ssstore.xcodeproj -scheme ssstore \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData "${build_settings[@]}" build 2>&1 | python3 scripts/report-build-errors.py

app="$PWD/build/DerivedData/Build/Products/Release-iphoneos/ssstore.app"
if [[ ! -d "$app" ]]; then
  echo "未找到编译产物：$app" >&2
  exit 1
fi
if [[ ! -f "$app/PlugIns/LoopbackTunnel.appex/Info.plist" ]]; then
  echo "编译产物缺少内置回环扩展。" >&2
  exit 1
fi
if [[ ! -f "$app/PlugIns/StoreWidget.appex/Info.plist" ]]; then
  echo "编译产物缺少桌面小组件。" >&2
  exit 1
fi
if [[ ! -s "$app/Assets.car" || "$(/usr/libexec/PlistBuddy -c "Print :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName" "$app/Info.plist")" != "AppIcon" ]]; then
  echo "编译产物缺少主图标 AppIcon。" >&2
  exit 1
fi
# Each build gets its own staging folder; no existing output folders are removed.
mkdir -p dist
stage=$(mktemp -d "$PWD/build/ipa.XXXXXX")
mkdir -p "$stage/Payload"
cp -R "$app" "$stage/Payload/ssstore.app"
output="$stage/ssstore.ipa"
(cd "$stage" && /usr/bin/zip -qry "$output" Payload)
cp "$output" "$PWD/dist/ssstore.ipa"
echo "已生成待自签 IPA：$PWD/dist/ssstore.ipa"


