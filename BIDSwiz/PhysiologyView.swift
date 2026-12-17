// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI
import UniformTypeIdentifiers

struct PhysiologyView: View {
    static let preferenceKey = "alwaysShowPhysiology"
    @State private var dropTargeted = false
    @ObservedObject var store: AppStore
    var families: [DICOMSeries] {
        let ids = Set(store.assessments.filter { $0.status == "Included" && $0.output?.suffix == "bold" }.map(\.id))
        var seen = Set<String>()
        return store.workspace.series.filter { ids.contains($0.id) && seen.insert($0.acquisitionID).inserted }
    }

    var body: some View {
        let recordings = store.workspace.physiology ?? []
        let targets = NativePhysiology.targets(store.workspace, store.assessments)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Physiology and eye tracking").font(.largeTitle.bold())
                if store.workspace.series.isEmpty {
                    ContentUnavailableView("Import a DICOM study first", systemImage: "waveform.path.ecg")
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: "waveform").font(.title2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Drop physiology or eye-tracking recordings here").font(.headline)
                            Text("GE ECG/Resp .1D files, a supplementary folder, or BIDS _physio.tsv.gz recordings with their JSON sidecars.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Choose recordings…") { store.chooseRecordings() }
                    }.padding(20)
                        .background(Color.accentColor.opacity(dropTargeted ? 0.12 : 0.04), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(dropTargeted ? 1 : 0.5),
                                                                                style: StrokeStyle(lineWidth: 1.5, dash: [6])))
                        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                            guard !store.busy else { return false }
                            return DropCollector.load(providers, completion: store.attachRecordings)
                        }
                }
                if !recordings.isEmpty {
                    Toggle("Export recordings with the matching BOLD runs", isOn: Binding(
                        get: { store.config.enabledPhysiologyTiming != nil },
                        set: { store.config.exportPhysiology = $0; store.dirty = true }))
                    if store.config.enabledPhysiologyTiming != nil {
                        Text("Protocol defaults").font(.headline)
                        Text("Leave Hz empty to estimate it from the full recording and BOLD duration. BIDS recordings use timing from their JSON. Start is the time of the original first sample relative to the first saved BOLD volume.")
                            .font(.caption).foregroundStyle(.secondary)
                        RecordingSettingsFields(settings: Binding(get: { store.config.recordingTiming }, set: { value in
                            store.config.physiologyTiming = value
                            store.dirty = true
                        }), perRecording: false)
                    }
                    if let issue = NativePhysiology.issue(store.workspace, store.assessments, store.config.enabledPhysiologyTiming) {
                        Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    }
                    ForEach(recordings) { recording in
                        DisclosureGroup {
                            Picker("BOLD acquisition", selection: field(recording.id, \.acquisitionID, fallback: "")) {
                                Text("Choose a run").tag("")
                                if !recording.acquisitionID.isEmpty && !families.contains(where: { $0.acquisitionID == recording.acquisitionID }) {
                                    Text("Outside included BOLD runs").tag(recording.acquisitionID)
                                }
                                ForEach(families) { row in Text("\(row.number) · \(row.name) · " + (store.workspace.studies.first(where: { $0.id == row.studyID })?.participant ?? "")).tag(row.acquisitionID) }
                            }
                            let overrides = field(recording.id, \.timing, fallback: nil)
                            Toggle("Override settings for this recording", isOn: Binding(get: { overrides.wrappedValue != nil }, set: { enabled in
                                overrides.wrappedValue = enabled ? PhysioTiming() : nil
                            }))
                            if recording.timing != nil {
                                RecordingSettingsFields(settings: Binding(get: { overrides.wrappedValue ?? PhysioTiming() },
                                                                          set: { overrides.wrappedValue = $0 }), perRecording: true)
                            }
                            if let target = targets.first(where: { $0.recording.id == recording.id }) {
                                let settings = target.settings(store.config.recordingTiming)
                                if let estimate = target.estimatedFrequency, let seconds = target.duration, let count = recording.sampleCount, recording.metadata == nil {
                                    Text("Rate estimate: " + estimate.formatted(.number.precision(.fractionLength(0...3))) + " Hz from " +
                                         count.formatted() + " samples over " + seconds.formatted() + " s of BOLD. Check the rate if the recording spans a different interval.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if let count = recording.sampleCount, let kept = settings.keptSamples(count),
                                   let hz = settings.frequency, hz > 0, let start = settings.start {
                                    Text("Export: " + kept.count.formatted() + " samples · StartTime " +
                                         (start + Double(kept.lowerBound) / hz).formatted(.number.precision(.fractionLength(0...6))) + " s")
                                        .font(.callout)
                                }
                                Text(target.ambiguous ? "Use distinct acq or run labels for these acquisitions." : target.stem + ".tsv.gz").font(.caption)
                            }
                            Button("Remove recording") { store.workspace.physiology?.removeAll { $0.id == recording.id } }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                let row = families.first { $0.acquisitionID == recording.acquisitionID }
                                Text(recording.channel.capitalized + (row.map { " · Series " + $0.number + " · " + $0.name } ??
                                     (recording.acquisitionID.isEmpty ? " · Choose a run" : " · Outside included BOLD runs"))).fontWeight(.medium)
                                HStack {
                                    Text(recording.originalName)
                                    if let target = targets.first(where: { $0.recording.id == recording.id }),
                                       let hz = target.settings(store.config.recordingTiming).frequency {
                                        let estimated = recording.timing?.frequency == nil && recording.metadata == nil && store.config.recordingTiming.frequency == nil
                                        Text((estimated ? "Estimated " : "") + hz.formatted(.number.precision(.fractionLength(0...3))) + " Hz")
                                    }
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(30)
        }.textFieldStyle(.roundedBorder)
    }

    private func field<T>(_ id: String, _ key: WritableKeyPath<PhysioRecording, T>, fallback: T) -> Binding<T> {
        Binding(get: { store.workspace.physiology?.first { $0.id == id }?[keyPath: key] ?? fallback }, set: { value in
            if let i = store.workspace.physiology?.firstIndex(where: { $0.id == id }) { store.workspace.physiology?[i][keyPath: key] = value }
        })
    }

}

private struct RecordingSettingsFields: View {
    @Binding var settings: PhysioTiming
    let perRecording: Bool

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text("Sampling rate (Hz)")
                TextField(perRecording ? "Inherit" : "Automatic", value: $settings.frequency, format: .number).frame(width: 95)
                Text("Start (s)")
                TextField(perRecording ? "Inherit" : "Offset", value: $settings.start, format: .number).frame(width: 95)
            }
            GridRow {
                Text("Trim front (samples)")
                TextField(perRecording ? "Inherit" : "0", value: $settings.trimFront, format: .number).frame(width: 95)
                Text("Trim back (samples)")
                TextField(perRecording ? "Inherit" : "0", value: $settings.trimBack, format: .number).frame(width: 95)
            }
        }.fixedSize()
    }
}
