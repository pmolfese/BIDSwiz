# BIDSwiz

A native SwiftUI macOS development app for reviewing MRI DICOM series and converting the included acquisitions to BIDS with an installed `dcm2niix`.

## Run this build

The built app is at **`.build/BIDSwiz.app`**. Open it in Finder, or run:

```sh
open .build/BIDSwiz.app
```

1. Use the protocol menu → **Import configuration…** to load a BIDSwiz or dcm2bids JSON, or start with an empty protocol.
2. Drop a DICOM folder, multiple folders, `.zip`, `.tgz`, or `.tar.gz` into the window. The file chooser also works. A new import replaces the current review.
3. In **Review series**, select an acquisition. Unmatched scans show a suggested MRI role with the header evidence behind it. Review/edit the proposed rule in the right inspector, then **Apply rule…**. Separate Include/Exclude buttons affect only this acquisition. A secondary assignment override changes only its BIDS entities.
4. Use **Associations** for B0 correction sources/targets. Save a rule-based recipe for future imports, or make a one-time association. Saved recipes apply to all matching included targets within each study.
5. Choose a destination in **Output**. Review and confirm participant/session labels. Suggestions use unused numeric participant labels; **Next session** checks the selected participant's existing sessions. These suggestions never establish identity.
6. Click **Convert To BIDS**. All unresolved series must first be mapped, explicitly included where appropriate, or excluded. Repeated assignments receive unused run numbers automatically; existing files are preserved.
7. **Save configuration…** saves reusable rules, minimum-volume expectations, sidecar overrides, association recipes, and an optional default destination. Manual exclusions, study assignments and per-series overrides are not stored in that configuration.

The gear button opens protocol configuration settings, including rules without current matches. Open **BIDSwiz → Settings…** (**⌘,**) to select the dcm2niix executable. Automatic discovery uses the app’s PATH in order, then `/opt/homebrew/bin` and `/usr/local/bin` for Finder launches. A custom selection is saved on this Mac across protocols; **Use automatic discovery** restores the default. Settings shows the resolved path and offers **Check version**. Review output also shows the selected converter and a Settings shortcut.

**Guided review:** orange review messages explain what is missing and offer a button to reach the relevant control; their question-mark bubbles show the same instructions. Clicking Include records the acquisition decision, then scrolls and focuses the first unresolved assignment field (or Apply Rule if the draft is complete). It does not silently apply a reusable rule. Changing a match header copies that header's value from the selected series; a missing header clears the value and explains the absence. Configuration Settings remains a manual editor when there is no selected-series context.

**Progress:** discovery and archive extraction show an activity indicator; once files are enumerated, header reading shows files processed/total and MR series found. Conversion shows included series completed/total plus a separate current-series percentage from `dcm2niix --progress y`. Staging, sidecar checks and output publication have their own status. If the converter has not reported a fraction, its indicator remains indeterminate; there is no simulated progress or time estimate.

**MRI suggestions:** MPRAGE/SPGR/T1/T1w → anatomical T1w; T2/T2w → anatomical T2w; FLAIR → FLAIR; BOLD/fMRI/rest → functional bold; DWI/DTI/diffusion → dwi; explicit blip/TOPUP/PEPOLAR or named spin-echo EPI with a direction → fmap/epi. T2*/T2star is a BOLD candidate requiring review; anatomical T2starw remains a manual option. Generic GRE fieldmap labels require choosing a subtype. AP/PA alone does not establish a fieldmap, and derived ADC/FA maps are suggested for exclusion. Tasks are inferred only from an explicit `task-...` or rest label; otherwise fill them in. Suggestions never include a scan automatically. Applying a suggestion creates an exact-header rule that can be edited and saved.

## Build and test

Requirements for building: macOS 14+, Xcode, and CMake. The app itself has **no Python or Rust dependency**. Install/select `dcm2niix` for the final conversion, as before.

