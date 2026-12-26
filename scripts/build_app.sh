#!/usr/bin/env bash
set -euo pipefail

APP_NAME="TunnelBar"
BUNDLE_ID="io.github.willaaaaaaaaa.TunnelBar"
APP_VERSION="1.1.1"
APP_BUILD="3"
MIN_MACOS="14.0"
SIGN_IDENTITY="-"

usage() {
    cat <<'EOF'
Usage: ./scripts/build_app.sh [--release | --universal] [--install | --run] [--version <X.Y.Z>] [--build-number <N>] [--sign-identity <id>]
       ./scripts/build_app.sh -h|--help

Build TunnelBar.app, assemble localized resources and AppIcon.icns, sign it
(ad hoc by default, or with hardened runtime and timestamp when --sign-identity
is set), and verify the bundle signature. By default writes dist/TunnelBar.app
inside this checkout without modifying /Applications.

Options:
  --release             Build a release binary for the host architecture (default: debug).
  --universal           Build a release Universal binary (arm64 + x86_64) and verify both slices.
  --install             Atomically install into /Applications/TunnelBar.app (with rollback on failure).
  --run                 Install into /Applications/TunnelBar.app and launch it.
  --version <X.Y.Z>     Override CFBundleShortVersionString (default: 1.1.1).
  --build-number <N>    Override CFBundleVersion (default: 3).
  --sign-identity <id>  Code-signing identity (default: "-" for ad hoc; non-"-" enables hardened runtime and timestamp).
  -h, --help            Show this help message and exit.
EOF
}

