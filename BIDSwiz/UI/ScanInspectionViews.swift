//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.


import SwiftUI

struct ScanPreviewButton: View {
    let scans: [DICOMSeries]
    @State private var presented = false

    var body: some View {
        if let first = scans.first {
            let grouped = scans.count > 1
            Button { presented = true } label: { Image(systemName: "eye") }
                .buttonStyle(.borderless)
                .accessibilityLabel(grouped ? "Preview \(scans.count) echoes, series \(first.number)" : "Preview series \(first.number), \(first.name)")
                .help(grouped ? "Compare echo center slices" : "Preview center slices")
                .popover(isPresented: $presented) {
                    if grouped {
                        EchoPreviewPopover(scans: scans)
                    } else {
                        ScanPreviewPopover(series: first)
                    }
                }
        }
    }
}

private struct EchoPreviewPopover: View {
    // Review supplies the acquisition members in echo-number order.
    let scans: [DICOMSeries]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Series \(scans[0].number) · \(scans.count) echoes").font(.headline)
            if scans.count > 4 {
                HStack(spacing: 12) {
                    tile(scans[0])
                    VStack(spacing: 2) {
                        Image(systemName: "ellipsis")
                        Text("\(scans.count - 2) more").font(.caption)
                    }.foregroundStyle(.secondary)
                    tile(scans[scans.count - 1])
                }
            } else {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    GridRow { ForEach(scans.prefix(2)) { tile($0) } }
                    if scans.count > 2 {
                        GridRow { ForEach(scans.dropFirst(2)) { tile($0) } }
                    }
                }
            }
            Text("Center slice in native XY plane · Volume 1").font(.caption).foregroundStyle(.secondary)
        }.padding(16)
    }

    private func tile(_ scan: DICOMSeries) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LoadedScanSlices(series: scan) { slices in
                SliceImage(slice: slices[2])
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Center slice for echo \(scan.echoIndex ?? 1)")
            }
            .frame(width: 150, height: 126)
            HStack {
                Text("Echo \(scan.echoIndex ?? 1)").fontWeight(.medium)
                if let time = scan.headers["EchoTime"] {
                    Text("TE " + time + " ms").foregroundStyle(.secondary)
                }
            }.font(.caption)
        }
    }
}

private struct ScanPreviewPopover: View {
    let series: DICOMSeries

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(series.name).font(.headline)
            LoadedScanSlices(series: series) { slices in
                HStack(spacing: 8) {
                    ForEach(slices.indices, id: \.self) { index in
                        VStack {
                            SliceImage(slice: slices[index]).frame(width: 166, height: 166)
                            Text(["X · YZ plane", "Y · XZ plane", "Z · XY plane"][index]).font(.caption)
                        }
                    }
                }
                Text("Center slices in native voxel axes · Volume 1").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(16).frame(width: 550, alignment: .leading)
    }
}

private struct SliceImage: View {
    let slice: NativeSlice

    var body: some View {
        ZStack {
            Color.black
            if let provider = CGDataProvider(data: slice.pixels as CFData),
               let image = CGImage(width: slice.width, height: slice.height,
                                   bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: slice.width,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
                Image(decorative: image, scale: 1).resizable().aspectRatio(slice.aspect, contentMode: .fit)
            }
        }
    }
}

private struct LoadedScanSlices<Content: View>: View {
    let series: DICOMSeries
    @ViewBuilder let content: ([NativeSlice]) -> Content
    @State private var slices: [NativeSlice]?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let slices { content(slices) }
            else if let error { Text(error).font(.callout).textSelection(.enabled) }
            else { ProgressView("Reading center slices…").controlSize(.small) }
        }
        .task(id: series.id) {
            slices = nil
            error = nil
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
