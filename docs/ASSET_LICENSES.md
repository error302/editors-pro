# Editors Pro — Asset Licences

**Status** Manifest of bundled creative assets and their redistribution rights.

## Rules

- Every bundled asset must permit the intended commercial redistribution.
- Record source, author, licence, attribution and redistribution permission.
- Do not bundle proprietary effects, LUTs or fonts from CapCut, Adobe or other
  commercial products.
- Third-party LUT assets are user-imported, never redistributed by the app.

## Current assets

| Asset | Type | Origin | Licence | Redistribution |
| --- | --- | --- | --- | --- |
| Effects, filters, looks | Code | Original Editos Pro Rust implementation | Project licence | Yes (as code) |
| Colour presets | Code | Original parameter recipes over own filters | Project licence | Yes (as code) |
| FFmpeg Android libraries | Binary | Built from pinned FFmpeg source, LGPL profile | LGPL 2.1+ | Follow LGPL (source + notices in release) |
| Fonts | Font | Existing project assets | See pubspec / third-party notices | Verify before store submission |

## Pending

- Confirm the bundled font licences before any store submission.
- Add a row for every future procedural texture, shader, sound or LUT shipped
  with the app.
