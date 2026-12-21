// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI
import Combine
import UniformTypeIdentifiers

struct XNATLogButton: View {
    @State private var unavailable = false

    var body: some View {
        Button("Show XNAT Log") {
            let file = XNATDiagnostics.shared.file
            if FileManager.default.fileExists(atPath: file.path) {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            } else { unavailable = true }
        }
        .help("Reveal the local listing log in Finder. It contains counts and error categories without identifiers.")
        .alert("No XNAT log available", isPresented: $unavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Refresh the XNAT browser to generate a log. If it’s still missing, check write access to ~/Library/Logs/BIDSwiz.")
        }
    }
}

struct XNATBrowser: View {
    let actions: SourceActions
    @ObservedObject private var settings = XNATSettings.shared
    @ObservedObject private var batch = BatchQueue.shared
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsTab.preferenceKey) private var settingsTab = SettingsTab.general
    @AppStorage(XNATDownloads.keepKey) private var keepZIPs = false
    @AppStorage(XNATDownloads.checkSizeKey) private var checkSize = false
    @AppStorage(XNATDownloads.concurrencyKey) private var concurrency = XNATDownloads.defaultConcurrency
    @AppStorage(XNATDownloads.folderKey) private var downloadFolder = ""
    @State private var siteID: UUID?
    @State private var projects: [XNATProject] = []
    @State private var skippedProjects = 0
    @State private var skippedSessions = 0
    @State private var filters = XNATSearch()
    @State private var columnFilters: XNATColumnFilters = [:]
    @State private var headerFilter: XNATHeaderFilter?
    @State private var columns = XNATColumnLayout()
    @State private var sessionSort: [XNATSessionSort] = []
    @State private var catalogSort = [XNATSessionSort(.label)]
    @State private var activeSearchID: UUID?
    @State private var loadedFields: Set<XNATSessionField> = []
    @State private var loadedWindow: XNATDateWindow?
    @State private var scannerInput = ""
    @State private var saving = false
    @State private var removing: XNATSavedSearch?
    @State private var projectSearch = ""
    @State private var sessions: [XNATSession] = []
    @State private var scannerNames = Set<String>()
    @State private var previewQuery: XNATSessionQuery?
    @State private var fetchProgress = ""
    @State private var selection = XNATSelection()
    @State private var scanLists = XNATScanLists()
    private var selected: Set<String> { selection.selected }
    @State private var search = ""
    @State private var refresh = UUID()
    @State private var loading = false
    @State private var error: String?
    @State private var opened: URL?
    @State private var catalog: XNATCatalog?
    @State private var choosingCatalog = false
    @State private var example = ""
    @State private var showingExample = false
    @State private var loaded: Request?
    @State private var loadedQuery: XNATSessionQuery?
    @State private var confirmedServer = false
    @State private var downloadRequest: XNATDownloadRequest?
    @State private var completedDownload: URL?
    @State private var signInSite: XNATSite?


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
        let query: XNATSessionQuery?
        let fields: Set<XNATSessionField>
        let window: XNATDateWindow?
    }

    private var request: Request {
        Request(site: site, signedIn: site.map(settings.available) ?? false, catalog: catalogURL,
                refresh: refresh, changing: settings.changing)
    }

    private var sortKeys: [XNATSessionSort] {
        if catalogURL != nil { return catalogSort }
        let visibleKeys = sessionSort.filter { columns.shows($0.column) }
        return visibleKeys.isEmpty ? [.initial(filters.byScan ? .scanned : .added)] : visibleKeys
    }

    private var headerSort: Binding<[XNATSessionSort]> {
        Binding(get: { sortKeys }, set: { descriptors in
            let next = sortKeys.applyingHeaderSort(descriptors)
            if catalogURL != nil { catalogSort = next }
            else { sessionSort = next }
        })
    }

    private var requestedFields: Set<XNATSessionField> {
        columns.requestedFields.union(columnFilters.keys.compactMap(\.field))
    }

    private var visible: [XNATSession] {
        // Keep the current rows visible while fetching newly enabled fields.
        guard catalogURL != nil || hasCurrentSessions || showingPreview else { return [] }
        let rows = catalogURL == nil
            ? columnFilters.filtered(sessions, scope: filters, text: search)
            : sessions.filter { $0.matches(search, since: "", byScanDate: false) }
        return XNATSessionSort.sorted(rows, by: sortKeys, selected: selected)
    }

    private var chosen: [XNATSession] { selection.chosen(from: sessions) }
    private var hasCurrentSessions: Bool {
        loaded == request && catalogURL == nil && filters.query != nil && filters.query == loadedQuery
    }
    private var showingPreview: Bool {
        loaded == request && catalogURL == nil && filters.query != nil && filters.query == previewQuery
    }
    private var ready: Bool {
        guard loaded == request, !settings.changing, !loading, error == nil else { return false }
        if let catalog {
            if let address = catalog.server { return address == site?.base }
            return confirmedServer
        }
        return hasCurrentSessions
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
            if let error {
                HStack {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                    if catalogURL == nil { XNATLogButton() }
                }
            }
            if catalogURL == nil && (skippedProjects > 0 || skippedSessions > 0) {
                HStack {
                    Label(skippedMessage, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    if error == nil { XNATLogButton() }
                }.font(.callout)
            }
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
                    if let site {
                        Button("Sign in…") { signInSite = site }
                            .buttonStyle(.borderedProminent)
                            .disabled(settings.changing)
                            .help("Sign in to " + site.name + " as " + site.account)
                    } else {
                        Button("Open Plug-in Settings…", action: preferences).buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .sheet(item: $signInSite) { site in
            XNATSignIn(site: site, settings: settings)
        }
        .sheet(item: $downloadRequest, onDismiss: {
            if let folder = completedDownload {
                completedDownload = nil
                actions.downloaded(folder)
            }
        }) { request in
            XNATDownloadView(studies: request.studies, folder: request.folder, checkSize: request.checkSize, concurrency: request.concurrency) { folder in
                completedDownload = folder
                downloadRequest = nil
            }
        }
        .onDisappear { scanLists.cancelPending() }
        .task(id: request) { await load() }
        .task(id: SessionRequest(source: request, query: loaded == request ? filters.query : nil,
                                 fields: requestedFields, window: filters.dateWindow(columnFilters))) {
            if loaded == request, catalogURL == nil { await loadSessions() }
        }
        .onChange(of: actions.catalog) { _, _ in opened = nil }
        .fileImporter(isPresented: $choosingCatalog, allowedContentTypes: [UTType(filenameExtension: "xcat") ?? .xml]) {
            do { opened = try $0.get(); refresh = UUID() }
            catch { self.error = error.localizedDescription }
        }
    }

    private var subsetSummary: String {
        guard !selection.subsets.isEmpty else { return "" }
        if selected.count == 1, let count = selection.subsets.values.first?.count {
            return count == 1 ? " · 1 scan only" : " · \(count) scans only"
        }
        return " · \(selection.subsets.count) partial"
    }

    private var skippedMessage: String {
        var parts: [String] = []
        if skippedProjects > 0 { parts.append(skippedProjects == 1 ? "1 project" : "\(skippedProjects) projects") }
        if skippedSessions > 0 { parts.append(skippedSessions == 1 ? "1 session" : "\(skippedSessions) sessions") }
        return "Skipped \(parts.joined(separator: " and ")) with missing or unsupported IDs."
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
            if let site, settings.available(site), catalogURL == nil {
                let active = settings.library.searches(for: site.id).first { $0.id == activeSearchID && $0.filters == filters }
                XNATColumnPicker(layout: $columns, keys: Binding(get: { sortKeys }, set: { sessionSort = $0 }),
                                 filters: columnFilters, savedSearch: active) { item, data in
                    settings.library.updateColumns(data, sortOrder: sortKeys, filters: columnFilters,
                                                   for: item.id, siteID: site.id)
                }.disabled(loaded != request)
            }
            Button("Open .xcat…") { choosingCatalog = true }
            Button("Plug-in Settings…", action: preferences)
        }
    }

    private func preferences() {
        UserDefaults.standard.set("xnat", forKey: SettingsTab.pluginKey)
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
                    savedSearches(site)
                    Text("Accessible projects").font(.headline).padding(.top, 4)
                    TextField("Find project", text: $projectSearch).textFieldStyle(.roundedBorder)
                    List(selection: Binding<String?>(get: { filters.project ?? "" }, set: { id in
                        guard let id, id != (filters.project ?? "") else { return }
                        var next = filters
                        columnFilters.removeAll()
                        next.project = id.isEmpty ? nil : id
                        if !id.isEmpty { next.scanner = "" }
                        apply(next)
                    })) {
                        Label("All projects", systemImage: "square.stack.3d.up").tag("")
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
                if catalogURL == nil { scannerBar }
                HStack {
                    TextField("Find session or subject", text: $search).textFieldStyle(.roundedBorder)
                    if catalogURL == nil {
                        if !columnFilters.hasDates {
                            Picker("Date", selection: $filters.byScan) {
                                Text("Date added").tag(false)
                                Text("Scan date").tag(true)
                            }.labelsHidden().fixedSize()
                            Picker("Range", selection: $filters.days) {
                                ForEach([7, 30, 90], id: \.self) { Text("Last \($0) days").tag($0) }
                                Text("All dates").tag(0)
                            }.labelsHidden().fixedSize()
                        }
                        XNATFilterPicker(filters: $columnFilters, sessions: sessions, scope: filters,
                                         text: search, layout: columns, shown: rows.count)
                            .disabled(!hasCurrentSessions).fixedSize()
                    }
                }
                if catalogURL == nil && loaded == request && !columnFilters.isEmpty {
                    HStack {
                        Text(columnFilters.filterSummary).lineLimit(1).help(columnFilters.filterSummary)
                        Spacer()
                        Button("Clear filters") { columnFilters.removeAll() }.buttonStyle(.link)
                    }.font(.callout)
                }
                if sortKeys.count > 1 {
                    Label(sortKeys.summary, systemImage: "arrow.up.arrow.down")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).help(sortKeys.summary)
                }
                sessionTable(rows)
                HStack {
                    Button("Select shown") { selection.selectShown(ids) }.disabled(ids.isEmpty || loading)
                        .help("Select all shown sessions and keep any individual scan choices")
                    Button("Clear") { selection = XNATSelection() }.disabled(selected.isEmpty)
                    if hidden > 0 && catalogURL == nil {
                        Button("Clear hidden") { selection.retain(ids) }
                            .help("Uncheck only sessions hidden by the current filters")
                    }
                    Spacer()
                    Text("\(rows.count) shown · \(selected.count) selected" + subsetSummary + (hidden > 0 ? " · \(hidden) hidden by filters" : ""))
                        .foregroundStyle(.secondary)
                }.font(.callout)
                HStack {
                    Toggle("Check download size", isOn: $checkSize)
                        .help("Estimate space and check available storage before downloading. Off by default.")
                    Spacer()
                    XNATDownloadConcurrencyPicker(value: $concurrency)
                }.font(.callout)
                HStack {
                    if loading && catalogURL == nil && loaded == request {
                        Text((showingPreview ? "Recent scans first · " : "") + "Loading sessions" + fetchProgress + "…")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        Text(keepZIPs ? "Keep one verified ZIP per scan" : "Delete ZIPs after conversion")
                            .font(.caption).foregroundStyle(.secondary)
                            .help(keepZIPs ? XNATDownloads.directory(downloadFolder).path : "Change ZIP storage in Plug-in Settings.")
                    }
                    Spacer()
                    Button("Download selected…") { downloadSelected(site) }
                        .disabled(selected.isEmpty)
                        .help("Save verified DICOM ZIPs without conversion or review.")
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
                }.disabled(!ready && !showingPreview)
            }
        }
        .sheet(isPresented: $showingExample) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Review one session first").font(.title2.bold())
                Picker("Example", selection: $example) {
                    ForEach(chosen) { row in Text(row.project.isEmpty ? row.label : row.project + " · " + row.label).tag(row.id) }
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

    private func apply(_ value: XNATSearch) {
        selection = XNATSelection()
        scanLists.reset()
        search = ""
        scannerInput = value.scanner
        filters = value
    }

    private func restoreLayout(_ item: XNATSavedSearch?) {
        activeSearchID = item?.id
        columns = XNATColumnLayout(saved: item?.columnLayout)
        columnFilters = item?.columnFilters ?? [:]
        sessionSort = item?.sortOrder ?? []
    }

    private func savedSearches(_ site: XNATSite) -> some View {
        let saved = settings.library.searches(for: site.id)
        return Menu {
            ForEach(saved) { item in
                Button {
                    projectSearch = ""
                    restoreLayout(item)
                    apply(item.filters)
                    refresh = UUID()
                } label: {
                    Label(item.name, systemImage: item.isDefault ? "star.fill" : "bookmark")
                }.help(item.filters.summary(columnFilters: item.columnFilters ?? [:]))
            }
            if !saved.isEmpty {
                Divider()
                Menu("Open by default") {
                    Picker("Default", selection: Binding<UUID?>(
                        get: { saved.first(where: \.isDefault)?.id },
                        set: { settings.library.setDefault($0, for: site.id) }
                    )) {
                        Text("First project").tag(nil as UUID?)
                        ForEach(saved) { Text($0.name).tag(Optional($0.id)) }
                    }.pickerStyle(.inline).labelsHidden()
                }
                Menu("Delete search") {
                    ForEach(saved) { item in Button(item.name) { removing = item } }
                }
                Divider()
            }
            Button("Save search…") { saving = true }.disabled(!ready)
        } label: {
            Label("Saved searches", systemImage: "bookmark")
        }
        .disabled(loaded != request)
        .sheet(isPresented: $saving) {
            XNATSaveSearch(site: site, filters: filters, columns: columns, columnFilters: columnFilters,
                           sortKeys: sortKeys, library: $settings.library,
                           activeSearchID: $activeSearchID)
        }
        .confirmationDialog("Delete the saved search “\(removing?.name ?? "")” from this Mac?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { item in
            Button("Delete search", role: .destructive) { settings.library.remove(item.id) }
        }
    }

    private var scannerBar: some View {
        HStack {
            if let project = filters.project {
                let scanners = scannerNames.union([filters.scanner]).subtracting([""]).sorted()
                Text(project).bold().lineLimit(1).help(project)
                Picker("Scanner", selection: Binding(get: { filters.scanner }, set: {
                    filters.scanner = $0
                    columnFilters[.scanner] = nil
                    selection = XNATSelection()
                })) {
                    Text("All scanners").tag("")
                    ForEach(scanners, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(maxWidth: 210)
                .disabled(scanners.isEmpty)
                .help(scanners.isEmpty ? "No scanner identifiers returned for this project" : "Filter by scanner")
            } else {
                let identifier = scannerInput.trimmingCharacters(in: .whitespacesAndNewlines)
                let valid = !identifier.isEmpty && !identifier.contains("*")
                Text("All projects").bold()
                TextField("Exact scanner ID", text: Binding(get: { scannerInput }, set: { value in
                    scannerInput = value
                    // Closing a popover can commit the same field value again.
                    if !filters.scanner.isEmpty && value.trimmingCharacters(in: .whitespacesAndNewlines) != filters.scanner {
                        filters.scanner = ""
                        columnFilters.removeAll()
                    }
                }))
                .textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                .onSubmit { if valid { filters.scanner = identifier } }
                Button("Search") {
                    if filters.scanner == identifier { refresh = UUID() }
                    else { filters.scanner = identifier }
                }.disabled(!valid || loaded != request)
            }
            Spacer()
            Button { saving = true } label: {
                Label("Save search…", systemImage: "bookmark")
            }.disabled(!ready)
        }
    }

    private func sessionTable(_ rows: [XNATSession]) -> some View {
        XNATSessionTable(sessions: rows, catalog: catalogURL != nil,
                         connection: site.flatMap(settings.connection), lists: scanLists,
                         selection: $selection, columns: $columns, sort: headerSort)
        .overlay {
            if catalogURL == nil {
                XNATHeaderFilters(filters: $columnFilters, enabled: hasCurrentSessions) {
                    headerFilter = $0
                }
            }
        }
        .popover(item: $headerFilter, attachmentAnchor: .rect(.rect(headerFilter?.anchor ?? .zero)),
                 arrowEdge: .bottom) { target in
            XNATFilterPanel(filters: $columnFilters, sessions: sessions, scope: filters, text: search,
                            layout: columns, shown: rows.count, column: target.column, singleColumn: true)
        }
        .overlay {
            if rows.isEmpty && !loading && error == nil {
                Text(filters.query == nil && catalogURL == nil
                     ? "Enter a scanner ID without wildcards to search all accessible projects."
                     : "No matching sessions. Check the search text and filters.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).padding()
            }
        }
    }

    private func downloadSelected(_ site: XNATSite) {
        guard ready || showingPreview, site == self.site, let client = settings.connection(site),
              settings.available(site), !chosen.isEmpty else { return }
        let studies = chosen.map { XNATStudy(site: site, session: $0, connection: client) }
        let panel = NSOpenPanel()
        panel.title = "Download selected DICOM scans"
        panel.prompt = "Download here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = XNATDownloads.directory(downloadFolder)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        downloadFolder = folder.path
        downloadRequest = XNATDownloadRequest(studies: studies, folder: folder, checkSize: checkSize, concurrency: XNATDownloads.concurrencyLimit(concurrency))
    }

    private func submit(_ site: XNATSite, reviewID: String?) {
        guard ready || showingPreview, site == self.site, let client = settings.connection(site), settings.available(site), !chosen.isEmpty else { return }
        let destination = keepZIPs ? XNATDownloads.directory(downloadFolder) : nil
        let studies = chosen.map { XNATStudy(site: site, session: $0, connection: client, keepZIPsIn: destination) }
        if let reviewID, let first = studies.first(where: { $0.session.id == reviewID }) {
            actions.review?(first, studies.filter { $0.session.id != reviewID })
        } else { actions.addToBatch(studies) }
    }

    private func load() async {
        guard !settings.changing else { return }
        let requested = request
        let previous = loaded?.site?.id == site?.id && loaded?.catalog == nil ? filters : nil
        loaded = nil; loadedQuery = nil; confirmedServer = false; projectSearch = ""
        loading = true; error = nil; projects = []; sessions = []; catalog = nil
        previewQuery = nil; fetchProgress = ""; scannerNames = []; loadedWindow = nil
        skippedProjects = 0; skippedSessions = 0
        apply(XNATSearch())
        defer { if !Task.isCancelled { loading = false } }
        do {
            if let url = catalogURL {
                let parsed = try await Task.detached { try XNATCatalog.load(url) }.value
                try Task.checkCancellation()
                catalog = parsed
                sessions = parsed.sessions
                selection.selectShown(Set(sessions.map(\.id)))
                loaded = requested
            } else if let site, settings.available(site), let connection = settings.connection(site) {
                let list = try await connection.projects()
                try Task.checkCancellation()
                projects = list.items
                skippedProjects = list.skipped
                if let previous {
                    apply(previous)
                } else {
                    let initial = settings.library.searches(for: site.id).first(where: \.isDefault)
                    restoreLayout(initial)
                    apply(initial?.filters ?? XNATSearch(project: projects.first?.id))
                }
                loaded = requested
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func loadSessions() async {
        let fields = requestedFields
        let window = filters.dateWindow(columnFilters)
        let updating = hasCurrentSessions
        loading = false; error = nil; fetchProgress = ""
        if updating {
            if fields.isSubset(of: loadedFields), loadedWindow?.covers(window) ?? true { return }
        } else if !showingPreview {
            loadedQuery = nil; selection = XNATSelection(); scanLists.reset(); sessions = []; loadedFields = []
            previewQuery = nil; scannerNames = []; loadedWindow = nil
            skippedSessions = 0
        }
        guard let query = filters.query, let site, let connection = settings.connection(site) else { return }
        if let id = filters.project, !projects.contains(where: { $0.id == id }) {
            error = "Project \(id) is no longer in your accessible projects. Choose a different project or search."
            return
        }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            // Combine rapid field or calendar edits. Narrower dates are local.
            if updating { try await Task.sleep(for: .milliseconds(300)) }
            let onUpdate: XNATConnection.SessionUpdate = { update in
                guard !Task.isCancelled, query == filters.query, site.id == self.site?.id, loaded == request else { return }
                switch update {
                case .recent(let rows):
                    guard !showingPreview else { return }
                    sessions = rows
                    scannerNames = Set(rows.map(\.scanner))
                    previewQuery = query
                case .loading(let count, let total):
                    fetchProgress = " \(count.formatted())" + (total.map { " of \($0.formatted())" } ?? "")
                }
            }
            let result = try await connection.sessions(query, fields: fields, window: window,
                                                       update: updating ? nil : onUpdate)
            try Task.checkCancellation()
            guard query == filters.query, site.id == self.site?.id, window == filters.dateWindow(columnFilters) else { return }
            // A bounded response says nothing about checked sessions outside it.
            var next = result.items
            if updating, let coverage = result.coverage, !selected.isEmpty {
                let returned = Set(next.map(\.id))
                next += sessions.filter { selected.contains($0.id) && !returned.contains($0.id) && !coverage.contains($0) }
            }
            sessions = next
            loadedWindow = result.coverage
            scannerNames = Set(sessions.map(\.scanner))
            skippedSessions = result.skipped
            if !selected.isEmpty { selection.retain(Set(sessions.map(\.id))) }
            previewQuery = nil
            loadedFields = fields
            loadedQuery = query
        } catch {
            if !Task.isCancelled {
                if showingPreview {
                    previewQuery = nil; sessions = []; selection = XNATSelection(); scanLists.reset(); scannerNames = []
                }
                self.error = error.localizedDescription
            }
        }
    }
}

private struct XNATSaveSearch: View {
    let site: XNATSite
    let filters: XNATSearch
    let columns: XNATColumnLayout
    let columnFilters: XNATColumnFilters
    let sortKeys: [XNATSessionSort]
    @Binding var library: XNATSearchLibrary
    @Binding var activeSearchID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var makeDefault = false
    @State private var error: String?

    var body: some View {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let duplicate = library.searches(for: site.id).contains { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }
        VStack(alignment: .leading, spacing: 14) {
            Text("Save search").font(.title2.bold())
            Text(filters.summary(columnFilters: columnFilters.savable))
            Label(sortKeys.summary, systemImage: "arrow.up.arrow.down")
            Text("Includes the current column layout and sort order.").foregroundStyle(.secondary)
            TextField("Search name", text: $name).textFieldStyle(.roundedBorder)
            if duplicate { Text("Choose a different name for this search.").foregroundStyle(.red) }
            if let error { Text(error).foregroundStyle(.red) }
            Toggle("Open by default for this account", isOn: $makeDefault)
            Text("Saved on this Mac for \(site.account) at \(site.name). Session, subject, accession and operator filters, search text, selections and results are excluded.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        var item = XNATSavedSearch(id: UUID(), siteID: site.id, name: trimmed, filters: filters,
                                                   isDefault: makeDefault, columnLayout: try JSONEncoder().encode(columns),
                                                   columnFilters: columnFilters)
                        item.sortOrder = sortKeys
                        library.save(item)
                        activeSearchID = item.id
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(duplicate || trimmed.isEmpty || filters.query == nil)
            }
        }.padding(22).frame(width: 430)
    }
}

private struct XNATDownloadRequest: Identifiable {
    let id = UUID()
    let studies: [XNATStudy]
    let folder: URL
    let checkSize: Bool
    let concurrency: Int
}

private struct XNATDownloadView: View {
    let studies: [XNATStudy]
    let folder: URL
    let checkSize: Bool
    let concurrency: Int
    let completed: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var job: Task<URL, Error>?
    @State private var progress: JobProgress?
    @State private var result: URL?
    @State private var failure: String?
    @State private var finished = false
    @State private var cancelling = false
    @State private var estimate = ""
    @State private var sessionProgress: [Int: JobProgress] = [:]
    @State private var rate = XNATDownloadRate()
    @State private var speed = XNATDownloadRate.Snapshot(bytes: 0, bytesPerSecond: 0)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Download selected data").font(.title2.bold())
            Text("\(studies.count) selected session(s) · Verified DICOM ZIPs")
            Text(folder.path).font(.caption).textSelection(.enabled)
            if !estimate.isEmpty { Text(estimate).font(.callout).foregroundStyle(.secondary) }
            if let result {
                Label("Download complete", systemImage: "checkmark.circle.fill")
                Text("Saved ZIPs and a session/scan index. You can import the ZIPs for review later.")
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([result]) }
            } else if let failure {
                Text(failure).foregroundStyle(.red).textSelection(.enabled)
            } else {
                ProgressView(value: progress?.converterFraction)
                Text(cancelling ? "Cancelling…" : (progress?.stage ?? (checkSize ? "Checking download size…" : "Preparing download…")))
                Text(progress?.detail ?? "Listing selected DICOM files before downloading.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !sessionProgress.isEmpty && !finished {
                Text(String(format: "%.1f MB/s", speed.bytesPerSecond / 1_000_000)
                     + " · " + ByteCountFormatter.string(fromByteCount: speed.bytes, countStyle: .file) + " received")
                    .font(.callout.monospacedDigit())
                    .help("Combined ZIP transfer rate over approximately five seconds, including retries. Local verification is separate.")
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(studies.enumerated()), id: \.offset) { index, study in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(index + 1). " + study.session.label).fontWeight(.medium).lineLimit(1)
                                Text(sessionProgress[index]?.stage ?? "Queued").foregroundStyle(.secondary)
                                if let update = sessionProgress[index] {
                                    if update.stage != "Complete" { ProgressView(value: update.converterFraction).controlSize(.small) }
                                    Text(update.detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 220)
            }
            HStack {
                Spacer()
                if finished {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { cancelling = true; job?.cancel() }.disabled(cancelling)
                }
            }
        }
        .padding(24).frame(width: 520)
        .interactiveDismissDisabled(!finished)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if !finished { speed = rate.snapshot() }
        }
        .task {
            let meter = rate
            let worker = Task.detached { () throws -> URL in
                let updates = NativeProgress { update in
                    Task { @MainActor in progress = update }
                }
                let plan = try await XNATDownloads.plan(studies, checkSize: checkSize, progress: updates)
                if checkSize {
                    let required = try XNATDownloads.requiredSpace(for: plan, concurrency: concurrency)
                    await MainActor.run {
                        estimate = "DICOM data: " + ByteCountFormatter.string(fromByteCount: plan.bytes, countStyle: .file)
                            + ". Estimated working space: " + ByteCountFormatter.string(fromByteCount: required, countStyle: .file)
                            + " (includes verification and temporary files)."
                    }
                }
                return try await XNATDownloads.download(plan, to: folder, progress: updates, concurrency: concurrency,
                    sessionUpdate: { index, update in
                        Task { @MainActor in
                            if sessionProgress[index]?.stage != "Complete" { sessionProgress[index] = update }
                        }
                    }, received: { meter.record($0) })
            }
            job = worker
            do {
                result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
            } catch {
                failure = worker.isCancelled ? "Download cancelled. Partial files were removed." : error.localizedDescription
            }
            finished = true
            if let result { completed(result) }
        }
        .onDisappear { job?.cancel() }
    }
}
