#!/bin/sh
# gen_clangd.sh — Generate compile_commands.json and a minimal .clangd for a Theos project.
# Called by `make clangd`. Outputs the .clangd YAML to stdout; writes compile_commands.json
# directly to REPO_ROOT.
#
# Why compile_commands.json?
#   clangd treats project .clangd files as "untrusted" — CompileFlags.Add and Compiler are
#   silently ignored. compile_commands.json is always trusted and provides the full compiler
#   invocation for every source file, bypassing the trust model entirely.
#
# Required environment variables (set by the Makefile target):
#   THEOS_ROOT       — Path to theos (e.g. /home/user/theos)
#   SDK_VERSION      — iOS SDK version (e.g. 26.0)
#   DEPLOY_VERSION   — Deployment target (e.g. 13.0)
#   TWEAK_NAME       — Tweak product name (e.g. BHTwitter)
#   TWEAK_DIR        — Tweak dir relative to repo root (e.g. tweak-master)
#   REPO_ROOT        — Absolute path to the repo root
#
# Optional:
#   EXTRA_DEFINES    — Space-separated -D flags (e.g. "-DFOO=1 -DBAR=2")
set -eu

: "${THEOS_ROOT:?THEOS_ROOT is required}"
: "${SDK_VERSION:?SDK_VERSION is required}"
: "${DEPLOY_VERSION:?DEPLOY_VERSION is required}"
: "${TWEAK_NAME:?TWEAK_NAME is required}"
: "${TWEAK_DIR:?TWEAK_DIR is required}"
: "${REPO_ROOT:?REPO_ROOT is required}"

# ---------------------------------------------------------------------------
# Normalize inputs
# ---------------------------------------------------------------------------

THEOS_ROOT="${THEOS_ROOT%/}"
REPO_ROOT="${REPO_ROOT%/}"
TWEAK_DIR="${TWEAK_DIR%/}"

SDK_DIR="${THEOS_ROOT}/sdks/iPhoneOS${SDK_VERSION}.sdk"
TWEAK_ABS="${REPO_ROOT}/${TWEAK_DIR}"
TWEAK_ABS="${TWEAK_ABS%/.}"
TWEAK_ABS="${TWEAK_ABS%/}"

# Escape regex-special characters in TWEAK_DIR for clangd PathMatch patterns
if [ "$TWEAK_DIR" = "." ]; then
    TWEAK_DIR_RE=".*"
else
    TWEAK_DIR_RE=$(printf '%s' "$TWEAK_DIR" | sed 's/[.[\*^$()+?{|\\]/\\&/g')
fi

# ---------------------------------------------------------------------------
# Preflight checks (warnings to stderr — don't pollute YAML on stdout)
# ---------------------------------------------------------------------------

warn() { printf '[gen_clangd] warning: %s\n' "$1" >&2; }

[ -d "$SDK_DIR" ] || warn "SDK not found: $SDK_DIR"
[ -d "${SDK_DIR}/System/Library/Frameworks" ] || warn "SDK frameworks missing: ${SDK_DIR}/System/Library/Frameworks"
[ -d "${THEOS_ROOT}/include" ] || warn "theos include dir missing: ${THEOS_ROOT}/include"

# Auto-detect cross-compiler (macOS native vs Linux toolchain)
if [ "$(uname)" = "Darwin" ]; then
    if command -v xcrun >/dev/null 2>&1; then
        COMPILER=$(xcrun --sdk iphoneos --find clang)
    else
        COMPILER="clang"
    fi
elif [ -x "${THEOS_ROOT}/toolchain/linux/iphone/bin/aarch64-apple-darwin-clang" ]; then
    COMPILER="${THEOS_ROOT}/toolchain/linux/iphone/bin/aarch64-apple-darwin-clang"
elif [ -x "${THEOS_ROOT}/toolchain/linux/iphone/bin/clang" ]; then
    COMPILER="${THEOS_ROOT}/toolchain/linux/iphone/bin/clang"
else
    COMPILER="clang"
    warn "no Theos cross-compiler found; falling back to system clang"
fi

# ---------------------------------------------------------------------------
# Collect source files and include dirs
# ---------------------------------------------------------------------------

printf '[gen_clangd] collecting source files...\n' >&2

# Collect .m, .mm, and Logos .x/.xm source files
SOURCE_FILES=$(find -P "$TWEAK_ABS" \( -name '*.m' -o -name '*.mm' -o -name '*.x' -o -name '*.xm' \) -not -path '*/.*' | sort)

# Collect .h header files so clangd indexes them with correct flags
HEADER_FILES=$(find -P "$TWEAK_ABS" -name '*.h' -not -path '*/.*' | sort)

