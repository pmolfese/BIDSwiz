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
                            Text("FMRIF ECG/Resp .1D files, a supplementary folder, or BIDS _physio.tsv.gz files with their JSON sidecars.")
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
                        get: { store.config.physiologyTiming != nil },
                        set: { store.config.physiologyTiming = $0 ? PhysioTiming(frequency: 50) : nil; store.dirty = true }))
                    if store.config.physiologyTiming != nil {
                        Text("Protocol timing for FMRIF waveforms. Start is seconds relative to the first saved BOLD volume.").font(.caption)
                        HStack {
                            Text("Sampling Hz")
                            TextField("Hz", value: protocolField(\.frequency), format: .number).frame(width: 80)
                            Text("Start (s)")
                            TextField("Offset", value: protocolField(\.start), format: .number).frame(width: 80)
                        }
                    }
                    if let issue = NativePhysiology.issue(store.workspace, store.assessments, store.config.physiologyTiming) {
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
                            Toggle("Use recording-specific timing", isOn: Binding(get: { recording.timing != nil }, set: { enabled in
                                field(recording.id, \.timing, fallback: nil).wrappedValue = enabled ? store.config.physiologyTiming ?? PhysioTiming() : nil
                            }))
                            if recording.timing != nil {
                                HStack {
                                    Text("Sampling Hz")
                                    TextField("Hz", value: timingField(recording, \.frequency), format: .number).frame(width: 80)
                                    Text("Start (s)")
                                    TextField("Offset", value: timingField(recording, \.start), format: .number).frame(width: 80)
                                }
                            }
                            if let target = targets.first(where: { $0.recording.id == recording.id }) {
                                Text(target.ambiguous ? "Use distinct acq or run labels for these acquisitions." : target.stem + ".tsv.gz").font(.caption)
                            }
                            Button("Remove recording") { store.workspace.physiology?.removeAll { $0.id == recording.id } }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                let row = families.first { $0.acquisitionID == recording.acquisitionID }
                                Text(recording.channel.capitalized + (row.map { " · Series " + $0.number + " · " + $0.name } ??
                                     (recording.acquisitionID.isEmpty ? " · Choose a run" : " · Outside included BOLD runs"))).fontWeight(.medium)
                                Text(recording.originalName).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(30)
        }.textFieldStyle(.roundedBorder)
    }

    private func protocolField(_ key: WritableKeyPath<PhysioTiming, Double?>) -> Binding<Double?> {
        Binding(get: { store.config.physiologyTiming?[keyPath: key] }, set: { store.config.physiologyTiming?[keyPath: key] = $0; store.dirty = true })
    }

    private func field<T>(_ id: String, _ key: WritableKeyPath<PhysioRecording, T>, fallback: T) -> Binding<T> {
        Binding(get: { store.workspace.physiology?.first { $0.id == id }?[keyPath: key] ?? fallback }, set: { value in
            if let i = store.workspace.physiology?.firstIndex(where: { $0.id == id }) { store.workspace.physiology?[i][keyPath: key] = value }
        })
    }

    private func timingField(_ rec: PhysioRecording, _ key: WritableKeyPath<PhysioTiming, Double?>) -> Binding<Double?> {
        let timing = field(rec.id, \.timing, fallback: nil)
        return Binding(get: { timing.wrappedValue?[keyPath: key] }, set: { timing.wrappedValue?[keyPath: key] = $0 })
    }
}
