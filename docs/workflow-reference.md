# BIDSwiz workflow reference

Return to the [BIDSwiz overview and quick start](../README.md).

## Interactive review

1. Use the protocol menu → **Import configuration…** to load a BIDSwiz or dcm2bids JSON (including JSON stored in a .txt file), or start with an empty protocol.
2. Drop a DICOM folder, multiple folders, `.zip`, `.tar`, `.tgz`, or `.tar.gz` into the window. The file chooser also works. A new import replaces the current review and opens **Review series**. Use **Back** and **Next** or press **⌘** and the number shown on a step.
3. In **Review series**, complete assignments are included by default. Command-click or Shift-click to select multiple rows. To rename them together, choose a shared filename field, enter its new label, and press **Return** or click **Apply to … scans**. For example, setting **dir** to **blip** gives the selected filenames `dir-blip`. **Exclude** or Delete keeps the selected rows visible and removes them from export. Select excluded rows to restore their default decisions. Blue marks show the affected scans while you edit a rule. Press **Return** in a rule field to apply the current rule to the matching scans.
4. In **Physiology**, check any supplementary waveforms or add recordings, assign their matching BOLD runs, and confirm their timing. The tab appears automatically for studies with recordings. To add files later, choose **Add physiology…** in Review and drop them in the Physiology tab. To keep the tab visible for every study, enable **Always show the Physiology tab** in BIDSwiz Settings.
5. In **Associations**, automatic matching pairs an included reverse-blip acquisition with included functional or diffusion runs in the same study when the scanner descriptions match after removing blip and direction labels. Available phase-encoding metadata must agree with the reversal. New protocols use one estimate per matching echo. Each blip links to the BOLD or diffusion files with the same echo index. Select **Share one estimate across echoes** when all echoes use the same correction. Older BIDSwiz protocols without a saved preference default to **Match corresponding echoes**. Ambiguous cases can be linked manually. Saved recipes and one-time associations take precedence. Select an association to highlight its correction sources and targets. Press **Delete** to remove the selected link. Automatic links are dismissed for this import. Deleting a protocol recipe edits the active configuration.
6. Use the eye beside a scan in **Review series** or **Output** to see the X, Y and Z center slices of its first volume. Previews read the NIfTI cached at import. The info button beside each filename in **Output** explains the planned filename against your selected MRI filename schema. Choose a destination in **Output**. Valid participant and session labels apply immediately. Edit them directly, or leave the session empty. Suggestions use unused numeric participant labels; **Next session** checks the selected participant's existing sessions. These suggestions never establish identity.
7. Click **Finalize BIDS export**. All unresolved series must first be mapped, explicitly included where appropriate, or excluded. Repeated assignments receive unused run numbers automatically. Export maintains one row per subject in `participants.tsv`, preserving existing rows and filling custom columns with `n/a` for new subjects.
8. **Save configuration…** offers BIDSwiz JSON, dcm2bids 3.x JSON, and a HeuDiConv Python heuristic. Both external files include an example command. Select **Save a companion script** for a runnable Python 3 or zsh example. Python 3 is the default language when the option is enabled. The native format retains minimum-volume expectations, sidecar overrides, association recipes, and the default destination. Manual exclusions, study assignments and per-series overrides are not stored in that configuration.

The gear button opens protocol configuration settings, including rules without current matches. Open **BIDSwiz → Settings…** (**⌘,**) to choose the dcm2niix executable and target BIDS version. BIDS 1.11.2 (default) and 1.10.0 MRI filename rules ship with the app and work offline. Select the dataset’s declared version when adding scans to an existing dataset. **Official schema JSON** opens the upstream download for the selected release. The MRI tables shipped in `BIDSwiz/Resources` can be reproduced from that JSON with `python3 scripts/extract-filename-schema.py schema.json`.

**dcm2niix** converts the whole selection once into a local review cache. For a single DICOM folder, dcm2niix reads the files in place. A single archive is extracted first. Multiple selections, folders beyond the converter’s search depth, and trees requiring file filtering use temporary staging. Each MR image gets a review row, including separate echoes or image parts. BIDSwiz reads its volume count from the NIfTI header. Export publishes the included images with their assigned names, sidecars, and applicable gradients.

