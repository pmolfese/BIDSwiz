//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.


import Darwin
import Foundation

enum NativeArchive {
    static let byteLimit: Int64 = 100 * 1024 * 1024 * 1024
    static let entryLimit = 300_000

    private struct Member {
        let path: String
        let size: Int64
    }

    private static var invalidArchive: NSError {
        Engine.engineError("Could not read the archive. It may be corrupt, encrypted, or unsupported.")
    }

    // Keep both tar passes on the same private snapshot. copyfile clones on a
    // compatible volume and copies the compressed input when cloning is unavailable.
    static func extract(_ source: URL, into destination: URL, bytes: inout Int64,
                        entries: inout Int, progress: NativeProgress) throws {
        let fm = FileManager.default
        guard mkdir(destination.path, 0o700) == 0 else {
            throw Engine.engineError("Could not create a private archive staging directory.")
        }
        var complete = false
        defer { if !complete { try? fm.removeItem(at: destination) } }
        let snapshot = destination.appendingPathComponent(UUID().uuidString)
        guard copyfile(source.path, snapshot.path, nil, copyfile_flags_t(COPYFILE_DATA | COPYFILE_CLONE | COPYFILE_EXCL)) == 0 else {
            throw Engine.engineError("Could not stage the selected archive: " + String(cString: strerror(errno)))
        }

        var expandedBytes = bytes, entryCount = entries
        let members = try withTarOutput(["-tvvf", snapshot.path, "--numeric-owner", "--uid", "0", "--gid", "0"]) { stream in
            var files: [Member] = []
            var line = [CChar](repeating: 0, count: Int(PATH_MAX) * 4 + 512)
            var foundFormat = false
            while fgets(&line, Int32(line.count), stream) != nil {
                try Task.checkCancellation()
                guard let text = String(validatingCString: line), text.hasSuffix("\n"), !foundFormat else { throw invalidArchive }
                let record = text.dropLast()
                if record.hasPrefix("Archive Format: ") {
                    try checkFormat(record)
                    foundFormat = true
                    continue
                }
                guard record.first == "-" || record.first == "d" else {
                    throw Engine.engineError("Archive contains a link or special file.")
                }
                // Mode, link count, numeric owner/group, size, and three date fields.
                // The single space after the date is followed by the full escaped name.
                guard let match = record.wholeMatch(of: #/\S+ +\d+ +0 +0 +(\d+) +\S+ +\S+ +\S+ (.+)/#),
                      let size = Int64(match.1) else { throw invalidArchive }
                guard entryCount < entryLimit, size <= byteLimit - expandedBytes else {
                    throw Engine.engineError("Archive exceeds the 100 GiB / 300,000 entry import limit.")
                }
                let path = try memberPath(match.2)
                entryCount += 1
                expandedBytes += size
                if record.first == "-" { files.append(Member(path: path, size: size)) }
                else if size != 0 { throw invalidArchive }
                progress.report("Checking archive", "\(source.lastPathComponent) · \(entryCount) entries")
            }
            guard foundFormat, ferror(stream) == 0 else { throw invalidArchive }
            return files
        }

        // -O emits only member data, in archive order. tar never creates paths,
        // restores metadata, or follows a member link on the destination volume.
        try withTarOutput(["-xOf", snapshot.path, "--no-mac-metadata"]) { stream in
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            for (index, file) in members.enumerated() {
                try Task.checkCancellation()
                // memberPath validated the relative components. This private tree only
                // contains directories and exclusively created regular files.
                let output = destination.appendingPathComponent(file.path, isDirectory: false)
                try fm.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try writeMember(output, size: file.size, from: stream, buffer: &buffer)
                progress.report("Extracting archive", "\(source.lastPathComponent) · \(index + 1) of \(members.count) files")
            }
            guard fgetc(stream) == EOF, ferror(stream) == 0 else { throw invalidArchive }
        }
        try fm.removeItem(at: snapshot)
        bytes = expandedBytes
        entries = entryCount
        complete = true
    }

    private static func checkFormat(_ record: Substring) throws {
        let fields = record.dropFirst("Archive Format: ".count).components(separatedBy: ",  Compression: ")
        let tarFormats = ["tar", "tar (non-POSIX)", "POSIX ustar format", "POSIX pax interchange format", "GNU tar format", "Solaris tar"]
        guard fields.count == 2, ["none", "gzip"].contains(fields[1]),
              fields[0] == "ZIP" || fields[0].hasPrefix("ZIP ") || tarFormats.contains(fields[0]) else {
            throw Engine.engineError("Choose a ZIP, tar, or gzip-compressed tar archive.")
        }
    }

    private static func memberPath(_ escaped: Substring) throws -> String {
        // bsdtar escapes literal backslashes, control characters, and unprintable
        // bytes in its listing. Decode before applying the same path checks to all names.
        var decoded = [CChar](repeating: 0, count: escaped.utf8.count + 1)
        let length = strnunvis(&decoded, decoded.count, String(escaped))
        guard length > 0, strlen(decoded) == Int(length), let path = String(validatingCString: decoded) else { throw invalidArchive }
        let name = path.replacingOccurrences(of: "\\", with: "/")
        guard !name.hasPrefix("/"), !name.contains(":"), !name.split(separator: "/").contains("..") else {
            throw Engine.engineError("Unsafe archive member path.")
        }
        return name
    }

    private static func writeMember(_ url: URL, size: Int64, from stream: UnsafeMutablePointer<FILE>,
                                    buffer: inout [UInt8]) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Engine.engineError("Cannot create archive destination: " + url.lastPathComponent) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var remaining = size
        while remaining > 0 {
            try Task.checkCancellation()
            let count = min(buffer.count, Int(remaining))
            guard fread(&buffer, 1, count, stream) == count else { throw invalidArchive }
            try file.write(contentsOf: buffer.prefix(count))
            remaining -= Int64(count)
        }
        try file.close()
    }

    private static func withTarOutput<T>(_ arguments: [String], _ read: (UnsafeMutablePointer<FILE>) throws -> T) throws -> T {
        let tar = Process(), pipe = Pipe()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        // Supplying an unavailable password makes encrypted input fail without a terminal prompt.
        // ZIP resource-fork entries must also count toward both budgets and pass the type checks.
        tar.arguments = arguments + ["--passphrase", UUID().uuidString, "--options", "zip:!mac-ext"]
        tar.environment = ["LC_ALL": "en_US.UTF-8", "COPYFILE_DISABLE": "1"]
        tar.standardInput = FileHandle.nullDevice
        tar.standardError = FileHandle.nullDevice
        tar.standardOutput = pipe
        try tar.run()
        defer {
            try? pipe.fileHandleForReading.close()
            if tar.isRunning { tar.terminate() }
            tar.waitUntilExit()
        }
        // stdio buffers the many short listing records and handles partial pipe reads.
        let fd = dup(pipe.fileHandleForReading.fileDescriptor)
        guard fd >= 0 else { throw invalidArchive }
        guard let stream = fdopen(fd, "r") else { close(fd); throw invalidArchive }
        defer { fclose(stream) }
        let result = try read(stream)
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw invalidArchive }
        return result
    }
}