```sh
./scripts/build.sh
./scripts/test-native.sh
```

The build compiles the Swift application and a small archive bridge, statically links pinned libarchive 3.8.4, assembles `.build/BIDSwiz.app`, and ad-hoc signs it. The first build downloads libarchive and verifies its SHA-256. Subsequent builds use the cached static library. This produces a build for the host architecture; it is not a notarized universal distribution.

After `scripts/prepare-native.sh`, the Xcode project also builds for **My Mac**. App Sandbox is disabled for this development build so the app can invoke the selected converter and read selected folder trees. dcm2niix is not bundled or downloaded automatically.

Native tests generate synthetic DICOM files directly in Swift. They exercise header encodings, grouping, exclusions, archive safety, rules, run allocation, converter discovery, and actual dcm2niix conversion when an installation is found. Set `BIDSWIZ_DCM2NIIX` to another executable to run that integration check. The legacy Python backend, tests, and demo generator have been removed; the application and test suite do not require Python.

## Swift DICOM header reader

The app contains a focused Swift adaptation of dicom-rs 0.10.0's element decoding and sequence traversal, with its MIT notice retained. It reads selected top-level MRI headers and stops before pixel values. There is no DICOM C library, Rust library, or helper process in the import path.

Supported header encodings include explicit and implicit little-endian, explicit big-endian, and deflated explicit little-endian. Compressed-pixel files such as JPEG and RLE retain readable headers without requiring image codecs. Raw datasets without a Part 10 preamble are recognized for the supported uncompressed encodings. Unknown transfer syntaxes and malformed headers are reported in the import notices. Big-endian headers are read directly; a dcm2niix JSON fallback is not needed.

Deflated headers stream through macOS system zlib. ZIP/tar/gzip extraction uses bundled libarchive through a small C++ bridge. All rules, suggestions, study assignments, associations, conversion orchestration, and progress reporting are Swift.

`BIDSwiz/Native/ArchiveBridge.h` and `.cpp` contain only archive extraction. `BIDSwiz-Bridging-Header.h` exposes that interface and system zlib to Swift. `BIDSwiz/Resources/Licenses` contains the required dependency notices; generated files and caches belong under `.build`. The packaging script recreates the app's resource directory from current inputs on each build.

This is not a full port of dicom-rs and does not inherit its full conformance claims. It does not decode pixels, validate every DICOM tag, interpret vendor CSA/private fields, or infer enhanced multiframe volume counts. Character sets outside the implemented Foundation mappings leave undecodable values unknown and trigger review. See [third-party notices](THIRD_PARTY_NOTICES.md) for exact source provenance and limits.

## Automatic runs

Scans with the same participant, session, datatype, suffix and other entities receive distinct `run-01`, `run-02`, etc., ordered by series number and UID. T1w and T2w have separate run sequences. Distinct tasks, acquisitions, directions and echoes also remain separate. Repeated explicit run preferences are advanced automatically; unused explicit preferences are reserved. Existing `.nii`, `.nii.gz`, `.json`, `.bval`, and `.bvec` files reserve their numerical run regardless of zero-padding. An existing unnumbered acquisition reserves the first run.

Assigned runs appear in the review/output filenames. They belong to the current conversion plan and do not modify saved rules. Conversion reassesses the destination before staging and still refuses any file that appears during publication. Repeated series are different from conflicting rules: rules assigning different outcomes still require review. Rules that specify identical action, assignment (apart from run preference), minimum and sidecar overrides can match together.

New rules default to exact SeriesDescription matching, falling back to ProtocolName only when the description is missing. This avoids assigning every scan in a study through a shared ProtocolName. Existing configurations are not silently rewritten. A rule whose assignment disagrees with the naming suggestion shows an actionable review warning; Include can acknowledge an intentional assignment.

## Configuration format (v1)

