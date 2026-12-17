//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

enum ImageFixture {
    static func littleEndianBytes(_ value: UInt32, _ count: Int = 4) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
    private static func element(_ tag: UInt32, _ vr: String, _ value: Data) -> Data {
        var data = littleEndianBytes(tag >> 16, 2) + littleEndianBytes(tag & 0xffff, 2) + Data(vr.utf8)
        if ["OB", "OW"].contains(vr) { data += littleEndianBytes(0, 2) + littleEndianBytes(UInt32(value.count)) }
        else { data += littleEndianBytes(UInt32(value.count), 2) }
        return data + value
    }
    private static func text(_ value: String, ui: Bool = false) -> Data {
        var data = Data(value.utf8)
        if data.count % 2 != 0 { data.append(ui ? 0 : 32) }
        return data
    }
    static func dicom(number: Int = 1, slice: Int = 0, name: String = "MPRAGE") -> Data {
        let sop = "1.2.826.0.1.3680043.10.543.\(number).\(slice + 1)", sopClass = "1.2.840.10008.5.1.4.1.1.4"
        var meta = element(0x00020001, "OB", Data([0, 1]))
        meta += element(0x00020002, "UI", text(sopClass, ui: true))
        meta += element(0x00020003, "UI", text(sop, ui: true))
        meta += element(0x00020010, "UI", text("1.2.840.10008.1.2.1", ui: true))
        meta += element(0x00020012, "UI", text("1.2.826.0.1.3680043.10.543", ui: true))
        var data = Data(repeating: 0, count: 128) + Data("DICM".utf8) + element(0x00020000, "UL", littleEndianBytes(UInt32(meta.count))) + meta
        let fields: [(UInt32, String, Data)] = [
            (0x00080005,"CS",text("ISO_IR 192")), (0x00080008,"CS",text("ORIGINAL\\PRIMARY\\M\\ND")),
            (0x00080016,"UI",text(sopClass,ui:true)), (0x00080018,"UI",text(sop,ui:true)),
            (0x00080020,"DA",text("20260101")), (0x00080030,"TM",text("120000")),
            (0x00080060,"CS",text("MR")), (0x00080070,"LO",text("Siemens")),
            (0x00081030,"LO",text("SYNTHETIC TEST")), (0x0008103e,"LO",text(name)),
            (0x00100010,"PN",text("SYNTHETIC^TEST")), (0x00100020,"LO",text("SYNTHETIC")),
            (0x00180020,"CS",text("GR")), (0x00180021,"CS",text("SP")), (0x00180023,"CS",text("3D")),
            (0x00180050,"DS",text("1")), (0x00180080,"DS",text("2000")), (0x00180081,"DS",text("3")),
            (0x00180086,"IS",text("1")), (0x00180088,"DS",text("1")),
            (0x00181030,"LO",text("SHARED_STUDY_PROTOCOL")), (0x00181314,"DS",text("9")),
            (0x0020000d,"UI",text("1.2.826.0.1.3680043.10.543.100",ui:true)),
            (0x0020000e,"UI",text("1.2.826.0.1.3680043.10.543.100.\(number)",ui:true)),
            (0x00200011,"IS",text(String(number))), (0x00200012,"IS",text("1")), (0x00200013,"IS",text(String(slice+1))),
            (0x00200032,"DS",text("0\\0\\\(slice)")), (0x00200037,"DS",text("1\\0\\0\\0\\1\\0")),
            (0x00280002,"US",littleEndianBytes(1,2)), (0x00280004,"CS",text("MONOCHROME2")),
            (0x00280010,"US",littleEndianBytes(16,2)), (0x00280011,"US",littleEndianBytes(16,2)),
            (0x00280030,"DS",text("1\\1")), (0x00280100,"US",littleEndianBytes(16,2)),
            (0x00280101,"US",littleEndianBytes(16,2)), (0x00280102,"US",littleEndianBytes(15,2)), (0x00280103,"US",littleEndianBytes(0,2))
        ]
        var dataset = Data()
        for (tag,vr,value) in fields.sorted(by: { $0.0 < $1.0 }) { dataset += element(tag,vr,value) }
        var pixels = Data()
        for value in 0..<256 { pixels += littleEndianBytes(UInt32(value + slice), 2) }
        dataset += element(0x7fe00010,"OW",pixels)
        data += dataset
        return data
    }

    static func niftiHeader(_ dimensions: [UInt32], bigEndian: Bool) -> Data {
        func field(_ value: UInt32, _ size: Int) -> Data {
            let data = littleEndianBytes(value, size)
            return bigEndian ? Data(data.reversed()) : data
        }
        var data = Data(repeating: 0, count: 352)
        data.replaceSubrange(0..<4, with: field(348, 4))
        for (i, value) in ([UInt32(dimensions.count)] + dimensions).enumerated() {
            let offset = 40 + 2 * i
            data.replaceSubrange(offset..<offset + 2, with: field(value, 2))
        }
        data.replaceSubrange(344..<348, with: [110, 43, 49, 0])
        return data
    }

    static func timingImage(shape: [UInt32], interval: Float = 2, units: UInt8 = 8, bigEndian: Bool = false) -> Data {
        var image = niftiHeader(shape, bigEndian: bigEndian)
        func put(_ value: UInt32, _ offset: Int, _ size: Int) {
            let data = littleEndianBytes(value, size)
            image.replaceSubrange(offset..<(offset + size), with: bigEndian ? Data(data.reversed()) : data)
        }
        put(2, 70, 2) // NIFTI_TYPE_UINT8
        put(8, 72, 2)
        for offset in [76, 80, 84, 88] { put(Float(1).bitPattern, offset, 4) }
        put(interval.bitPattern, 92, 4)
        put(Float(352).bitPattern, 108, 4)
        image[123] = units | 2 // spatial units in mm
        image.append(Data(repeating: 1, count: shape.reduce(1) { $0 * Int($1) }))
        return image
    }
}
