//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

final class ArchiveFixture {
    enum Format: String, CaseIterable {
        case zip, tar, tgz
        var arguments: [String] {
            switch self {
            case .zip: return ["--format", "zip"]
            case .tar: return []
            case .tgz: return ["-z"]
            }
        }
    }

    let root: URL
    let inputs: URL

    init(in parent: URL = FileManager.default.temporaryDirectory) throws {
        root = parent.appendingPathComponent(UUID().uuidString)
        inputs = root.appendingPathComponent("inputs")
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func writeStudy(_ workspace: ImportWorkspace) throws {
        for row in workspace.series {
            let folder = inputs.appendingPathComponent("series" + row.number)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for slice in 0..<8 {
                try ImageFixture.dicom(number: Int(row.number)!, slice: slice, name: row.name)
                    .write(to: folder.appendingPathComponent("\(slice).dcm"))
            }
        }
    }

    func makeArchive(_ format: Format, paths: [String] = ["."]) throws -> URL {
        let url = root.appendingPathComponent("inputs." + format.rawValue)
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-cf", url.path, "--no-mac-metadata"] + format.arguments + ["-C", inputs.path] + paths
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw Engine.engineError("Could not create " + url.lastPathComponent) }
        return url
    }

    static func zip(_ name: String, contents: Data, mode: UInt32 = 0o100600) -> Data {
        var crc: UInt32 = 0xffffffff
        for byte in contents { crc ^= UInt32(byte); for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0) } }
        crc ^= 0xffffffff
        let nameData = Data(name.utf8), length = UInt32(contents.count)
        func pack(_ fields: [(UInt32, Int)]) -> Data { fields.reduce(into: Data()) { $0 += ImageFixture.littleEndianBytes($1.0, $1.1) } }
        var local = pack([(0x04034b50,4),(20,2),(0,2),(0,2),(0,4),(crc,4),(length,4),(length,4),(UInt32(nameData.count),2),(0,2)])
        local += nameData; local += contents
        let offset = UInt32(local.count)
        var central = pack([(0x02014b50,4),(0x0314,2),(20,2),(0,2),(0,2),(0,4),(crc,4),(length,4),(length,4),(UInt32(nameData.count),2),(0,2),(0,2),(0,2),(0,2),(mode << 16,4),(0,4)])
        central += nameData; local += central
        local += pack([(0x06054b50,4),(0,2),(0,2),(1,2),(1,2),(UInt32(central.count),4),(offset,4),(0,2)])
        return local
    }
}