configuration="debug"
universal=0
action="build-only"

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --release)
            configuration="release"
            shift
            ;;
        --universal)
            configuration="release"
            universal=1
            shift
            ;;
        --install)
            action="install"
            shift
            ;;
        --run)
            action="run"
            shift
            ;;
        --version)
            [[ $# -ge 2 ]] || { echo "ERROR: --version requires a value" >&2; exit 2; }
            APP_VERSION="$2"
            shift 2
            ;;
        --build-number)
            [[ $# -ge 2 ]] || { echo "ERROR: --build-number requires a value" >&2; exit 2; }
            APP_BUILD="$2"
            shift 2
            ;;
        --sign-identity)
            [[ $# -ge 2 && -n "$2" ]] || { echo "ERROR: --sign-identity requires a non-empty value" >&2; exit 2; }
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        *)
            echo "ERROR: Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_DIR"

ICON_SOURCE="$PROJECT_DIR/assets/AppIcon.png"
if [[ ! -f "$ICON_SOURCE" ]]; then
    echo "ERROR: Missing icon source at $ICON_SOURCE (regenerate with: swift scripts/generate_icon.swift)" >&2
    exit 1
fi

architectures=()
if [[ "$universal" -eq 1 ]]; then
    architectures=(--arch arm64 --arch x86_64)
fi

echo "Building $APP_NAME ($configuration${universal:+, universal})..."
swift build -c "$configuration" ${architectures[@]+"${architectures[@]}"}
BIN_DIR="$(swift build -c "$configuration" ${architectures[@]+"${architectures[@]}"} --show-bin-path)"
EXECUTABLE="$BIN_DIR/$APP_NAME"
RESOURCE_BUNDLE="$BIN_DIR/${APP_NAME}_${APP_NAME}.bundle"

if [[ ! -x "$EXECUTABLE" ]]; then
    echo "ERROR: Built executable not found at $EXECUTABLE" >&2
    exit 1
fi
if [[ ! -d "$RESOURCE_BUNDLE" ]]; then
    echo "ERROR: SPM resource bundle not found at $RESOURCE_BUNDLE" >&2
    exit 1
fi

STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tunnelbar-bundle.XXXXXX")"
ICON_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tunnelbar-icon.XXXXXX")"
trap 'rm -rf "$STAGE_DIR" "$ICON_DIR"' EXIT

APP_BUNDLE="$STAGE_DIR/$APP_NAME.app"
RESOURCES_DIR="$APP_BUNDLE/Contents/Resources"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$RESOURCES_DIR"

install -m 0755 "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
if [[ "$configuration" == "release" ]]; then
    strip -x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
fi
cp -R "$RESOURCE_BUNDLE" "$RESOURCES_DIR/"

if [[ -d "$RESOURCE_BUNDLE/Contents/Resources" ]]; then
    SPM_RES_SRC="$RESOURCE_BUNDLE/Contents/Resources"
else
    SPM_RES_SRC="$RESOURCE_BUNDLE"
fi

if [[ -d "$SPM_RES_SRC/Assets.xcassets" ]]; then
    cp -R "$SPM_RES_SRC/Assets.xcassets" "$RESOURCES_DIR/"
fi
if [[ -f "$SPM_RES_SRC/Assets.car" ]]; then
    cp "$SPM_RES_SRC/Assets.car" "$RESOURCES_DIR/"
fi

shopt -s nullglob
for lproj in "$SPM_RES_SRC"/*.lproj; do
    [[ -d "$lproj" ]] || continue
    base="$(basename "$lproj")"
    lower="$(printf '%s' "$base" | tr '[:upper:]' '[:lower:]')"
    case "$lower" in
        zh-hans.lproj) target="$RESOURCES_DIR/zh-Hans.lproj" ;;
        en.lproj) target="$RESOURCES_DIR/en.lproj" ;;
        *) target="$RESOURCES_DIR/$base" ;;
    esac
    rm -rf "$target"
    cp -R "$lproj" "$target"
done
shopt -u nullglob

for required_lang in "en" "zh-Hans"; do
    strings_file="$RESOURCES_DIR/${required_lang}.lproj/Localizable.strings"
    if [[ ! -s "$strings_file" ]]; then
        echo "ERROR: Missing or empty localization file: $strings_file" >&2
        exit 1
    fi
done

SKILL_SRC_DIR="$PROJECT_DIR/skills/tunnelbar"
SKILL_DEST_DIR="$RESOURCES_DIR/skills/tunnelbar"
SKILL_MD_SRC="$SKILL_SRC_DIR/SKILL.md"
SKILL_EVALS_SRC="$SKILL_SRC_DIR/evals/trigger_cases.json"

if [[ ! -f "$SKILL_MD_SRC" || -L "$SKILL_MD_SRC" || ! -s "$SKILL_MD_SRC" ]]; then
    echo "ERROR: Missing, symlinked, or empty canonical skill file: $SKILL_MD_SRC" >&2
    exit 1
fi

rm -rf "$SKILL_DEST_DIR"
mkdir -p "$SKILL_DEST_DIR"
install -m 0644 "$SKILL_MD_SRC" "$SKILL_DEST_DIR/SKILL.md"

if [[ -f "$SKILL_EVALS_SRC" && ! -L "$SKILL_EVALS_SRC" ]]; then
    mkdir -p "$SKILL_DEST_DIR/evals"
    install -m 0644 "$SKILL_EVALS_SRC" "$SKILL_DEST_DIR/evals/trigger_cases.json"
fi

if [[ ! -f "$SKILL_DEST_DIR/SKILL.md" || -L "$SKILL_DEST_DIR/SKILL.md" || ! -s "$SKILL_DEST_DIR/SKILL.md" ]]; then
    echo "ERROR: Missing or empty bundled skill file: $SKILL_DEST_DIR/SKILL.md" >&2
    exit 1
fi

ICONSET="$ICON_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ICON_SOURCE" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$ICON_SOURCE" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RESOURCES_DIR/AppIcon.icns"

cat > "$APP_BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>LSMinimumSystemVersion</key>
    <string>${MIN_MACOS}</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

codesign_args=(--force --sign "$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" != "-" ]]; then
    codesign_args=(--force --options runtime --timestamp --sign "$SIGN_IDENTITY")
fi

# Sign nested SPM resource bundle first when present, then sign the app bundle.
if [[ -d "$RESOURCES_DIR/${APP_NAME}_${APP_NAME}.bundle" ]]; then
    codesign "${codesign_args[@]}" "$RESOURCES_DIR/${APP_NAME}_${APP_NAME}.bundle"
fi
codesign "${codesign_args[@]}" "$APP_BUNDLE"
codesign --verify --strict --verbose=2 "$APP_BUNDLE"

if [[ "$universal" -eq 1 ]]; then
    bin="$APP_BUNDLE/Contents/MacOS/$APP_NAME"
    for cpu in arm64 x86_64; do
        lipo "$bin" -verify_arch "$cpu"
        xcrun vtool -arch "$cpu" -show-build "$bin" | grep -q "minos ${MIN_MACOS}"
    done
fi

install_app() {
    local dest="/Applications/${APP_NAME}.app"
    local replaced="$STAGE_DIR/replaced-${APP_NAME}.app"
    if [[ -d "$dest" ]] && ! mv "$dest" "$replaced"; then
        echo "ERROR: Cannot replace $dest. Remove it manually and rerun." >&2
        exit 1
    fi
    if ! mv "$APP_BUNDLE" "$dest"; then
        if [[ -d "$replaced" ]]; then
            mv "$replaced" "$dest"
        fi
        echo "ERROR: Cannot install to $dest. The previous app was kept." >&2
        exit 1
    fi
    rm -rf -- "$PROJECT_DIR/dist/${APP_NAME}.app"
    echo "Installed $dest"
}

case "$action" in
    build-only)
        OUT="$PROJECT_DIR/dist/${APP_NAME}.app"
        mkdir -p "$PROJECT_DIR/dist"
        rm -rf -- "$OUT"
        mv "$APP_BUNDLE" "$OUT"
        echo "Built and verified: $OUT"
        ;;
    install)
        install_app
        ;;
    run)
        install_app
        open "/Applications/${APP_NAME}.app"
        echo "Launched /Applications/${APP_NAME}.app"
        ;;
esac
