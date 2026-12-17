# BIDSwiz: first product design

Status: product design, 16 December 2026. A native development build now implements the first DICOM-to-BIDS workflow. See [README](../README.md) for runnable instructions, tested behavior, and current limitations. The sections below retain the broader planned scope; not every planned capability is implemented. The interactive mockups use synthetic scans.

## Product direction

A native SwiftUI macOS application for turning a reviewed collection of DICOM acquisitions into a BIDS dataset. Drop a directory, a directory containing participant/session directories, or a `.zip`, `.tgz`, or `.tar.gz` archive. Inspect series and their headers, assign BIDS destinations, exclude acquisitions, connect fieldmaps, save a reusable protocol configuration, and explicitly start conversion.

Three separate things can be saved:

1. **Protocol configuration** (`.bidswiz.json`): portable, versioned rules, BIDS assignments, quality expectations, association recipes, and output preferences. No participant identifiers, source paths, or current-series UIDs by default.
2. **Import workspace** (`.bidswizproject`): local source references, participant/session assignments, a configuration snapshot, review decisions, and reasons for exclusions. Can resume work without converting. Warn when sources have moved or changed.
3. **Conversion manifest**: immutable record of the approved plan, configuration revision, input identities, command arguments, tool versions, actual outputs, warnings, exclusions, and validation result. Stored outside the raw BIDS tree by default.

“Exclude this series” changes only the workspace. “Always exclude matching scans” is a separate configuration edit. Saving a protocol never silently turns a one-off exclusion into a future rule.

## Workflow and screens

### 1. Import

- Large drop target plus an ordinary file chooser; accept multiple inputs and recursively discover files regardless of extension.
- Extract archives into managed temporary storage, preserving sources. Reject path traversal and escaping links, cap expansion size, and surface encrypted/corrupt archives. Nested directories are supported; recursively expanding archives inside archives is deferred.
- Index headers with cancellable progress. Group by StudyInstanceUID and SeriesInstanceUID rather than directory names or SeriesNumber; deduplicate by SOPInstanceUID and report conflicting duplicates. Keep per-instance evidence and variation within each series.
- Assign participant and optional session labels per study. Never assume one folder equals one participant or use PatientName as an output label. Review ambiguous identity grouping before proceeding.
- Choose a saved configuration from a persistent toolbar picker or start without one. Its last item is “Import configuration…”. Matching is a dry run: importing does not call dcm2niix.

### 2. Review series

A macOS split view: source/study navigation, a central series table, and a selected-series inspector. Columns: series, description, observed size, matched rule, BIDS destination, and decision. The inspector exposes relevant headers, match explanation, warnings, BIDS entities, and exclusion reason. Bulk editing and keyboard selection follow the initial workflow.

Every series has an explicit disposition: **Include**, **Exclude**, or **Needs review**. A unique matching rule may propose Include; ambiguity, unknown required metadata, or a failed quality expectation produces Needs review. The conversion plan omits all Exclude series. Needs review blocks the approved batch until the user resolves it, including the option to explicitly exclude it.

Incomplete acquisition handling uses evidence, not a universal “complete” claim. File count, DICOM frame count, slice count, and timepoint count are different. Volume estimation must identify its method and uncertainty, including mosaics and Enhanced MR functional groups. A protocol may expect 240 volumes, accept a minimum of 200, or expect a particular geometry. Unknown volume count means Needs review, never zero. Header review cannot establish image quality or always prove acquisition completeness; actual converted dimensions are checked again.

Synthetic example: series 03 has 42 estimated volumes and series 04 has 240. These were invented design fixtures, not measurements or evidence of an interruption. Label the condition “Below configured minimum”; show the observed value, estimator, minimum, configuration name/revision, and rule. A shorter scan may be intentional. In this example, both match the rest protocol. The short scan is held for review; excluding it for this import leaves the complete repeat eligible and does not alter future matching. The included repeat becomes run-01 under the proposed “number included acquisitions chronologically” policy. Freeze numbering at approval and preview conflicts against existing datasets.

