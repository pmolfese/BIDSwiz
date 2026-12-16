# BIDSwiz application icon

`bidswiz-icon-master.png` is the approved original artwork, generated with the built-in imagegen tool on 2026-12-16. Its transparency is retained. `scripts/generate-icon.sh` uses macOS `sips` to derive the asset-catalog sizes and `iconutil` to package the ICNS; it does not change the design.

The Xcode target uses `BIDSwiz/Assets.xcassets/AppIcon.appiconset`. The command-line build embeds `.build/BIDSwiz.icns` and declares it in the app's Info.plist.

## Generation prompt

Use case: logo-brand. Asset type: finished macOS application icon for BIDSwiz, an MRI DICOM-to-BIDS organizer. Create one playful, polished icon: a large floppy cobalt-blue wizard hat perched on top of a compact stack of three softly rounded medical-image cards. The front card has a simple stylized brain silhouette in blue and cyan, recognizable as neuroimaging, not a detailed anatomical drawing. The hat is the dominant silhouette, with a curved tip, a rich darker-blue brim, and one small golden star. Friendly tactile 3D illustration, restrained soft shading, crisp edges, strong readability at small Dock sizes. Center the composition on a pale ice-blue rounded-square macOS icon tile with generous breathing room. Straight-on view, no perspective background scene. Transparent outside the rounded-square tile, no opaque outer canvas. Square 1024-by-1024 composition. No text, letters, watermark, surrounding UI, extra characters, or separate icon variants.
