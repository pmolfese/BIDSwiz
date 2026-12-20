# XNAT as a BIDSwiz source plug-in

This document records the design discussion and future options. The [workflow reference](workflow-reference.md#xnat-import) describes the implemented version, including the source switch, plug-in settings, optional Keychain storage, scan-level catalogs and ZIP-per-scan transfers. The first compatibility check is what the target site permits for sign-in and DICOM retrieval.

## The first session teaches BIDSwiz how to handle the rest

Put a **Local files | XNAT** switch inside Import and add **Add from… → XNAT** in Batch. Default to Local files on first launch. Hide the switch if only one source is available. Keep the [window-wide drop target](../BIDSwiz/UI/ContentView.swift) active from either source when idle. A local drop while browsing XNAT should offer to switch to Local files, retain the remote selection for later, and respect the existing prompt before replacing work in Review. Show the active source clearly before any import.

An alternative for frequent batch users is to keep the drop area and a saved project's recent sessions side by side. Move to a source sidebar if labs routinely have several servers or plug-ins. Put connection management under **Settings → Plug-ins**. A lab with two XNAT servers uses one plug-in and two connections.

1. **Connect.** Enter the full HTTPS base URL, including any site path. Sign in with a username and password to request an alias automatically, or paste an alias and secret from the XNAT website. Exchange the alias and secret for a session in BIDSwiz. Remember the server name and URL by default. Offer an explicit **Keep me signed in on this Mac** option where permitted.
2. **Pick a project or scanner.** Show the account's accessible projects by name and ID. Search locally across project names or look up an exact scanner across projects. Save recurring searches on this Mac, scoped to the connection. A project being visible does not guarantee every scan can be downloaded.
3. **Select MR sessions.** Start with the last 30 days by date added to XNAT. Offer scan date as a separate filter, including a way to see undated records. A delayed upload can be new even when the scan is old. Allow search by session or subject, multi-selection across pages, and a count of selected rows hidden by filters. Keep selections scoped to the project. Show missing DICOMs and unknown sizes explicitly.
4. **Choose a route.** One session goes to Review. For several, offer **Review one first** with a choice of example, or **Add to Batch** with a saved protocol. Keep the remaining references in memory while the example is open. After the user saves a protocol, offer the remaining rows in Batch. Show the example separately until exported or explicitly requeued. Never export it twice by default.
5. **Confirm identity and output.** Keep server labels separate from BIDS labels. Show the same subject's visits together and allow editable participant and session labels. Use the app's numeric suggestions or an explicitly approved local crosswalk. Never infer identity from patient names, a label suffix, or visit order. Block conflicting assignments. Confirm protocol and destination before Run batch. Show unmatched series counts since Batch currently skips those series.

## A small extension point

Ship a Swift source protocol and an explicit registry compiled into BIDSwiz. The XNAT adapter and a fixture adapter should be enough to test it. Keep the existing local chooser as the baseline. Avoid imposing folders or XNAT project terminology on every future source.

| Owner | Responsibilities |
| --- | --- |
| Source plug-in | Describe the connection, authenticate, browse optional collections and paged items, inspect available resources, and stream the selected input into a host-provided temporary location. Report progress, cancellation and typed errors. |
| BIDSwiz | Own selection, credential lifetime policy, cache cleanup, download scheduling, review state, participant labels, protocols, conversion, conflicts and publication. Give the source no dataset destination. |
| Later data action | Use a separate contract for an explicit input selection and a returned report or proposed change. A read-only dataset check is a good first test. Require user approval for edits. |

The handoff is an opaque source reference followed by a verified local input with a defined lifetime. For XNAT, keep server, account, project context and experiment ID with the reference. Use stable IDs for retrieval and detect the same experiment shared between projects. Keep site-specific references, identities and credentials out of portable protocol files and BIDS output.

Compiled-in modules share the app's privileges. Before accepting third-party code, design process isolation, version negotiation, signing and permission grants. First test a second source such as DICOMweb to learn which parts of the interface actually generalize.

## Staying signed in

XNAT has two independent clocks. The documented [administrator defaults](https://wiki.xnat.org/documentation/admin-ui-security-settings) are 15 minutes of inactivity for a session and two days for an alias token. Site policy, revocation, and [single-use tokens](https://wiki.xnat.org/xnat-api/user-alias-token-api) can change what is possible. The desktop client's [saved connections](https://wiki.xnat.org/xnat-tools/application-settings) are separate from credential persistence.

- By default use an ephemeral session, keep credentials in memory and discard them at quit. With opt-in, store only a reusable alias and secret in this Mac's [Keychain](https://developer.apple.com/documentation/security/keychain-services), keyed to the exact HTTPS server, site path and account. Keep the session cookie in memory. Never store the institutional password. Show estimated expiry only when supplied.
- On demand after relaunch or session expiry, use a still-valid credential to open a new session. Serialize renewal for concurrent requests and retry a failed read at most once. Treat denied permissions separately. Avoid background keep-alive traffic or automatic token chaining.
- If reauthentication is required, pause that connection's work, retain the queue, verify the returning account and recheck access before resuming. Clear local secrets on explicit sign-out and end the current server session. Distinguish forgetting the server from revoking an alias in XNAT.
- For longer persistence, ask the pilot site whether it provides an approved renewable credential or browser sign-in flow that works with the XNAT REST API. Test expiry, single-use tokens, SSO and MFA on that deployment.

## What the XNAT Desktop Client actually downloads

The [web application can hand off a catalog](https://wiki.xnat.org/xnat-tools/downloading-image-sessions) through an `xnat://` or `xnats://` launch link, or the user can open a saved `.xcat` XML file. The catalog describes the selection. The [client's catalog reader](https://github.com/NrgXnat/xnat-desktop-client/blob/4ffd4f9536a6e37b7a29055b53fb850b6cb0900d/renderer-process/home.js#L231-L310) adds `?format=zip` to entry requests. The [transfer code](https://github.com/NrgXnat/xnat-desktop-client/blob/4ffd4f9536a6e37b7a29055b53fb850b6cb0900d/renderer-process/_download.js#L331-L445) downloads each temporary ZIP, extracts the files and removes the archive. The resulting folders hide the transport details.

For BIDSwiz, build the equivalent transfer list from the REST API so the XNAT Desktop Client is optional. A session becomes one private directory with separate scan folders.

| Transfer strategy | When to use it | Retry after interruption |
| --- | --- | --- |
| One ZIP per scan's DICOM resource | First choice for typical MR sessions. Keep request count low and avoid a large temporary session ZIP. | Repeat the unfinished scan and keep verified scans while the job is active. |
| Raw DICOM file requests | Fallback for resource packaging failures or unusually large resources. Limit concurrent requests. | Repeat only missing or failed files, at the cost of many more requests. |
| Grouped DICOM ZIP | Optional fast path for a small session, after verifying grouped requests on the site. | Repeat the whole group. |

Check expected file counts, sizes and any available digests against the transfer list before conversion. Recheck the list when resuming. Never treat an authorization failure as a reason to try alternative downloads. Test all three paths on the same study for time, scratch space, interrupted transfers and identical BIDS results.

As a later convenience, accept a dropped `.xcat` in Import and open the XNAT selection for confirmation. Treat catalogs as untrusted references, disable external XML entities, require a matching saved server and filter to DICOM resources. Leave the system's XNAT URL handler alone. Never log token-bearing links.

## XNAT calls to test

| Step | Candidate request | Check on the pilot server |
| --- | --- | --- |
| [Issue an alias](https://wiki.xnat.org/xnat-api/user-alias-token-api) | `GET /data/services/tokens/issue` using the user's credentials over HTTPS | Only on explicit password sign-in. Sites requiring browser authentication may need manual alias entry. |
| [Session](https://wiki.xnat.org/documentation/generating-and-reusing-a-jsession-id-for-scripted-) | `POST /data/JSESSION` with an [alias and secret](https://wiki.xnat.org/documentation/generating-an-alias-token-for-scripted-authenticat) | Token availability, site path, expiration and sign-out. Reject cross-origin credential forwarding and unexpected login pages. |
| [Projects](https://wiki.xnat.org/xnat-api/project-api) | `GET /data/projects?accessible=true&format=json` | Compare with the same account in the web UI, including shared data and a restricted account. |
| [Scanner across projects](https://wiki.xnat.org/xnat-api/experiment-data-rest-xml-path-shortcuts) | `GET /data/experiments?xsiType=xnat:mrSessionData&scanner=MR-03&columns=ID,label,subject_ID,date,insert_date,xsiType,project,scanner&format=json` | Compare known session IDs across two projects with the exact scanner value. Check for missing or shared identifiers. |
| [Sessions](https://wiki.xnat.org/xnat-api/experiment-api) | `GET /data/projects/{id}/experiments?xsiType=xnat:mrSessionData&format=json` | Page with limit and offset. Compare date and insert_date, project-specific labels, and stable ordering. If reliable server filtering is unavailable, page through metadata before claiming a complete filtered result. |
| [Resources](https://wiki.xnat.org/xnat-api/image-scan-resource-api) | `GET /data/experiments/{id}/scans/{scan}/resources/DICOM/files?format=json` | Inspect selected sessions on demand. Verify resource labels and available file metadata. Flag missing or denied scans before conversion. |
| [Scan download](https://wiki.xnat.org/xnat-api/how-to-download-files-via-the-xnat-rest-api) | Request the scan's DICOM files endpoint with `?format=zip`. | Extract and verify each resource in its own subfolder. Exclude snapshots and derived resources. |
| [File download](https://wiki.xnat.org/xnat-api/image-scan-resource-api) | GET each validated file URI returned by the resource listing. | Expect raw file contents. Check for login pages and truncated responses. |

## Implementation sequence

1. **Prove one import.** With synthetic data, compare a manual download against the plug-in on one test server. Use a private UUID directory under the existing [cache](../BIDSwiz/Shared/NativeTemporaryFiles.swift). Download to a partial file, validate the response and expected contents, then expose the finished input. Use [NativeArchive](../BIDSwiz/Shared/NativeArchive.swift) for safe extraction. Retain the staged input until the asynchronous [AppStore.importURLs](../BIDSwiz/App/AppStore.swift) job finishes. Confirm the same series, sidecars, fieldmap pairs and planned names. Never publish on download.
2. **Prove a batch.** [BatchQueue](../BIDSwiz/App/BatchQueue.swift) currently stores local URLs. Give each row a local URL or deferred source reference. Materialize only the active row, then use [NativeBatch.convert](../BIDSwiz/Modalities/MRI/NativeBatch.swift) unchanged for the initial trial. It requires exactly one MR study per input. Route failures to Review and keep other rows moving. Pause for expired sign-in, recheck the account and access, and retry only unfinished rows. Cancel active transfers on stop or quit. Clear raw temporary files after use, failure or cancellation. Keep the normal local review cache lifecycle.
3. **Test repeat use.** Try two visits for one participant, duplicate labels across projects, a session with multiple studies, missing DICOM, changed resources, interrupted ZIPs, insufficient disk space, revoked access and an expired login mid-queue. Check that logs and shared configurations omit credentials and source identifiers. Confirm that a failed transfer cannot silently publish a partial study. A successful transfer verifies the selected files only. Acquisition completeness and de-identification remain separate review questions.
4. **Consider a saved project shortcut.** Bind server, project, date preference and protocol locally. Show new arrivals on demand. If adding history, track successful exports separately from downloads, account for changed resources, and let the researcher choose when to run. Defer background polling, write-back and automatic export.