# Discover all directories under the tweak tree that contain .h files.
# Outputs absolute paths, sorted and deduped. Skips hidden dirs and the tweak root itself.
INCLUDE_DIRS=$(
    find -P "$TWEAK_ABS" -name '*.h' -not -path '*/.*' \
        | while IFS= read -r f; do printf '%s\n' "${f%/*}"; done \
        | sort -u \
        | while IFS= read -r d; do
            [ "$d" = "$TWEAK_ABS" ] && continue
            printf '%s\n' "$d"
        done
)

EXTRA_DEFINES_VAL="${EXTRA_DEFINES:-}"

# ---------------------------------------------------------------------------
# Generate compile_commands.json via Python 3
# All values are passed via environment variables — no shell-quoting-in-heredoc tricks.
# ---------------------------------------------------------------------------

GEN_COMPILER="$COMPILER" \
GEN_REPO_ROOT="$REPO_ROOT" \
GEN_TWEAK_DIR="$TWEAK_DIR" \
GEN_SDK_DIR="$SDK_DIR" \
GEN_THEOS_ROOT="$THEOS_ROOT" \
GEN_TWEAK_ABS="$TWEAK_ABS" \
GEN_DEPLOY_VERSION="$DEPLOY_VERSION" \
GEN_TWEAK_NAME="$TWEAK_NAME" \
GEN_EXTRA_DEFINES="$EXTRA_DEFINES_VAL" \
GEN_SOURCE_FILES="$SOURCE_FILES" \
GEN_HEADER_FILES="$HEADER_FILES" \
GEN_INCLUDE_DIRS="$INCLUDE_DIRS" \
python3 - <<'PYEOF'
import json, os, sys

compiler      = os.environ['GEN_COMPILER']
repo_root     = os.environ['GEN_REPO_ROOT']
tweak_dir     = os.environ['GEN_TWEAK_DIR']
sdk_dir       = os.environ['GEN_SDK_DIR']
theos_root    = os.environ['GEN_THEOS_ROOT']
tweak_abs     = os.environ['GEN_TWEAK_ABS']
deploy_ver    = os.environ['GEN_DEPLOY_VERSION']
tweak_name    = os.environ['GEN_TWEAK_NAME']
extra_defines = os.environ.get('GEN_EXTRA_DEFINES', '')
src_raw       = os.environ.get('GEN_SOURCE_FILES', '')
hdr_raw       = os.environ.get('GEN_HEADER_FILES', '')
inc_raw       = os.environ.get('GEN_INCLUDE_DIRS', '')

# Base compile flags — order matters
base_flags = [
    f'--target=arm64-apple-ios{deploy_ver}',
    '-isysroot', sdk_dir,
    '-isystem', f'{theos_root}/include',
    '-isystem', f'{theos_root}/vendor/include',
    '-isystem', f'{sdk_dir}/usr/include',
    f'-F{sdk_dir}/System/Library/Frameworks',
    f'-F{theos_root}/vendor/lib',
    f'-F{theos_root}/vendor/lib/iphone/rootless',
    '-fobjc-arc',
    '-fblocks',
    '-fno-modules',
    '-fno-implicit-modules',
    '-fno-implicit-module-maps',
    '-ferror-limit=0',
    '-Wno-deprecated-declarations',
    '-Wno-nullability-completeness',
    '-Wno-unused-function',
    '-Wno-unused-property-ivar',
    '-Wno-error',
    '-DDEBUG=1',
    f'-DTHEOS_INSTANCE_NAME={tweak_name}',
    '-DTARGET_IPHONE=1',
    '-D__THEOS__=1',
    '-I.',
    f'-I{tweak_dir}',
]

# Extra defines from Makefile
extra_flags = [f for f in extra_defines.split() if f.strip()]

# Include dirs from auto-discovery (absolute paths -> repo-relative -I flags)
seen_includes = set()
inc_flags = []
for d in inc_raw.strip().splitlines():
    d = d.strip()
    if not d or d == tweak_abs:
        continue
    if d.startswith(repo_root + '/'):
        rel = d[len(repo_root)+1:]
    else:
        rel = d
    flag = f'-I{rel}'
    if flag not in seen_includes:
        seen_includes.add(flag)
        inc_flags.append(flag)