Automatic discovery uses the app’s PATH in order, then `/opt/homebrew/bin` and `/usr/local/bin` for Finder launches. A custom selection is saved on this Mac across protocols; **Use automatic discovery** restores the default. Settings shows the resolved path and offers **Check version**. The Output panel shows when the reviewed images are ready for export.

**Guided review:** orange review messages explain what is missing and offer a button to reach the relevant control; their question-mark bubbles show the same instructions. Changing a match header copies that header's value from the selected series; a missing header clears the value and explains the absence. Configuration Settings remains a manual editor when there is no selected-series context.

**Progress:** discovery and archive extraction show an activity indicator; bulk import shows progress from dcm2niix. Export shows included series completed/total. Staging, sidecar checks and output publication have their own status. If the converter has not reported a fraction, its indicator remains indeterminate; there is no simulated progress or time estimate.

**MRI suggestions:** MPRAGE/SPGR/T1/T1w → anatomical T1w; T2/T2w → anatomical T2w; FLAIR → FLAIR; BOLD/fMRI/rest → functional bold; DWI/DTI/diffusion → dwi; explicit blip/TOPUP/PEPOLAR or named spin-echo EPI with a direction → fmap/epi. T2*/T2star is a BOLD candidate requiring review; anatomical T2starw remains a manual option. Generic GRE fieldmap labels require choosing a subtype. AP/PA alone does not establish a fieldmap, and derived ADC/FA maps are suggested for exclusion. Tasks are inferred only from an explicit `task-...` or rest label; otherwise fill them in. A complete suggestion is included automatically. Missing required labels and conflicting assignments appear in review. Applying a suggestion creates an exact-header rule that can be edited and saved.

## Physiology and eye tracking

BIDSwiz detects FMRIF `ECG_…_scan_….1D` and `Resp_…_scan_….1D` waveforms during DICOM import. It matches the scan number and date to a unique neighboring scanner report, then uses its study and series UIDs to identify the acquisition. In **Physiology**, enable export and review the timing. The FMRIF preset is 50 Hz. Enter the verified start time in seconds relative to the first saved BOLD volume. The protocol stores the common timing. Expand a recording to override its timing or assign its run for this import.

Drop files into the Physiology tab or click **Choose recordings…**. BIDSwiz also accepts BIDS `*_physio.tsv.gz` files with sibling JSON sidecars, including eye-tracking recordings. Choose the corresponding BOLD acquisition for these pairs. The sidecar supplies their own timing, columns, and device metadata. Native eye-tracker formats such as EDF need conversion to a BIDS recording pair first.

