//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.


import SwiftUI

struct ScanPreviewButton: View {
    let series: DICOMSeries
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: { Image(systemName: "eye") }
            .buttonStyle(.borderless)
            .accessibilityLabel("Preview series \(series.number), \(series.name)")
            .help("Preview center slices")
            .popover(isPresented: $presented) {
                ScanPreviewPopover(series: series)
            }
    }
}

private struct ScanPreviewPopover: View {
    let series: DICOMSeries
    @State private var slices: [NativeSlice]?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(series.name).font(.headline)
            if let slices {
                HStack(spacing: 8) {
                    ForEach(slices.indices, id: \.self) { index in
                        let slice = slices[index]
                        VStack {
                            ZStack {
                                Color.black
                                if let provider = CGDataProvider(data: slice.pixels as CFData),
                                   let image = CGImage(width: slice.width, height: slice.height,
                                       bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: slice.width,
                                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                                    Image(decorative: image, scale: 1).resizable().aspectRatio(slice.aspect, contentMode: .fit)
                                }
                            }.frame(width: 166, height: 166)
                            Text(["X · YZ plane", "Y · XZ plane", "Z · XY plane"][index]).font(.caption)
                        }
                    }
                }
                Text("Center slices in native voxel axes · Volume 1").font(.caption).foregroundStyle(.secondary)
            } else if let error {
                Text(error).font(.callout).textSelection(.enabled)
            } else {
                ProgressView("Reading center slices…")
                    .controlSize(.small)
            }
        }.padding(16).frame(width: 550, alignment: .leading)
        .task(id: series.id) {
            do {
                let result = try await NativeScanPreview.load(series: series)
                try Task.checkCancellation()
                slices = result
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct FilenameExplanationButton: View {
    let record: SeriesAssessment
    let series: DICOMSeries
    let schema: NativeFilenameSchema?
    let mapping: MappingRule?
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            Image(systemName: "info.circle")
        }
            .buttonStyle(.borderless)
            .help("Why this name?")
            .accessibilityLabel("Why this name?")
            .popover(isPresented: $presented) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Why this name?").font(.headline)
                    Text(URL(fileURLWithPath: record.preview).lastPathComponent)
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    if let schema {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 9) {
                                ForEach(schema.reasons(record: record, series: series, rule: mapping)) { reason in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(reason.token).font(.system(.callout, design: .monospaced).weight(.semibold))
                                        Text(reason.detail).foregroundStyle(.secondary)
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Link("BIDS \(schema.bidsVersion) filename entities", destination: URL(string: "https://bids-specification.readthedocs.io/en/v\(schema.bidsVersion)/appendices/entity-table.html")!)
                    } else { Text("The selected BIDS schema could not be loaded.") }
                }.padding(16).frame(width: 430, height: 350)
            }
    }
}
