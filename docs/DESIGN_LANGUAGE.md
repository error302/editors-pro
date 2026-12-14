# Editors Pro — Design Language

**Status** Proposal, grounded in shipped code · **Date** 14 December 2026
**Tokens** `lib/core/theme/studio_tokens.dart` · **Shared motion** `lib/core/widgets/studio_motion.dart`
**Implemented-system record** `docs/UI_DESIGN_SYSTEM.md` (this file is the language spec; that file records what is built)
**Legend** ✅ implemented · ◐ partially implemented / duplicated · ○ proposed

This document names the repeatable interface language of Editors Pro and gives each part
exact numbers. Every claim cites the file and token that grounds it. Where the reference
designs suggest something the code does not have yet, it is marked ○ and described as a
build, never as an existing feature.

Token names are the ones in `studio_tokens.dart`: `StudioColors.control`,
`controlSoft`, `controlBorder`, `canvas`, `surface`, `elevated`, `elevatedHigh`,
`hairline`, `videoCanvas`, `textPrimary`, `textSecondary`, `textTertiary`, `success`,
`warning`, `error`, `trackVideo`, `trackAudio`, `trackText`, `trackOverlay`, `playhead`.
Note: `docs/UI_DESIGN_SYSTEM.md` lists `blueSoft`, but the code defines `controlSoft`
(`0x1FDEE1E5`). The code wins; this spec uses `controlSoft`.

## 1. Principles

1. **The media is the hero; chrome recedes.** The viewer sits on `StudioColors.canvas`
   (`#0B0C0F`) and video on `videoCanvas` (`#000000`); every control is neutral
   (`control` `#DEE1E5` on graphite). PhotoLab already frames the image in a
   `hairline`-bordered `StudioRadius.card` box (`photo_editor_screen.dart:518-525`).
2. **One active tool at a time.** The PhotoLab rail has exactly one selected
   `_PhotoPanel` (`photo_editor_screen.dart:1226-1285`); the editor dock highlights one
   slot (`mobile_clip_tools.dart:265-299`). Two "active" pills is a bug, not a style.
3. **No control without a visible state.** Selected = `controlSoft` fill + `controlBorder`
   border + `control` icon; unselected = transparent + `textSecondary`; disabled =
   `textTertiary` and never fakes an action (see `canEdit` gating,
   `editor_toolbar.dart:66-73`). Sliders always show their numeric value.
4. **Earned colour: accent only for the active thing.** `control`/`controlSoft` mark
   selection; `trackVideo/Audio/Text/Overlay` identify timeline lane types
   (`timeline_panel.dart:641-651`); `success/warning/error` are semantics only. A colour
   that does not encode state is removed.
5. **Bipolar values read bipolar.** Any value with a meaningful zero (exposure, warmth,
   straighten, pan) gets a centred slider with a centre tick and a signed readout.
   A unipolar track for a bipolar value is a lie about the range.
6. **Touch first.** A 19–21 dp glyph sits inside a ≥48 dp target
   (`StudioSpace.touchTarget`, `StudioTapTarget` in `studio_motion.dart:279-310`), or the
   whole slot is tappable (`mobile_clip_tools.dart:303-308`).
7. **Motion explains, never decorates.** Only `StudioMotion.instant` 90 ms,
   `fast` 160 ms, `normal` 220 ms with `snappy`/`standard`/`spring`; reduced motion
   collapses to zero (`StudioMotion.reduced`, `studio_tokens.dart:87-88`).

### Reference distillation

| Source | Distilled into |
| --- | --- |
| Owner reference A (creator app) | near-black rounded `MediaCard`s, a hero add tile, rows with thumbnail + title + metadata + ellipsis, floating toast chips, filmstrip + waveform, a bottom icon+label tool row with one active tool |
| Owner reference B (photo editor) | a two-way segmented switch above the canvas, a large canvas, a tick ruler with a triangle at the current value, a circular icon row where only the active tool's control is shown, crop grid with ratio icons |
| VSCO pattern | pure-black canvas, hairline bipolar slider, horizontal preset carousel |
| CapCut pattern | fixed centre playhead with the filmstrip scrolling under it |
| Splice pattern | colour-coded timeline lanes, captions with the spoken word highlighted |
| Boomerang pattern | controls on a dark gradient growing out of the footage, play/undo/redo + timecode |

