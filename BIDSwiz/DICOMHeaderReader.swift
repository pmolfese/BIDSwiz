//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.
//
// The notice above covers original BIDSwiz contributions. Element/VR decoding
// and sequence traversal are adapted from dicom-rs 0.10.0 under its MIT option.
// Copyright (c) 2016 Eduardo Pinho. See Resources/Licenses/dicom-rs-MIT.txt
// and THIRD_PARTY_NOTICES.md. The adapted portions retain that license.

import Foundation

private protocol DICOMBytes: AnyObject {
    var position: UInt64 { get }
    var remaining: UInt64? { get }
    func read(_ count: Int, allowEOF: Bool) throws -> [UInt8]
    func skip(_ count: UInt32) throws
}

private final class DICOMFileBytes: DICOMBytes {
    let file: FileHandle
    let size: UInt64
    var position: UInt64 = 0
    var remaining: UInt64? { size - min(size, position) }
    private var buffer: [UInt8] = []
    private var bufferStart: UInt64 = 0
    init(_ path: String) throws {
        file = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        size = try file.seekToEnd()
    }
    deinit { try? file.close() }
    func read(_ count: Int, allowEOF: Bool = false) throws -> [UInt8] {
        if allowEOF && position == size { return [] }
        guard count >= 0, UInt64(count) <= remaining! else { throw DICOMHeaderReader.invalid("Truncated header element.") }
        if count == 0 { return [] }
        if position < bufferStart || position + UInt64(count) > bufferStart + UInt64(buffer.count) {
            try file.seek(toOffset: position)
            bufferStart = position
            buffer = Array(try file.read(upToCount: max(count, 32768)) ?? Data())
        }
        let offset = Int(position - bufferStart)
        guard count <= buffer.count - offset else { throw DICOMHeaderReader.invalid("Truncated header element.") }
        position += UInt64(count)
        return Array(buffer[offset..<(offset + count)])
    }
    func skip(_ count: UInt32) throws {
        guard UInt64(count) <= remaining! else { throw DICOMHeaderReader.invalid("Element length exceeds file size.") }
        position += UInt64(count)
    }
}

/// The equivalent of dicom-rs's FlateAdapter, using macOS zlib rather than
/// the Rust flate2 crate. Inflates only bytes requested by the header reader.
private final class DICOMDeflateBytes: DICOMBytes {
    let source: DICOMFileBytes
    let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    let input = UnsafeMutablePointer<UInt8>.allocate(capacity: 32768)
    var position: UInt64 = 0
    var remaining: UInt64? { nil }
    var ended = false
    var initialized = false
    init(_ source: DICOMFileBytes) throws {
        self.source = source
        stream.initialize(to: z_stream())
        let status = inflateInit2_(stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw DICOMHeaderReader.invalid("Could not initialize deflated header reader.") }
        initialized = true
    }
    deinit {
        if initialized { inflateEnd(stream) }
        stream.deinitialize(count: 1); stream.deallocate(); input.deallocate()
    }
    func read(_ count: Int, allowEOF: Bool = false) throws -> [UInt8] {
        if count == 0 { return [] }
        guard count > 0, position + UInt64(count) <= DICOMHeaderReader.headerLimit else { throw DICOMHeaderReader.invalid("Inflated header exceeds import limit.") }
        let output = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        defer { output.deallocate(); stream.pointee.next_out = nil; stream.pointee.avail_out = 0 }
        stream.pointee.next_out = output; stream.pointee.avail_out = uInt(count)
        while stream.pointee.avail_out > 0 && !ended {
            if stream.pointee.avail_in == 0 {
                let chunk = try source.read(Int(min(32768, source.remaining!)), allowEOF: true)
                guard !chunk.isEmpty else { throw DICOMHeaderReader.invalid("Truncated deflated header stream.") }
                input.update(from: chunk, count: chunk.count)
                stream.pointee.next_in = input; stream.pointee.avail_in = uInt(chunk.count)
            }
            let status = inflate(stream, Z_NO_FLUSH)
            if status == Z_STREAM_END { ended = true }
            else if status != Z_OK { throw DICOMHeaderReader.invalid("Invalid deflated header stream.") }
        }
        let received = count - Int(stream.pointee.avail_out)
        position += UInt64(received)
        if received == 0 && allowEOF { return [] }
        guard received == count else { throw DICOMHeaderReader.invalid("Truncated deflated header element.") }
        return Array(UnsafeBufferPointer(start: output, count: count))
    }
    func skip(_ count: UInt32) throws {
        var left = UInt64(count)
        while left > 0 {
            let size = Int(min(left, 32768)); _ = try read(size); left -= UInt64(size)
        }
    }
}

