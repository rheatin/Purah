#!/usr/bin/env bash
# ==============================================================================
# build.sh - Build and package Purah into a macOS Application Bundle (.app)
# ==============================================================================
set -euo pipefail

# Terminal colors
BOLD="\033[1m"
GREEN="\033[0;32m"
CYAN="\033[0;36m"
YELLOW="\033[0;33m"
RED="\033[0;31m"
RESET="\033[0m"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
cd "$REPO_ROOT"

CONFIGURATION="release"
CLEAN=false
OPEN_APP=false

print_usage() {
    cat <<EOF
${BOLD}Usage:${RESET} ./build.sh [options]

${BOLD}Options:${RESET}
  -c, --configuration <debug|release>  Build configuration (default: release)
      --clean                          Clean build artifacts before building
      --open                           Launch the application after successful build
  -h, --help                           Show this help message

${BOLD}Environment Variables:${RESET}
  APPLE_SIGNING_IDENTITY               Codesign identity (default: the only valid
                                       identity on this Mac, else "-" ad-hoc)
  PURAH_SIGN_IDENTITY                  Same thing, under the name release.sh uses

EOF
}

# Parse command line options
while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--configuration)
            CONFIGURATION="$2"
            shift 2
            ;;
        --clean)
            CLEAN=true
            shift
            ;;
        --open)
            OPEN_APP=true
            shift
            ;;
        -h|--help)
            print_usage
            exit 0
            ;;
        *)
            echo -e "${RED}Error: Unknown option $1${RESET}" >&2
            print_usage
            exit 1
            ;;
    esac
done

if [[ "$CONFIGURATION" != "release" && "$CONFIGURATION" != "debug" ]]; then
    echo -e "${RED}Error: Configuration must be 'debug' or 'release'. Got: $CONFIGURATION${RESET}" >&2
    exit 1
fi

echo -e "${BOLD}${CYAN}🔨 [Purah] Starting build in '${CONFIGURATION}' mode...${RESET}"
START_TIME=$(date +%s)

# Optional clean
if [ "$CLEAN" = true ]; then
    echo -e "${YELLOW}🧹 Cleaning build artifacts...${RESET}"
    swift package clean
    rm -rf build/ .build/out
fi