No reference brand mark, logo, wordmark or proprietary illustration is reproduced. The
product identity stays `AppBrandMark`/`AppBrandWordmark` (`project_home_screen.dart:392-398`).

## 2. Component inventory

### 2.1 SegmentedModeSwitch — ◐ (exists as `StudioSegmented`)

Reuse `StudioSegmented` (`studio_motion.dart:92-179`) instead of Material
`SegmentedButton`.

| Property | Spec |
| --- | --- |
| Container | height 40, padding 3, fill `StudioColors.elevated`, radius `StudioRadius.control` (10) |
| Indicator | `FractionallySizedBox` 1/n, fill `StudioColors.control`, radius 8, `AnimatedAlign` over `StudioMotion.normal` with `standard` |
| Label | Inter 12.5; selected `canvas` w700; unselected `textSecondary` w500 |
| Items | 2–4 only; 2 items = the default mode switch ("Adjustment \| Ratio & Crop") |
| Input | whole segment tappable, `HapticFeedback.selectionClick` on change |
| Reduced motion | `Duration.zero` when `StudioMotion.reduced(context)` |

Adopt: export codec/format (`export_screen.dart:513-545`), PhotoLab library filters
(replaces the `FilterChip` row, `photo_lab_screen.dart:554-591`), PhotoLab editor
Adjust/Crop split, trim-sheet mode (advanced trim modes), settings option sets.
Never use it for tool selection (that is the ToolCarousel) or for more than 4 items.

### 2.2 ToolCarousel — ◐ (two implementations, not yet shared)

Ground truth: PhotoLab rail `_railItem` (`photo_editor_screen.dart:1226-1285`) and editor
dock `_dockAction` (`mobile_clip_tools.dart:245-326`).

| Property | Spec |
| --- | --- |
| Item | icon pill 36 × 28 (rail) or 34 × 28 (dock), radius 9, transparent when idle |
| Active pill | fill `controlSoft`, 1 dp `controlBorder`, icon `control`; idle icon `textSecondary` |
| Icon | 19–21 dp (`Icons.tune` 19 in the rail; dock 19) |
| Label | 10.5 (rail) / 10 (dock), height 1.1, w700 active, w500–600 idle, `textPrimary` active / `textSecondary` idle |
| Gap | 3 (rail) / 2 (dock) between pill and label |
| Slot | rail item `Expanded` across 6 panels in a 54 dp bar; dock slot 76 wide × 54 tall, full slot tappable |
| Count | 5–6 max; no wrapping; if more, the overflow lives in "All tools" (`all_tools_sheet.dart`) |
| Semantics | `Semantics(selected:, label:)` + `StudioPressable` press |

Adopt: formalise as one `StudioToolRail` widget; use in the PhotoLab editor (6 panels),
the video editor dock (Split/Trim/Effects/Text/All tools), and the Effects Studio header.
The tool row in reference A and the circular icon row in reference B are the same
component at different densities; the circular variant is allowed only when the label is
present (never icon-only for a primary tool).

### 2.3 BipolarSlider — ◐ (private `_slider`, `photo_editor_screen.dart:2087-2153`)

| Property | Spec |
| --- | --- |
| Header | label 12.5 w500 `textSecondary`; value chip right-aligned |
| Value chip | fill `elevated`, radius `StudioRadius.capsule`, padding 8 × 3, text 11.5 w600 `textPrimary`, `StudioText.tabular`, always signed (`+0.35` / `−1.20`) |
| Track | 3 dp; active `control`, inactive `hairline`; thumb white r7; overlay r16 |
| Centre tick | 1 × 8 dp `textTertiary` at the zero position when min < 0 < max |
| Touch target | ≥44 dp, 48 preferred (`StudioSpace.touchTarget`) via `SliderTheme` overlay |
| Commit | `onChangeStart` snapshots the recipe, `onChangeEnd` writes one undo entry (`_finishSliderGesture`, 1125-1131) |
| Reset | double-tap the value chip resets to default (○); long-press types an exact value (○) |
| Accessibility | `Semantics(label:)`; `semanticFormatterCallback` with units (`photo_editor_screen.dart:1089-1090`) |

Adopt: every tone/colour/mask/crop slider in PhotoLab; the settings slider
(`settings_screen.dart:922-970`). Replace raw `Slider` walls (see §4).

### 2.4 RulerScrubber — ◐ (timeline ruler is ✅; photo scrubber ○)