# ClassDump include dirs (depth-4 ObjC dirs under ClassDump/Headers)
cd_root = os.path.join(repo_root, 'ClassDump', 'Headers')
cd_flags = []
if os.path.isdir(cd_root):
    for dirpath, dirnames, _ in os.walk(cd_root):
        dirnames[:] = sorted(d for d in dirnames if not d.startswith('.'))
        rel = os.path.relpath(dirpath, repo_root)
        parts = rel.replace(os.sep, '/').split('/')
        if len(parts) == 4 and 'ObjC' in parts:
            flag = f'-I{rel}'
            if flag not in seen_includes:
                seen_includes.add(flag)
                cd_flags.append(flag)
    cd_flags.sort()

all_flags = base_flags + extra_flags + inc_flags + cd_flags

def make_entry(fpath, lang):
    if fpath.startswith(repo_root + '/'):
        rel = fpath[len(repo_root)+1:]
    else:
        rel = fpath
    return {
        'directory': repo_root,
        'file': rel,
        'arguments': [compiler, '-x', lang] + all_flags + [fpath],
    }

entries = []

for line in src_raw.strip().splitlines():
    fpath = line.strip()
    if not fpath:
        continue
    if fpath.endswith('.xm'):
        lang = 'objective-c++'
    elif fpath.endswith('.x'):
        lang = 'objective-c'
    elif fpath.endswith('.mm'):
        lang = 'objective-c++'
    else:
        lang = 'objective-c'
    entries.append(make_entry(fpath, lang))

for line in hdr_raw.strip().splitlines():
    fpath = line.strip()
    if not fpath:
        continue
    if fpath.endswith(('.hh', '.hpp')):
        lang = 'objective-c++-header'
    else:
        lang = 'objective-c-header'
    entries.append(make_entry(fpath, lang))

out_path = os.path.join(repo_root, 'compile_commands.json')
with open(out_path, 'w') as f:
    json.dump(entries, f, indent=2)
    f.write('\n')

print(f'[gen_clangd] wrote {len(entries)} entries to {out_path}', file=sys.stderr)
PYEOF

# ---------------------------------------------------------------------------
# Output the minimal .clangd (stdout → REPO_ROOT/.clangd via Makefile redirect)
# ---------------------------------------------------------------------------
# compile_commands.json handles all trusted compile flags. The .clangd here only:
#   1. Global Remove list (strip Theos-injected flags clangd can't handle)
#   2. ClassDump suppression (suppress all diagnostics for class-dumped headers)
#   3. File-type language hints (.h/.m/.mm) for the tweak directory
# No CompileFlags.Add — those live in compile_commands.json where they are trusted.

cat <<'STATIC_HEADER'
# Auto-generated by: make clangd
# Re-run after adding source dirs or changing SDK version.
#
# Compile flags (SDK path, toolchain, -I includes) live in compile_commands.json.
# clangd trusts compile_commands.json unconditionally; project .clangd files are
# "untrusted" and have CompileFlags.Add silently ignored.
#
# This file contains NO global CompileFlags section intentionally:
#   - compile_commands.json provides all flags for tweak source files
#   - A global Remove here would strip --target/-isysroot/-I from compile_commands.json entries
#   - File-type language hints (-x objective-c) are in the per-extension sections below
#   - ClassDump diagnostics are suppressed per-path section

Index:
  Background: Build

Diagnostics:
  UnusedIncludes: None
  MissingIncludes: None
  ClangTidy:
    Remove: ["*"]
STATIC_HEADER

# --- ClassDump header sections (suppress all diagnostics) ---
for _pair in "h:objective-c-header" "m:objective-c" "mm:objective-c++"; do
    _ext="${_pair%%:*}"
    _lang="${_pair#*:}"
    cat <<EOF

---
If:
  PathMatch: (^|.*/)ClassDump/Headers/.*\\.${_ext}\$
CompileFlags:
  Add:
    - -x
    - ${_lang}
  Remove:
    - --target=*
    - -isysroot
    - -isystem
    - -I
    - -F
    - -include
    - -fobjc-arc
    - -Wno-unguarded-availability-new
    - -DDEBUG=1
    - -DTARGET_IPHONE=1
    - -D__THEOS__=1
    - -DTHEOS_INSTANCE_NAME=*

Diagnostics:
  Suppress: ["*"]
  UnusedIncludes: None
  MissingIncludes: None
  ClangTidy:
    Remove: ["*"]
EOF
done

# --- File-type language hints for the tweak directory ---
for _pair in "h:objective-c-header" "m:objective-c" "mm:objective-c++"; do
    _ext="${_pair%%:*}"
    _lang="${_pair#*:}"
    cat <<EOF

---
If:
  PathMatch: (^|.*/)${TWEAK_DIR_RE}/.*\\.${_ext}\$
CompileFlags:
  Add:
    - -x
    - ${_lang}
EOF
done