The native export writes a headerless compressed TSV and JSON for each channel or supplied recording. Filenames follow the final BOLD entities, with one recording shared by all echoes of an acquisition. Use distinct acquisition or run labels if multiple BOLD acquisitions would inherit the same recording. Physiology conversion is available in BIDSwiz interactive and batch exports. [BIDS physiological recordings](https://bids-specification.readthedocs.io/en/stable/modality-specific-files/physiological-recordings.html)

## Batch conversion

Open **File → Batch conversion…** (hold Command and press **b**) or **Batch…** in the top bar. Choose a saved BIDSwiz configuration and a dataset destination, then add one DICOM study folder per row. Enter participant and optional session labels and click **Run batch**. Each row uses the app’s selected dcm2niix and BIDS version. Unmatched series are skipped. A study requiring review reports the problem in its row and the queue continues. Retrying the queue skips completed rows. The per-study conversion report lists the exported files.

## Image reading

BIDSwiz uses dcm2niix JSON sidecars for scanner metadata. Its Swift NIfTI-1 reader adapts afni_swift under the BIDSwiz government-work notice. Import reads the first 348 decompressed bytes to count volumes. A preview streams scalar voxels from the first volume, applies the NIfTI scaling, and displays the center planes at their voxel spacing.

BIDSwiz imports ZIP, tar, and gzip-compressed tar archives with macOS `/usr/bin/tar`. BIDSwiz takes a private snapshot of the selected archive so it can check its contents and extract from the same data. This uses a filesystem clone where available and a compressed-file copy elsewhere. The importer writes regular files into a private staging directory and limits each import to 100 GiB of expanded data and 300,000 archive entries across all selected archives. See the [third-party notices](../THIRD_PARTY_NOTICES.md) for the shipped dependencies and attributions.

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

**Match scans** compares headers using `equals`, `glob`, or `contains`. Choose **All conditions (AND)** or **Any condition (OR)**. Older protocols use AND. **Name files** controls the BIDS datatype, suffix, and filename labels. The segmented control stays visible while the inspector scrolls. Complete suggestions apply when no rule matches. Conflicting rules or incomplete assignments require review. A rule entity may use `*` to resolve a label for each matched image. BIDSwiz uses explicit scanner labels, echo indices, image components, and available sidecar metadata. Default filenames omit the component for magnitude-only scans and include direction on EPI fieldmaps or to distinguish otherwise matching functional or diffusion scans. Complex components retain their labels. Explicit configuration labels and requested wildcards take precedence. Repeated multi-echo acquisitions share a run number across echoes. BOLD filenames use `echo-1`, `echo-2`, etc. For EPI fieldmaps and diffusion images, BIDSwiz distinguishes echoes in the acquisition label (for example `acq-meEcho2`). A rule can set `minimumVolumes`; unknown or below-minimum counts require review until explicitly included or excluded. Header timing values are DICOM values (typically milliseconds), whereas `sidecarOverrides` must use BIDS units (seconds where specified).

Indexed fields: ProtocolName, SeriesDescription, ImageType (backslash-separated), Modality, Manufacturer, SequenceName, ScanningSequence, SequenceVariant, MRAcquisitionType, EchoTime, RepetitionTime, FlipAngle, EchoNumbers, SeriesNumber, Rows, Columns, InPlanePhaseEncodingDirection, PhaseEncodingDirection, ComplexImageComponent, TaskName and ContrastBolusAgent. Available fields depend on the scan and its converted sidecar. Prefer stable protocol fields over SeriesNumber for reusable rules.

dcm2bids import supports direct string criteria for ProtocolName, SeriesDescription, Modality, Manufacturer, SequenceName, MRAcquisitionType and PhaseEncodingDirection, numeric EchoNumber criteria, the metadata-derived echo entity, plus datatype, suffix, custom entities and ordinary sidecar changes. **It is a migration, not full compatibility**: dcm2bids matches converted JSON, while BIDSwiz matches its supported DICOM fields. BIDSwiz maps available sidecar fields to that vocabulary and converts timing values to milliseconds for matching. Unsupported criteria, options and relationship fields disable affected rules and list the required repairs. Rewrite them before acknowledging migration issues in the editor. The external formats support OR alternatives on the same header, except floating-point comparisons. Use the BIDSwiz format for OR across different headers. When exporting to dcm2bids, BIDSwiz writes finalized include rules as descriptions, exact echo labels from metadata or matching EchoNumber criteria, and B0 associations using description IDs. Saved recipes and active automatic blip matches between exported mappings are included. dcm2bids resolves these IDs to the actual filenames for each participant/session. Its JSON stores literal B0 identifiers. The optional dcm2bids companion script uses Python 3 to create a temporary config for each labeled session. It appends the session suffix (for example, `_ses-02`) to each `B0FieldIdentifier` and matching `B0FieldSource`. Pass either `02` or `ses-02` as the last argument. A direct dcm2bids invocation uses the literal identifiers from the saved JSON. BIDSwiz checks the observed study for mappings that would link unrelated scans. The JSON carries the observed protocol relationships, so review the links again if the acquisition protocol changes. Exported descriptions keep the conditions from Match scans. When matching scans need different filenames or blip links, BIDSwiz adds only the sidecar criteria needed to distinguish them, such as EchoNumber. Run the exported config with `dcm2bids -d DICOMS -p 001 -s 01 -c protocol.dcm2bids.json -o OUTPUT`. Leave `--auto_extract_entities` off because the export supplies the labels. Temporary dcm2niix basenames use series numbers and UIDs to handle scanner names containing brackets. Repeats use dcm2bids run allocation. When observed repeats have different echo sets, BIDSwiz reports that dcm2bids could assign different run numbers to echoes from the same acquisition. The HeuDiConv export groups those echoes by acquisition. Current-import associations, manual decisions, default guesses, and disabled rules are outside this reusable mapping. dcm2bids skips unmatched scans. Keep the BIDSwiz file for editing. Volume-count checks and untranslatable criteria produce a rule-specific export error.

The HeuDiConv heuristic selects scans using the conditions from Match scans. It reads echo numbers from each converted acquisition for naming and linking, including previously unseen echoes. Other filename variants may use sidecar fields to resolve their labels. HeuDiConv runs dcm2niix on each DICOM series. The heuristic matches the resulting sidecars, assigns run numbers across echo siblings, and writes saved B0 recipes and enabled automatic blip links after it has seen every series. Use one unpacked study per invocation. Keep the archived copy outside the input folder. HeuDiConv stores its conversion tables in the output dataset’s hidden `.heudiconv` directory. Use a fresh participant/session for each conversion. The heuristic stops on a filename collision.

Both external formats take a DICOM directory, participant label, optional session label, and dataset directory. The dcm2bids JSON stores its example in `_bidswiz_usage`. The HeuDiConv file has the example in a Python comment. Replace the paths and labels in that command, or select **Save a companion script**. Python 3 is selected by default. You can also choose zsh. The Python script can be run directly or with `python3`.

```zsh
./rest.heudiconv.command.py "/path/to/unpacked study" 002 "/path/to/bids" 01
./rest.dcm2bids.command.py "/path/to/unpacked study" 002 "/path/to/bids" 01
```

Choose the script for the converter you want to run. Omit the last argument for a sessionless export. Both scripts accept `02` or `ses-02` and use the config beside them. The HeuDiConv heuristic adds the session to its B0 identifiers when writing sidecars, including when invoked directly with `-ss 02`. BIDSwiz also scopes its own B0 identifiers to the assigned session.

For example, in a dcm2bids script export, an echo-2 blip could have `B0FieldIdentifier: bidswizB02_ses-02`. Its echo-2 BOLD target carries the same value in `B0FieldSource`, and the blip’s `IntendedFor` names that BOLD NIfTI in `ses-02/func/`. An independent correction in session 1 has a different identifier even when testing with the same DICOMs. Both converters need dcm2niix on `PATH`. [HeuDiConv heuristics](https://heudiconv.readthedocs.io/en/latest/heuristics.html).

The older `docs/rest-protocol.example.bidswiz.json` remains a design proposal, not a v1 executable configuration.

## Current boundaries

- Review the assignments of split outputs such as echoes or complex components individually. Volume counts come from the converted NIfTI headers.
- B0 associations only. SBRef pairing, multipart DWI, events import, interactive conversion cancellation, and saved review workspaces are not implemented yet. Closing the app loses current review decisions; save the reusable configuration before closing.
- MRI datatype/suffix options are deliberately limited in the editor. Conversion writes `.nii.gz` (or `.nii` if returned by the converter), JSON and DWI bval/bvec files. It checks selected required MRI metadata but **does not run the full BIDS validator**. Task events and defacing require separate tools.
- Export stages included images for publication. Conversion failures do not publish partial scan output; publication refuses collisions and rolls back files created by that attempt. A crash/power loss during publication is not a transactional guarantee. Conversion reports live under `code/bidswiz/` and include the configuration, output names, and excluded-series count. Bulk import warnings appear in the import report.
- Everything runs locally. dcm2niix is invoked with anonymized JSON enabled, but complete de-identification is not guaranteed. Source paths, DICOM identifiers and local metadata are present in memory and archive caches. Review caches live under `~/Library/Caches/BIDSwiz/Imports`. BIDSwiz releases a review cache when its import is replaced. Export stages files in a hidden `.bidswiz-staging-<UUID>` folder inside the selected output directory and removes it after export. A normal quit stops an active import and lets an active export finish before cleanup. After a crash or Force Quit, the temporary files remain available for inspection through the next launch. On a clean quit with no other BIDSwiz instance running, the app clears leftover import caches and any export staging they record. If an output volume is offline, a small receipt remains for a later clean quit.
- Archives reject traversal, links, special files, and more than 100 GiB / 300,000 entries. Archives inside archives are not recursively expanded.

See the [design history](product-plan.md). The implementation boundaries above describe what can be tested now.