#### Future work — MRI default exclusions

Store named default exclusions in **Preferences → MRI → Default exclusions**, where users can edit, disable, or remove them. Defaults apply across MRI imports on that installation. Shared protocols carry their own explicit rules.

1. In **Review series**, clicking **Exclude** applies to the current selection for this import. Choose **Exclude similar scans…** from its menu to create a default using the selected series as an example.
2. Prefill the condition with the series’ actual `SeriesDescription`. For example, a user reviewing `3Plane Loc SSFSE` could choose **contains** and enter `3Plane Loc`. Highlight matching rows as the condition changes so the user can check its scope before choosing **Save as MRI default**.
3. Keep matching rows visible with a decision such as **Excluded · 3-plane localizer**. Show the matched condition in the inspector and offer **Include for this import**. If the user includes a scan that still needs a BIDS assignment, guide them through the remaining Review fields.

**Proposed precedence, pending confirmation.** Apply the user’s decision for this import first, followed by explicit protocol rules, MRI defaults, and finally the app’s suggestion. Under this proposal, a QA protocol can explicitly include a localizer that the user usually excludes. Conflicting explicit protocol rules still go to Review. Confirm whether an explicit protocol inclusion should override a default exclusion before designing the panel.

Batch should list active defaults before the run starts and apply the same precedence as interactive Review. The conversion report should identify each series excluded by a default and the named condition it matched.

### 3. Reusable rules

Each named rule contains:

- AND/OR predicates on typed header values: exact, contains, glob, regex, numeric range/tolerance, array membership, or presence. Missing values have explicit behavior. Raw tags remain inspectable; normalized values use named units and record their origin.
- A destination: datatype, suffix, and entities such as task, acquisition, direction, reconstruction, echo, part, and run policy. Only valid entities for the selected output are offered.
- Quality expectations with a chosen response: review by default; automatically exclude only when explicitly configured.
- Optional sidecar overrides, each visibly distinguished from converter-generated metadata.

Prefer stable acquisition properties such as ProtocolName, SeriesDescription, ImageType, sequence attributes, and timing. Do not build portable rules from instance UIDs, dates, participant IDs, or incidental series numbers. Raw DICOM timing and BIDS timing may use different units; do not compare them implicitly.

There is no hidden first-match-wins behavior. Multiple matching rules are conflicts, including conflicts between include and exclude rules. Show all matched clauses and test edits against every indexed series before saving. A saved configuration has a schema version and revision; unsaved changes are visible. Reapplication reports unmatched series, ambiguous matches, changed protocol properties, and proposed associations before conversion.

The illustrative configuration in `rest-protocol.example.bidswiz.json` sketches the data model; it is not a finalized schema or a dcm2bids-compatible file.

The toolbar configuration picker lists saved profiles, “No configuration,” and finally “Import configuration…”. Selection previews reassignment, expectations, associations, output defaults, and label suggestions. Preserve prior configuration snapshots and surface affected decisions; do not silently overwrite a modified profile. The proposed iteration-3 interface removes the Configuration tab: selecting a series opens its rule editor in a persistent inspector. Configuration-wide defaults live in a Configuration Settings sheet opened beside the picker. Imported profiles become editable BIDSwiz configurations after migration review.

Import adapters have distinct capabilities:

