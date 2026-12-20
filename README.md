<p align="center">
  <img src="BIDSwiz/Assets.xcassets/AppIcon.appiconset/icon-256.png" width="112" height="112" alt="BIDSwiz app icon">
</p>

# BIDSwiz

Turn a folder of MRI DICOMs into a BIDS dataset you can inspect before you write a single file to your study directory. Drop a scan session into BIDSwiz, check what each series will be called, and save the rules for the next participant. If your lab already uses **dcm2bids** or **HeuDiConv**, you can take those rules with you.

**[Download BIDSwiz v0.2.0 for macOS (ZIP)](https://github.com/pmolfese/BIDSwiz/releases/download/v0.2.0/BIDSwiz_020.zip)** · [All releases and release notes](https://github.com/pmolfese/BIDSwiz/releases)

![Review series with an arrow from the reverse-blip fieldmap to the resting-state run and a shared task label for its three echoes](docs/images/review.png)

*Meet the Cedar Rest Pilot, a fictional study used throughout this tour. All study labels, scan descriptions, and paths are synthetic. Only the three center slices in the scan preview come from an example EPI.*

## Try it on your Mac

You’ll need **macOS 14 or later** and a local installation of **dcm2niix** for DICOM conversion. Unzip the download and open BIDSwiz.

In BIDSwiz 0.2.0 and later, choose **BIDSwiz → Check for Updates…** to check GitHub for a newer release. Choose **Open Release Page** to download it.
To check each time BIDSwiz opens, enable **Automatically check for updates on launch** in **Settings → General**. Launch checks show an alert only when a newer release is available.

Drop a DICOM folder into **Import**. BIDSwiz looks for `dcm2niix` on the app’s PATH, then in the usual Homebrew locations. If neither search finds it, BIDSwiz looks for AFNI’s `dcm2niix_afni` on the app’s PATH. If you keep the converter elsewhere, select the executable in **BIDSwiz → Settings**. You can start with an empty protocol or load an existing BIDSwiz or supported dcm2bids configuration.

### Build from source

Install Xcode or the macOS Command Line Tools, then run the commands below. The build script signs the app locally.

```sh
git clone https://github.com/pmolfese/BIDSwiz.git
cd BIDSwiz
./scripts/build.sh
open .build/BIDSwiz.app
```

## From the scanner to a dataset

**XNAT in the development build.** In **BIDSwiz → Settings → Plug-ins**, add an HTTPS server and sign in with your XNAT username and password. BIDSwiz requests an alias token automatically. You can also enter a token from your XNAT account. Select **XNAT** in Import to browse projects or open a scan-level `.xcat` catalog. Download one MR session for review or send several to Batch. The [XNAT guide](docs/workflow-reference.md#xnat-import) covers optional Keychain storage, catalog compatibility, and retrying a transfer.

**Import once.** Drop a study folder or a ZIP, tar, or tgz archive. For a typical single folder, dcm2niix reads the DICOMs in place. BIDSwiz keeps the converted images in a local review cache, ready for previews and export.

<details>
<summary>See the Import panel</summary>

![Import panel with a drop area for DICOM folders or archives and a file chooser](docs/images/import.png)

</details>

**Review what you acquired.** Each row shows a series, its volume count, and its inclusion status. Select an echo group to edit its shared filename labels. In **Match scans**, one rule can pick up every echo of a resting-state run. In **Name files**, give the run a task label such as `rest`. BIDSwiz keeps the echoes distinct. Choose **Exclude** in the rule to exclude matching scans. For a one-time exclusion, select one or more rows and right-click **Exclude series** or press Delete. The rows stay in the list.

Click the **eye** beside a series to see the center of its first volume in three planes. Use the eye on an echo group to compare its echoes side by side.

<img src="docs/images/scan-preview.png" width="550" alt="Native scan preview with three grayscale EPI center slices in the X, Y, and Z voxel directions">

**Bring the recordings along.** The optional **Physiology** step picks up supported GE ECG and respiration `.1D` files in the DICOM folder. Or choose **Add physiology…** in Review and drop in recordings later, including BIDS-formatted eye tracking. Detected recordings are selected for export by default. Select a recording to check its acquisition, start time, and output filename. Use **Override run assignment…** to choose any imported acquisition. BIDSwiz uses its Review labels and assigns distinct run numbers automatically when needed. BIDSwiz reads the rate from a BIDS sidecar or estimates it from the sample count and scan duration. You can override the rate and trim samples from either end. One recording can accompany all echoes of that run.

![Physiology showing the cardiac and respiratory recordings linked to the three-echo run, with controls for acquisition and start offset](docs/images/physiology.png)

**Check the blip pairing.** In **Review series**, connect the rings beside a fieldmap and its target run. An arrow shows which run the fieldmap corrects. In **Fieldmap associations**, read each row from its correction source to its target scan. Pairings are grouped by target run. Use the pencil to change either scan or echo, then choose **Save** to apply the correction to this import. Matching echoes is the default for multi-echo runs. If your protocol uses a single estimate across echoes, choose that option here.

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
- Run `./scripts/test-native.sh` from the checkout for the native regression suite, including real DICOM conversion when a converter is available. Add `--ui` for window and keyboard tests in a logged-in macOS session.
- BIDSwiz’s original code carries P. Molfese’s NIH government-work notice. See the [license](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md).

## Source layout

- [App](BIDSwiz/App) contains the app entry point, window state, batch queue, and quit handling.
- [UI](BIDSwiz/UI) contains the SwiftUI screens and AppKit controls.
- [Shared](BIDSwiz/Shared) contains archive handling, temporary-file management, and BIDS participant-table updates.
- [Modalities/MRI](BIDSwiz/Modalities/MRI) contains the MRI workflow and its models, with subfolders for import, review, export, and resources. Add future modalities alongside `MRI`.
