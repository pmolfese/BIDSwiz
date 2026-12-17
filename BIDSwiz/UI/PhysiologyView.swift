// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI
import UniformTypeIdentifiers

private struct PhysiologyReview {
    let families: [DICOMSeries]
    let members: [String: [DICOMSeries]]
    let assessments: [String: SeriesAssessment]
    let recordings: [PhysioRecording]
    let targets: [String: NativePhysiology.Target]
    let stemCounts: [String: Int]
    let peers: [String: Set<String>]

    init(workspace: ImportWorkspace, assessments: [SeriesAssessment]) {
        let bold = assessments.filter { $0.status == "Included" && $0.output?.suffix == "bold" }
        self.assessments = Dictionary(uniqueKeysWithValues: bold.map { ($0.id, $0) })
        let included = Set(bold.map(\.id))
        let rows = workspace.series.filter { included.contains($0.id) }
        members = Dictionary(grouping: rows, by: \.acquisitionID)
        var seen = Set<String>()
        families = rows.filter { seen.insert($0.acquisitionID).inserted }
        recordings = workspace.physiology ?? []
        let planned = NativePhysiology.targets(workspace, assessments)
        targets = Dictionary(uniqueKeysWithValues: planned.map { ($0.recording.id, $0) })
        stemCounts = Dictionary(grouping: planned, by: \.stem).mapValues(\.count)
        var peers: [String: Set<String>] = [:]
        for target in planned {
            let id = target.recording.acquisitionID
            peers[id, default: []].formUnion(target.conflictingAcquisitionIDs)
            for other in target.conflictingAcquisitionIDs { peers[other, default: []].insert(id) }
        }
        self.peers = peers
    }

    func namingIssue(_ row: DICOMSeries) -> String? {
        let others = conflictingFamilies(row)
        if !others.isEmpty {
            let series = ([row] + others).map { "Series " + $0.number }.formatted(.list(type: .and))
            return series + " match the same physiology filename because it omits echo numbers. Give each acquisition a different run number (for example, 1 and 2), or use acquisition labels that describe their scan settings."
        }
        if targets.values.contains(where: { $0.recording.acquisitionID == row.acquisitionID && $0.inconsistentLabels }) {
            return "The images in this acquisition have different BOLD labels. Use a common run number and acquisition label across its echoes. Check the remaining filename fields in Review series if the names still differ."
        }
        return nil
    }

    func conflictingFamilies(_ row: DICOMSeries) -> [DICOMSeries] {
        families.filter { peers[row.acquisitionID]?.contains($0.acquisitionID) == true }
    }

    func recordingIssues(_ recording: PhysioRecording, timing: PhysioTiming?) -> [NativePhysiology.RecordingIssue] {
        guard let timing, let target = targets[recording.id] else { return [] }
        return target.recordingIssues(timing, duplicate: !target.ambiguous && stemCounts[target.stem, default: 0] > 1)
    }

    func blockers(_ row: DICOMSeries, linked: [PhysioRecording], timing: PhysioTiming?) -> [String] {
        guard let timing else { return [] }
        var reasons: [String] = []
        let peers = conflictingFamilies(row)
        if !peers.isEmpty {
            reasons.append("Filename also matches " + peers.map { "Series " + $0.number }.formatted(.list(type: .and)))
        }
        if linked.contains(where: { targets[$0.id]?.inconsistentLabels == true }) { reasons.append("Echo or part labels disagree") }
        for issue in NativePhysiology.RecordingIssue.allCases {
            let channels = linked.filter { recordingIssues($0, timing: timing).contains(issue) }.map { $0.channel.capitalized }
            if !channels.isEmpty { reasons.append(issue.rawValue + " · " + channels.formatted(.list(type: .and))) }
        }
        return reasons
    }
}

struct PhysiologyView: View {
    static let preferenceKey = "alwaysShowPhysiology"
    @ObservedObject var store: AppStore
    private enum Selection: Hashable { case acquisition(String), recording(String) }
    @State private var selection: Selection?
    @State private var dropTargeted = false
    @State private var showDefaults = false

