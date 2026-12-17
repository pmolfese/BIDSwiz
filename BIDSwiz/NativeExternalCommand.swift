//  Developed by P. Molfese, National Institutes of Health (NIH).
//
//  This software is a "work of the United States Government" prepared by a federal
//  employee as part of official duties. As such, it is not subject to copyright
//  protection within the United States (17 U.S.C. § 105). International copyrights
//  may apply.

import Foundation

enum ExternalCommand {
    case dcm2bids, heudiconv

    private func invocation(dicoms: String, participant: String, session: String, config: String, output: String) -> String {
        switch self {
        case .dcm2bids:
            return "dcm2bids -d \(dicoms) -p \(participant) \(session) -c \(config) -o \(output)"
        case .heudiconv:
            return "heudiconv --files \(dicoms) -s \(participant) \(session) -f \(config) -c dcm2niix -b notop --minmeta -o \(output)"
        }
    }

    private var sessionFlag: String { self == .dcm2bids ? "-s" : "-ss" }

    var example: String {
        let config = self == .dcm2bids ? #""/path/to/protocol.dcm2bids.json""# : #""/path/to/protocol.py""#
        return invocation(dicoms: #""/path/to/dicoms""#, participant: "SUBJECT", session: sessionFlag + " SESSION",
                          config: config, output: #""/path/to/bids""#)
    }

    func save(_ data: Data, to config: URL, includeScript: Bool) throws {
        guard includeScript else { try data.write(to: config, options: .atomic); return }
        let script = config.deletingPathExtension().appendingPathExtension(self == .dcm2bids ? "command.zsh" : "heudiconv.command.zsh")
        let basename = "'" + config.lastPathComponent.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        let sibling = #""${0:A:h}"/"# + basename
        func command(config: String) -> String {
            invocation(dicoms: #""$1""#, participant: #""$2""#, session: #""${session[@]}""#, config: config, output: #""$3""#)
        }
        let header = """
        #!/bin/zsh
        # Usage: zsh "${0:t}" DICOM_FOLDER PARTICIPANT BIDS_OUTPUT [SESSION]
        set -eu
        if (( $# < 3 || $# > 4 )); then
          print -u2 -- "Usage: zsh ${0:t} DICOM_FOLDER PARTICIPANT BIDS_OUTPUT [SESSION]"
          exit 2
        fi
        session=()
        """
        let basic = header + "\n" + """
        if [[ -n ${4:-} ]]; then session=(\(sessionFlag) "$4"); fi
        exec \(command(config: sibling))

        """
        let sessionSetup = #"""
        if [[ -n ${4:-} ]]; then
          label=${4#ses-}
          if [[ -z $label || $label == *[^a-zA-Z0-9]* ]]; then
            print -u2 -- "Session labels must be alphanumeric."
            exit 2
          fi
          session=(\#(sessionFlag) "$label")
        """#
        let scopeIdentifiers = #"""
          scratch=$(mktemp -d "${TMPDIR:-/tmp}/bidswiz-dcm2bids.XXXXXXXX")
          trap 'rm -rf -- "$scratch"' EXIT
          trap 'exit 129' HUP
          trap 'exit 130' INT
          trap 'exit 143' TERM
          python3 - "$config" "$scratch/config.json" "$label" <<'PYTHON'
        import json
        import sys

        source, destination, session = sys.argv[1:]
        with open(source, encoding="utf-8") as stream:
            config = json.load(stream)
        for description in config["descriptions"]:
            changes = description.get("sidecar_changes", {})
            for key in ("B0FieldIdentifier", "B0FieldSource"):
                if key in changes:
                    value = changes[key]
                    if isinstance(value, list):
                        changes[key] = [v + "_ses-" + session for v in value]
                    else:
                        changes[key] = value + "_ses-" + session
        with open(destination, "w", encoding="utf-8") as stream:
            json.dump(config, stream)
        PYTHON
          config="$scratch/config.json"
        """#
        var lines = [header, "config=" + sibling, sessionSetup]
        if self == .dcm2bids { lines.append(scopeIdentifiers) }
        lines.append("fi")
        let run = command(config: #""$config""#)
        lines.append(self == .heudiconv ? "exec " + run : run)
        let scriptData = Data((lines.joined(separator: "\n") + "\n").utf8)
        do {
            try scriptData.write(to: script, options: .withoutOverwriting)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
            let previous = try Data(contentsOf: script)
            if previous == Data(basic.utf8) {
                // An untouched companion from the previous exporter can be upgraded.
                try scriptData.write(to: script, options: .atomic)
                do { try data.write(to: config, options: .atomic) }
                catch { try previous.write(to: script, options: .atomic); throw error }
                return
            }
            guard previous == scriptData else {
                throw Engine.engineError("An example script named “\(script.lastPathComponent)” already exists. Choose another configuration name or turn off the example script.")
            }
            try data.write(to: config, options: .atomic)
            return
        }
        do { try data.write(to: config, options: .atomic) }
        catch { try? FileManager.default.removeItem(at: script); throw error }
    }
}
