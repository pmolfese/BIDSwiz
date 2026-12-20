// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI
import UniformTypeIdentifiers

struct XNATBrowser: View {
    let actions: SourceActions
    @ObservedObject private var settings = XNATSettings.shared
    @ObservedObject private var batch = BatchQueue.shared
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsTab.preferenceKey) private var settingsTab = SettingsTab.general
    @State private var siteID: UUID?
    @State private var projects: [XNATProject] = []
    @State private var project = ""
    @State private var projectSearch = ""
    @State private var sessions: [XNATSession] = []
    @State private var selected: Set<String> = []
    @State private var search = ""
    @State private var days = 30
    @State private var byScan = false
    @State private var refresh = UUID()
    @State private var loading = false
    @State private var error: String?
    @State private var opened: URL?
    @State private var catalog: XNATCatalog?
    @State private var choosingCatalog = false
    @State private var example = ""
    @State private var showingExample = false
    @State private var loaded: Request?
    @State private var loadedProject: String?
    @State private var confirmedServer = false

    private var catalogURL: URL? { opened ?? actions.catalog }
    private var site: XNATSite? {
        settings.sites.first(where: { $0.id == siteID }) ?? settings.sites.first
    }

    private struct Request: Equatable {
        let site: XNATSite?
        let signedIn: Bool
        let catalog: URL?
        let refresh: UUID
        let changing: Bool
    }

    private struct SessionRequest: Equatable {
        let source: Request
        let project: String
    }

    private var request: Request {
        Request(site: site, signedIn: site.map(settings.available) ?? false, catalog: catalogURL,
                refresh: refresh, changing: settings.changing)
    }

    private var visible: [XNATSession] {
        let date = Calendar.current.date(byAdding: .day, value: 1 - days, to: Date()) ?? Date()
        let format = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        let threshold = days == 0 || catalogURL != nil ? "" : date.formatted(format)
        return sessions.filter { $0.matches(search, since: threshold, byScanDate: byScan) }.sorted {
            let a = byScan ? $0.scanned : $0.added
            let b = byScan ? $1.scanned : $1.added
            return a == b ? $0.label.localizedStandardCompare($1.label) == .orderedAscending : a > b
        }
    }

    private var chosen: [XNATSession] { sessions.filter { selected.contains($0.id) } }
    private var ready: Bool {
        guard loaded == request, !settings.changing, !loading else { return false }
        if let catalog {
            if let address = catalog.server { return address == site?.base }
            return confirmedServer
        }
        return catalogURL == nil && !project.isEmpty && project == loadedProject
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            toolbar
            if let url = catalogURL {
                HStack {
                    Label(url.lastPathComponent, systemImage: "doc.text")
                    if let catalog {
                        if let server = catalog.server { Text(server.absoluteString) }
                        else if let site {
                            Toggle("Use \(site.base.absoluteString) for this catalog’s relative links", isOn: $confirmedServer)
                        }
                        if catalog.ignored > 0 { Text("\(catalog.ignored) non-DICOM entries skipped") }
                    }
                    Spacer()
                    Button("Close catalog") { opened = nil; actions.closeCatalog() }
                }.font(.callout)
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if let site, settings.available(site) {
                if let server = catalog?.server, server != site.base {
                    ContentUnavailableView("Choose the catalog’s server", systemImage: "server.rack",
                                           description: Text(server.absoluteString))
                } else if catalogURL != nil && catalog == nil {
                    Spacer()
                } else {
                    browser(site)
                }
            } else {
                ContentUnavailableView {
                    Label(site == nil ? "Connect to XNAT" : "Sign in to XNAT", systemImage: "server.rack")
                } description: {
                    Text("Sign in with your XNAT username and password or an alias token to browse projects and download scans.")
                } actions: {
                    Button("Open Plug-in Settings…", action: preferences).buttonStyle(.borderedProminent)
                }
            }
        }
        .task(id: request) { await load() }
        .task(id: SessionRequest(source: request, project: loaded == request ? project : "")) {
            if loaded == request { await loadSessions(project) }
        }
        .onChange(of: actions.catalog) { _, _ in opened = nil }
        .fileImporter(isPresented: $choosingCatalog, allowedContentTypes: [UTType(filenameExtension: "xcat") ?? .xml]) {
            do { opened = try $0.get(); refresh = UUID() }
            catch { self.error = error.localizedDescription }
        }
    }

    private var toolbar: some View {
        HStack {
            if let site {
                Picker("Server", selection: Binding(get: { site.id }, set: { siteID = $0 })) {
                    ForEach(settings.sites) { server in
                        Text(server.name + " · " + server.account).tag(server.id)
                    }
                }.frame(maxWidth: 330).help(site.base.absoluteString)
                if settings.available(site) {
                    Button { refresh = UUID() } label: { Image(systemName: "arrow.clockwise") }
                        .help("Refresh from XNAT")
                }
            }
            if loading { ProgressView().controlSize(.small) }
            Spacer()
            Button("Open .xcat…") { choosingCatalog = true }
            Button("Plug-in Settings…", action: preferences)
        }
    }

    private func preferences() {
        settingsTab = .plugins
        openSettings()
    }

    private func browser(_ site: XNATSite) -> some View {
        let rows = visible
        let ids = Set(rows.map(\.id))
        let hidden = selected.subtracting(ids).count
        return HStack(alignment: .top, spacing: 14) {
            if catalogURL == nil {
                VStack(alignment: .leading) {
                    Text("Accessible projects").font(.headline)
                    TextField("Find project", text: $projectSearch).textFieldStyle(.roundedBorder)
                    List(selection: Binding<String?>(get: { project }, set: { if let id = $0 { project = id } })) {
                        ForEach(projects.filter { projectSearch.isEmpty || ($0.name + " " + $0.id).localizedCaseInsensitiveContains(projectSearch) }) { item in
                            VStack(alignment: .leading) {
                                Text(item.name)
                                if item.id != item.name { Text(item.id).font(.caption).foregroundStyle(.secondary) }
                            }.tag(item.id)
                        }
                    }.listStyle(.bordered)
                }.frame(width: 190)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("Find session or subject", text: $search).textFieldStyle(.roundedBorder)
                    if catalogURL == nil {
                        Picker("Date", selection: $byScan) {
                            Text("Date added").tag(false)
                            Text("Scan date").tag(true)
                        }.labelsHidden().fixedSize()
                        Picker("Range", selection: $days) {
                            ForEach([7, 30, 90], id: \.self) { Text("Last \($0) days").tag($0) }
                            Text("All dates").tag(0)
                        }.labelsHidden().fixedSize()
                    }
                }
                Table(rows) {
                    TableColumn("Use") { row in
                        Toggle("Select " + row.label, isOn: Binding(get: { selected.contains(row.id) }, set: { value in
                            if value { selected.insert(row.id) } else { selected.remove(row.id) }
                        })).labelsHidden().toggleStyle(.checkbox)
                    }.width(36)
                    TableColumn("MR session") { row in Text(row.label).help(row.id) }
                    TableColumn("Subject ID") { row in Text(row.subject.isEmpty ? "—" : row.subject) }
                    TableColumn("Added") { row in Text(row.added.isEmpty ? "—" : row.added) }
                    TableColumn("Scanned") { row in Text(row.scanned.isEmpty ? "—" : row.scanned) }
                    TableColumn("DICOM scans") { row in
                        Text(row.scans.map { String($0.count) } ?? "All")
                            .help(row.scans?.joined(separator: ", ") ?? "Download all scan DICOM resources")
                    }
                }
                .overlay {
                    if rows.isEmpty && !loading {
                        Text("No matching sessions. Check the filters or refresh.").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Select shown") { selected.formUnion(ids) }.disabled(ids.isEmpty)
                    Button("Clear") { selected.removeAll() }.disabled(selected.isEmpty)
                    Spacer()
                    Text("\(selected.count) selected" + (hidden > 0 ? " · \(hidden) hidden by filters" : ""))
                        .foregroundStyle(.secondary)
                }.font(.callout)
                HStack {
                    Text("One ZIP per scan · Verified locally before conversion").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if actions.review != nil {
                        if selected.count == 1 {
                            Button("Download & review") { submit(site, reviewID: selected.first) }
                                .buttonStyle(.borderedProminent)
                        } else if selected.count > 1 {
                            Button("Review one first…") {
                                example = chosen.first?.id ?? ""
                                showingExample = true
                            }.disabled(batch.running)
                        }
                    }
                    Button("Add to Batch…") { submit(site, reviewID: nil) }
                        .disabled(batch.running || selected.isEmpty)
                }.disabled(!ready)
            }
        }
        .sheet(isPresented: $showingExample) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Review one session first").font(.title2.bold())
                Picker("Example", selection: $example) {
                    ForEach(chosen) { row in Text(row.label).tag(row.id) }
                }
                Text("After Review opens, the other \(selected.count - 1) sessions will be added to Batch. Choose your saved protocol and confirm labels before running.")
                HStack {
                    Spacer()
                    Button("Cancel") { showingExample = false }.keyboardShortcut(.cancelAction)
                    Button("Review & queue the rest") {
                        showingExample = false
                        submit(site, reviewID: example)
                    }.disabled(batch.running || !selected.contains(example)).keyboardShortcut(.defaultAction)
                }
            }.padding(22).frame(width: 440)
        }
    }

    private func submit(_ site: XNATSite, reviewID: String?) {
        guard ready, site == self.site, let client = settings.connection(site), settings.available(site), !chosen.isEmpty else { return }
        let studies = chosen.map { XNATStudy(site: site, session: $0, connection: client) }
        if let reviewID, let first = studies.first(where: { $0.session.id == reviewID }) {
            actions.review?(first, studies.filter { $0.session.id != reviewID })
        } else { actions.addToBatch(studies) }
    }

    private func load() async {
        guard !settings.changing else { return }
        let requested = request
        loaded = nil; loadedProject = nil; confirmedServer = false; projectSearch = ""
        loading = true; error = nil; projects = []; project = ""; sessions = []; selected = []; search = ""; catalog = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            if let url = catalogURL {
                let parsed = try await Task.detached { try XNATCatalog.load(url) }.value
                try Task.checkCancellation()
                catalog = parsed
                sessions = parsed.sessions
                selected = Set(sessions.map(\.id))
                loaded = requested
            } else if let site, settings.available(site), let connection = settings.connection(site) {
                let list = try await connection.projects()
                try Task.checkCancellation()
                projects = list
                project = list.first?.id ?? ""
                loaded = requested
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func loadSessions(_ id: String) async {
        guard !id.isEmpty, catalogURL == nil, let site, let connection = settings.connection(site) else { return }
        loadedProject = nil; selected = []; sessions = []; search = ""; loading = true; error = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            let result = try await connection.sessions(project: id)
            try Task.checkCancellation()
            guard id == project, site.id == self.site?.id else { return }
            sessions = result
            loadedProject = id
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
