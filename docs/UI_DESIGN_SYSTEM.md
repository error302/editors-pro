# Editors Pro — UI Design System (implemented)

**Last updated** 7 December 2026
**Source of truth** `EDITORS_PRO_MASTER_PLAN.md` §4.4 (binding visual blueprint)
**Implementation** `lib/core/theme/studio_tokens.dart`,
`lib/core/widgets/studio_motion.dart`, `lib/features/editor/widgets/*`

This file records what is actually implemented, where the tokens live, and any
justified deviation. It is not a second specification: the master plan wins.

## 1. Tokens

`StudioColors` is the single source for editor and studio chrome.

| Token | Value | Use |
| --- | --- | --- |
| `canvas` | `#0B0C0F` | App / editor background |
| `surface` | `#16181D` | Panels, docks, sheets |
| `elevated` | `#24272E` | Tiles, chips, inert rows |
| `blue` | `#328BFF` | Selection, primary actions, focus |
| `blueSoft` | `#29328BFF` | Selected chip / icon container fill |
| `hairline` | `#2A2E36` | 1 dp separators and tile borders |
| `textPrimary` | `#F5F5F7` | Titles, values |
| `textSecondary` | `#989DA8` | Metadata, captions |
| `textTertiary` | `#6C727E` | Disabled, hints |
| `success` / `warning` / `error` | `#30D158` / `#FFB340` / `#FF453A` | Semantics only |
| `trackVideo/Audio/Text/Overlay` | blue / green / violet / amber | Timeline track identity |

Spacing is a 4 dp scale (`StudioSpace`), radii are 10 (control), 14 (card),
26 (sheet), 999 (capsule). `StudioText.tabular` is required for timecode and
numeric readouts.

`AppTheme` still supplies the Material theme (Inter family, dark surfaces for
non-editor screens). New editor surfaces read `StudioColors` so a token change
lands in every panel at once.

## 2. Motion

`StudioMotion` holds the curve and duration vocabulary. Every primitive in
`studio_motion.dart` falls back to zero duration when
`MediaQuery.disableAnimations` is set.

| Curve | Value | Applied to |
| --- | --- | --- |
| `snappy` | `Cubic(0.2, 0.9, 0.1, 1)` | press-in, chip selection |
| `standard` | `Cubic(0.32, 0.72, 0, 1)` | segmented pill, staggering |
| `spring` | `Cubic(0.18, 1.32, 0.4, 1)` | press release |
| `anticipate` | `Cubic(0.62, -0.22, 0.30, 1.12)` | available for wind-up |

Durations: 90 ms instant, 160 ms fast, 220 ms normal, 300 ms sheets.

## 3. Components

| Component | Purpose | Principles applied |
| --- | --- | --- |
| `StudioPressable` | Any tappable surface | squash & stretch on press, anticipation, spring release, selection haptic, disabled state never fakes an action |
| `StudioStagger` | Entrance of grouped items | pose to pose, slow in / slow out |
| `StudioSegmented` | 4-section selector (Effects) | Hick's law (one row, four choices), sliding indicator, slow in / slow out |
| `StudioSheetHandle` / `StudioSheetFrame` | Rounded sheets with 36 × 4 handle | iOS-style chrome separation |
| `StudioTapTarget` | 48 dp invisible hit area for compact icons | Fitts's law, larger hit areas |
| `AllToolsSheetView` | Searchable Four-column tool grid | Jakob's law (familiar tool drawer), Miller's law (chunked categories), Doherty threshold (instant local filter) |

## 4. Screen implementations

### Effects Studio (`effect_catalog.dart`)
Library first, controls second. Header = segmented control (Looks / Visual FX /
Stack / Saved) + search + favourites. Body = wrapping category chips and a
3-column visual grid (4 columns ≥ 620 dp, 2 < 330 dp) of real library entries.
Tiles use the selected clip's own thumbnail when available and never a stock
image implying a rendered effect; the canvas remains the authoritative preview.
Selecting a look reveals a compact intensity bar with numeric value, switch,
slider, reset and bypass. Visual FX adds effects with a blue "+" affordance and
lists the applied stack inline. Editing stays on the library surface; there is
no unrelated Split/Trim row.

### Contextual dock (`mobile_clip_tools.dart`)
One dock, five slots: Split, Trim (menu with start/end, ripple, roll, slide,
slip), Effects, Text, All tools. Each slot is a full fifth of the dock at 54 dp
tall. Destructive and occasional commands (duplicate, delete, ripple delete,
replace source, transitions, SmartEdit, inspector, save) live in the clip info
row overflow, so nothing is removed from reach while the dock stays legible.

### Editor header (`editor_toolbar.dart`)
Compact title + resolution/FPS, undo/redo, blue Export at 48 dp. A complete
current/total timecode chip appears at ≥ 480 dp inside a `Flexible` +
`FittedBox` so larger text scales shrink it instead of overflowing; the
transport under the preview always shows the complete timecode.

### Timeline (`timeline_panel.dart`)
Track colours come from `StudioColors`; clips are rounded 7 dp with a subtle
vertical tonal gradient, real thumbnails/waveforms, and selected clips read as a
blue outline with a soft glow rather than a filled blue block. With an inspector
open the timeline keeps 132 dp rather than collapsing to a thin row.

## 5. Deviations and boundaries

- Per-effect graded thumbnails are not generated yet. Tiles show the clip's
  real frame; the graded result is shown on the canvas. Generating per-tile
  renders is tracked as follow-up work, and the UI does not claim otherwise.
- Favourites and recents in Effects are session-scoped.
- Inter is loaded for real screenshots; the Material icon font comes from the
  Flutter SDK in the screenshot harness only.
- Light theme still uses `AppTheme.lightTheme`; the editor remains a dark
  workspace by design.

## 6. Screenshot harness

`test/screenshots/ui_capture_test.dart` renders the real widgets at 393 × 852
and writes PNGs to `build/screenshots/`:

- `effects-looks-393x852.png`
- `effects-visual-fx-393x852.png`
- `all-tools-393x852.png`
- `editor-dock-393x852.png`

These are Flutter widget renders with fixture data, not on-device captures; the
preview canvas is empty because no engine is attached in a widget test. Run
`flutter test test/screenshots/ui_capture_test.dart` to regenerate.
