#!/usr/bin/env bash
# Installs the FPGA and RISC-V toolchain this project needs on Linux / macOS.
#
#   OSS CAD Suite (YosysHQ): yosys, nextpnr-ice40, icestorm (icepack/iceprog),
#   iverilog/vvp, gtkwave, verilator, sby, openFPGALoader
#   xPack GNU RISC-V Embedded GCC: riscv-none-elf-gcc, -as, -objcopy, -objdump,
#   ... to build test programs for the CPU
#
# GNU make is not installed (it needs your package manager / sudo); the script
# tells you how if it is missing.
#
# Usage: scripts/install-tools.sh [options]
#   --install-root DIR   folder for oss-cad-suite/ and riscv-none-elf-gcc/ (default: ~/tools)
#   --release TAG        OSS CAD Suite release, e.g. 2026-12-14 (default: latest)
#   --gcc-release TAG    xPack RISC-V GCC release, e.g. v15.2.0-1 (default: latest)
#   --platform P         override detection: linux-x64 | linux-arm64 | darwin-arm64
#   --skip-riscv-gcc     don't install the RISC-V GCC toolchain
#   --no-path            don't add the tools to PATH in your shell rc file
#   --force              reinstall even if up to date / replace a foreign install
#   --dry-run            only show what would be done
#
# Safe to re-run: a package that is already on the requested release is kept.
# Works with the bash 3.2 that ships with macOS.
set -euo pipefail

INSTALL_ROOT="$HOME/tools"
RELEASE="latest"
GCC_RELEASE="latest"
PLATFORM=""
SKIP_GCC=0
ADD_PATH=1
FORCE=0
DRY_RUN=0

step() { printf '\033[36m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[33mWARNING: %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --install-root)   INSTALL_ROOT="$2"; shift 2 ;;
        --release)        RELEASE="$2"; shift 2 ;;
        --gcc-release)    GCC_RELEASE="$2"; shift 2 ;;
        --platform)       PLATFORM="$2"; shift 2 ;;
        --skip-riscv-gcc) SKIP_GCC=1; shift ;;
        --no-path)        ADD_PATH=0; shift ;;
        --force)          FORCE=1; shift ;;
        --dry-run)        DRY_RUN=1; shift ;;
        -h|--help)        sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)                die "unknown option: $1 (see --help)" ;;
    esac
done

case "$INSTALL_ROOT" in *" "*) die "--install-root must not contain spaces: '$INSTALL_ROOT'" ;; esac

# --- Platform -----------------------------------------------------------------------
if [ -z "$PLATFORM" ]; then
    case "$(uname -s)" in
        Linux)  os=linux ;;
        Darwin) os=darwin ;;
        *)      die "unsupported OS '$(uname -s)'. On Windows use scripts/install-tools.ps1." ;;
    esac
    case "$(uname -m)" in
        x86_64|amd64)  arch=x64 ;;
        aarch64|arm64) arch=arm64 ;;
        *)             die "unsupported CPU '$(uname -m)'" ;;
    esac
    PLATFORM="$os-$arch"
fi

