//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

enum NativeParticipants {
    /// Read the dataset under the publication lock. Preserve original TSV bytes, including quoted cells.
    static func updated(in dataset: URL, adding participants: Set<String>) throws -> Data? {
        let fm = FileManager.default
        var needed = participants
        for entry in try fm.contentsOfDirectory(at: dataset, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) {
            let name = entry.lastPathComponent
            if name.hasPrefix("sub-"), NativeRules.label(String(name.dropFirst(4))),
               try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                needed.insert(name)
            }
        }

        let file = dataset.appendingPathComponent("participants.tsv")
        var data: Data
        do {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw Engine.engineError("Expected a regular file at participants.tsv.")
            }
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            data = Data("participant_id\n".utf8)
        }

        guard var text = String(data: data, encoding: .utf8) else {
            throw Engine.engineError("participants.tsv must be UTF-8.")
        }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        var rows = try records(text).makeIterator()
        guard let header = rows.next(), let column = header.firstIndex(of: "participant_id"),
              !header.contains(""), Set(header).count == header.count else {
            throw Engine.engineError("participants.tsv needs a participant_id column and unique, nonempty column names.")
        }
        var existing = Set<String>()
        for row in rows {
            guard row.count == header.count else { throw Engine.engineError("A row in participants.tsv has a different number of columns than its header.") }
            let id = row[column]
            guard id.hasPrefix("sub-"), NativeRules.label(String(id.dropFirst(4))), existing.insert(id).inserted else {
                throw Engine.engineError("participants.tsv needs one unique sub-<label> per row.")
            }
        }
        let missing = needed.subtracting(existing).sorted()
        guard !missing.isEmpty else { return nil }
        let newline = text.first(where: { $0.isNewline }).map(String.init) ?? "\n"
        if text.last?.isNewline != true { data.append(contentsOf: newline.utf8) }
        for id in missing {
            var row = Array(repeating: "n/a", count: header.count)
            row[column] = id
            data.append(contentsOf: (row.joined(separator: "\t") + newline).utf8)
        }
        return data
    }

    private static func records(_ text: String) throws -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = ""
        var quoted = false, closedQuote = false
        var chars = text.makeIterator()
        while let c = chars.next() {
            if c == "\"" && quoted {
                quoted = false
                closedQuote = true
            } else if c == "\"" && (closedQuote || field.isEmpty) {
                if closedQuote { field.append(c) }
                quoted = true
                closedQuote = false
            } else if !quoted && (c == "\t" || c.isNewline) {
                row.append(field)
                if c.isNewline { rows.append(row); row = [] }
                field = ""
                closedQuote = false
            } else {
                guard !closedQuote else { throw Engine.engineError("Invalid quoted cell in participants.tsv.") }
                field.append(c)
            }
        }
        guard !quoted else { throw Engine.engineError("Unclosed quoted cell in participants.tsv.") }
        if !row.isEmpty || !field.isEmpty || closedQuote { row.append(field); rows.append(row) }
        return rows
    }
}
