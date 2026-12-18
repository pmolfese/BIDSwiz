// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

struct RecordingStartField: View {
    let target: NativePhysiology.Target
    let defaults: PhysioTiming
    let suggestion: NativePhysiology.OnsetSuggestion?
    let required: Bool
    let apply: (Double?, PhysioRecording.OnsetTrigger?) -> Void
    @State private var draft: String?
    @State private var showGuide = false

    private var local: Double? { target.recording.timing?.start }
    private var effective: Double? { target.settings(defaults).start }
    private var entry: String {
        if let draft { return draft }
        if let local { return String(local) }
        if effective == nil, let suggestion { return String(suggestion.seconds) }
        return ""
    }
    private var input: String { entry.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var seconds: Double? { Double(input) }
    private var valid: Bool { input.isEmpty || seconds?.isFinite == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Start offset (s)")
                TextField(effective.map { String($0) } ?? "Seconds", text: Binding(get: { entry }, set: { draft = $0 }))
                    .frame(width: 92).accessibilityLabel("Recording start offset in seconds")
                    .onSubmit { commit() }
                Button("Apply onset", action: commit).disabled(!valid || seconds == local)
                Button { showGuide = true } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Start offset guide").help("Find the start offset step by step")
                    .popover(isPresented: $showGuide) {
                        OnsetGuide(target: target, defaults: defaults, suggestion: suggestion) { value, trigger in
                            apply(value, trigger)
                            draft = nil
                            showGuide = false
                        }
                    }
            }
            if !valid {
                Text("Enter seconds as a number, for example -2.5.").foregroundStyle(.orange)
            } else if required, case .pairedChannel(let channel) = suggestion?.source {
                Text("Suggested from the paired " + channel.lowercased() + " recording. Apply only if their first samples were recorded together.")
                    .foregroundStyle(.orange)
            } else if required {
                Text("Start offset needed. Open the info button for help finding it.").foregroundStyle(.orange)
            } else if local == nil, let suggestion {
                Text(suggestion.explanation).foregroundStyle(.secondary)
            } else if let trigger = target.recording.onsetTrigger {
                Text("Applied from trigger sample \(trigger.sample) at \(trigger.frequency.formatted()) Hz.").foregroundStyle(.secondary)
            }
        }
        .onChange(of: local) { draft = nil }
    }

    private func commit() {
        guard valid, seconds != local else { return }
        apply(seconds, nil)
        draft = nil
    }
}

private extension NativePhysiology.OnsetSuggestion {
    var explanation: String {
        switch source {
        case .sidecar: return "The recording’s JSON sidecar specifies StartTime of " + String(seconds) + " s."
        case .gePreference: return "Using the GE start offset from Settings (" + String(seconds) + " s)."
        case .protocolDefault: return "The protocol specifies a default offset of " + String(seconds) + " s."
        case .pairedChannel(let channel): return channel + " has an entered offset of " + String(seconds) + " s for this capture. Verify that both channels began together."
        }
    }
}

private struct OnsetGuide: View {
    let target: NativePhysiology.Target
    let defaults: PhysioTiming
    let suggestion: NativePhysiology.OnsetSuggestion?
    let apply: (Double, PhysioRecording.OnsetTrigger?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editedSample: String?
    private var sample: String { editedSample ?? target.recording.onsetTrigger.map { String($0.sample) } ?? "" }
    private var rate: Double? { target.settings(defaults).frequency }

    private var result: Double? {
        guard let sample = sampleNumber, let hz = rate else { return nil }
        return target.onsetAtTrigger(sample: sample, frequency: hz)
    }

    private var sampleNumber: Int? { Int(sample.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private func applyCalculation() {
        guard let result, let sampleNumber, let rate else { return }
        apply(result, .init(sample: sampleNumber, frequency: rate))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start offset · " + target.recording.channel.capitalized).font(.title3.bold())
            if let start = target.recording.timing?.start {
                Text("Applied to this recording: " + String(start) + " s").font(.headline)
                if let trigger = target.recording.onsetTrigger {
                    Text("Calculated from sample \(trigger.sample) at \(trigger.frequency.formatted()) Hz.")
                } else {
                    Text("A start offset is already set. Use the calculator only if you want to replace it using a trigger log.")
                }
            } else if let suggestion {
                Text(suggestion.explanation)
                if case .pairedChannel = suggestion.source {
                    Button("Apply suggested onset to recording") { apply(suggestion.seconds, nil) }
                }
            } else { Text("This recording still needs a start offset.") }
            Divider()
            Text("Calculate from a trigger log").font(.headline)
            Text("Enter the sample where the first saved BOLD volume began. Count from 1 in the original, untrimmed waveform. If you already know the offset in seconds, enter it directly on the recording card.")
            HStack {
                Text("Trigger sample")
                TextField("Sample", text: Binding(get: { sample }, set: { editedSample = $0 }))
                    .accessibilityLabel("Trigger sample").frame(width: 80)
                    .onSubmit { applyCalculation() }
                if let rate { Text("at " + rate.formatted() + " Hz") }
            }
            if rate?.isFinite != true || (rate ?? 0) <= 0 {
                Text("Set the sampling rate under Override timing on the recording card first.").font(.caption)
            } else if target.recording.timing?.frequency == nil && target.recording.metadata == nil && defaults.frequency == nil {
                Text("This rate is estimated. Verify it against your recording settings. To change it, use Override timing on the recording card.").font(.caption)
            }
            if let result, let rate {
                Text("Offset = (1 − " + sample + ") / " + rate.formatted() + " = " + result.formatted(.number.precision(.significantDigits(1...8))) + " s")
            } else if !sample.isEmpty {
                Text("Enter a sample within the recording and a positive sampling rate.").foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Apply to recording", action: applyCalculation)
                    .buttonStyle(.borderedProminent).disabled(result == nil)
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(width: 420)
    }
}

struct RecordingSettingsFields: View {
    @Binding var settings: PhysioTiming
    let perRecording: Bool
    var showsStart = true

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text("Sampling rate (Hz)")
                TextField(perRecording ? "Inherit" : "Automatic", value: $settings.frequency, format: .number).frame(width: 95)
                if showsStart {
                    Text("Start offset (s)")
                    TextField(perRecording ? "Inherit" : "Offset", value: $settings.start, format: .number).frame(width: 95)
                }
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