    var body: some View {
        let review = PhysiologyReview(workspace: store.workspace, assessments: store.assessments)
        let unmatched = review.recordings.filter { review.members[$0.acquisitionID] == nil }
        let choices = review.families.map { Selection.acquisition($0.acquisitionID) } + unmatched.map { Selection.recording($0.id) }
        GeometryReader { window in
            HSplitView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Physiology and eye tracking").font(.title.bold())
                    if store.workspace.series.isEmpty {
                        ContentUnavailableView("Import a DICOM study first", systemImage: "waveform.path.ecg")
                    } else {
                        dropArea
                        if !review.recordings.isEmpty {
                            Toggle("Export recordings with BOLD runs", isOn: Binding(
                                get: { store.config.enabledPhysiologyTiming != nil },
                                set: { store.config.exportPhysiology = $0; store.dirty = true; store.refresh() }))
                            Button("Protocol timing defaults…") { showDefaults = true }
                                .disabled(store.config.enabledPhysiologyTiming == nil)
                                .popover(isPresented: $showDefaults) {
                                    VStack(alignment: .leading, spacing: 12) {
                                        Text("Protocol timing defaults").font(.headline)
                                        Text("Leave the rate empty to estimate it from the recording and BOLD duration. BIDS recordings use timing from their sidecars. Start is the first sample’s time relative to the first saved BOLD volume.")
                                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                                        RecordingSettingsFields(settings: Binding(get: { store.config.recordingTiming }, set: {
                                            store.config.physiologyTiming = $0; store.dirty = true
                                        }), perRecording: false)
                                        Button("Done") { showDefaults = false }
                                    }.padding(16).frame(width: 460).textFieldStyle(.roundedBorder)
                                }
                        }
                        List(selection: $selection) {
                            if !review.families.isEmpty {
                                Section("BOLD acquisitions") {
                                    ForEach(review.families) { row in
                                        let linked = review.recordings.filter { $0.acquisitionID == row.acquisitionID }
                                        let timing = store.config.enabledPhysiologyTiming
                                        let reasons = review.blockers(row, linked: linked, timing: timing)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(seriesTitle(row)).fontWeight(.medium).lineLimit(2)
                                            Text(studyLabel(row) + " · " + (linked.isEmpty ? "No recordings" : linked.map { $0.channel.capitalized }.joined(separator: ", ")))
                                                .font(.caption).foregroundStyle(.secondary)
                                            ForEach(reasons, id: \.self) { reason in
                                                Label(reason, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
                                            }
                                        }.padding(.vertical, 3).tag(Selection.acquisition(row.acquisitionID))
                                    }
                                }
                            }
                            if !unmatched.isEmpty {
                                Section("Other recordings") {
                                    ForEach(unmatched) { recording in
                                        VStack(alignment: .leading) {
                                            Text(recording.originalName).lineLimit(2)
                                            Text(recording.acquisitionID.isEmpty ? "Choose a BOLD acquisition" : "Outside included BOLD runs")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }.tag(Selection.recording(recording.id))
                                    }
                                }
                            }
                        }.listStyle(.inset)
                    }
                }.padding(18).frame(minWidth: 330, idealWidth: 470, maxWidth: max(330, window.size.width * 0.45), maxHeight: .infinity, alignment: .topLeading)
                GeometryReader { viewport in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if case .acquisition(let id) = selection, let rows = review.members[id], let row = rows.first {
                                acquisitionInspector(row, rows: rows, review: review)
                            } else if case .recording(let id) = selection, let recording = unmatched.first(where: { $0.id == id }) {
                                Text("Recording assignment").font(.title2.bold())
                                Text(recording.acquisitionID.isEmpty ? "Choose the BOLD run acquired with this recording." : "This recording is skipped while its BOLD acquisition is outside the included runs.")
                                recordingEditor(recording, review: review)
                            } else {
                                ContentUnavailableView("Select an acquisition or recording", systemImage: "waveform")
                            }
                        }.padding(20).frame(width: viewport.size.width, alignment: .leading)
                    }.id(selection)
                }.frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .textFieldStyle(.roundedBorder)
        .onChange(of: choices, initial: true) { _, choices in
            if let selection, choices.contains(selection) { return }
            if let first = unmatched.first(where: { $0.acquisitionID.isEmpty }) { selection = .recording(first.id) }
            else if let first = review.families.first(where: { review.namingIssue($0) != nil }) { selection = .acquisition(first.acquisitionID) }
            else { selection = choices.first }
        }
    }

    private var dropArea: some View {
        HStack {
            Label("Drop recordings here", systemImage: "waveform").font(.headline)
            Spacer()
            Button("Choose recordings…") { store.chooseRecordings() }
        }.padding(12)
            .background(Color.accentColor.opacity(dropTargeted ? 0.12 : 0.04), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(dropTargeted ? 1 : 0.5),
                                                                   style: StrokeStyle(lineWidth: 1.5, dash: [6])))
            .help("Drop GE ECG/Resp .1D files, a supplementary folder, or BIDS _physio.tsv.gz recordings with their JSON sidecars.")
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                guard !store.busy else { return false }
                return DropCollector.load(providers, completion: store.attachRecordings)
            }
    }

    private func seriesTitle(_ row: DICOMSeries) -> String {
        "Series " + row.number + " · " + (row.headers["SeriesDescription"] ?? row.name)
    }

    private func studyLabel(_ row: DICOMSeries) -> String {
        guard let study = store.workspace.studies.first(where: { $0.id == row.studyID }) else { return "Study" }
        return "sub-" + study.participant + (study.session.isEmpty ? "" : " · ses-" + study.session)
    }

    @ViewBuilder private func acquisitionInspector(_ row: DICOMSeries, rows: [DICOMSeries], review: PhysiologyReview) -> some View {
        let linked = review.recordings.filter { $0.acquisitionID == row.acquisitionID }
        let records = rows.compactMap { review.assessments[$0.id] }
        let echoes = Set(records.compactMap { $0.output?.entities["echo"].flatMap(Int.init) }).sorted()
        Text(seriesTitle(row)).font(.title2.bold())
        let rules = Set(records.compactMap(\.ruleName)).sorted()
        if !rules.isEmpty {
            LabeledContent(rules.count == 1 ? "Review rule" : "Review rules", value: rules.joined(separator: ", "))
        }
        if !echoes.isEmpty {
            Text("Each linked recording covers " + (echoes.count == 1 ? "echo " : "echoes ") + echoes.map(String.init).joined(separator: ", ") + " of this acquisition.")
        }
        if let issue = review.namingIssue(row), store.config.enabledPhysiologyTiming != nil {
            Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("BOLD filename labels").font(.headline)
            Text("BIDSwiz uses the Review labels and adds a run number when acquisitions share a recording filename. You can override the labels for this import.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(["run", "acq"], id: \.self) { key in
                PhysiologyLabelField(key: key, overrides: Set(rows.map { $0.filenameLabels?[key] ?? "" }),
                    resolved: Set(records.map { $0.output?.entities[key] ?? "" })) { value in
                        store.setFilenameLabel(value, for: key, seriesIDs: Set(rows.map(\.id)))
                    }
            }
            if let first = records.first {
                Text((first.preview as NSString).lastPathComponent).font(.caption.monospaced()).textSelection(.enabled)
            }
            if review.targets.values.contains(where: { $0.recording.acquisitionID == row.acquisitionID && $0.inconsistentLabels }) {
                Button("Review BOLD series") {
                    store.selectedSeriesIDs = Set(rows.map(\.id))
                    store.page = "Review series"
                }
            }
        }.id(row.acquisitionID)
        Divider()
        Text("Linked recordings").font(.headline)
        if linked.isEmpty { Text("No recordings assigned to this acquisition.").foregroundStyle(.secondary) }
        ForEach(linked) { recording in recordingEditor(recording, review: review) }
    }

    private func recordingEditor(_ recording: PhysioRecording, review: PhysiologyReview) -> some View {
        let overrides = field(recording.id, \.timing, fallback: nil)
        let assignment = field(recording.id, \.acquisitionID, fallback: "")
        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text(recording.channel.capitalized).font(.headline)
                Text(recording.originalName).font(.caption).textSelection(.enabled)
                Picker("BOLD acquisition", selection: Binding(get: { assignment.wrappedValue }, set: { id in
                    assignment.wrappedValue = id
                    store.refresh()
                    selection = id.isEmpty ? .recording(recording.id) : .acquisition(id)
                })) {
                    Text("Choose a run").tag("")
                    if !recording.acquisitionID.isEmpty && review.members[recording.acquisitionID] == nil {
                        Text("Outside included BOLD runs").tag(recording.acquisitionID)
                    }
                    ForEach(review.families) { row in
                        let name = review.assessments[row.id]?.ruleName ?? row.name
                        Text("Series " + row.number + " · " + name + " · " + studyLabel(row)).tag(row.acquisitionID)
                    }
                }
                if let target = review.targets[recording.id] {
                    let issues = review.recordingIssues(recording, timing: store.config.enabledPhysiologyTiming)
                    ForEach(issues.filter { $0 != .start }, id: \.self) { issue in
                        Label(issue.message(for: target), systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(.orange)
                    }
                    RecordingStartField(target: target, defaults: store.config.recordingTiming,
                                        suggestion: target.onsetSuggestion(store.config.recordingTiming, recordings: review.recordings),
                                        required: issues.contains(.start)) { start, trigger in
                        if let index = store.workspace.physiology?.firstIndex(where: { $0.id == recording.id }) {
                            store.workspace.physiology?[index].applyOnset(start, trigger: trigger)
                        }
                    }
                }
                Toggle("Override timing for this recording", isOn: Binding(get: { overrides.wrappedValue != nil }, set: {
                    overrides.wrappedValue = $0 ? PhysioTiming() : nil
                }))
                if recording.timing != nil {
                    RecordingSettingsFields(settings: Binding(get: { overrides.wrappedValue ?? PhysioTiming() },
                                                              set: { overrides.wrappedValue = $0 }), perRecording: true,
                                            showsStart: review.targets[recording.id] == nil)
                }
                if let target = review.targets[recording.id] {
                    let settings = target.settings(store.config.recordingTiming)
                    if let hz = settings.frequency {
                        let estimated = recording.timing?.frequency == nil && recording.metadata == nil && store.config.recordingTiming.frequency == nil
                        if estimated, let duration = target.duration, let count = recording.sampleCount {
                            Text("Estimated " + hz.formatted() + " Hz from " + count.formatted() + " samples over " + duration.formatted() + " s of BOLD.")
                        } else { Text("Sampling rate " + hz.formatted() + " Hz") }
                        if let start = settings.start, hz > 0, let count = recording.sampleCount, let kept = settings.keptSamples(count) {
                            Text("Export " + kept.count.formatted() + " samples · StartTime " + (start + Double(kept.lowerBound) / hz).formatted() + " s")
                        }
                    }
                    Text(target.stem + ".tsv.gz").font(.caption.monospaced()).textSelection(.enabled)
                }
                Button("Remove recording") {
                    store.workspace.physiology?.removeAll { $0.id == recording.id }
                    store.refresh()
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private func field<T>(_ id: String, _ key: WritableKeyPath<PhysioRecording, T>, fallback: T) -> Binding<T> {
        Binding(get: { store.workspace.physiology?.first { $0.id == id }?[keyPath: key] ?? fallback }, set: { value in
            if let i = store.workspace.physiology?.firstIndex(where: { $0.id == id }) { store.workspace.physiology?[i][keyPath: key] = value }
        })
    }
}

private struct PhysiologyLabelField: View {
    let key: String
    let overrides: Set<String>
    let resolved: Set<String>
    let apply: (String?) -> Void
    @State private var draft = ""

    var body: some View {
        let valid = draft.isEmpty || NativeRules.validFilenameLabel(draft, for: key)
        let changed = overrides != [draft]
        let inherited = resolved.count == 1 ? resolved.first ?? "" : "Mixed"
        HStack {
            Text(key == "run" ? "Run number" : "Acquisition label").frame(width: 110, alignment: .leading)
            TextField(inherited.isEmpty ? "Automatic" : inherited, text: $draft)
                .accessibilityLabel(key == "run" ? "Run number" : "Acquisition label")
                .onSubmit { commit() }
            Button("Apply", action: commit).disabled(!valid || !changed)
        }
        .onChange(of: overrides, initial: true) { _, values in draft = values.count == 1 ? values.first ?? "" : "" }
        if !valid {
            Text(key == "run" ? "Enter a whole number of 1 or greater." : "Use letters and digits for the acquisition label.")
                .font(.caption).foregroundStyle(.orange)
        }
    }

    private func commit() {
        guard overrides != [draft], draft.isEmpty || NativeRules.validFilenameLabel(draft, for: key) else { return }
        apply(draft.isEmpty ? nil : draft)
    }
}
