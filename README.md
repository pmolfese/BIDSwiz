<p align="center">
  <img src="BIDSwiz/Assets.xcassets/AppIcon.appiconset/icon-256.png" width="112" height="112" alt="BIDSwiz app icon">
</p>

# BIDSwiz

Turn MRI DICOMs into a BIDS dataset you can inspect before writing to your study directory. Drop a local scan session into BIDSwiz or [import from XNAT](#import-from-xnat). Check what each series will be called and save the rules for the next participant. If your lab already uses **dcm2bids** or **HeuDiConv**, you can take those rules with you.

**[Download BIDSwiz v0.3.0 for macOS (ZIP)](https://github.com/pmolfese/BIDSwiz/releases/download/v0.3.0/BIDSwiz_030.zip)** · [All releases and release notes](https://github.com/pmolfese/BIDSwiz/releases)

**Illustrated manual** · Open [docs/index.html](docs/index.html) in a browser from a local checkout. The guide follows one session from import through BIDS export and batch conversion. It also documents XNAT browsing, search, and import.

![Review series with an arrow from the reverse-blip fieldmap to the resting-state run and a shared task label for its three echoes](docs/images/review.png)

*Meet the Cedar Rest Pilot, a fictional study used throughout this tour. All study labels, scan descriptions, and paths are synthetic. Only the three center slices in the scan preview come from an example EPI.*

## Try it on your Mac

You’ll need **macOS 14 or later** and a local installation of **dcm2niix** for DICOM conversion. Unzip the download and open BIDSwiz.

In BIDSwiz 0.2.0 and later, choose **BIDSwiz → Check for Updates…** to check GitHub for a newer release. Choose **Open Release Page** to download it.
To check each time BIDSwiz opens, turn on launch checks in **Settings → General**. Launch checks show an alert only when a newer release is available.

Press **⌘,** to open Settings. Choose **General** or **Saved Protocols** in the sidebar, or select **XNAT**, **Defacer**, or **Quick Look** under **Plug-ins**. Settings remembers the last pane you opened.

In Finder, select a `.nii` or `.nii.gz` file and press **Space** to preview the axial, coronal, and sagittal center slices and header details. For 4D files, BIDSwiz shows the first volume. On first launch, BIDSwiz enables its Quick Look extension unless another registered provider already supports NIfTI. Change this in **Settings → Plug-ins → Quick Look**. The switch controls only BIDSwiz’s extension. If you enable several providers, macOS decides which one to use.

Drop a DICOM folder into **Import**. BIDSwiz looks for `dcm2niix` on the app’s PATH, then in the usual Homebrew locations. If neither search finds it, BIDSwiz looks for AFNI’s `dcm2niix_afni` on the app’s PATH. If you keep the converter elsewhere, select the executable in **BIDSwiz → Settings**. You can start with an empty protocol or load an existing BIDSwiz or supported dcm2bids configuration.

### Build from source

Install Xcode or the macOS Command Line Tools, then run the commands below. The build script signs the app locally.

```sh
git clone https://github.com/pmolfese/BIDSwiz.git
cd BIDSwiz
./scripts/build.sh
open .build/BIDSwiz.app
```

## Deface T1w images on export

To enable defacing, turn on **Settings → Plug-ins → Defacer → Deface T1w images on export**. This experimental option applies to included `anat/T1w` images in local and XNAT conversions and batches. It runs in Swift on your Mac. The default is off.

**Keep `sourcedata/pre-deface/` private.** The usual `anat/` path contains the defaced image. The same dataset also contains the unmodified image, scanner JSON and review PNGs under `sourcedata/pre-deface/`. Exclude that folder from any shared copy. [Review each result](docs/workflow-reference.md#defacer) for residual facial features and brain tissue loss, and check the metadata separately.

## Import from XNAT

BIDSwiz includes XNAT as a source in **Import** and **Batch**. Browse the MR sessions you can access, choose the ones you need and send them straight to the same review workflow as local files.

![XNAT session browser with a scanner search across projects and filters on Project and Scanned](docs/images/xnat-header-filters.png)

1. **Connect once.** In **Settings → Plug-ins → XNAT → Add server…**, enter the HTTPS address and your XNAT credentials. BIDSwiz uses the password once to request an alias token. You can also supply a token directly. **Keep me signed in on this Mac** stores the token in Keychain. The [read-only shield](docs/workflow-reference.md#read-only-access) means BIDSwiz blocks uploads, edits and deletion of study data.
2. **Find recent sessions.** Choose **Import → XNAT** and pick a project, or search **All projects** by exact scanner ID. The default search requests the last 30 days by **Date added**, so a scan acquired last month and uploaded today still appears. Choose **Scan date** to search by acquisition instead.
3. **Arrange the results.** Choose **Columns** to show fields such as coil and field strength. Drag headers to rearrange them. Click **Project**, then Option-click **Scanned** for the [newest scans within each project](docs/images/xnat-sort.png). Use a funnel to filter a column, hover to check the filter and right-click to clear it.
4. **Save your view.** Use **Save search…** to remember the scope, reusable filters, column layout and each sort field’s priority and direction. Make a search the default for that account to open it with fresh results each time.
5. **[Pick individual scans](docs/images/xnat-scans.png).** Expand a session with the chevron beside **Use**. Check only the scans you need, or check the session for all scans. The count beside the session shows how many you’ve selected. Browsing scans only requests metadata.
6. **Download first.** Choose **Download selected…** and pick a folder to save verified DICOM ZIPs without conversion or Review. This includes checked sessions hidden by filters and respects individual scan choices and catalog subsets. Each download gets a new folder with one ZIP per scan and an `index.json` mapping files to session and scan IDs. Progress and cancellation are available; incomplete downloads are removed. When downloading finishes, BIDSwiz opens **Downloaded** with the new sessions selected.
7. **Return to downloaded sessions.** Open **Import → Downloaded** to scan the configured XNAT download folder. Select one session and choose **Open in Review**, or select several and choose **Add to Batch**. Each batch row contains all scans from one session. Use **Choose folder…** to change the shared download location, **Refresh** to rescan, or **Show in Finder** to locate a session. Missing ZIPs are flagged and cannot be imported. Older flat ZIP downloads are listed by folder name.
8. **Download and review.** Choose **Download & review** for one session or **Add to Batch…** for several. Have a scan-level catalog? Choose **Open .xcat…**. BIDSwiz verifies one DICOM ZIP per scan and removes temporary files after conversion. To retain the ZIPs, enable **Keep DICOM ZIPs after conversion** in Plug-ins and choose an approved folder. The default is `~/Downloads/BIDSwiz`.

**Parallel downloads and speed.** **Simultaneous sessions** defaults to **2** and can be set from **1–6** in the XNAT browser or Plug-in Settings. Each session downloads its own scans in order. The progress sheet shows individual session progress and a combined **MB/s** reading based on received ZIP bytes over approximately five seconds. This measures transfer throughput, includes bytes received again on retries, and falls to zero during a sustained stall; extraction and verification are separate. More simultaneous sessions may help when the server and connection have capacity, but do not guarantee a proportional speedup.

**Optional disk-space check.** **Check download size** is off by default. Turn it on in the XNAT browser or **Settings → Plug-ins → XNAT** to list DICOM sizes and estimate working space before downloading. It uses macOS’s capacity for important downloads, including reclaimable storage, with a raw-free-space fallback. The estimate accounts for retained ZIPs, verification files and temporary archives for the configured number of simultaneous sessions, modest ZIP overhead, and a 512 MiB reserve. Missing sizes stop the optional check; with the option off, downloading proceeds without size estimation or capacity queries and still verifies each scan. The check applies to **Download selected…**; Review and Batch are unchanged.

**Browsing large projects.** BIDSwiz asks XNAT for the requested date range and reuses the rows it already has when you narrow that range. Sorting and filtering loaded values happen on your Mac. If the server cannot reliably filter by upload date, BIDSwiz checks the full history so late uploads are included. [Explore saved searches and session fields](docs/workflow-reference.md#saved-searches-and-session-fields) or [check a slow listing or download](docs/workflow-reference.md#troubleshoot-xnat-listings).

## From the scanner to a dataset

**Import once.** Drop a study folder or a ZIP, tar, or tgz archive. For a typical single folder, dcm2niix reads the DICOMs in place. BIDSwiz keeps the converted images in a local review cache, ready for previews and export.

Main-window errors open a separate **Activity log** window with selectable text, Copy, and Save controls. Reopen it from **File → Activity log…**. It keeps the latest 10 reports until cleared or the app quits; converter diagnostics retain up to the last 8 MiB and indicate when earlier output was omitted. Failed conversions remain blocked rather than importing partial output.


<details>
<summary>See the Import panel</summary>

![Import panel with a drop area for DICOM folders or archives and a file chooser](docs/images/import.png)

</details>

**Review what you acquired.** Each row shows a series, its volume count, and its inclusion status. Select an echo group to edit its shared filename labels. In **Match scans**, one rule can pick up every echo of a resting-state run. In **Name files**, give the run a task label such as `rest`. BIDSwiz keeps the echoes distinct. Choose **Exclude** in the rule to exclude matching scans. For a one-time exclusion, select one or more rows and right-click **Exclude series** or press Delete. The rows stay in the list.

Click the **eye** beside a series to see the center of its first volume in three planes. Use the eye on an echo group to compare its echoes side by side.

<img src="docs/images/scan-preview.png" width="550" alt="Native scan preview with three grayscale EPI center slices in the X, Y, and Z voxel directions">

**Bring the recordings along.** The optional **Physiology** step picks up supported GE ECG and respiration `.1D` files in the DICOM folder. Or choose **Add physiology…** in Review and drop in recordings later, including BIDS-formatted eye tracking. Detected recordings are selected for export by default. Select a recording to check its acquisition, start time, and output filename. Use **Override run assignment…** to choose any imported acquisition. BIDSwiz uses its Review labels and assigns distinct run numbers automatically when needed. BIDSwiz reads the rate from a BIDS sidecar or estimates it from the sample count and scan duration. You can override the rate and trim samples from either end. One recording can accompany all echoes of that run.

![Physiology showing the cardiac and respiratory recordings linked to the three-echo run, with controls for acquisition and start offset](docs/images/physiology.png)

**Check the blip pairing.** In **Review series**, connect the rings beside a fieldmap and its target run. An arrow shows which run the fieldmap corrects. In **Fieldmap associations**, read each row from its correction source to its target scan. Expand a target run to inspect the individual pairings. A three-echo run can show three rows under one heading. Collapsing the run leaves every link intact. Use the pencil to change either scan or echo, then choose **Save** to apply the correction to this import. Matching echoes is the default for multi-echo runs. If your protocol uses a single estimate across echoes, choose that option here.

![Fieldmap associations grouped by target run, with a pencil beside each source and target echo pairing](docs/images/associations.png)

**See the filenames before export.** Set the participant and optional session in **Output**. Check paths such as `sub-017_ses-01_task-rest_echo-2_bold.nii.gz`, or click the info button to see how a name follows the selected BIDS schema. **Finalize BIDS export** writes the included images, sidecars, and selected recordings. A second visit for the same participant keeps their existing row and custom columns in `participants.tsv`.

<details>
<summary>See the Output panel</summary>

![Output for participant 017, session 01, showing two recordings selected for export and the planned NIfTI filenames](docs/images/output.png)

</details>

## Keep the protocol. Choose the converter.

After review, choose a format from **Save configuration…**. The save dialog opens with the matching filename extension.

| Format | Use it for |
| --- | --- |
| **BIDSwiz** · `.bidswiz.json` | Reopen the editable protocol or batch-convert the next set of participants. Keeps review settings, association recipes, and protocol-level physiology timing. |
| **dcm2bids 3.x** · `.dcm2bids.json` | Run your MRI mappings with dcm2bids. The export carries supported match criteria and blip links, including active automatic matches. The optional companion script scopes B0 identifiers to each session. |
| **HeuDiConv** · `.py` | Run the MRI protocol as a Python heuristic. It groups echoes by acquisition, names them from the converted images, and writes the corresponding B0 links. |

<img src="docs/images/export-formats.png" width="552" alt="Save configuration controls with dcm2bids selected and an optional Python 3 companion script enabled">

Both external formats include an example command. Enable **Save a companion script** for a runnable Python 3 or zsh file. Keep a native BIDSwiz copy for future edits. The [workflow reference](docs/workflow-reference.md#configuration-format-v1) covers supported criteria and differences between converters.

**Ready for the rest of the study?** Press **⌘B** or choose **File → Batch conversion…**. Pick the saved BIDSwiz protocol, add one study folder per row, set participant and session labels, and run the queue. If one study needs attention, its row reports the issue and the queue continues.

<details>
<summary>See the batch window</summary>

![Batch window set up to run one Cedar Rest protocol on three fictional participants](docs/images/batch.png)

</details>

## Details for your lab

- All conversion happens on your Mac. The [workflow reference](docs/workflow-reference.md) covers cache cleanup, archive handling, scanner metadata, and de-identification considerations.
- The app bundles MRI filename rules for **BIDS 1.11.2** and **1.10.0**. Choose the version in Settings. Use the full BIDS Validator separately when validating a dataset.
- In Xcode, select the **BIDSwiz** scheme and **My Mac**, then press **⌘U** to test converter discovery, Review guidance, rule matching, run allocation, multi-echo naming, and automatic blip association. The suite also covers participant and session label validation, archive extraction, dcm2bids configuration generation, protocol save, reload and migration, physiology timing and assignment, NIfTI previews, diffusion gradients, BOLD timing, fieldmap links, and GRE fieldmaps. A smoke test also imports one synthetic MR series with dcm2niix. It skips when the converter is unavailable. To test a specific installation, set `BIDSWIZ_DCM2NIIX` to its executable path in the scheme’s test environment.
- The Xcode suite includes [XNAT read-only enforcement tests](BIDSwizTests/XNATReadOnlyTests.swift). They check that blocked requests never reach the transport. The [plug-in tests](BIDSwizTests/XNATTests.swift) exercise the allowed operations against a simulated server. Both run without XNAT credentials.
- Run `./scripts/test-native.sh` from the checkout for the native regression suite, including real DICOM conversion when a converter is available. Add `--ui` for window and keyboard tests in a logged-in macOS session.
- BIDSwiz’s original code carries P. Molfese’s NIH government-work notice. See the [license](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md).

## Source layout

- [App](BIDSwiz/App) contains the app entry point, window state, batch queue, and quit handling.
- [BIDSwizQuickLook](BIDSwizQuickLook) contains the Finder preview extension and NIfTI reader adapted from EVA.
- [UI](BIDSwiz/UI) contains the SwiftUI screens and AppKit controls.
- [Shared](BIDSwiz/Shared) contains archive handling, temporary-file management, and BIDS participant-table updates.
- [Modalities/MRI](BIDSwiz/Modalities/MRI) contains the MRI workflow and its models, with subfolders for import, review, export, and resources. Add future modalities alongside `MRI`.

Downloaded sessions can be expanded to show individual scans. New downloads save scan descriptions, types, and quality labels in `index.json` alongside the ZIPs for offline browsing. Older downloads remain readable and display their saved scan IDs.

In Downloaded, check individual scans in the expanded rows or session inspector. Open in Review and Add to Batch use only those checked scans; clearing all scans disables those actions. The selection does not change saved ZIPs or `index.json`.