# --- Package helpers -----------------------------------------------------------------
# resolve_pkg ID NAME REPO RELEASE ASSET_REGEX DIR
# Looks up the release asset (no jq/python needed) and sets ID_TAG, ID_ASSET,
# ID_SIZE, ID_SHA, ID_URL, ID_DIR, ID_INSTALLED and ID_NEEDED.
resolve_pkg() {
    id="$1" name="$2" repo="$3" release="$4" regex="$5" dir="$6"
    step "Looking up $name release '$release' for $PLATFORM"
    if [ "$release" = latest ]; then
        api="https://api.github.com/repos/$repo/releases/latest"
    else
        api="https://api.github.com/repos/$repo/releases/tags/$release"
    fi
    json="$(curl -fsSL -H 'Accept: application/vnd.github+json' "$api")" || die "could not query $api"

    # One "key": value per line, then pick the fields of our asset
    fields="$(printf '%s' "$json" | tr ',{}[]' '\n\n\n\n\n')"
    tag="$(printf '%s\n' "$fields" | sed -n 's/^ *"tag_name": *"\([^"]*\)".*/\1/p' | head -n1)"
    read -r asset size sha url <<EOF
$(printf '%s\n' "$fields" | awk -v pat="$regex" '
    function val(s) { sub(/^[^:]*: */, "", s); gsub(/"/, "", s); return s }
    /^ *"name":/            { n = val($0); mine = (n ~ pat); if (mine) name = n }
    mine && /^ *"size":/    { size = val($0) }
    mine && /^ *"digest":/  { d = val($0); if (d ~ /^sha256:/) sha = substr(d, 8) }
    mine && /^ *"browser_download_url":/ { sub(/^[^:]*: */, ""); gsub(/"/, ""); url = $0; mine = 0 }
    END { print (name ? name : "-"), (size ? size : 0), (sha ? sha : "-"), (url ? url : "-") }')
EOF
    [ -n "$tag" ] || die "unexpected API response from $api"
    { [ "$asset" != "-" ] && [ "$url" != "-" ]; } || die "$name release $tag has no package for $PLATFORM"

    installed=""
    [ -f "$dir/.installed-release" ] && installed="$(tr -d '[:space:]' < "$dir/.installed-release")"
    if [ -d "$dir" ] && [ -z "$installed" ] && [ "$FORCE" = 0 ]; then
        die "'$dir' exists but was not installed by this script. Remove it, use --install-root, or pass --force."
    fi
    needed=0
    { [ "$FORCE" = 1 ] || [ "$installed" != "$tag" ]; } && needed=1

    for v in TAG:tag ASSET:asset SIZE:size SHA:sha URL:url DIR:dir INSTALLED:installed NEEDED:needed; do
        printf -v "${id}_${v%%:*}" '%s' "$(eval "printf '%s' \"\$${v#*:}\"")"
    done
    echo "  Release     : $tag"
    echo "  Package     : $asset ($((size / 1048576)) MB)"
    echo "  Install to  : $dir"
    if [ -n "$installed" ]; then echo "  Installed   : $installed"; fi
}

get() { eval "printf '%s' \"\${$1_$2}\""; }   # get ID FIELD

plan_pkg() {   # dry-run description
    if [ "$(get "$1" NEEDED)" = 1 ]; then
        echo "  - download $(get "$1" URL)"
        if [ "$(get "$1" SHA)" != "-" ]; then echo "  - verify SHA-256 $(get "$1" SHA)"; fi
        if [ -d "$(get "$1" DIR)" ]; then echo "  - replace existing $(get "$1" DIR)"; fi
        echo "  - extract to $(get "$1" DIR)"
    else
        echo "  - $2 is up to date, keep it"
    fi
}

install_pkg() {   # install_pkg ID NAME
    id="$1" name="$2"
    dir="$(get "$id" DIR)"; asset="$(get "$id" ASSET)"; sha="$(get "$id" SHA)"
    if [ "$(get "$id" NEEDED)" != 1 ]; then
        step "$name $(get "$id" INSTALLED) is already installed"
        return
    fi
    mkdir -p "$INSTALL_ROOT"

    step "Downloading $asset"
    curl -fL --retry 3 -o "$TMP/$asset" "$(get "$id" URL)"

    if [ "$sha" != "-" ]; then
        step "Verifying SHA-256"
        if command -v sha256sum >/dev/null 2>&1; then
            actual="$(sha256sum "$TMP/$asset" | cut -d' ' -f1)"
        else
            actual="$(shasum -a 256 "$TMP/$asset" | cut -d' ' -f1)"
        fi
        [ "$actual" = "$sha" ] || die "checksum mismatch for $asset: expected $sha, got $actual"
    else
        warn "$name publishes no checksum; skipping verification"
    fi

    step "Extracting"
    staging="$dir.partial"
    rm -rf "$staging"; mkdir -p "$staging"
    tar -xzf "$TMP/$asset" -C "$staging"
    rm -f "$TMP/$asset"
    # The archive must contain exactly one top-level folder with bin/ inside
    set -- "$staging"/*/
    { [ $# -eq 1 ] && [ -d "$1/bin" ]; } || die "unexpected archive layout in $staging (expected one folder containing bin/)"

    if [ -d "$dir" ]; then
        step "Removing previous install ($(get "$id" INSTALLED))"
        rm -rf "$dir"
    fi
    mv "${1%/}" "$dir"
    rmdir "$staging"
    echo "$(get "$id" TAG)" > "$dir/.installed-release"
}

# --- Resolve ---------------------------------------------------------------------------
SUITE_DIR="$INSTALL_ROOT/oss-cad-suite"
GCC_DIR="$INSTALL_ROOT/riscv-none-elf-gcc"
PATH_DIRS="$SUITE_DIR/bin"

resolve_pkg SUITE "OSS CAD Suite" YosysHQ/oss-cad-suite-build "$RELEASE" \
    "^oss-cad-suite-$PLATFORM-[0-9]+[.]tgz\$" "$SUITE_DIR"
if [ "$SKIP_GCC" = 0 ]; then
    resolve_pkg GCC "RISC-V GCC (xPack)" xpack-dev-tools/riscv-none-elf-gcc-xpack "$GCC_RELEASE" \
        "^xpack-riscv-none-elf-gcc-.*-$PLATFORM[.]tar[.]gz\$" "$GCC_DIR"
fi
# Keep an installed toolchain on PATH even when --skip-riscv-gcc skips updating it
if [ "$SKIP_GCC" = 0 ] || [ -f "$GCC_DIR/.installed-release" ]; then
    PATH_DIRS="$PATH_DIRS $GCC_DIR/bin"
fi

# Shell rc file and the PATH block to put in it
case "$(basename "${SHELL:-bash}")" in
    zsh)  RC="$HOME/.zshrc" ;;
    fish) RC="$HOME/.config/fish/config.fish" ;;
    *)    if [ "$(uname -s)" = Darwin ]; then RC="$HOME/.bash_profile"; else RC="$HOME/.bashrc"; fi ;;
esac
BEGIN_MARK="# >>> oss-cad-suite (install-tools.sh) >>>"
END_MARK="# <<< oss-cad-suite (install-tools.sh) <<<"
BLOCK="$BEGIN_MARK"
for d in $PATH_DIRS; do
    if [ "$(basename "${SHELL:-bash}")" = fish ]; then
        BLOCK="$BLOCK
fish_add_path \"$d\""
    else
        BLOCK="$BLOCK
export PATH=\"$d:\$PATH\""
    fi
done
BLOCK="$BLOCK
$END_MARK"

if [ "$DRY_RUN" = 1 ]; then
    step "Dry run - planned actions:"
    plan_pkg SUITE "OSS CAD Suite"
    if [ "$SKIP_GCC" = 0 ]; then plan_pkg GCC "RISC-V GCC (xPack)"; fi
    if [ "$ADD_PATH" = 1 ]; then echo "  - put this block in $RC:"; printf '%s\n' "$BLOCK" | sed 's/^/      /'; fi
    command -v make >/dev/null 2>&1 || echo "  - make is missing: you will be told how to install it"
    exit 0
fi

# --- Install ---------------------------------------------------------------------------
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
install_pkg SUITE "OSS CAD Suite"
if [ "$SKIP_GCC" = 0 ]; then install_pkg GCC "RISC-V GCC (xPack)"; fi

# --- PATH --------------------------------------------------------------------------------
for d in $PATH_DIRS; do PATH="$d:$PATH"; done   # this session, for the checks below
export PATH
if [ "$ADD_PATH" = 1 ]; then
    mkdir -p "$(dirname "$RC")"; touch "$RC"
    current="$(awk -v b="$BEGIN_MARK" -v e="$END_MARK" '$0==b{on=1} on{print} $0==e{on=0}' "$RC")"
    if [ "$current" = "$BLOCK" ]; then
        step "$RC already sets up the tools"
    else
        step "Updating the tool PATH block in $RC"
        awk -v b="$BEGIN_MARK" -v e="$END_MARK" '$0==b{skip=1;next} $0==e{skip=0;next} !skip' "$RC" > "$TMP/rc"
        printf '\n%s\n' "$BLOCK" >> "$TMP/rc"
        cat "$TMP/rc" > "$RC"
    fi
fi

# --- Check ---------------------------------------------------------------------------------
step "Checking tools"
tools="yosys nextpnr-ice40 icepack iverilog vvp gtkwave"
if [ "$SKIP_GCC" = 0 ]; then tools="$tools riscv-none-elf-gcc riscv-none-elf-objcopy"; fi
tools="$tools make"
ok=1
for tool in $tools; do
    if p="$(command -v "$tool")"; then
        printf '  [ok]      %-24s %s\n' "$tool" "$p"
    else
        printf '  [missing] %s\n' "$tool"; ok=0
    fi
done
yosys -V 2>/dev/null || true
if [ "$SKIP_GCC" = 0 ]; then riscv-none-elf-gcc --version 2>/dev/null | head -n1 || true; fi

if ! command -v make >/dev/null 2>&1; then
    echo
    warn "GNU make is missing. Install it with your package manager, e.g.:"
    echo "    Debian/Ubuntu: sudo apt install make"
    echo "    Fedora:        sudo dnf install make"
    echo "    Arch:          sudo pacman -S make"
    echo "    macOS:         xcode-select --install"
fi

echo
if [ "$ok" = 1 ]; then
    echo "Done. Open a new terminal (or: source $RC) so the PATH change takes effect."
else
    echo "Finished with missing tools (see above)."
fi
