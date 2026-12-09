---
name: combee-sync-and-verify
description: >-
  Verify Combee Lua files for Lua 5.1 syntax, 60-upvalue limits, and
  cross-module ns.* exports, then sync runtime addon files from C:\git\Combee to
  the WoW Forever AddOns\Combee folder using native PowerShell (no Python). Use after
  editing Combee code before testing in-game.
---

# Combee Verify & Sync Runbook

Always run this procedure using **Windows PowerShell 5.1** only (never Python).

## Paths
- **Source repo:** `C:\git\Combee`
- **WoW test target:** `c:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\Combee`

## Steps

1. **Static Lua 5.1 Verification (in `C:\git\Combee`):**
   Run a PowerShell check across all `*.lua` files in `C:\git\Combee` verifying:
   - Balanced Lua blocks (`function`/`if`/`for`/`while`/`do`/`end`, `repeat`/`until`) and delimiters (`()`, `{}`, `[]`).
   - Every function has `<= 60` upvalues (warn if any function reaches `> 50`).
   - No occurrences of `COMBAT_LOG_EVENT_UNFILTERED`.
   - Every `ns.<Symbol>` referenced across modules is defined, and every non-`Core.lua`/non-`Options.lua` `ns.<Symbol>` is listed in `RegisterFeature` (`modules`) or `RegisterService` (`exports`).

2. **Sync Runtime Files to WoW AddOns Folder:**
   Copy only `*.lua` and `*.toc` files (never `.git`, `GEMINI.md`, or `.agents`):
   ```powershell
   $src = 'C:\git\Combee'
   $dst = 'c:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\Combee'
   New-Item -ItemType Directory -Path $dst -Force | Out-Null
   Get-ChildItem -LiteralPath $src -File | Where-Object { $_.Extension -in '.lua', '.toc' } | ForEach-Object {
       Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $dst $_.Name) -Force
   }
   ```

3. **Verify Integrity (SHA-256):**
   Compare `Get-FileHash -Algorithm SHA256` for every copied `*.lua` and `*.toc` file between `$src` and `$dst` and confirm zero mismatches before reporting ready for `/reload`.
