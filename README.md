# KOCalculator — Calculator Plugin for KOReader

A full-featured calculator plugin for KOReader with Standard and Scientific modes, cursor navigation, configurable sizing, and calculation history.

## Features

### Two Calculator Modes

| Mode | Buttons | Functions |
|---|---|---|
| **Standard** | 6 rows × 5 cols | +, −, ×, ÷, √, x², ±, 1/x, %, ( ) |
| **Scientific** | 7 rows × 5 cols | All Standard + sin, cos, tan, log, ln, π, e |

### Proportional Sizing

All elements — buttons, fonts, and title — scale proportionally with each size:

| Size | Screen Coverage |
|---|---|
| **Small** | 40% |
| **Medium** | 60% (default) |
| **Large** | 80% |
| **Extra Large** | 90% |

Full-screen mode (⤢ toggle) uses 95% of screen width with large, finger-friendly buttons.

### 2-Line Display

- **Line 1**: Expression with visible cursor (`│`) during editing, or the full expression after pressing `=`
- **Line 2**: Result after pressing `=`

Dynamic display length auto-calculated from dialog width and font size — no overflow at any size.

### Cursor Navigation

- **◀ / ▶**: Move cursor within the expression (UTF-8 safe, works with `×`, `÷`, `−`, `²`)
- Edit anywhere in the expression, not just the end
- Backspace deletes at cursor position; function tokens (`sqrt(`, `sin(`, etc.) are deleted as a unit

### Settings Panel (⚙)

All settings accessible from inside the calculator — no need to leave the app:

| Setting | Description |
|---|---|
| **Size** | Small / Medium / Large / XL (with `●` indicator) |
| **Mode** | Standard / Scientific (calculator rebuilds instantly) |
| **History** | Browse last 50 calculations |
| **Clear History** | Wipe all saved calculations |
| **About** | Plugin info |

### Calculation History

- Stores up to 50 calculations automatically
- Tap any entry to recall the result into the expression
- Clear all history with one tap
- Persistent across KOReader restarts

### Expression Engine

- **Implicit multiplication**: `2(3+4)` → `14`, `(2)(3)` → `6`
- **Percentage**: `200+10%` → `220`
- **Constants**: `π` → `3.141592654`, `e` → `2.718281828`
- **10-digit precision**: Matches standard scientific calculator accuracy
- **Auto-scientific notation**: Very large/small numbers displayed in scientific notation
- **Error handling**: Division by zero, invalid expressions, overflow → `Error`

### Input Safety

- 200-character input limit prevents runaway expressions
- Leading zero protection (no `007`)
- Smart operator replacement (typing `+` after `×` replaces it)
- Balanced parentheses auto-closed on `=`

## Installation

Clone or download into your KOReader plugins directory:

```sh
cd ~/.config/koreader/plugins/        # Desktop (AppImage)
git clone https://github.com/right9code/kocalculator.koplugin.git
```

Other platforms:
- **Kobo**: `/mnt/onboard/.adds/koreader/plugins/`
- **Kindle**: `/mnt/us/koreader/plugins/`
- **Android**: Wherever your KOReader data directory is located.

Restart KOReader. The calculator appears under **Tools → KOCalculator**.

## Quick Start

1. Open from **Tools > KOCalculator** (or assign a gesture via KOReader settings)
2. Tap digits and operators to build an expression
3. Use **◀ / ▶** to move the cursor and edit anywhere
4. Press **=** to evaluate — result appears on line 2
5. Continue from the result with operators, or start fresh with **AC**
6. Tap **⚙** to change size, mode, or view history

### Keyboard Shortcuts (via KOReader gesture system)

Assign the **KOCalculator** action to any gesture in KOReader **Settings > Gestures** for instant access.

## File Structure

```
kocalculator.koplugin/
├── .gitignore
├── LICENSE
├── README.md
└── kocalculator.koplugin/
    ├── _meta.lua          # Plugin metadata (KOReader registration)
    └── main.lua           # Full plugin implementation
```

## Requirements

- KOReader 2024.01 or later
- No external dependencies — pure Lua, no network required

---

**Author**: right9code  
**Version**: 1.0.0  
**License**: [Creative Commons Attribution-NonCommercial 4.0 International (CC BY-NC 4.0)](https://creativecommons.org/licenses/by-nc/4.0/)