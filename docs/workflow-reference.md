# BIDSwiz workflow reference

Return to the [BIDSwiz overview and quick start](../README.md).

## XNAT import

The development build includes a read-only XNAT data source. It needs access to the server's classic REST endpoints and the authenticated username endpoint at `/xapi/users/username`. The XNAT Desktop Client is optional. You still need a local dcm2niix executable.

### Read-only access

The shield in **Settings → Plug-ins → XNAT** shows that BIDSwiz always enforces read-only access to study data. It applies to Import, Batch, saved searches, catalog downloads and retries. The plug-in blocks uploading, changing or deleting study data. Export writes to your chosen filesystem destination.

| Purpose | Allowed requests |
| --- | --- |
| Browse | GET accessible projects, MR sessions by project or scanner, and scans for a session |
| Retrieve files | GET a scan’s DICOM file listing or its ZIP |
| Password sign-in | GET `/data/services/tokens/issue` to issue an [alias token](https://wiki.xnat.org/xnat-api/user-alias-token-api) for the current user |
| Verify identity | GET `/xapi/users/username` |
| Manage the [login session](https://wiki.xnat.org/xnat-api/user-session-management-api) | POST `/data/JSESSION` to start or renew access and DELETE `/data/JSESSION` to sign out |

Before sending, BIDSwiz checks the selected HTTPS server, port, site path, method, endpoint, query parameters and credential headers against the requested operation. It rejects request bodies, unknown operations and unexpected parameters. It never follows redirects. If the app reports a policy block, that request stayed on your Mac.

Sign-in and sign-out can change authentication state on XNAT. The shield does not change the permissions of your account or token. For server-enforced read-only access to a project, ask the project owner about the [Project Collaborator role](https://wiki.xnat.org/documentation/understanding-user-roles-and-permissions).

### Troubleshoot XNAT listings

Refresh **Import → XNAT**, then choose **Show XNAT Log** beside the warning or in **Settings → Plug-ins → XNAT**. Finder reveals `~/Library/Logs/BIDSwiz/XNAT.log`. BIDSwiz starts a fresh log when the next entry would exceed 64 KiB. The log stays on this Mac and records timestamps, listing types, counts and error categories. It omits server URLs, credentials, raw responses, names and identifiers.

Look for the latest `projects`, `sessions` or `scans` line. `alternateCase` counts accepted IDs whose field name used different capitalization. `rejected` counts rows with missing, conflicting or unsupported IDs. BIDSwiz skips these projects or sessions and shows a warning. A full session download stops if any scan ID is unusable.

For slow listings, look for `recent` (the preview) and `sessions` (the search). Each page records the cumulative row count, server total when available, elapsed milliseconds, date field and requested window length. For example, `dateFilter=insert_date days=30` covers today and the previous 29 calendar days. BIDSwiz asks through the following midnight to include uploads throughout today and checks the exact dates locally. `dateFilter=date` means scan date, `dateFilter=insert_date` means upload date and `fallback=full` means BIDSwiz is checking the full history. A `files` failure concerns the DICOM file list for an individual scan. Each completed ZIP transfer records its position in the session, compressed byte count and elapsed milliseconds. These timings exclude extraction and conversion.

### Connect and import

1. Open **BIDSwiz → Settings → Plug-ins → XNAT → Add server…**. Enter the full HTTPS address including the site path, such as `https://imaging.example.org/xnat`. The display name is optional. Verify the address before entering credentials. BIDSwiz declines HTTP redirects and uses the system's certificate checks.
2. With **Password** selected, enter your XNAT username and password. BIDSwiz uses the password once to [request an alias token](https://wiki.xnat.org/xnat-api/user-alias-token-api) and never saves the password. If your site requires browser sign-in, use **Manage Alias Tokens** on the XNAT website to [create an alias and secret](https://wiki.xnat.org/documentation/generating-an-alias-token-for-scripted-authenticat), then choose **Alias token** in BIDSwiz. Both methods require your site to support aliases.
3. Optionally check **Keep me signed in on this Mac**, then click **Sign in**. BIDSwiz saves the server name, address and account name in app preferences. It keeps the alias and secret in memory unless you opt into local Keychain storage. A token marked single-use works for the current session only. [Site settings](https://wiki.xnat.org/documentation/admin-ui-security-settings) control expiration. When your token expires, choose **Update sign-in…** and enter your password again or supply a fresh token for the same account. **Sign out** clears the local token and attempts to end the session. You can revoke tokens on the XNAT website.
4. Switch **Import → Local files** to **XNAT**, pick the server and project, and select MR sessions. The default filter covers the last 30 days by date added. Switch to **Scan date** or **All dates** to find older or undated records. Check the selection count when filtering. Hidden selections remain included. Changing projects or refreshing starts a new selection.
5. Use **Download & review** for one session. With several selected, **Review one first…** lets you pick an example. Once the example imports successfully, the others appear in Batch. Return to Review to finish the example and save a protocol, then choose it in Batch. **Add to Batch…** queues the entire selection without starting a transfer. You can also use **Add from XNAT…** in Batch.
6. Confirm participant and optional session labels, the saved protocol and destination before running Batch. Each remote row downloads on its turn and must contain one MR study. Use your approved study key for identity mapping. XNAT labels are for browsing. The app does not copy them into participant or session fields.

### Choose individual scans

In **Import → XNAT** or **Add from XNAT…** in Batch, click the chevron beside a session. The browser requests that session’s scan list once and reuses it when you collapse and expand the row. Hover over a scan for its ID and available description, type and quality. If the list fails to load, choose **Retry** on that row.

Check the session for all its scans, or select individual scan rows. A mixed checkbox and a count such as **2/5** identify a partial session. Collapsing the session, sorting the table and filtering the results keep the selection. **Select shown** adds whole sessions while preserving existing partial selections. **Clear hidden** removes selections outside the current results. Refreshing, switching projects or scanners, or opening a saved search clears scan choices.

**Download & review**, **Review one first…** and **Add to Batch…** carry each session’s selection forward. A partial download requests file lists and ZIPs only for those scan IDs. Include any fieldmaps and echoes needed by your protocol. Batch shows the chosen scan IDs and treats different selections from the same session as separate rows. Identical selections are skipped as duplicates.

**XML catalogs.** Drop a single `.xcat` file into Import or the Batch drop area, or choose **Open .xcat…**. Use a UTF-8 XNAT download catalog up to 8 MiB with scan-level entries such as `/archive/experiments/XNAT_E00014/scans/2/resources/DICOM/files`. Absolute HTTPS links must match the selected server, including the site path. Explicitly confirm the server for relative entries. Expand a session to narrow its selection to a subset of the catalog’s scan IDs. Check the session and scan counts before continuing. BIDSwiz uses identifiers from the catalog to construct its own requests. It ignores non-DICOM scan resources, ignores destination paths and query parameters, and rejects mixed servers, XML entities, individual-file catalogs and ambiguous numeric resource labels. It does not register as a handler for desktop launch links.

**Transfers.** BIDSwiz fetches one ZIP per scan's DICOM resource, extracts it under the private import cache, and checks filenames, counts and available sizes against the server listing. A missing or inconsistent scan stops that study. No snapshots, assessments or separate physiology resources are requested. Attach recordings in Review if needed. File checks establish transfer consistency only. Review acquisition completeness and identifying information separately.

**Download progress.** The progress bar tracks the current scan. While XNAT prepares the ZIP, BIDSwiz shows which scan it requested. As data arrives, it shows the bytes received. A percentage appears only when the server reports the ZIP size. Extraction, file verification and conversion have their own status messages.

**Keeping originals.** By default, BIDSwiz removes the temporary ZIPs and extracted DICOMs under `~/Library/Caches/BIDSwiz/Imports` when conversion finishes or stops. To save the original ZIPs, turn on **Settings → Plug-ins → XNAT → Keep DICOM ZIPs after conversion** before starting a download or adding studies to Batch. Choose **Open** to see the folder, **Choose…** to change it, or **Reset** to use `~/Downloads/BIDSwiz`. BIDSwiz creates the folder if needed. Each verified session gets a separate dated folder with one numbered ZIP per scan. These copies remain even if later conversion fails or you turn the option off. DICOMs can contain identifying information. Choose a location approved for your data and remove saved copies when you no longer need them.

The app retries a transient ZIP download once. **Cancel import** or **Stop batch** cancels active work. A failed or cancelled session loses its temporary files. Start that session again to retry. If Batch pauses for sign-in, update the account in Settings and click **Run batch** again. Completed rows are skipped. The queue lives in memory for this launch. Converted previews follow the usual import cache lifecycle.

### Manage downloaded sessions

Use **Download selected…** to save ZIPs for later. Open **Import → Downloaded** to select sessions for Review or Batch. The **Converted** column shows BIDS exports recorded on this Mac for these downloads.

- A green checkmark means a BIDS export succeeded with all downloaded scans selected. Review decisions or protocol rules can still exclude individual series.
- **Partial** means an export succeeded with a subset of scans selected.
- A dash means there is no recorded export. Earlier exports and imports through **Local files** are not tracked.

Select one or more session rows and choose **Move to Trash…** to remove their original ZIPs after confirmation. This includes unchecked scans. Other sessions and BIDS output stay in place. Check the exported files before removing the originals. BIDSwiz never moves downloads to the Trash automatically.

### Saved searches and session fields

| Goal | Search and sort |
| --- | --- |
| Review this week’s uploads | Choose a project, **Date added** and **Last 7 days**. Sort **Added** newest first to include late uploads near the top. |
| Check one scanner across projects | Under **All projects**, search for its exact scanner ID. Click **Project**, then Option-click **Scanned**. Each project starts with its newest scan. |
| Compare scanner setups | In one project, show **Field strength** and **Coil**. Sort by **Scanner**, then add **Coil** with **Columns → Then by**. |
| Check a batch before downloading | Use **Clear hidden** if you only want visible checks. Click **Use** to bring checked rows to the top. |

#### What loads from XNAT

BIDSwiz requests the selected [scan date range](https://wiki.xnat.org/xnat-api/experiment-api) or tries the server’s upload date filter. It requests up to 5,000 rows per page and stops at the end of the results. For individual days, BIDSwiz requests the span from the earliest to the latest selected day and filters out intervening days locally. Narrower searches reuse loaded rows. Widening the range or switching the date field can require another request.

**All dates** and searches that include undated sessions can require a full listing. If XNAT rejects the date filter or returns an empty or unsupported upload-date result, BIDSwiz checks the full history to avoid losing late uploads. A preview of recent scans can appear during that search. You can check and download individual sessions while it loads. Wait for the full search to finish before using **Select shown**.

For a recurring project, choose it under **Accessible projects**. Optionally choose one scanner from the project’s list. For a cross-project search, choose **All projects**, enter the exact scanner identifier and click **Search**. Choosing a scanner in a project before switching to **All projects** carries it over. The server receives a paged MR session query with the scanner filter. BIDSwiz checks the returned scanner and collapses duplicate accession IDs. Changing project or scanner clears the selection.

![Example of a scanner search across XNAT projects](images/xnat-browser.png)

Click a column’s funnel to filter the loaded sessions. Hover over a [filled funnel](images/xnat-header-filters.png) to see the selected values or date range. **Right-click or Control-click** the filled funnel to clear just that column’s filter immediately. You can also click it and choose **Clear filter**. Both actions keep the other filters, project or scanner search, and sort order in place. Use **Filters** beside the search box to manage all column filters, including hidden fields.

Open the **Added** or [Scanned funnel](images/xnat-header-dates.png) and check individual days, or choose an inclusive [date range](images/xnat-date-range.png). Fixed dates override the rolling window until cleared. Select **Scanner** to choose machines within a project or **Project** to narrow an all-projects scanner query. Use **MR session** for exact labels or **Accession ID** for a unique study. Enable optional acquisition fields in **Columns** to filter them.

Choose any number of values per field. A session must match one value from every filtered field. For example, [three days and two projects](images/xnat-filters.png) narrow eleven sessions to three. BIDSwiz filters loaded values locally. Changing the date range or requesting additional fields can trigger a new listing. **Clear filters** removes the column filters. **Clear hidden** unchecks selected sessions that are currently filtered out.

Choose **Save search…**. Give the search a non-identifying name and optionally enable **Open by default for this account**. Use **Saved searches** to run it again, switch the default or delete it. The Mac stores project, scanner, date, field strength, coil, modality and session type filters for the server connection. Session, subject, accession and operator filters, search text, checked IDs and results stay out of saved searches. Removing the server removes its searches. Opening a catalog bypasses saved searches.

#### Sort and customize the table

In Import or Batch, open **Columns** to show or hide fields and drag headers to reorder them. **Use** and **MR session** stay visible. Click a header to sort, then click it again to reverse the order. Click **Use** to put checked sessions first. Sorting works locally, preserves selections and leaves missing values last within each group.

For [newest scans first within each project](images/xnat-sort.png), click **Project**, then Option-click **Scanned**. Option-click the secondary header again to reverse it. Click a different header without Option to start a new sort. The summary above the table shows the priority from left to right. In **Columns**, use **Then by** to add another field, click an entry to reverse it, move it up with the chevron or remove it with the minus button.

**Save search…** stores the layout and all sort fields in priority order with their directions. To change an existing search, reopen it and keep its original project or scanner scope and rolling window. Adjust column filters, layout or sorting and choose **Columns → Update** with the search’s name. **Done** leaves the saved copy unchanged. **Reset** restores the standard layout and sorts newest first by the date field in the filter. Existing single-column sorts still work. Older searches without a saved sort open newest first.

**Accession ID** uses the existing experiment ID. Enabling **Field strength**, **Coil**, **Session type**, **Modality** or **Operator** requests those additional fields through the same read-only listing. A dash indicates missing metadata. Changing columns preserves checked sessions still present in the results. The .xcat scan list has a fixed layout.

The [XNAT experiment API](https://wiki.xnat.org/xnat-api/experiment-api) always includes `ID` and `URI`. The default listing adds `label`, `project`, `xsiType`, `date` and `insert_date`. BIDSwiz requests [subject_ID and scanner](https://wiki.xnat.org/xnat-api/experiment-data-rest-xml-path-shortcuts) as well. Each row represents an MR session. Hover over a session label for the accession ID. **Added** uses the insert date and **Scanned** uses the acquisition date.

For a first check, try **All dates** on a familiar project. Verify the **Scanner** value against a known session before using it across projects. The site may leave it empty or use a value shared by multiple scanners. A DICOM station name, model or serial number may differ. You can perform this check without downloading images.

## Interactive review

1. Use the protocol menu → **Import configuration…** to load a BIDSwiz or dcm2bids JSON (including JSON stored in a .txt file), or start with an empty protocol.
2. Drop a DICOM folder, multiple folders, `.zip`, `.tar`, `.tgz`, or `.tar.gz` into the window. The file chooser also works. A new import replaces the current review and opens **Review series**. Use **Back** and **Next** or press **⌘** and the number shown on a step.
3. In **Review series**, complete assignments are included by default. Command-click or Shift-click to select multiple rows. To rename them together, choose a shared filename field, enter its new label, and press **Return** or click **Apply to … scans**. For example, setting **dir** to **blip** gives the selected filenames `dir-blip`. The toolbar, right-click **Exclude** action, and Delete key keep the selected rows visible and exclude them for this import. Choosing **Exclude** in **Rule recommendation** immediately applies the reusable rule to matching scans. An explicit acquisition decision takes precedence. Select excluded rows to restore their default decisions. Blue marks show the affected scans while you edit a rule. Click **Apply rule** or press **Return** in a text field to apply other rule edits.
4. In **Physiology**, check any supplementary waveforms or add recordings, assign their matching BOLD runs, and confirm their timing. The tab appears automatically for studies with recordings. To add files later, choose **Add physiology…** in Review and drop them in the Physiology tab. To keep the tab visible for every study, enable **Always show the Physiology tab** in BIDSwiz Settings.
5. In **Fieldmap associations**, automatic matching pairs an included reverse-blip acquisition with included functional or diffusion runs in the same study when the scanner descriptions match after removing blip and direction labels. Review also shows these pairings when a functional scan is waiting for its task label. Enter the label before export. Available phase-encoding metadata must agree with the reversal. New protocols use one estimate per matching echo. Each blip links to the BOLD or diffusion files with the same echo index. Select **Share one estimate across echoes** when all echoes use the same correction. Older BIDSwiz protocols without a saved preference default to **Match corresponding echoes**. Ambiguous cases can be linked manually. Saved recipes and one-time associations take precedence. With **Save as protocol recipe** enabled, selected scans without a matching Review rule are marked in their source or target row. Create a rule in **Review series**, or turn off the recipe option to link those scans for this import. Click the chevron beside a target run to expand or collapse its pairings. A run with three target echoes can show three rows, one per echo. Collapsing a heading leaves all pairings intact. Use the pencil to change the correction source, source echo, target scan, or target echo. **Save** replaces that pairing for this import. Reopen its pencil and choose **Restore automatic** to return to automatic matching. Larger studies have page controls below the table. Use **New association…** to create a link or recipe. In **Manage associations…**, select a link and press **Delete** to remove it. Automatic links are dismissed for this import. Deleting a protocol recipe edits the active configuration.
6. Use the eye beside a scan in **Review series** or **Output** to see the X, Y and Z center slices of its first volume. Previews read the NIfTI cached at import. The info button beside each filename in **Output** explains the planned filename against your selected MRI filename schema. Choose a destination in **Output**. Valid participant and session labels apply immediately. Edit them directly, or leave the session empty. Suggestions use unused numeric participant labels; **Next session** checks the selected participant's existing sessions. These suggestions never establish identity.
7. Click **Finalize BIDS export**. All unresolved series must first be mapped, explicitly included where appropriate, or excluded. Repeated assignments receive unused run numbers automatically. Export maintains one row per subject in `participants.tsv`, preserving existing rows and filling custom columns with `n/a` for new subjects.
8. **Save configuration…** offers BIDSwiz JSON, dcm2bids 3.x JSON, and a HeuDiConv Python heuristic. Both external files include an example command. Select **Save a companion script** for a runnable Python 3 or zsh example. Python 3 is the default language when the option is enabled. The native format retains minimum-volume expectations, sidecar overrides, association recipes, and the default destination. Manual exclusions, study assignments and per-series overrides are not stored in that configuration.

The gear button opens protocol configuration settings, including rules without current matches. Open **BIDSwiz → Settings…** (**⌘,**) to choose the dcm2niix executable and target BIDS version. BIDS 1.11.2 (default) and 1.10.0 MRI filename rules ship with the app and work offline. Select the dataset’s declared version when adding scans to an existing dataset. **Official schema JSON** opens the upstream download for the selected release. The MRI tables shipped in `BIDSwiz/Modalities/MRI/Resources` can be reproduced from that JSON with `python3 scripts/extract-filename-schema.py schema.json`.

To remove a protocol from the toolbar menu, choose **Manage saved protocols…** or open **Settings → Saved Protocols**, then click **Remove from Menu** beside its path. The protocol file stays on disk and can be imported again. BIDSwiz also clears missing files from the menu when their containing folders are accessible.

**dcm2niix** converts the whole selection once into a local review cache. For a single DICOM folder, dcm2niix reads the files in place. A single archive is extracted first. Multiple selections, folders beyond the converter’s search depth, and trees requiring file filtering use temporary staging. Review nests images with distinct detected echo numbers from the same acquisition. Expand a heading to inspect individual echoes. A group with an echo that needs review starts expanded. Drag the ring beside a series number onto another ring, or click the two rings in sequence. Choose **Group echoes…** to confirm echo numbers for separately stored series. Right-click the group heading to ungroup a manual set.

Choose **Associate…** to connect a fieldmap to a task or diffusion run. Each ring represents a whole acquisition, including its eligible echoes. To add several target runs, select them together and drag a selected ring onto the source. Review previews the pairs and offers an acquisition-label field if a generated sidecar also applies to another acquisition. **Save association** records the link for this import. The same pairs appear in **Fieldmap associations**. Review draws one arrow from the source heading to each target run, even when the echoes are expanded. Use **Fieldmap associations** to inspect or edit an individual echo pairing. A dashed line marks a pair awaiting classification. Assign the fieldmap role to orient the link. Click a linked ring and choose **Break link** beside a run to disconnect its underlying pairings together. Use **Edit → Undo** or **Redo** for association changes, including an acquisition-label repair saved with a link.

Select an echo-group heading to edit its decision, BIDS target, and shared filename labels in one form. Apply the edited fields to the selected acquisition. Each child retains its echo number and echo time. BIDSwiz reads its volume count from the NIfTI header. Export publishes the included images with their assigned names, sidecars, and applicable gradients.

Automatic discovery uses the app’s PATH in order, then `/opt/homebrew/bin` and `/usr/local/bin` for Finder launches. A custom selection is saved on this Mac across protocols; **Use automatic discovery** restores the default. Settings shows the resolved path and offers **Check version**. The Output panel shows when the reviewed images are ready for export.

**Guided review:** orange review messages explain what is missing and offer a button to reach the relevant control; their question-mark bubbles show the same instructions. In **Match scans**, **Rule name** identifies the rule in the protocol. The header menu shows each field’s value for the selected series, with echo and repetition times in milliseconds. Choosing a field copies its value into the editable condition. A missing header clears the value. Configuration Settings remains a manual editor when there is no selected-series context.

**Progress:** discovery and archive extraction show an activity indicator; bulk import shows progress from dcm2niix. Export shows included series completed/total. Staging, sidecar checks and output publication have their own status. If the converter has not reported a fraction, its indicator remains indeterminate; there is no simulated progress or time estimate.

**MRI suggestions:** MPRAGE/SPGR/T1/T1w → anatomical T1w; T2/T2w → anatomical T2w; FLAIR → FLAIR; BOLD/fMRI/rest → functional bold; DWI/DTI/diffusion → dwi; explicit blip/TOPUP/PEPOLAR or named spin-echo EPI with a direction → fmap/epi. T2*/T2star is a BOLD candidate requiring review; anatomical T2starw remains a manual option. Generic GRE fieldmap labels require choosing a subtype. AP/PA alone does not establish a fieldmap, and derived ADC/FA maps are suggested for exclusion. Tasks are inferred only from an explicit `task-...` or rest label; otherwise fill them in. A complete suggestion is included automatically. Missing required labels and conflicting assignments appear in review. Applying a suggestion creates an exact-header rule that can be edited and saved.

## BOLD timing in native Review and batch export

Review checks each included BOLD time series against its NIfTI shape and final timing metadata. A fixed-volume TR must match the NIfTI time axis after unit conversion. A variable-timing run needs one onset per saved volume and either slice times or the acquisition duration field for the selected BIDS release. Enable **Sparse BOLD acquisition** on a rule for a known sparse sequence. Open **Name files → Sidecar metadata overrides** to correct verified timing in seconds. In a native BOLD rule, setting a timing key to JSON `null` removes the scanner’s local value. Check higher-level dataset sidecars if an unwanted value is inherited.

A 3D-EPI BOLD run has three spatial dimensions and a fourth dimension for successive volumes. The sidecar may contain both the per-shot `RepetitionTimeExcitation` and the volume `RepetitionTime`. For irregular volume onsets use `VolumeTiming` alongside the excitation timing. Native export checks the staged image and destination metadata again before publication. [dcm2niix sidecar fields](https://github.com/rordenlab/dcm2niix/blob/master/BIDS/README.md) · [BIDS functional MRI timing](https://bids-specification.readthedocs.io/en/stable/modality-specific-files/magnetic-resonance-imaging-data.html#required-fields)

In **Review series**, choose **Override warning for this series** to accept a classification or BOLD timing warning for this import. **Undo warning override** restores the check. If matching rules conflict, **Override assignment for this series…** lets you choose its datatype, suffix, and labels directly.

## Diffusion gradients in native Review and batch export

BOLD and functional reference images can arrive with incidental `.bval` and `.bvec` files. BIDSwiz omits those files from functional output. For diffusion images and EPI fieldmaps with gradients, Review expects one b-value and one three-component vector per saved volume, arranged as one row of b-values and three rows of vector components. A malformed table identifies the file, row or volume that needs attention. For unit vectors, BIDSwiz allows an absolute norm error of 0.001 to accommodate decimal rounding. BIDSwiz treats b-values below 100 s/mm² as low-b for accepting an exact zero vector. A 4D EPI fieldmap can carry a gradient pair and must include at least one b-value below 100 when it does. Valid gradient files are published byte-for-byte. If both scanner gradient files are absent, BIDSwiz checks applicable tables already in the destination using BIDS inheritance. A lone scanner gradient file needs repair.

A gradient-free diffusion reference can use `dwi/sbref`. A single-band reference with gradients belongs under `dwi/dwi`. Review suggests `acq-singleband` and gives an identified multiband acquisition in that study a separate `acq-multiband` label. You can supply your own distinct labels in **Name files**. When scanner metadata and descriptions do not establish the band type, set the acquisition labels from the protocol. Native batch export checks the staged gradient files against the staged NIfTI under the dataset publication lock. [BIDS diffusion imaging](https://bids-specification.readthedocs.io/en/stable/modality-specific-files/magnetic-resonance-imaging-data.html#diffusion-imaging-data)

## GRE field-map sets in native Review and batch export

Select a GRE image in Review to see the filenames that make up its estimate. Members share the participant, session, acquisition label and run. Scanner echo numbers stay in the metadata. The numbered suffixes identify the echoes.

| Method | Required images | Metadata checked |
| --- | --- | --- |
| Phase difference | `phasediff`, `magnitude1`. `magnitude2` is optional. | Positive numeric `EchoTime1` and `EchoTime2` in seconds. The second echo must be 0.0001 through 0.01 s later. |
| Separate phases | `phase1`, `phase2`, `magnitude1`, `magnitude2` | Each phase supplies its own positive numeric `EchoTime` in seconds. The second must be later. |
| Direct field map | `fieldmap`, `magnitude` | The map's `Units` must be `Hz`, `rad/s` or `T`. Verify the voxel units before entering an override. |

For repeated estimates, BIDSwiz can assign a run to each complete set from one DICOM Series UID. When repeats span multiple series and membership is ambiguous, give the members of each estimate the same explicit `acq` or `run` label. On append, Review can use matching NIfTI companions already in the destination. Select a run if several estimates could accept the new member. Native export rechecks those companions and the effective sidecar metadata under the dataset lock before publishing. [BIDS field-map methods](https://bids-specification.readthedocs.io/en/stable/modality-specific-files/magnetic-resonance-imaging-data.html#types-of-b0-fieldmaps)

## Field-map links in native Review and batch export

Review resolves `IntendedFor` against the allocated image filenames and checks every `B0FieldSource` against the identifiers declared in the same participant’s tree, including earlier visits. A selected association writes local `bids::` URIs and takes precedence for the fields it generates. Other scanner, rule, and inherited relationship fields are checked as supplied. A source can also be a target, and multiple images can contribute to a single estimate. BIDSwiz accepts older participant-relative paths when they resolve to a local image. The native workflow checks links within the destination dataset.

When a link fails, Review identifies the field and affected series. If a planned sidecar also applies to another acquisition, **Edit series … filename labels** opens the acquisition that supplied it, including its mapped echoes. Give different acquisition protocols distinct `acq` labels, use `run` for repeated acquisitions, and use `task` for different functional tasks. Repair incorrect pairings in **Fieldmap associations**. For a metadata error, check the sidecar that supplies the value. Batch rechecks the staged sidecars against the destination under the publication lock. A repeat in the same visit receives a fresh estimate identifier when it gets new source filenames. [BIDS field-map intent](https://bids-specification.readthedocs.io/en/stable/modality-specific-files/magnetic-resonance-imaging-data.html#expressing-the-mr-protocol-intent-for-fieldmaps)

## Physiology and eye tracking

In **Physiology**, select a recording and choose its acquisition. BOLD runs appear in the picker even while they need review. **Override run assignment…** lists every imported acquisition with its scan number, study, and current classification. Manual assignments follow the selected acquisition through export, including non-BOLD runs. An excluded acquisition keeps its link for later inclusion. If Review flags an ambiguous recording filename, the recording card lets you accept the displayed filename for that recording.

BIDSwiz detects GE `ECG_…_scan_….1D` and `Resp_…_scan_….1D` waveforms during DICOM import. It matches the scan number and date to a unique neighboring scanner report, then uses its study and series UIDs to identify the acquisition. Detected recordings are selected for export by default. In **Physiology**, review the timing or switch off recording export for the protocol. **Output** shows the recording count and planned filenames. For these GE waveforms, an empty sampling-rate field uses the full sample count divided by the matched BOLD duration (volume count × TR). All echoes must agree on the duration. The estimate is displayed and rates within 0.5% of a whole Hz are rounded. Check it if recording started early or stopped late. Raw GE waveforms use the **GE physiology start offset (s)** in **Settings → General**, initially −2.5 s. Clear it to require a supplied offset. Physiology flags a GE default that places every retained sample outside the assigned run. To override it, enter **Start offset (s)** on the recording card and click **Apply onset**. For example, enter `-2` if the first sample was recorded two seconds before the first saved BOLD volume. Enter `0` only when the starts coincide. To use a shared offset across recordings, enter it in **Protocol timing defaults…**. The info button beside **Apply onset** explains the timing source. If only the paired GE channel has a known onset, the field suggests it for confirmation. To calculate an offset from a trigger log, enter the one-based sample number of the first saved BOLD volume in the guide and verify the displayed rate. Choose **Apply to recording** or press Return. This saves the calculated start offset, trigger sample, and rate for that recording in the current import. Reopen the guide to inspect them. **Cancel** discards an unapplied sample. If you already know the offset in seconds, use the recording card directly. Set front and back trim counts in samples. Both default to zero. Front trimming advances the exported StartTime by the number of discarded samples divided by the sampling rate. Back trimming leaves StartTime unchanged. Select the acquisition on the left to override timing or reassign a recording for this import. **Protocol timing defaults…** sets timing shared by the protocol. BIDS tables use their sidecar timing unless you enter an override for that recording.

Drop files into the Physiology tab or click **Choose recordings…**. BIDSwiz also accepts BIDS `*_physio.tsv.gz` files with sibling JSON sidecars, including eye-tracking recordings. Choose the corresponding BOLD acquisition for these pairs. The sidecar supplies their own timing, columns, and device metadata. Native eye-tracker formats such as EDF need conversion to a BIDS recording pair first.

The native export writes a headerless compressed TSV and JSON for each channel or supplied recording. Filenames follow the final image entities, with one recording shared by all echoes of an acquisition. Choose the series in **Acquisition** to link a recording. The export uses the BIDS entities assigned in Review and allocates distinct run numbers when a recording would match another included acquisition. You can override **Run number** or **Acquisition label** for the selected series and click **Apply**. The right pane shows the resulting filenames. One edit covers every included echo and part of the selected acquisition. Physiology conversion is available in BIDSwiz interactive and batch exports. [BIDS physiological recordings](https://bids-specification.readthedocs.io/en/stable/modality-specific-files/physiological-recordings.html)

## Batch conversion

Open **File → Batch conversion…** (hold Command and press **b**) or **Batch…** in the top bar. Choose a saved BIDSwiz configuration and a dataset destination, then drop study folders, DICOM files, or supported archives into the batch window’s drop area. You can also use **Choose files or folders…**. Each top-level item adds a separate row and must contain one MR study. Enter participant and optional session labels and click **Run batch**. Each row uses the app’s selected dcm2niix and BIDS version. Unmatched series are skipped. A study requiring review reports the problem in its row and the queue continues. Retrying the queue skips completed rows. The per-study conversion report lists the exported files.

## Image reading

BIDSwiz uses dcm2niix JSON sidecars for scanner metadata. Its Swift NIfTI-1 reader adapts afni_swift under the BIDSwiz government-work notice. Import reads the first 348 decompressed bytes to count volumes. A preview streams scalar voxels from the first volume, applies the NIfTI scaling, and displays the center planes at their voxel spacing.

BIDSwiz imports ZIP, tar, and gzip-compressed tar archives with macOS `/usr/bin/tar`. BIDSwiz takes a private snapshot of the selected archive so it can check its contents and extract from the same data. This uses a filesystem clone where available and a compressed-file copy elsewhere. The importer writes regular files into a private staging directory and limits each import to 100 GiB of expanded data and 300,000 archive entries across all selected archives. See the [third-party notices](../THIRD_PARTY_NOTICES.md) for the shipped dependencies and attributions.

## Automatic runs

Scans with the same participant, session, datatype, suffix and other entities receive distinct `run-01`, `run-02`, etc., ordered by series number and UID. T1w and T2w have separate run sequences. Distinct tasks, acquisitions, directions and echoes also remain separate. Repeated explicit run preferences are advanced automatically; unused explicit preferences are reserved. Existing `.nii`, `.nii.gz`, `.json`, `.bval`, and `.bvec` files reserve their numerical run regardless of zero-padding. An existing unnumbered acquisition reserves the first run.

Assigned runs appear in the review/output filenames. They belong to the current conversion plan and do not modify saved rules. Conversion reassesses the destination before staging and still refuses any file that appears during publication. Repeated series are different from conflicting rules: rules assigning different outcomes still require review. Rules that specify identical action, assignment (apart from run preference), minimum and sidecar overrides can match together.

New rules default to exact SeriesDescription matching, falling back to ProtocolName only when the description is missing. This avoids assigning every scan in a study through a shared ProtocolName. Existing configurations are not silently rewritten. When a naming suggestion disagrees with a matched rule, Review displays the difference and uses the rule’s assignment automatically.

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

dcm2bids import supports direct string criteria for ProtocolName, SeriesDescription, Modality, Manufacturer, SequenceName, MRAcquisitionType and PhaseEncodingDirection, numeric EchoNumber criteria, the metadata-derived echo entity, plus datatype, suffix, custom entities and ordinary sidecar changes. **It is a migration, not full compatibility**: dcm2bids matches converted JSON, while BIDSwiz matches its supported DICOM fields. BIDSwiz maps available sidecar fields to that vocabulary and converts timing values to milliseconds for matching. Unsupported criteria, options and relationship fields disable affected rules and list the required repairs. Rewrite them before acknowledging migration issues in the editor. The external formats support OR alternatives on the same header, except floating-point comparisons. Use the BIDSwiz format for OR across different headers. When exporting to dcm2bids, BIDSwiz writes finalized include rules as descriptions, exact echo labels from metadata or matching EchoNumber criteria, and B0 associations using description IDs. Saved recipes and active automatic blip matches between exported mappings are included. Each description has a readable ID derived from its Review rule name. Echo variants receive echo suffixes, and matching names receive numeric suffixes as needed. Ordinary descriptions use `id`. A correction source that writes `IntendedFor` uses `_bidswiz_id` so dcm2bids processes it after every referenced target. dcm2bids resolves the target IDs to actual filenames for each participant/session. Each field estimate takes its name from the current fieldmap rule. Echo-specific estimates include the echo number. Echoes grouped into one estimate share one identifier. The optional dcm2bids companion script uses Python 3 to create a temporary config for each labeled session. It appends the session suffix (for example, `_ses-02`) to each `B0FieldIdentifier` and matching `B0FieldSource`. Pass either `02` or `ses-02` as the last argument. A direct dcm2bids invocation uses the literal identifiers from the saved JSON. BIDSwiz checks the observed study for mappings that would link unrelated scans. The JSON carries the observed protocol relationships, so review the links again if the acquisition protocol changes. Exported descriptions keep the conditions from Match scans. When matching scans need different filenames or blip links, BIDSwiz adds only the sidecar criteria needed to distinguish them, such as EchoNumber. Run the exported config with `dcm2bids -d DICOMS -p 001 -s 01 -c protocol.dcm2bids.json -o OUTPUT`. Leave `--auto_extract_entities` off because the export supplies the labels. Temporary dcm2niix basenames use series numbers and UIDs to handle scanner names containing brackets. Repeats use dcm2bids run allocation. When observed repeats have different echo sets, BIDSwiz reports that dcm2bids could assign different run numbers to echoes from the same acquisition. The HeuDiConv export groups those echoes by acquisition. Current-import associations, manual decisions, default guesses, and disabled rules are outside this reusable mapping. dcm2bids skips unmatched scans. Keep the BIDSwiz file for editing. Volume-count checks and untranslatable criteria produce a rule-specific export error.

The HeuDiConv heuristic selects scans using the conditions from Match scans. It reads echo numbers from each converted acquisition for naming and linking, including previously unseen echoes. Other filename variants may use sidecar fields to resolve their labels. HeuDiConv runs dcm2niix on each DICOM series. The heuristic matches the resulting sidecars, assigns run numbers across echo siblings, and writes saved B0 recipes and enabled automatic blip links after it has seen every series. Use one unpacked study per invocation. Keep the archived copy outside the input folder. HeuDiConv stores its conversion tables in the output dataset’s hidden `.heudiconv` directory. Use a fresh participant/session for each conversion. The heuristic stops on a filename collision.

Both external formats take a DICOM directory, participant label, optional session label, and dataset directory. The dcm2bids JSON stores its example in `_bidswiz_usage`. The HeuDiConv file has the example in a Python comment. Replace the paths and labels in that command, or select **Save a companion script**. Python 3 is selected by default. You can also choose zsh. The Python script can be run directly or with `python3`.

```zsh
./rest.heudiconv.command.py "/path/to/unpacked study" 002 "/path/to/bids" 01
./rest.dcm2bids.command.py "/path/to/unpacked study" 002 "/path/to/bids" 01
```

Choose the script for the converter you want to run. Omit the last argument for a sessionless export. Both scripts accept `02` or `ses-02` and use the config beside them. The HeuDiConv heuristic adds the session to its B0 identifiers when writing sidecars, including when invoked directly with `-ss 02`. BIDSwiz also scopes its own B0 identifiers to the assigned session.

For example, in a dcm2bids script export, an echo-2 blip could have `B0FieldIdentifier: rest_blip_echo2_ses-02`. Its echo-2 BOLD target carries the same value in `B0FieldSource`, and the blip’s `IntendedFor` names that BOLD NIfTI in `ses-02/func/`. An independent correction in session 1 has a different identifier even when testing with the same DICOMs. Both converters need dcm2niix on `PATH`. [HeuDiConv heuristics](https://heudiconv.readthedocs.io/en/latest/heuristics.html).

The older `docs/rest-protocol.example.bidswiz.json` remains a design proposal, not a v1 executable configuration.

## Current boundaries

- Review the assignments of split outputs such as echoes or complex components individually. Volume counts come from the converted NIfTI headers.
- B0 associations only. SBRef pairing, multipart DWI, events import, interactive conversion cancellation, and saved review workspaces are not implemented yet. Closing the app loses current review decisions; save the reusable configuration before closing.
- MRI datatype/suffix options are deliberately limited in the editor. Conversion writes `.nii.gz` (or `.nii` if returned by the converter), JSON and DWI bval/bvec files. It checks selected required MRI metadata but **does not run the full BIDS validator**. Task events require a separate tool. Optional [Defacer](#defacer) processing covers only T1w images.
- Export stages included images for publication. Conversion failures do not publish partial scan output; publication refuses collisions and rolls back files created by that attempt. A crash/power loss during publication is not a transactional guarantee. Conversion reports live under `code/bidswiz/` and include the configuration, output names, and excluded-series count. Bulk import warnings appear in the import report.
- Everything runs locally. dcm2niix is invoked with anonymized JSON enabled, but complete de-identification is not guaranteed. Source paths, DICOM identifiers and local metadata are present in memory and archive caches. Review caches live under `~/Library/Caches/BIDSwiz/Imports`. BIDSwiz releases a review cache when its import is replaced. Export stages files in a hidden `.bidswiz-staging-<UUID>` folder inside the selected output directory and removes it after export. A normal quit stops an active import and lets an active export finish before cleanup. After a crash or Force Quit, the temporary files remain available for inspection through the next launch. On a clean quit with no other BIDSwiz instance running, the app clears leftover import caches and any export staging they record. If an output volume is offline, a small receipt remains for a later clean quit.
- Archives reject traversal, links, special files, and more than 100 GiB / 300,000 entries. Archives inside archives are not recursively expanded.

See the [design history](product-plan.md). The implementation boundaries above describe what can be tested now.


## Defacer

Enable **Settings → Plug-ins → Defacer → Deface T1w images on export** before starting an export or batch. This Mac remembers the switch. Each job reads it once at the start. The setting stays out of saved protocols and exported heuristics. It covers every included `anat/T1w` assignment, including separate runs and echoes, from disk or XNAT. It does not process other anatomical contrasts, import previews or previously exported images.

BIDSwiz follows the [BIDS curation example](https://bids-specification.readthedocs.io/en/v1.11.2/derivatives/introduction.html). For a scan called `sub-01_T1w.nii.gz`, the relevant files are

```text
sub-01/anat/sub-01_T1w.nii.gz
sub-01/anat/sub-01_T1w.json
sourcedata/pre-deface/sub-01/anat/sub-01_T1w.nii.gz
sourcedata/pre-deface/sub-01/anat/sub-01_T1w.json
sourcedata/pre-deface/sub-01/anat/sub-01_T1w.nii.gz.vol-1.png
```

**Do not share the entire output folder.** Only the first image is defaced. The private folder includes the original dcm2niix files and previews that show the face. Exclude it from any shared copy. Review sidecars, other images and identifying metadata separately.

After a single export, choose **Reveal private Defacer previews** in Output. Open the PNG for each volume. The top row highlights the removal region on the original. The lower row shows the result. Check the full NIfTI in a viewer for remaining facial features, alignment errors and accidental brain removal. The report under `code/bidswiz/` lists the file paths, volume number, registration correlation and number of nonzero voxels removed. A good correlation alone cannot establish privacy or anatomical accuracy.

### Implementation and limitations

The [AFNI tutorial](https://afni.nimh.nih.gov/pub/dist/doc/htmldoc/tutorials/refacer/refacer_run.html) demonstrates `afni_refacer2`, a tcsh script. Its deface mode uses `3dUnifize -GM` and weighted `3dAllineate` registration to a skull-on MNI152 template. It inverts the matrix, transfers the shell by nearest neighbor, cleans isolated voxels, and zeros the face region in the original data. AFNI also offers optional header cleanup, refacing modes and QC images.

BIDSwiz adapts AFNIKit’s Swift registration for a nine-parameter affine fit with translation, rotation and independent scaling. A global correlation search initializes weighted local Pearson matching. For registration only, it estimates local white matter intensity from the 70th–80th percentile band in 18.3 mm neighborhoods and adjusts gray matter contrast. This approximates AFNI’s normalization with a coarser gain map and simpler background threshold. The search uses intensity centroids and a limited set of starting positions. It omits AFNI’s source automask and full multi-start optimization. It maps the corrected 2.1 shell directly onto each volume without AFNI’s isolated-voxel cleanup. The export keeps the original grid, strips NIfTI text and extensions, and preserves unmasked voxel bytes when the intensity intercept is zero. A nonzero intercept requires scaled Float32 output to represent zero consistently.

This experimental method targets whole-head human T1w scans. Cropping, unusual contrast, motion and atypical anatomy can cause errors. BIDSwiz checks alignment on a separate grid using a 3 mm Gaussian filter on both the template and the registered samples. This filter affects only the quality check. The fit needs at least 90% coverage of the weighted template sample locations, an overall correlation of at least 0.45 and positive correlation in each of eight regions. BIDSwiz stops the current export or batch row if geometry is missing, alignment is weak or the amount of removed signal is implausible. These checks are heuristics. Inspect all results before use.

Maintainers can regenerate the bundled data with `python3 scripts/extract-defacer.py ~/abin` using AFNI’s MNI152 SSW and 2.1 shell files. The script applies the July 6, 2026 coverage correction from AFNI’s `adjunct_refacer_make_master_addendum2` v1.1 to the filled shell. This avoids the shallower second frame in the July 1 shell. See [third-party notices](../THIRD_PARTY_NOTICES.md).