Ground truth: `_TimeRuler`, `_TimeRulerPainter`, `_PlayheadRulerPainter`
(`timeline_panel.dart:681-863`) and the triangle handle `_TriangleHandlePainter`
(`timeline_panel.dart:1459-1481`).

| Property | Spec |
| --- | --- |
| Tick spacing | minor ticks never closer than 16 px (`_calculateTickInterval`, 726-733) |
| Minor tick | 1 dp, `textDisabled` at 50% alpha, from 70% height to baseline |
| Major tick | every 5th tick, full `textDisabled`, from 45% height to baseline |
| Label | 10 pt Inter w500 `textSecondary`, tabular, drawn only if it does not collide (`lastLabelEndX`, 785-818) |
| Indicator | downward triangle 12 × 8 in `StudioColors.playhead` (`#E67D70`), 2 dp playhead line |
| Grab | 32 dp invisible drag strip centred on the indicator (`timeline_panel.dart:1428-1451`) |
| Readout | `StudioText.timecode` above the triangle when the compact transport does not already show it |
| Haptics | selection click on each major tick (○) |

Adopt: photo Straighten (−45…45), perspective vertical/horizontal, crop rotation angle,
audio scrub in the mixer, and any value where the user scrubs rather than types.

### 2.5 MediaCard — ◐ (three divergent cards)

Ground truth: `_PhotoTile` (`photo_lab_screen.dart:745-886`), `_ProjectCard`
(`project_home_screen.dart:1348-1465`), `_ProjectListTile` (1468-1574).

| Property | Spec |
| --- | --- |
| Surface | `StudioColors.surface`, radius `StudioRadius.card` (14), 1 dp `hairline` border, `Clip.antiAlias` |
| Selected | 1.5 dp `StudioColors.control` border (no fill change) |
| Thumbnail | fills the card (`BoxFit.cover`); portrait media may use `contain` on `canvas` (`project_home_screen.dart:1377-1384`) |
| Text block | exactly 2 lines: name + metadata, never 3 |
| Name | 12.5–14 w600–700 `textPrimary`, maxLines 1, ellipsis |
| Metadata | 10.5–11 `textSecondary`, `StudioText.tabular`; format `W × H · RAW fmt · Edited` (`photo_lab_screen.dart:739-742`) or `Edited dd/mm/yyyy` |
| Duration | `black87` capsule radius 5, `StudioText.timecode`, bottom-right of the thumbnail |
| Overflow | `more_horiz` 18–21 dp, top-right overlay on media or trailing in the row |
| Badges | `_TileBadge` style: black 60% capsule, 9.5 w600 white ("RAW", "Edited") |
| List variant | 44 dp (photo) / 70 dp (project) square thumbnail, radius 7–8, then the same 2-line block |
| Grid | photo columns 2 / 3 / 4 at ≥560 / ≥840 (`photo_lab_screen.dart:651-657`) |

One card, two densities (grid tile and list row). The metadata string is the contract.

### 2.6 DashedAddTile — ○

Same footprint as one MediaCard cell in the grid so the add affordance aligns with media.

| Property | Spec |
| --- | --- |
| Border | 1.5 dp dashed `StudioColors.controlBorder`, radius `StudioRadius.card`, transparent fill |
| Glyph | 40 dp circle, 1 dp dashed ring, `+` icon 20 `textSecondary` centred |
| Label | 12 w600 `textSecondary`, one line ("Import photo", "New project", "Use template") |
| Press | `StudioPressable` scale 0.97; opens the picker directly, no intermediate sheet |
| Never | a gradient fill, a stock image, or an enabled-looking tile with no action |

Adopt: first grid cell of the PhotoLab library (replacing the extended FAB while in
grid mode, `photo_lab_screen.dart:485-490`), the project home creation row
(`_creationAction`, `project_home_screen.dart:336-384`), the templates empty slot
(`_PlaceholderSlotItem`, `template_browser.dart:1473`). Grounding for the visual:
the empty-state circle in `photo_lab_screen.dart:613-623` (`controlSoft` fill,
`controlBorder` ring) is the same idea at 76 dp.

### 2.7 ToastChip — ○ (today: inline status bar + SnackBars)

Ground truth for placement and tone: `_status` bar (`photo_editor_screen.dart:626-645`)
and the `SnackBar` calls in `editor_toolbar.dart:44-50, 95-99`.

