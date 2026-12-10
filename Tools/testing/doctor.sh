#!/bin/sh
# Check development prerequisites for Asciine without modifying system configuration.
set -eu

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BLENDER_BIN="${BLENDER:-/Applications/Blender.app/Contents/MacOS/Blender}"
UV_BIN="${UV:-uv}"
failures=0

ok() {
    printf '[ok]       %-18s %s\n' "$1" "$2"
}

warn() {
    printf '[optional] %-18s %s\n' "$1" "$2"
}

fail() {
    printf '[missing]  %-18s %s\n' "$1" "$2" >&2
    failures=$((failures + 1))
}

echo "Asciine environment check ($ROOT)"
echo ""

# macOS version
if [ "$(uname -s)" = "Darwin" ]; then
    ok "macOS" "$(sw_vers -productVersion) ($(uname -m))"
else
    fail "macOS" "Asciine requires macOS."
fi

# Xcode and Swift toolchain
dev_dir="$(xcode-select -p 2>/dev/null || true)"
if command -v xcodebuild >/dev/null 2>&1 && xcodebuild -version >/dev/null 2>&1; then
    xcode_ver="$(xcodebuild -version | tr '\n' ' ' | sed 's/ $//')"
    ok "Xcode" "$xcode_ver ($dev_dir${DEVELOPER_DIR:+, DEVELOPER_DIR set})"
else
    fail "Xcode" "Full Xcode required (active: ${dev_dir:-none}${DEVELOPER_DIR:+, DEVELOPER_DIR=$DEVELOPER_DIR}). Set DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer or install Xcode."
fi

if xcrun swift --version >/dev/null 2>&1; then
    ok "Swift" "$(xcrun swift --version 2>&1 | head -n 1)"
else
    fail "Swift" "xcrun swift is unavailable."
fi

if xcrun swift-format --version >/dev/null 2>&1; then
    ok "swift-format" "$(xcrun swift-format --version 2>&1 | head -n 1)"
else
    fail "swift-format" "xcrun swift-format is unavailable (requires Xcode)."
fi

if xcrun -sdk macosx metal --version >/dev/null 2>&1; then
    ok "Metal toolchain" "$(xcrun -sdk macosx metal --version 2>&1 | head -n 1)"
else
    fail "Metal toolchain" "Install the Metal toolchain in Xcode (xcodebuild -downloadComponent MetalToolchain)."
fi

# Homebrew / CLI quality tools
if command -v swiftlint >/dev/null 2>&1; then
    ok "SwiftLint" "$(swiftlint version)"
else
    fail "SwiftLint" "Install via: make bootstrap (or brew install swiftlint)"
fi

if command -v periphery >/dev/null 2>&1; then
    ok "Periphery" "$(periphery version)"
else
    fail "Periphery" "Install via: make bootstrap (or brew install periphery)"
fi

if command -v "$UV_BIN" >/dev/null 2>&1; then
    ok "uv" "$("$UV_BIN" --version)"
    if [ ! -x "$ROOT/.venv/bin/ruff" ] || [ ! -x "$ROOT/.venv/bin/pyright" ] || [ ! -x "$ROOT/.venv/bin/rumdl" ]; then
        fail "Python dev tools" "Virtual environment not synced. Run: make bootstrap (or uv sync --frozen --group dev)"
    else
        venv_py="$("$ROOT/.venv/bin/python" --version 2>/dev/null || echo "unknown")"
        if uv_err="$("$UV_BIN" run --frozen --no-sync --group dev ruff --version 2>&1)" \
            && pyright_ver="$("$UV_BIN" run --frozen --no-sync --group dev pyright --version 2>&1)" \
            && rumdl_ver="$("$UV_BIN" run --frozen --no-sync --group dev rumdl --version 2>&1)"; then
            ok "Python dev tools" "$uv_err; $pyright_ver; $rumdl_ver ($venv_py)"
        else
            fail "Python dev tools" "uv could not execute synced .venv ($venv_py): $(printf '%s' "$uv_err" | head -n 1)"
        fi
    fi
else
    fail "uv" "Install via: make bootstrap (or brew install uv)"
fi

# Optional tools
if command -v lefthook >/dev/null 2>&1; then
    ok "Lefthook" "$(lefthook version)"
else
    warn "Lefthook" "Optional Git hooks (install via: make bootstrap)"
fi

if [ -x "$BLENDER_BIN" ]; then
    blender_ver="$("$BLENDER_BIN" --version 2>/dev/null | head -n 1 || echo "installed")"
    blender_py="$("$BLENDER_BIN" --background --factory-startup --python-expr "import sys; print(f'Python {sys.version.split()[0]}')" 2>/dev/null | awk '/^Python [0-9]/{print; exit}' || true)"
    host_py="$(python3 --version 2>/dev/null || echo 'python3 unavailable')"
    ok "Blender" "$blender_ver (${blender_py:-embedded Python unknown}; host $host_py; $BLENDER_BIN)"
else
    warn "Blender" "Optional — only needed for Ocean Drive asset authoring ($BLENDER_BIN)"
fi

if command -v hdiutil >/dev/null 2>&1 && command -v tiffutil >/dev/null 2>&1 && command -v osascript >/dev/null 2>&1; then
    ok "DMG tools" "hdiutil, tiffutil, osascript available"
else
    warn "DMG tools" "Optional — only needed for make dmg"
fi

echo ""
if [ "$failures" -gt 0 ]; then
    echo "Found $failures missing required prerequisite(s)." >&2
    exit 1
fi
echo "All required prerequisites are ready."
