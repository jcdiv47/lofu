#!/usr/bin/env bash
# Builds lofu.app for macOS, or for the iOS Simulator or a device, under target/.
#
#   apps/apple/bundle.sh mac [--release] [--open]
#   apps/apple/bundle.sh ios-sim [--release] [--install]   (installs in the booted simulator)
#   apps/apple/bundle.sh ios [--release] -- <scripts/ios-app signing flags>
#
# iOS bundling goes through Rune's scripts/ios-app; set RUNE (default ~/GitHub/rune) to a
# checkout of Rune at the rev Cargo.toml pins.
set -euo pipefail
cd "$(dirname "$0")"

target=${1:?mac, ios-sim or ios}
shift
profile=debug
open=false
install=false
extra=()
while [ $# -gt 0 ]; do
  case $1 in
    --release) profile=release ;;
    --open) open=true ;;
    --install) install=true ;;
    --) shift; extra=("$@"); break ;;
    *) echo "unknown flag $1" >&2; exit 2 ;;
  esac
  shift
done
cargo_profile=()
[ "$profile" = release ] && cargo_profile=(--release)
version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
id=app.lofu.reader
icon=../../design/logo/logo.png
# Cargo's target directory (a config or CARGO_TARGET_DIR can move it from ./target).
target_dir=$(cargo metadata --format-version 1 --no-deps | python3 -c 'import json, sys; print(json.load(sys.stdin)["target_directory"])')

case $target in
  mac)
    cargo build "${cargo_profile[@]}" --bin lofu
    app=target/macos/$profile/lofu.app
    rm -rf "$app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$target_dir/$profile/lofu" "$app/Contents/MacOS/lofu"
    iconset=$(mktemp -d)/lofu.iconset
    mkdir -p "$iconset"
    for s in 16 32 128 256 512; do
      sips -z $s $s "$icon" --out "$iconset/icon_${s}x${s}.png" >/dev/null
      sips -z $((s * 2)) $((s * 2)) "$icon" --out "$iconset/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$iconset" -o "$app/Contents/Resources/lofu.icns"
    cat >"$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>lofu</string>
  <key>CFBundleDisplayName</key><string>lofu</string>
  <key>CFBundleIdentifier</key><string>$id</string>
  <key>CFBundleExecutable</key><string>lofu</string>
  <key>CFBundleIconFile</key><string>lofu</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
EOF
    codesign --force --sign - "$app" >/dev/null
    echo "$app"
    if $open; then open "$app"; fi
    ;;
  ios-sim | ios)
    rust_target=aarch64-apple-ios-sim
    mode=sim
    if [ "$target" = ios ]; then rust_target=aarch64-apple-ios; mode=device; fi
    IPHONEOS_DEPLOYMENT_TARGET=17.0 cargo build "${cargo_profile[@]}" --target $rust_target --bin lofu
    rune=${RUNE:-$HOME/GitHub/rune}
    args=(--binary "$target_dir/$rust_target/$profile/lofu" -p lofu-apple --name lofu --display-name lofu
      --bundle-id $id --version "$version" --deployment-target 17.0 --icon "$icon"
      --target $mode --out "target/ios/$mode/$profile")
    "$rune/scripts/ios-app" "${args[@]}" ${extra[@]+"${extra[@]}"} >/dev/null
    app=target/ios/$mode/$profile/lofu.app
    echo "$app"
    if $install && [ "$mode" = sim ]; then
      xcrun simctl install booted "$app"
    fi
    ;;
  *)
    echo "unknown target $target: mac, ios-sim or ios" >&2
    exit 2
    ;;
esac