/// Selected top-level MRI headers, without a pixel decoder or full object model.
/// This is a scoped adaptation, not the complete dicom-rs toolkit.
final class DICOMHeaderReader {
    struct Field { let name: String; let vr: String }
    struct Element { let tag: UInt32; let vr: String; let length: UInt32 }
    static let headerLimit: UInt64 = 512 * 1024 * 1024
    static let fields: [UInt32: Field] = [
        0x00080005: Field(name: "SpecificCharacterSet", vr: "CS"),
        0x00080008: Field(name: "ImageType", vr: "CS"),
        0x00080018: Field(name: "SOPInstanceUID", vr: "UI"),
        0x00080020: Field(name: "StudyDate", vr: "DA"),
        0x00080060: Field(name: "Modality", vr: "CS"),
        0x00080070: Field(name: "Manufacturer", vr: "LO"),
        0x00081030: Field(name: "StudyDescription", vr: "LO"),
        0x0008103e: Field(name: "SeriesDescription", vr: "LO"),
        0x00100020: Field(name: "PatientID", vr: "LO"),
        0x00180020: Field(name: "ScanningSequence", vr: "CS"),
        0x00180021: Field(name: "SequenceVariant", vr: "CS"),
        0x00180023: Field(name: "MRAcquisitionType", vr: "CS"),
        0x00180024: Field(name: "SequenceName", vr: "SH"),
        0x00180080: Field(name: "RepetitionTime", vr: "DS"),
        0x00180081: Field(name: "EchoTime", vr: "DS"),
        0x00180086: Field(name: "EchoNumbers", vr: "IS"),
        0x00181030: Field(name: "ProtocolName", vr: "LO"),
        0x00181312: Field(name: "InPlanePhaseEncodingDirection", vr: "CS"),
        0x00181314: Field(name: "FlipAngle", vr: "DS"),
        0x0020000d: Field(name: "StudyInstanceUID", vr: "UI"),
        0x0020000e: Field(name: "SeriesInstanceUID", vr: "UI"),
        0x00200011: Field(name: "SeriesNumber", vr: "IS"),
        0x00200100: Field(name: "TemporalPositionIdentifier", vr: "IS"),
        0x00280008: Field(name: "NumberOfFrames", vr: "IS"),
        0x00280010: Field(name: "Rows", vr: "US"),
        0x00280011: Field(name: "Columns", vr: "US")
    ]
    static let shortVRs: Set<String> = ["AE", "AS", "AT", "CS", "DA", "DS", "DT", "FL", "FD", "IS", "LO", "LT", "PN", "SH", "SL", "SS", "ST", "TM", "UI", "UL", "US"]
    static let longVRs: Set<String> = ["OB", "OD", "OF", "OL", "OV", "OW", "SQ", "UC", "UR", "UT", "UN", "SV", "UV"]
    static let pixelTags: Set<UInt32> = [0x7fe00010, 0x7fe00008, 0x7fe00009]
    private let file: DICOMFileBytes
    private var source: DICOMBytes
    var littleEndian = true
    var explicitVR = true
    private var elementCount = 0
    var warnings: [String] = []
    init(path: String) throws {
        file = try DICOMFileBytes(path); source = file
    }
    static func invalid(_ message: String) -> NSError { Engine.engineError("DICOM header: " + message) }
    func unsigned(_ bytes: [UInt8]) -> UInt32 {
        (littleEndian ? Array(bytes.reversed()) : bytes).reduce(0) { ($0 << 8) | UInt32($1) }
    }
    /// Adapted from dicom-rs explicit_le/explicit_be/implicit_le decode_header.
    private func element(allowEOF: Bool = false) throws -> Element? {
        guard elementCount < 2_000_000, source.position <= Self.headerLimit else { throw Self.invalid("Header complexity exceeds import limit.") }
        elementCount += 1
        let tagBytes = try source.read(4, allowEOF: allowEOF)
        if tagBytes.isEmpty { return nil }
        let tag = unsigned(Array(tagBytes[0..<2])) << 16 | unsigned(Array(tagBytes[2..<4]))
        let bytes = try source.read(4, allowEOF: false)
        if !explicitVR || tag >> 16 == 0xfffe {
            return Element(tag: tag, vr: Self.fields[tag]?.vr ?? "UN", length: unsigned(bytes))
        }
        let vr = String(bytes: bytes[0..<2], encoding: .ascii) ?? ""
        if Self.shortVRs.contains(vr) { return Element(tag: tag, vr: vr, length: unsigned(Array(bytes[2..<4]))) }
        // Unlike upstream's unknown-VR recovery, malformed VRs fail closed.
        guard Self.longVRs.contains(vr), bytes[2] == 0, bytes[3] == 0 else { throw Self.invalid("Invalid explicit VR or reserved bytes.") }
        return Element(tag: tag, vr: vr, length: unsigned(try source.read(4, allowEOF: false)))
    }
    private func skipValue(_ element: Element, depth: Int) throws {
        if element.length == UInt32.max {
            // Like dicom-rs lazy_read, undefined non-pixel values are sequences.
            try sequence(end: nil, depth: depth + 1)
        } else if element.vr == "SQ" {
            try sequence(end: source.position + UInt64(element.length), depth: depth + 1)
        } else { try source.skip(element.length) }
    }
    /// Sequence and item boundaries follow dicom-rs's lazy dataset reader.
    /// Nested values are traversed, never substituted for top-level headers.
    private func sequence(end: UInt64?, depth: Int) throws {
        guard depth <= 64 else { throw Self.invalid("Sequence nesting exceeds 64 levels.") }
        while true {
            if let end {
                if source.position == end { return }
                guard source.position < end else { throw Self.invalid("Sequence length mismatch.") }
            }
            guard let item = try element() else { throw Self.invalid("Missing sequence delimiter.") }
            if item.tag == 0xfffee0dd {
                guard end == nil, item.length == 0 else { throw Self.invalid("Unexpected sequence delimiter.") }
                return
            }
            guard item.tag == 0xfffee000 else { throw Self.invalid("Expected a sequence item.") }
            let itemEnd = item.length == UInt32.max ? nil : source.position + UInt64(item.length)
            if let end, let itemEnd, itemEnd > end { throw Self.invalid("Item exceeds its sequence.") }
            if let itemEnd {
                // Unselected defined-length items can be skipped without a
                // dictionary for every private tag or allocation of their values.
                try source.skip(item.length)
                guard source.position == itemEnd else { throw Self.invalid("Item length mismatch.") }
            } else {
                while true {
                    guard let child = try element() else { throw Self.invalid("Missing item delimiter.") }
                    if child.tag == 0xfffee00d {
                        guard child.length == 0 else { throw Self.invalid("Nonempty item delimiter.") }
                        break
                    }
                    guard child.tag >> 16 != 0xfffe else { throw Self.invalid("Unexpected item delimiter.") }
                    try skipValue(child, depth: depth)
                    if let end, source.position > end { throw Self.invalid("Item exceeds its sequence.") }
                }
            }
        }
    }
    func parse() throws -> [String: Data] {
        guard file.size >= 8 else { throw Self.invalid("Not a DICOM dataset.") }
        var part10 = false
        if file.size >= 132 {
            file.position = 128
            part10 = try file.read(4) == Array("DICM".utf8)
        }
        file.position = part10 ? 132 : 0
        var syntax = "", metaSOP: Data?
        // Some files omit the preamble but retain the explicit-LE meta group.
        let first = try file.read(8); file.position -= 8
        let hasMeta = first[0] == 2 && first[1] == 0
        if part10 || hasMeta {
            while true {
                let start = file.position
                let tag = try file.read(4); file.position = start
                if tag[0] != 2 || tag[1] != 0 { break }
                let header = try element()!
                guard header.length != UInt32.max else { throw Self.invalid("Invalid file-meta length.") }
                if header.tag == 0x00020010 || header.tag == 0x00020003 {
                    guard header.length <= 128 else { throw Self.invalid("Invalid file-meta UID.") }
                    let data = Data(try source.read(Int(header.length), allowEOF: false))
                    if header.tag == 0x00020010 { syntax = String(data: data, encoding: .ascii)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) ?? "" }
                    else { metaSOP = data }
                } else { try source.skip(header.length) }
            }
            switch syntax {
            case "1.2.840.10008.1.2": explicitVR = false
            case "1.2.840.10008.1.2.1": break
            case "1.2.840.10008.1.2.2": littleEndian = false
            case "1.2.840.10008.1.2.1.99": source = try DICOMDeflateBytes(file)
            case "1.2.840.10008.1.2.5": break
            default:
                guard syntax.hasPrefix("1.2.840.10008.1.2.4.") else { throw Self.invalid("Unsupported transfer syntax: \(syntax.isEmpty ? "missing" : syntax).") }
            }
        } else {
            littleEndian = first[1] == 0
            let group = unsigned(Array(first[0..<2]))
            guard [UInt32(8), 16, 24, 32, 40].contains(group) else { throw Self.invalid("Not a recognized DICOM dataset.") }
            let vr = String(bytes: first[4..<6], encoding: .ascii) ?? ""
            explicitVR = Self.shortVRs.contains(vr) || Self.longVRs.contains(vr)
            guard littleEndian || explicitVR else { throw Self.invalid("Implicit big-endian datasets are unsupported.") }
        }
        var values: [String: Data] = [:]
        while let header = try element(allowEOF: true) {
            if Self.pixelTags.contains(header.tag) {
                if header.length != UInt32.max, let remaining = source.remaining, UInt64(header.length) > remaining {
                    warnings.append("Pixel Data is shorter than its declared length. This file may be truncated; inspect or exclude this series.")
                }
                break
            }
            guard header.tag >> 16 != 0xfffe else { throw Self.invalid("Unexpected top-level delimiter.") }
            if let field = Self.fields[header.tag] {
                guard header.length <= 65536 else { throw Self.invalid("Selected header exceeds 64 KiB.") }
                let bytes = try source.read(Int(header.length), allowEOF: false)
                let value: Data
                if field.vr == "US" {
                    guard header.vr == "US" && bytes.count == 2 else { throw Self.invalid("Invalid numeric header: \(field.name).") }
                    value = Data(String(unsigned(bytes)).utf8)
                } else {
                    guard !explicitVR || header.vr == field.vr else { throw Self.invalid("Unexpected VR for \(field.name).") }
                    value = Data(bytes)
                }
                if let old = values[field.name], old != value { throw Self.invalid("Conflicting duplicate header: \(field.name).") }
                values[field.name] = value
            } else { try skipValue(header, depth: 0) }
        }
        if let metaSOP, let sop = values["SOPInstanceUID"], metaSOP != sop {
            let trim = CharacterSet(charactersIn: "\0 ")
            if String(data: metaSOP, encoding: .ascii)?.trimmingCharacters(in: trim) != String(data: sop, encoding: .ascii)?.trimmingCharacters(in: trim) { warnings.append("SOPInstanceUID disagrees with file metadata; inspect this acquisition.") }
        }
        return values
    }
}