| Property | Spec |
| --- | --- |
| Content | one line, maxLines 1 with ellipsis; icon 16 optional |
| Size | height 32, padding 10 × 6, max width min(screen − 32, 320) |
| Surface | fill `elevated`, 1 dp `hairline` border, radius `StudioRadius.capsule`, shadow none |
| Text | 12 w500 `textPrimary` |
| Position | centred, 8 dp above the tool bar / bottom dock; never over the canvas centre |
| Lifetime | auto-dismiss 2500 ms; enter `StudioMotion.fast` + `snappy`, exit `instant`; a new toast replaces the old (max 1) |
| Blocking | `IgnorePointer`; never steals a gesture |
| Semantics | `Semantics(liveRegion: true)` |
| Error variant | 4 s, leading 6 dp `error` dot; still single-line, full text in the tooltip |

Copy examples from the references: "Shape added", "Blur effect deleted". Current
messages that move here: "Photo project saved", "Preset saved on N photos", "Clip
deleted", "Could not save project".

### 2.8 TimelineLane colours — ✅ tokens, ◐ chrome

| Lane | Token | Value | Use |
| --- | --- | --- | --- |
| Video | `StudioColors.trackVideo` | `#91A7B9` | video clip border, filmstrip tint |
| Audio | `StudioColors.trackAudio` | `#84AF9F` | audio clip border, waveform |
| Text | `StudioColors.trackText` | `#B2A5C3` | text/caption clips |
| Overlay / effect | `StudioColors.trackOverlay` | `#C6AB85` | effects, overlays, stickers |
| Playhead | `StudioColors.playhead` | `#E67D70` | playhead line, triangle, time badge |

Clip chrome (`timeline_panel.dart:1160-1169`): fill
`Color.alphaBlend(trackColor.withValues(alpha: .18), StudioColors.surface)`, border
track colour at 48% alpha, radius 5, selected = 2 dp `textPrimary`. Trim handles 6 × 25,
radius 2, track colour. Lane height `AppTheme.trackHeight` (56), minimum clip
`AppTheme.clipMinWidth` (24), playhead `AppTheme.playheadWidth` (2). Lane colour only
ever means "track type" — captions highlight the spoken word with `textPrimary` on the
track tint, not a new hue.

### 2.9 FilmstripAudioStrip — ◐ (separate in clips; combined strip ○)

| Property | Spec |
| --- | --- |
| Video lane | repeated real frame tiles, tile width = lane height × 1.12 landscape / 0.62 portrait, `cacheHeight: 160`, max 120 tiles (`timeline_panel.dart:1182-1215`) |
| Audio lane | `AudioWaveformWidget` peaks, track colour at 60% alpha, height lane − 8, width ≥ `clipMinWidth` (`timeline_panel.dart:1217-1230`) |
| Combined trim strip | filmstrip 40 dp on top, waveform 28 dp below, one shared time axis, one playhead line across both |
| Fallback | if tiles are missing, one thumbnail repeated; if no waveform, an empty lane, never a fake sine |
| Labels | duration `1.2s` in a black 62% capsule at bottom-left when width > 36 (`timeline_panel.dart:1231-1262`) |

Adopt: the clip body (already), the mobile trim sheet (combined strip), the audio mixer
row, and the export preview.

## 3. Screen mapping

| Screen | Adopts | Replaces |
| --- | --- | --- |
| PhotoLab library (`photo_lab_screen.dart`) | MediaCard, DashedAddTile, SegmentedModeSwitch, ToastChip | `_PhotoTile`/`ListTile` divergence, All/Edited/RAW `FilterChip` row, extended FAB in grid mode, SnackBars for preset/sync results |
| PhotoLab editor (`photo_editor_screen.dart`) | ToolCarousel, SegmentedModeSwitch, BipolarSlider, RulerScrubber, ToastChip, horizontal MediaCard preset strip | 6-panel rail (formalised), 20+ stacked sliders in Adjust, `_status` bar, `OutlinedButton` ratio wrap |
| PhotoLab crop mode | SegmentedModeSwitch ("Adjustment \| Ratio & Crop"), 3 × 3 grid overlay, ratio icon row with Square default | `_cropTools` button wall (`photo_editor_screen.dart:1932-2050`) |
| Video editor (`timeline_panel.dart`, `editor_toolbar.dart`, `mobile_clip_tools.dart`) | ToolCarousel, TimelineLane, FilmstripAudioStrip, RulerScrubber, ToastChip | dock duplication, SnackBars for clip ops, ad-hoc clip colours |
| Export (`export_screen.dart`) | SegmentedModeSwitch, MediaCard summary, ToastChip | Material `SegmentedButton` codec/format, export-complete SnackBar |
| Templates (`template_browser.dart`) | MediaCard, DashedAddTile, SegmentedModeSwitch for top-level type | `_TemplateCard` styling drift, empty placeholder slot |
| Settings (`settings_screen.dart`) | BipolarSlider, SegmentedModeSwitch | raw `Slider` (`_SettingsSlider`), dropdowns with 2 options |