```json
{
  "schemaVersion": 1,
  "name": "My MRI protocol",
  "defaultOutputDirectory": "~/Studies/MyStudy_BIDS",
  "rules": [{
    "id": "t1",
    "name": "T1 anatomy",
    "conditions": [{
      "field": "SeriesDescription",
      "operation": "equals",
      "value": "t1_mprage",
      "caseSensitive": true
    }],
    "action": "include",
    "output": {"datatype": "anat", "suffix": "T1w", "entities": {}},
    "sidecarOverrides": {},
    "blockedReasons": []
  }],
  "associationRules": []
}
```

Conditions are combined with AND; operations are `equals`, `glob`, and `contains`. No matching rule or conflicting matching rules requires review. A rule can set `minimumVolumes`; unknown or below-minimum counts require review until explicitly included or excluded. Header timing values are DICOM values (typically milliseconds), whereas `sidecarOverrides` must use BIDS units (seconds where specified).

Indexed fields: ProtocolName, SeriesDescription, ImageType (backslash-separated), Modality, Manufacturer, SequenceName, ScanningSequence, SequenceVariant, MRAcquisitionType, EchoTime, RepetitionTime, FlipAngle, EchoNumbers, SeriesNumber, Rows, Columns, and InPlanePhaseEncodingDirection. Prefer stable protocol fields over SeriesNumber for reusable rules.

dcm2bids import supports direct string criteria for ProtocolName, SeriesDescription, Modality, Manufacturer, SequenceName and MRAcquisitionType, plus datatype, suffix, custom entities and ordinary sidecar changes. **It is a migration, not full compatibility**: dcm2bids matches converted JSON, while this app matches DICOM headers. Unsupported criteria, options and relationship fields disable affected rules and list the required repairs. Rewrite them before acknowledging migration issues in the editor. HeuDiConv import is deferred. The older `docs/rest-protocol.example.bidswiz.json` remains a design proposal, not a v1 executable configuration.

## Current boundaries

- One NIfTI output per DICOM series. Multi-echo/complex series yielding multiple outputs stop the entire batch before publication. Mapping individual outputs is the next conversion milestone.
- Volume estimates currently use Siemens MOSAIC instances or TemporalPositionIdentifier. Ordinary slices and enhanced multiframe data can be indexed but may show **Unknown** volumes. File/frame counts never prove completeness; slice gaps and duplicate conflicting SOP contents are not exhaustively validated.
- B0 associations only. SBRef pairing, multipart DWI, events import, cancellation, and saved review workspaces are not implemented yet. Closing the app loses current review decisions; save the reusable configuration before closing.
- MRI datatype/suffix options are deliberately limited in the editor. Conversion writes `.nii.gz` (or `.nii` if returned by the converter), JSON and DWI bval/bvec files. It checks selected required MRI metadata but **does not run the full BIDS validator**. Task events and defacing require separate tools.
- Files are staged by included series. Conversion failures do not publish partial scan output; publication refuses collisions and rolls back files created by that attempt. A crash/power loss during publication is not a transactional guarantee. Conversion reports live under `code/bidswiz/` and include the configuration and dcm2niix logs.
- Everything runs locally. dcm2niix is invoked with anonymized JSON enabled, but complete de-identification is not guaranteed. Source paths, DICOM identifiers and local metadata are present in memory and archive caches. Archive caches live under `~/Library/Caches/BIDSwiz/Imports` and are not automatically purged in this build; they can be removed after closing the app.
- Archives reject traversal, links, special files, and more than 100 GiB / 300,000 entries. Archives inside archives are not recursively expanded.

Design history remains in `docs/product-plan.md`. The implementation boundaries above describe what can be tested now.

## License

BIDSwiz's original code carries P. Molfese's NIH government-work notice; see [LICENSE](LICENSE). Adapted dicom-rs code retains its MIT attribution, and libarchive retains its own notices. These are included in the app bundle. New original source files should use the same NIH header; adapted third-party source must also preserve its applicable attribution and license.
