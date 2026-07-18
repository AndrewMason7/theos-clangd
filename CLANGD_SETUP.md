# clangd IDE Setup for Theos iOS Tweak Projects (macOS & Linux)

A complete guide to getting clangd working correctly in VS Code (or any LSP editor) for a Theos-based iOS tweak project on macOS or Linux. Applies to any project using the Theos build system targeting iOS.

---

## Why clangd breaks by default

Three independent problems compound each other. Each one alone produces errors. All three together make the root cause nearly impossible to diagnose.

### Problem 1: clangd's trust model

clangd distinguishes between **trusted** and **untrusted** config sources:

| Source | Trust | `CompileFlags.Add` works? | `Compiler:` works? |
|--------|-------|--------------------------|---------------------|
| `compile_commands.json` | Always trusted | N/A (it's a full command) | N/A |
| Global user `config.yaml` | Trusted | Yes | Yes |
| Per-project `.clangd` file | **Untrusted** | **Silently ignored** | **Silently ignored** |

*Note: The global user config file is located at `~/Library/Preferences/clangd/config.yaml` on macOS, and `~/.config/clangd/config.yaml` on Linux.*

Every guide on the internet tells you to put compiler flags in your `.clangd` file under `CompileFlags.Add`. On Theos projects this silently does nothing. clangd falls back to your host compiler and reports hundreds of errors.

`CompileFlags.Remove` in untrusted configs **does** work — and this creates a second trap: if your `.clangd` has a global `Remove` list with `-isysroot`, `--target=*`, `-I`, etc., it will strip those flags from `compile_commands.json` entries too, undoing your carefully crafted compile commands.

### Problem 2: `--enable-config` is not on by default in VS Code

clangd will not read any `.clangd` file or global `config.yaml` unless it is started with `--enable-config`. Without this flag, all config files are ignored entirely. The VS Code clangd extension does **not** pass this flag by default.

### Problem 3: The clangd binary path becomes stale after toolchain upgrades (Linux)

If you use swiftly to manage Swift toolchains and point `clangd.path` at a version-pinned path (e.g. `.../toolchains/6.3.0/usr/bin/clangd`), the next `swiftly install` of a new toolchain removes that path. clangd silently stops working until you manually update the setting.

---

## The correct architecture

```
compile_commands.json          ← full trusted compiler invocation per source file
                                 (SDK path, --target, -I flags, -isysroot, etc.)

Global User config.yaml       ← trusted global config
                                 ONLY: Logos .x/.xm diagnostic suppression

.clangd (per-project)         ← untrusted project config
                                 NO global CompileFlags section
                                 ONLY: ClassDump suppression, file-type hints (.h/.m/.mm)
```

`compile_commands.json` is always fully trusted by clangd. All compiler flags live there. The `.clangd` file is kept minimal and contains nothing that requires trust.

---

## Step 1: VS Code settings

Open the user settings JSON file:
- **macOS:** `~/Library/Application Support/Code/User/settings.json` (or `Preferences: Open User Settings (JSON)`)
- **Linux:** `~/.config/Code/User/settings.json`

### 1a. Point clangd at the binary path

- **macOS:** If you have Homebrew LLVM installed, point to `/opt/homebrew/opt/llvm/bin/clangd`. Otherwise, you can omit `clangd.path` to let VS Code download it automatically, or use system clangd.
- **Linux:** If using swiftly to manage Swift toolchains, swiftly maintains version-agnostic proxy binaries at `~/.local/share/swiftly/bin/`. Use:
  ```json
  "clangd.path": "/home/USERNAME/.local/share/swiftly/bin/clangd",
  ```

### 1b. Add `--enable-config`

```json
"clangd.arguments": [
    "--enable-config",
    "--background-index",
    "--header-insertion=never",
    "--pch-storage=memory",
    "--log=error"
],
```

`--enable-config` is the critical flag. Without it, clangd ignores all config files.

### 1c. Set file associations for Objective-C and Logos files

```json
"files.associations": {
    "*.m": "objective-c",
    "*.mm": "objective-cpp",
    "*.x": "objective-c",
    "*.xm": "objective-cpp"
},
```

This tells VS Code which language mode to use for syntax highlighting and which LSP to attach.

### 1d. Disable the Microsoft C/C++ IntelliSense engine

clangd and the Microsoft IntelliSense engine conflict with each other:

```json
"C_Cpp.intelliSenseEngine": "disabled",
```

### Complete settings.json example (macOS/Homebrew)

```json
{
    "clangd.path": "/opt/homebrew/opt/llvm/bin/clangd",
    "clangd.detectExtensionConflicts": true,
    "clangd.arguments": [
        "--enable-config",
        "--background-index",
        "--header-insertion=never",
        "--pch-storage=memory",
        "--log=error"
    ],
    "C_Cpp.intelliSenseEngine": "disabled",
    "files.associations": {
        "*.m": "objective-c",
        "*.mm": "objective-cpp",
        "*.x": "objective-c",
        "*.xm": "objective-cpp"
    }
}
```

---

## Step 2: Global clangd config for Logos files

Logos `.x` and `.xm` files use macros (`%hook`, `%orig`, `%ctor`, `%end`, etc.) that are preprocessed before compilation. clangd tries to parse them as raw C and reports hundreds of parse errors. Suppress all diagnostics for these files globally.

Create your global config file:
- **macOS:** `~/Library/Preferences/clangd/config.yaml`
- **Linux:** `~/.config/clangd/config.yaml`

```yaml
---
If:
  PathMatch: .*\.x$
CompileFlags:
  Add:
    - -x
    - objective-c
    - -Wno-everything
    - -ferror-limit=0
    - -D__LOGOS_PREPROCESSOR__=1
Diagnostics:
  Suppress: ["*"]
  UnusedIncludes: None
  MissingIncludes: None
  ClangTidy:
    Remove: ["*"]
---
If:
  PathMatch: .*\.xm$
CompileFlags:
  Add:
    - -x
    - objective-c++
    - -Wno-everything
    - -ferror-limit=0
    - -D__LOGOS_PREPROCESSOR__=1
Diagnostics:
  Suppress: ["*"]
  UnusedIncludes: None
  MissingIncludes: None
  ClangTidy:
    Remove: ["*"]
```

This file is in the global config location and is therefore **trusted** — `CompileFlags.Add` works here.

---

## Step 3: Generate `compile_commands.json`

### What it needs to contain

Each entry in `compile_commands.json` is a JSON object describing how to compile one source file:

```json
{
  "directory": "/absolute/path/to/repo/root",
  "file": "relative/path/to/Tweak.xm",
  "arguments": [
    "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang",
    "-x", "objective-c++",
    "--target=arm64-apple-ios13.0",
    "-isysroot", "/path/to/theos/sdks/iPhoneOS26.0.sdk",
    "-isystem", "/path/to/theos/include",
    "-isystem", "/path/to/theos/vendor/include",
    "-isystem", "/path/to/theos/sdks/iPhoneOS26.0.sdk/usr/include",
    "-F/path/to/theos/sdks/iPhoneOS26.0.sdk/System/Library/Frameworks",
    "-fobjc-arc",
    "-fblocks",
    "-fno-modules",
    "-fno-implicit-modules",
    "-fno-implicit-module-maps",
    "-I.", "-Itweak-master",
    "-Itweak-master/Core/Runtime",
    "... all other include dirs ...",
    "/absolute/path/to/repo/root/relative/path/to/Tweak.xm"
  ]
}
```

Key flags explained:

| Flag | Why |
|------|-----|
| `--target=arm64-apple-ios13.0` | Tells clang this is iOS ARM64, not the host platform |
| `-isysroot /path/to/iPhoneOSXX.sdk` | Points to the iOS SDK for framework and system header resolution |
| `-fno-modules -fno-implicit-modules -fno-implicit-module-maps` | Theos does not use Clang modules; enabling them causes include resolution failures |
| `-fobjc-arc` | ARC is used throughout |
| `-fblocks` | Required for Objective-C blocks |
| `-I.` and `-Itweak-master` | clangd's working directory is the repo root; imports like `#import "Core/Foo.h"` need the tweak dir on the include path |

### Why use Python to generate it

Shell JSON escaping is error-prone for any path containing spaces or special characters. Use Python 3, which is available on any modern macOS or Linux system, to write the JSON file directly.

### Generator script outline

A generator script should:

1. Accept the following inputs (from the Makefile as environment variables):
   - `THEOS_ROOT` — path to the Theos installation
   - `SDK_VERSION` — iOS SDK version string (e.g. `16.5`)
   - `DEPLOY_VERSION` — deployment target (e.g. `16.0`)
   - `TWEAK_NAME` — the product name (e.g. `MoesReddit`)
   - `TWEAK_DIR` — the tweak subdirectory relative to the repo root (e.g. `tweak-master`)
   - `REPO_ROOT` — absolute path to the repo root
   - `EXTRA_DEFINES` — optional space-separated `-D` flags

2. Auto-detect the compiler (resolves macOS Xcode developer paths dynamically):
   ```sh
   if [ "$(uname)" = "Darwin" ]; then
       if command -v xcrun >/dev/null 2>&1; then
           COMPILER=$(xcrun --sdk iphoneos --find clang)
       else
           COMPILER="clang"
       fi
   elif [ -x "${THEOS_ROOT}/toolchain/linux/iphone/bin/aarch64-apple-darwin-clang" ]; then
       COMPILER="${THEOS_ROOT}/toolchain/linux/iphone/bin/aarch64-apple-darwin-clang"
   else
       COMPILER="clang"
   fi
   ```

3. Discover include directories by finding all directories in the tweak tree that contain `.h` files:
   ```sh
   find -P "$TWEAK_ABS" -name '*.h' -not -path '*/.*' \
       | while IFS= read -r f; do printf '%s\n' "${f%/*}"; done \
       | sort -u
   ```

4. Collect all source files (including `.m`, `.mm`, `.x`, and `.xm`):
   ```sh
   find -P "$TWEAK_ABS" \( -name '*.m' -o -name '*.mm' -o -name '*.x' -o -name '*.xm' \) -not -path '*/.*' | sort
   ```

5. Also collect all `.h` headers — clangd will index these with correct flags:
   ```sh
   find -P "$TWEAK_ABS" -name '*.h' -not -path '*/.*' | sort
   ```

6. Pass all collected values to Python via environment variables (never interpolate them into a heredoc or shell string for JSON generation):
   ```sh
   GEN_COMPILER="$COMPILER" GEN_REPO_ROOT="$REPO_ROOT" ... python3 - <<'PYEOF'
   import json, os, sys
   compiler = os.environ['GEN_COMPILER']
   # ... build entries ...
   with open(os.path.join(repo_root, 'compile_commands.json'), 'w') as f:
       json.dump(entries, f, indent=2)
       f.write('\n')
   PYEOF
   ```

7. Write the `.clangd` file to stdout (the Makefile target redirects it to `REPO_ROOT/.clangd`).

The complete reference implementation is at [`gen_clangd.sh`](gen_clangd.sh).

### Alternative: The Global `gen_clangd` Command

To make this even easier, you can install the script globally (e.g., in `~/.local/bin/gen_clangd`). 

The global script auto-detects `THEOS_ROOT` (using the `$THEOS` env or Makefile parsing), searches upwards for the git repository root (`REPO_ROOT`), parses the `Makefile` parameters, auto-detects macOS/Linux compilers, and creates `compile_commands.json` and `.clangd` dynamically.

With this setup, you can simply run:
```sh
gen_clangd
```
from the root of **any** Theos project directory to generate the IDE configuration instantly, without needing project-specific Makefile targets or shell scripts.

---

## Step 4: Minimal `.clangd` (no global CompileFlags)

The `.clangd` file must **not** have a global `CompileFlags` section. Here is what it should contain:

```yaml
# Compile flags live in compile_commands.json — always trusted.
# This file only handles: ClassDump suppression, file-type hints.

Index:
  Background: Build

Diagnostics:
  UnusedIncludes: None
  MissingIncludes: None
  ClangTidy:
    Remove: ["*"]

---
If:
  PathMatch: (^|.*/)ClassDump/Headers/.*\.h$
CompileFlags:
  Add:
    - -x
    - objective-c-header
  Remove:
    - --target=*
    - -isysroot
    - -isystem
    - -I
    - -F

Diagnostics:
  Suppress: ["*"]
  UnusedIncludes: None
  MissingIncludes: None
  ClangTidy:
    Remove: ["*"]

# ... same for .m and .mm ClassDump sections ...

---
If:
  PathMatch: (^|.*/)tweak-master/.*\.h$
CompileFlags:
  Add:
    - -x
    - objective-c-header

---
If:
  PathMatch: (^|.*/)tweak-master/.*\.m$
CompileFlags:
  Add:
    - -x
    - objective-c

---
If:
  PathMatch: (^|.*/)tweak-master/.*\.mm$
CompileFlags:
  Add:
    - -x
    - objective-c++
```

**Why no global `CompileFlags.Remove`**: `Remove` in untrusted configs is applied to the merged flag set from all sources, including `compile_commands.json`. A global `Remove` list containing `-isysroot`, `--target=*`, `-I`, `-F` will strip those flags from your trusted `compile_commands.json` entries, leaving clangd with no SDK and the wrong target triple.

---

## Step 5: Makefile integration

Add a `make clangd` target that parses your `TARGET` variable and executes the generator script. This handles resolving the `latest` SDK dynamically:

```makefile
# --- clangd target ---
SDK_VERSION_RAW := $(word 3,$(subst :, ,$(TARGET)))
DEPLOY_VERSION  := $(word 4,$(subst :, ,$(TARGET)))

ifeq ($(SDK_VERSION_RAW),latest)
  SDK_VERSION := $(shell ls -1 "$(THEOS)/sdks" 2>/dev/null | grep -E '^iPhoneOS[0-9.]+\.sdk$$' | sed -E 's/iPhoneOS([0-9.]+)\.sdk/\1/' | sort -V | tail -n 1)
else
  SDK_VERSION := $(SDK_VERSION_RAW)
endif

.PHONY: clangd
clangd:
	@THEOS_ROOT="$(THEOS)" \
	SDK_VERSION="$(SDK_VERSION)" \
	DEPLOY_VERSION="$(DEPLOY_VERSION)" \
	TWEAK_NAME="$(TWEAK_NAME)" \
	TWEAK_DIR="." \
	REPO_ROOT="$(PWD)" \
	/bin/sh "../gen_clangd.sh" > ".clangd"
	@printf '%s\n' '[clangd] generated .clangd and compile_commands.json'
```

---

## Step 6: Add generated files to `.gitignore`

Both generated files contain absolute paths specific to the developer's machine. They must not be committed:

```gitignore
.clangd
compile_commands.json
```

Every developer on the project runs `make clangd` once after cloning (or after Theos/SDK changes).

---

## Step 7: Verify it works

### Command-line check

Run clangd in check mode against a source file. The working directory must be the **repo root** (the same directory as `compile_commands.json`):

```sh
cd /path/to/repo/root
clangd --check=Tweak.xm --enable-config --log=verbose 2>&1 | grep -E '(Loaded|triple|All checks|errors)'
```

Look for:
- `Loaded compilation database from .../compile_commands.json` — CDB found
- `triple arm64-apple-ios16.0` in the cc1 args — correct target, not macOS/Linux
- `-isysroot /path/to/iPhoneOSXX.sdk` in the cc1 args — iOS SDK in use
- `All checks completed, 0 errors` — success

### VS Code check

After saving `settings.json`, restart clangd: open the command palette (`Ctrl+Shift+P`) and run `clangd: Restart Language Server`. Open a `.xm` file and verify errors are gone. The bottom status bar should show `clangd` (not `C/C++`).