## 4. Anti-patterns

1. **Slider walls.** The Adjust panel stacks ~20 sliders in one scroll
   (`photo_editor_screen.dart:887-920`). Replace with tool sections that show one group
   at a time and a BipolarSlider per value; never more than ~6 sliders visible.
2. **Decorative gradients.** Gradients are allowed only as an honest placeholder for
   missing media (`_PhotoTile`, `photo_lab_screen.dart:794-801`) or a timeline clip tint.
   No gradient behind controls, buttons, or text.
3. **Duplicated controls.** Undo appears in the header and the transport row
   (`editor_toolbar.dart:203-204` and `355-362`); Compare appears as both a preview mode
   and a text button (`photo_editor_screen.dart:672-697`). One command, one place per
   breakpoint.
4. **Colour without meaning.** A hue that does not identify a lane, a semantic state, or
   the active control is removed. No "accent" decoration.
5. **Two active tools.** Never two highlighted pills, never a selected tool whose panel
   is not shown.
6. **Wrapping tool rows.** The tool rail scrolls or overflows into "All tools"; it never
   wraps to a second line.
7. **Icon-only primary tools.** Every primary tool has its 10–10.5 label; icon-only is
   reserved for secondary actions with tooltips.
8. **Unlabelled values.** A slider or numeric field without its value chip and tabular
   figures is incomplete (`StudioText.tabular`).
9. **Blocking feedback.** A toast that covers the canvas, queues, or intercepts taps.
10. **Fake states.** A disabled control styled as enabled, a preview pretending to be
    rendered, a preset ring that does not match the recipe (the ring is cleared on any
    other edit, `photo_editor_screen.dart:88-91`).

## 5. Phased rollout

**P0 — highest impact, lowest risk (a shared-widget pass, no layout change)**
1. Extract BipolarSlider from `_slider` (`photo_editor_screen.dart:2087-2153`) into
   `lib/core/widgets/`, add the centre tick and signed chip.
2. Extract ToastChip and replace `_status` (`photo_editor_screen.dart:626-645`) and the
   project-save SnackBar (`editor_toolbar.dart:44-50`).
3. Standardise on `StudioSegmented` for export codec/format (`export_screen.dart:513-545`).
4. Formalise ToolCarousel from `_railItem` + `_dockAction`; no visual change, just one API.

**P1 — card and library unification**
5. MediaCard contract (`W × H · RAW · Edited`, 2-line block) applied to `_PhotoTile` and
   `_ProjectCard`.
6. DashedAddTile in the PhotoLab grid and the project-home creation row.
7. SegmentedModeSwitch replaces PhotoLab library filter chips.

**P2 — editor depth**
8. RulerScrubber for Straighten, perspective and crop angle.
9. Crop mode: 3 × 3 grid overlay + ratio icon row (Square default) under a
   "Adjustment | Ratio & Crop" switch.
10. Combined FilmstripAudioStrip in the trim sheet.
11. Timeline chrome migration from `AppTheme.surface/border` to `StudioColors`
    (`timeline_panel.dart:286-289, 754-762`), keeping the existing lane tokens.

**P3 — breadth and polish**
12. Templates and Settings adoption.
13. Toast error variant + haptics on the ruler.
14. Screenshot harness coverage for each new component, extending
    `test/screenshots/ui_capture_test.dart` at 393 × 852 as documented in
    `docs/UI_DESIGN_SYSTEM.md` §6.

Each phase must keep `flutter analyze` clean and update `docs/UI_DESIGN_SYSTEM.md` with
what was actually implemented. A component is only marked ✅ here after it ships.
