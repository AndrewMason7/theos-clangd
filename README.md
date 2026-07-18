# `theos-clangd` — Automated LSP Proxy for Theos iOS Projects

`theos-clangd` is a zero-configuration, drop-in Python wrapper around the `clangd` language server. It solves standard LSP autocomplete and diagnostics issues for iOS Tweak projects built using the Theos build system.

---

## The Problem It Solves

When developing iOS tweaks on macOS or Linux, standard `clangd` suffers from two primary issues:
1. **The Trust Model Trap:** `clangd` treats project-level `.clangd` files as *untrusted*, silently ignoring compiler paths and target-triple additions (like `-isysroot` or `--target=arm64-apple-ios`). Consequently, it falls back to the host compiler, leading to hundreds of errors like `'UIKit/UIKit.h' file not found`.
2. **Logos Preprocessor Parse Errors:** Logos preprocessor macros (like `%hook`, `%orig`, `%ctor`, and `%end`) are non-standard syntax. Standard compilers treat them as syntax errors, resulting in red squiggly lines throughout your `.x` and `.xm` files.

---

## How it Works

`theos-clangd` acts as a middleman for your editor. When your editor starts the language server:
1. **Environment Scan:** It traverses directories to find the project root and locate the primary Theos `Makefile` (handling subdirectory structures like `Source/Makefile` or `Tweak/Makefile` automatically).
2. **Makefile Variable Evaluation:** It dynamically queries GNU `make` using stdin redirection to extract parameters like `THEOS`, `TARGET`, and instance targets.
3. **Configuration Generation:** It automatically generates `compile_commands.json` (mapping target triples, SDK folders, and include search paths) and the project `.clangd` file.
4. **Logos Support:** It updates your global `config.yaml` to suppress diagnostic warnings on `.x` and `.xm` files.
5. **Chain-load:** It transparently replaces itself with the real `clangd` binary, forwarding all arguments and input/output streams with **zero latency** and **crash-proof error handling**.

---

## Installation

### 1. Save the script
Clone this repository or copy the [theos-clangd](theos-clangd) script to a persistent directory on your machine (e.g., `/usr/local/bin/theos-clangd` or inside your home folder).

### 2. Make it executable
Open your terminal and run:
```bash
chmod +x /path/to/theos-clangd
```

---

## Editor Configuration

### VS Code

1. Install the official **[clangd](https://marketplace.visualstudio.com/items?itemName=llvm-vs-code-extensions.vscode-clangd)** extension.
2. Disable the built-in Microsoft C/C++ IntelliSense to prevent conflicts.
3. Open your global `settings.json` (`Cmd+Shift+P` -> `Preferences: Open User Settings (JSON)`) and add the following lines:
   ```json
   "clangd.path": "/path/to/theos-clangd",
   "clangd.arguments": [
       "--enable-config",
       "--background-index"
   ],
   "C_Cpp.intelliSenseEngine": "disabled",
   "files.associations": {
       "*.m": "objective-c",
       "*.mm": "objective-cpp",
       "*.x": "objective-c",
       "*.xm": "objective-cpp"
   }
   ```
4. Restart the language server by opening the Command Palette (`Cmd+Shift+P` / `Ctrl+Shift+P`) and running:
   **`clangd: Restart Language Server`**

---

### Neovim (using `nvim-lspconfig`)

Configure the `clangd` path in your Neovim configuration to point to the wrapper script:

```lua
local lspconfig = require('lspconfig')

lspconfig.clangd.setup({
  cmd = { "/path/to/theos-clangd", "--background-index", "--enable-config" },
  filetypes = { "c", "cpp", "objc", "objcpp", "cuda", "proto" },
  -- Optional: add mapping for .x/.xm files to objc/objcpp in your filetype detection
})
```

---

## Advanced Options

If `theos-clangd` has trouble locating your primary `clangd` binary (e.g., if it's installed in a non-standard location), you can override the path by setting the `THEOS_CLANGD_REAL` environment variable in your shell profile:

```bash
export THEOS_CLANGD_REAL="/path/to/your/real/clangd"
```

## Ignored Folders
To prevent slow startup times, the wrapper automatically skips indexing of common non-project subdirectories:
* `.git`, `.theos`, `obj`, `build`, `layout`, `packages`
* `node_modules`, `venv`, `.venv`, `Carthage`, `Pods`, `dist`
* `docs`, `documentation`