- BIDSwiz JSON: schema validation, version migration, and an explicit review of workspace-specific settings.
- dcm2bids JSON: translate supported descriptions, predicates, entities, and sidecar links. Its criteria match dcm2niix sidecars, so raw-header equivalence must be verified per field, including units and arrays. Converter-only criteria remain unresolved until rewritten or checked after the user starts conversion; do not run dcm2niix during header import just to satisfy them. No unsupported predicate may be silently dropped. [dcm2bids configuration](https://unfmontreal.github.io/Dcm2Bids/3.2.0/how-to/create-config-file/).
HeuDiConv import is deferred at the user’s request. It is not offered by the initial importer. A later adapter would need to address Python heuristics separately from declarative JSON; arbitrary heuristic compatibility is not assumed. [HeuDiConv heuristics](https://heudiconv.readthedocs.io/en/latest/heuristics.html).

Every adapter produces a report of translated, deferred, and unsupported features before a profile is activated. The prototype illustrates this with examples, not real file parsing.

### Output defaults and study suggestions

A configuration may store `outputPreferences.defaultOutputDirectory` as an optional path hint. The workspace can override it. Resolve and validate local access when used; a shared JSON path is neither guaranteed to exist nor a filesystem permission grant. The saved profile also records label policy (prefix/width/start/step), not a mutable “next subject” counter.

Interpret “next in the series” as the next available participant/session label in the selected output dataset. For example, existing sub-001 through sub-013 suggest sub-014/ses-01 for a new participant. For an explicitly identified existing participant sub-013 with ses-01, suggest ses-02. Do not increment a participant or session once per DICOM series: all series assigned to one study share the study assignment.

Use a verified local participant mapping first, configured extraction rules second, and numeric allocation as a fallback suggestion. Uncertain identity stays unconfirmed. Show suggestion evidence and allow editing or a sessionless dataset. Nonnumeric label schemes require a configured rule or manual input. Existing sessions can be intentionally extended; that is distinct from allocating a new session.

Reserve suggestions across studies in a batch, detect reimports via input identities, and check existing and reserved labels again immediately before publishing. Never infer whether someone is a new participant from acquisition order alone. An output-directory change invalidates dataset-derived suggestions and requires rechecking. In the prototype, directory inventories are synthetic; editing an arbitrary path yields “not inspected,” not a claimed next label.

### 4. Fieldmap associations

Use **Fieldmap associations** as the tab label. Treat an association as a typed, named group of sources and targets, with readable scan names and acquisition context. Start with reversed phase-encoding EPI pairs and GRE magnitude/phase families. Show missing members, incompatible metadata, excluded targets, and multiple candidate groups.

Relationship types must not all serialize to the same JSON key. The first release models B0 distortion correction (including reverse phase-encoding EPI and GRE sources), and reference-image pairing. Multipart diffusion grouping is another useful MRI extension. BIDS supports B0 estimation intent on appropriate imaging files outside `fmap/`; the folder alone does not determine a source’s role. SBRef pairing uses appropriate entities and reference naming in our application model, without inventing a generic BIDS link field. Multipart DWI uses `MultipartID`. [BIDS MRI specification](https://bids-specification.readthedocs.io/en/stable/modality-specific-files/magnetic-resonance-imaging-data.html).

External task events are a future association type: corresponding acquisition files and timing must be checked; events can apply through BIDS inheritance. They are not DICOM series and are not automatically generated from scan headers. [BIDS events](https://bids-specification.readthedocs.io/en/stable/modality-agnostic-files/events.html).

Save recipes referencing rule IDs, scoped to the same participant/session. Allow explicit target selection for the current import. Later add time-window recipes with clear tie handling; proximity alone never silently establishes a relationship. Excluding a target removes it from the generated references; excluding a required source invalidates the group and requires review. Different fieldmaps may legitimately serve different run groups.

Generate a concrete identifier unique within the participant tree for each resolved fieldmap group, then write `B0FieldIdentifier` on its sources and `B0FieldSource` on its targets. Also offer `IntendedFor` with BIDS URIs for downstream compatibility. Resolve references after final output naming. AP/PA naming is not a substitute for verified `PhaseEncodingDirection` and readout metadata. [BIDS MRI specification](https://bids-specification.readthedocs.io/en/stable/modality-specific-files/magnetic-resonance-imaging-data.html#expressing-the-mr-protocol-intent-for-fieldmaps).

### 5. Preview and convert

Show the participant/session tree, planned filenames, exclusions and reasons, outstanding issues, compression choice, output directory, configuration revision, and resolved dcm2niix executable. Label this a planned output: one DICOM series can produce several files, such as multiple echoes or image components.

“Convert To BIDS” freezes the reviewed plan and runs only the included series. Stage approved inputs in isolated acquisition groups so a mixed input directory cannot accidentally convert excluded series. Invoke dcm2niix directly with an argument array, not a shell command assembled from user text. Capture logs, exit status, version, cancellation, and failures.

Convert into a work directory, enumerate actual outputs, reconcile them with the plan, apply BIDS names and metadata, check collisions and associations, and validate the assembled dataset before publishing it to the chosen destination. Unexpected outputs or metadata go back to review. Do not overwrite existing files silently. Multi-file output publication needs a transaction journal and rollback; a sequence of file moves is not globally atomic. A failed run can be retried without losing source data or presenting a partial dataset as complete.

Keep `.nii` or `.nii.gz` plus `.json`; preserve diffusion `.bval` and `.bvec` files. Generate the dataset description and appropriate summary files. Functional task events require an external source when applicable; do not invent them from DICOM. Full BIDS validation follows conversion and is separate from preflight. If a validator is unavailable, report “validation not run,” never “valid.” [BIDS MRI specification](https://bids-specification.readthedocs.io/en/stable/modality-specific-files/magnetic-resonance-imaging-data.html).

## Proposed implementation

Use the existing SwiftUI starter for the native shell, document lifecycle, drag-and-drop, tables, inspectors, and progress. Keep the domain model independent of the UI: `ImportWorkspace`, `SeriesRecord`, `ProtocolConfiguration`, `MappingRule`, `ReviewDecision`, `AssociationRecipe`, and `ConversionPlan`.

The implemented Swift backend indexes the NIfTI images and JSON sidecars produced by dcm2niix at import. The Swift NIfTI reader supplies volume counts and previews. Archive extraction uses the macOS tar utility. See the README for current limits.

dcm2niix remains the user's installed converter. Resolve PATH when launched from Terminal; for Finder launch, also support common installation locations and an explicit “Locate dcm2niix” preference. Show and verify the resolved path and version. Test this on a clean Mac early, including executable access and distribution/sandbox constraints. Prefer a notarized direct-download prototype while evaluating the final distribution model. [dcm2niix project](https://github.com/rordenlab/dcm2niix).

Local processing is the default. Configurations export selected acquisition properties only; workspace headers and logs may contain identifying information and stay local. Sidecar privacy review and pseudonymous labels are part of export. Do not describe the application as performing full DICOM de-identification or anatomical defacing.

## Delivery sequence and acceptance

1. **Design iteration — current deliverable.** Try import, series decisions, rule saving/testing, fieldmap linking, and output preview with synthetic data. Agree on the information hierarchy and distinction between workspace and protocol.
2. **Header-only vertical slice.** Drop folders/archives, index actual DICOM headers, group studies, inspect series, and persist a workspace. Demonstrate cancellation, duplicate handling, Enhanced MR, and no converter invocation.
3. **Rules and review.** Build and save a configuration; reimport a second scan set and reproduce assignments. Verify conflicts, absent tags, units, incomplete repeats, and one-off exclusions. Finalize the configuration schema with migrations.
4. **Relationships and plan.** Save/apply fieldmap recipes, preview resolved targets and filenames, block unresolved cases, and test renaming/exclusion without stale links.
5. **Conversion and validation.** Execute dcm2niix on approved acquisitions, reconcile outputs, preserve gradients, validate, publish safely, and report failures. Confirm that excluded source identities never enter converter inputs.
6. **Release hardening.** Exercise representative de-identified Siemens, GE, and Philips fixtures; mosaic and multiframe data; multi-echo/complex splits; missing metadata; existing-dataset conflicts; cancellation; interrupted publication; and a clean macOS install. Unsupported acquisitions stay in review with an actionable explanation.

Design decisions accepted in iteration 2: use Associations; select profiles in a persistent configuration picker; edit rules and defaults (the proposed iteration-3 placement is a series inspector plus Configuration Settings sheet); expose expectation provenance; offer BIDSwiz/dcm2bids JSON configuration migration (HeuDiConv deferred); and suggest study labels from the selected output dataset with editable confirmation. Next: test these choices with actual acquisition examples and finalize migration support boundaries.


## Iteration 3: configure from the selected series (scope toggle superseded below)

Proposal for discussion: remove the Configuration workflow tab. Keep Import, Review series, Associations, and Output preview. Selecting a Review row exposes configuration at the point where its effect is visible.

The preferred layout is a persistent trailing inspector that follows the selected series. Apple describes inspectors as updating with the selected item and explicitly allows a split-view pane. A popover anchored to the row is an alternative for quick edits; it obscures part of the table and needs explicit handling of dismissal and drafts. Both are explored in the new concept. [Apple: Panels](https://developer.apple.com/design/human-interface-guidelines/panels).

The editor identifies the selected series and matched rule, with an explicit scope choice:

- **This series only:** store a workspace override for the edited properties; never export it as a reusable predicate. Include/exclude decisions and reasons also remain per import unless separately promoted to a rule.
- **Reusable rule:** edit matching conditions, BIDS entities, and quality expectations. Show the current match set and a per-series impact preview before applying. Applying updates the working configuration and re-evaluates affected series; saving the configuration persists those edits for future imports.

Selection changes and popover dismissal retain draft edits under their original series/rule, without applying them. Revert discards only that editor's draft. A saved configuration contains applied rules/defaults, not unsubmitted drafts or one-off exclusions. A visible dirty indicator distinguishes the working configuration from its saved revision. If multiple rules match, show the conflict instead of silently choosing an editor; an unmatched series gets a Create Rule from Series action in the native implementation.

The toolbar retains the configuration picker and its final Import configuration item. A nearby Settings action opens a sheet for the configuration name, default output folder, and participant/session numbering policy. The sheet can list all rules, including rules with no matches in the current import. Selecting one opens its editor; unmatched rules must remain editable without fabricated scan evidence. The focused mockup only shows rules with current matches. It retains BIDSwiz/dcm2bids import scope, with HeuDiConv deferred.

The native implementation should use SwiftUI selection binding and an inspector or split pane; the alternative uses an anchored popover. Provide keyboard selection and an explicit Edit Rule action. Keep full header browsing in a disclosure or secondary inspector section. Configuration editing should not require navigating away from the series table.


## Iteration 4: accepted inspector structure

Keep the side-by-side table and persistent inspector. Remove the popover alternative and the “This series only / Reusable rule” scope toggle.

The inspector has three separate areas:

1. **Series decision**, at the top: Include and Exclude controls plus an optional exclusion reason. These change only the current import. Unresolved series initially show Needs review with neither choice selected. An explicit Include records the reviewer’s decision even when the acquisition is below its configured minimum; the observation remains visible. No unassigned output can be included. “Use rule recommendation” removes a manual decision.
2. **Matched configuration rule**, the main editor: header predicates, BIDS assignment, and quality expectations. Show “Affects 2 series” and an impact preview before applying edits. Manual Include/Exclude decisions survive rule edits. Applying marks the working configuration dirty; saving persists applied rules/defaults for future imports.
3. **Series assignment**, below the rule: show the current filename and a secondary “Override assignment for this series…” action. Expand a small editor for BIDS assignment fields only. Applied overrides get an explicit indicator and a “Use rule assignment” action to remove them. They do not alter matching criteria, minimum expectations, or Include/Exclude decisions, and are not exported in the reusable configuration.

The updated focused Review mockup checks these behaviors with synthetic scans. The other workflow views remain represented by earlier concepts; actual DICOM parsing and conversion are still not implemented.