# Self-heal stale XCBuild intermediates referencing unmounted cryptex/MetalToolchain or .metal compilation
if [ -d ".build/out" ]; then
    HAS_STALE_METAL=false
    # Check for stale CompileMetalFile tasks or .metal compiler invocation
    if grep -rq "CompileMetalFile" .build/out/Intermediates.noindex 2>/dev/null || \
       grep -rq "Metal.xctoolchain/usr/bin/metal" .build/out/Intermediates.noindex 2>/dev/null || \
       [ -n "$(find .build/out -name "*.air" 2>/dev/null)" ]; then
        HAS_STALE_METAL=true
    else
        # Check if any cached MetalToolchain path in XCBuildData points to an unmounted/non-existent cryptex
        for toolchain_path in $(strings .build/out/Intermediates.noindex/XCBuildData/*.xcbuilddata/attachments/* 2>/dev/null | grep -oE '/var/run/com\.apple\.security\.cryptexd/mnt/com\.apple\.MobileAsset\.MetalToolchain-[^/ ]+' | sort -u); do
            if [ ! -e "$toolchain_path" ]; then
                HAS_STALE_METAL=true
                break
            fi
        done
    fi

    if [ "$HAS_STALE_METAL" = true ]; then
        echo -e "${YELLOW}🧹 Detected stale MetalToolchain build artifacts in .build/out, self-healing...${RESET}"
        rm -rf .build/out
    fi
fi

# 1. Compile Swift package
#
# Strict concurrency and warnings-as-errors are declared per target in
# Package.swift rather than passed here: `-Xswiftc` reaches every target in
# the graph including the vendored SwiftTerm, which is Swift 5 code and cannot
# satisfy them, and a command-line flag is part of the build fingerprint — one
# bare `swift build` would re-dirty the whole cache. Keep this invocation
# flag-free so every tool produces the same build plan.
BUILD_FLAGS=(
    -c "$CONFIGURATION"
    --disable-sandbox
)

echo -e "${CYAN}📦 Compiling Swift modules (PurahCore, PurahUI, PurahApp, PurahSMCHelper, PurahPluginHost)...${RESET}"
swift build "${BUILD_FLAGS[@]}"

# 2. Locate built binary directory
BIN_DIR=$(swift build -c "$CONFIGURATION" --disable-sandbox --show-bin-path)
EXECUTABLE_PATH="${BIN_DIR}/Purah"
HELPER_PATH="${BIN_DIR}/PurahSMCHelper"
PLUGIN_HOST_PATH="${BIN_DIR}/PurahPluginHost"

if [ ! -f "$EXECUTABLE_PATH" ]; then
    echo -e "${RED}Error: Executable not found at $EXECUTABLE_PATH${RESET}" >&2
    exit 1
fi
if [ ! -f "$HELPER_PATH" ]; then
    echo -e "${RED}Error: Helper executable not found at $HELPER_PATH${RESET}" >&2
    exit 1
fi
if [ ! -f "$PLUGIN_HOST_PATH" ]; then
    echo -e "${RED}Error: Plugin host executable not found at $PLUGIN_HOST_PATH${RESET}" >&2
    exit 1
fi

# 3. Create .app bundle directory structure
APP_BUNDLE="build/Purah.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
HELPER_TOOLS_DIR="${CONTENTS_DIR}/Library/HelperTools"
LAUNCH_DAEMONS_DIR="${CONTENTS_DIR}/Library/LaunchDaemons"

echo -e "${CYAN}📁 Assembling ${APP_BUNDLE}...${RESET}"
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR"
mkdir -p "$RESOURCES_DIR"
mkdir -p "$HELPER_TOOLS_DIR"
mkdir -p "$LAUNCH_DAEMONS_DIR"

cp -p "$EXECUTABLE_PATH" "${MACOS_DIR}/Purah"
cp -p "$PLUGIN_HOST_PATH" "${MACOS_DIR}/PurahPluginHost"
cp -p "$HELPER_PATH" "${HELPER_TOOLS_DIR}/PurahSMCHelper"

HELPER_PLIST="Sources/PurahApp/Resources/com.rheatin.purah.smc-helper.plist"
if [ -f "$HELPER_PLIST" ]; then
    cp -p "$HELPER_PLIST" "${LAUNCH_DAEMONS_DIR}/com.rheatin.purah.smc-helper.plist"
else
    echo -e "${RED}Error: $HELPER_PLIST missing!${RESET}" >&2
    exit 1
fi

# Strip symbols from the copied binary only — never from the SwiftPM build
# product, which is shared with the debugger and the test run.
#
# SwiftPM's release build leaves the full symbol table in place: 217k symbols
# for 30MB, of which the overwhelming majority is debug metadata that ships to
# every user. `strip -x` removes the local ones and keeps the exported set,
# taking the binary to 11MB. Stripping has to happen before codesign, because
# editing a signed Mach-O invalidates its signature.
if [ "$CONFIGURATION" = "release" ]; then
    BEFORE=$(du -h "${MACOS_DIR}/Purah" | cut -f1)
    if strip -x "${MACOS_DIR}/Purah" 2>/dev/null; then
        AFTER=$(du -h "${MACOS_DIR}/Purah" | cut -f1)
        echo -e "   └── Stripped symbols: ${BEFORE} → ${AFTER}"
    else
        echo -e "${YELLOW}⚠️  strip failed; shipping an unstripped binary${RESET}"
    fi
    strip -x "${MACOS_DIR}/PurahPluginHost" 2>/dev/null || true
    strip -x "${HELPER_TOOLS_DIR}/PurahSMCHelper" 2>/dev/null || true
fi

# Copy Info.plist
INFO_PLIST="Sources/PurahApp/Resources/Info.plist"
if [ -f "$INFO_PLIST" ]; then
    cp -p "$INFO_PLIST" "${CONTENTS_DIR}/Info.plist"
else
    echo -e "${RED}Error: $INFO_PLIST missing!${RESET}" >&2
    exit 1
fi

# Copy AppIcon.icns
APP_ICON="Sources/PurahApp/Resources/AppIcon.icns"
if [ -f "$APP_ICON" ]; then
    cp -p "$APP_ICON" "${RESOURCES_DIR}/AppIcon.icns"
fi

# Copy all SPM resource bundles (including SwiftTerm Metal shaders and Purah bundles)
shopt -s nullglob
RESOURCE_BUNDLES=("${BIN_DIR}"/*.bundle)
for bundle in "${RESOURCE_BUNDLES[@]}"; do
    echo -e "   └── Packaging resource bundle: $(basename "$bundle")"
    cp -Rp "$bundle" "$RESOURCES_DIR/"
done
shopt -u nullglob

# Bundle PluginSDK (SDK source + developer guides) for external plugin authors & agents
PLUGIN_SDK_DEST="${RESOURCES_DIR}/PluginSDK"
mkdir -p "$PLUGIN_SDK_DEST"
cp -p "Sources/PurahUI/Resources/PurahExternalPluginSDK.swift" "${PLUGIN_SDK_DEST}/PurahExternalPluginSDK.swift"
if [ -f "docs/PLUGIN_DEVELOPMENT_GUIDE.md" ]; then
    cp -p "docs/PLUGIN_DEVELOPMENT_GUIDE.md" "${PLUGIN_SDK_DEST}/PLUGIN_DEVELOPMENT_GUIDE.md"
fi
if [ -f "docs/PLUGIN_DEVELOPMENT_GUIDE_EN.md" ]; then
    cp -p "docs/PLUGIN_DEVELOPMENT_GUIDE_EN.md" "${PLUGIN_SDK_DEST}/PLUGIN_DEVELOPMENT_GUIDE_EN.md"
fi
echo -e "   └── Bundled PluginSDK: PurahExternalPluginSDK.swift + docs"

# Bundle ThemeSDK (SDK source + developer guides) for external theme authors & agents
THEME_SDK_DEST="${RESOURCES_DIR}/ThemeSDK"
mkdir -p "$THEME_SDK_DEST"
cp -p "Sources/PurahUI/Resources/PurahExternalThemeSDK.swift" "${THEME_SDK_DEST}/PurahExternalThemeSDK.swift"
if [ -f "docs/THEME_DEVELOPMENT_GUIDE.md" ]; then
    cp -p "docs/THEME_DEVELOPMENT_GUIDE.md" "${THEME_SDK_DEST}/THEME_DEVELOPMENT_GUIDE.md"
fi
if [ -f "docs/THEME_DEVELOPMENT_GUIDE_EN.md" ]; then
    cp -p "docs/THEME_DEVELOPMENT_GUIDE_EN.md" "${THEME_SDK_DEST}/THEME_DEVELOPMENT_GUIDE_EN.md"
fi
echo -e "   └── Bundled ThemeSDK: PurahExternalThemeSDK.swift + docs"

# 4. Code signing
#
# Hardened runtime is required for notarization. Ad-hoc (`-`) builds keep it off
# because it has no security meaning without a real identity and would only make
# local debugging (attaching a debugger, `dtruss`) harder.
#
# A configured certificate is picked up silently: an ad-hoc rebuild resets the
# app's TCC grants, so local builds want the same identity releases use.
source "$REPO_ROOT/signing-identity.sh"
SIGNING_IDENTITY="$(purah_resolve_signing_identity)"
SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"
ENTITLEMENTS="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}/Sources/PurahApp/Resources/Purah.entitlements"

# Refuse to build with an identity that is not the one every shipped release
# uses. TCC binds grants to this certificate; drifting to another one (or to
# ad-hoc) resets Calendar/Reminders for every existing user on update.
if ! purah_require_pinned_identity "$REPO_ROOT" "$SIGNING_IDENTITY"; then
    exit 1
fi

HARDENED_ARGS=()
ENTITLEMENTS_ARGS=()
if [ "$SIGNING_IDENTITY" != "-" ]; then
    HARDENED_ARGS=(--options runtime "$(purah_codesign_timestamp_arg)")
    if [ -f "$ENTITLEMENTS" ]; then
        ENTITLEMENTS_ARGS=(--entitlements "$ENTITLEMENTS")
        echo -e "   └── Entitlements: $(basename "$ENTITLEMENTS")"
    else
        echo -e "${YELLOW}⚠️  Entitlements file missing: $ENTITLEMENTS${RESET}"
        echo -e "${YELLOW}   Signing without entitlements may break AppleScript and Terminal.${RESET}"
    fi
fi

echo -e "${CYAN}🔏 Signing application bundle (Identity: ${SIGNING_IDENTITY})...${RESET}"

# Sign nested resource bundles and embedded helper tools first: re-signing a
# bundle that contains an already-signed nested executable invalidates the outer seal.
# `${arr[@]+"${arr[@]}"}` is the Bash 3.2-safe way to expand a possibly-empty
# array under `set -u`; plain `"${arr[@]}"` is an unbound-variable error there.
find "${RESOURCES_DIR}" -name "*.bundle" -type d -exec \
    codesign --force ${HARDENED_ARGS[@]+"${HARDENED_ARGS[@]}"} --sign "$SIGNING_IDENTITY" {} +

if [ -f "${HELPER_TOOLS_DIR}/PurahSMCHelper" ]; then
    codesign --force ${HARDENED_ARGS[@]+"${HARDENED_ARGS[@]}"} \
        --sign "$SIGNING_IDENTITY" "${HELPER_TOOLS_DIR}/PurahSMCHelper"
fi

if [ -f "${MACOS_DIR}/PurahPluginHost" ]; then
    PLUGIN_HOST_ENTITLEMENTS="${REPO_ROOT}/Sources/PurahPluginHost/PurahPluginHost.entitlements"
    PLUGIN_HOST_ENT_ARGS=()
    if [ "$SIGNING_IDENTITY" != "-" ] && [ -f "$PLUGIN_HOST_ENTITLEMENTS" ]; then
        PLUGIN_HOST_ENT_ARGS=(--entitlements "$PLUGIN_HOST_ENTITLEMENTS")
    fi
    codesign --force ${HARDENED_ARGS[@]+"${HARDENED_ARGS[@]}"} ${PLUGIN_HOST_ENT_ARGS[@]+"${PLUGIN_HOST_ENT_ARGS[@]}"} \
        --identifier "com.rheatin.purah.plugin-host" \
        --sign "$SIGNING_IDENTITY" "${MACOS_DIR}/PurahPluginHost"
fi

# Sign the overall .app bundle. `--deep` is avoided here on purpose: it re-signs
# nested code with the outer options and is explicitly discouraged by Apple for
# signing (it is a verification convenience, not a signing strategy).
codesign --force ${HARDENED_ARGS[@]+"${HARDENED_ARGS[@]}"} ${ENTITLEMENTS_ARGS[@]+"${ENTITLEMENTS_ARGS[@]}"} \
    --sign "$SIGNING_IDENTITY" "$APP_BUNDLE"

# 5. Verify codesign
echo -e "${CYAN}🔍 Verifying codesign signature...${RESET}"
codesign --verify --deep --strict "$APP_BUNDLE"

END_TIME=$(date +%s)
ELAPSED=$((END_TIME - START_TIME))

APP_SIZE=$(du -sh "$APP_BUNDLE" | cut -f1)
echo -e "${BOLD}${GREEN}✅ Successfully built ${APP_BUNDLE} (${APP_SIZE}) in ${ELAPSED}s${RESET}"

# Optional launch
if [ "$OPEN_APP" = true ]; then
    echo -e "${CYAN}🚀 Launching ${APP_BUNDLE}...${RESET}"
    open "$APP_BUNDLE"
fi
