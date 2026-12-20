// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI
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
    @State private var selected: Set<String> = []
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

    private var chosen: [XNATSession] { sessions.filter { selected.contains($0.id) } }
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
                    Button("Open Plug-in Settings…", action: preferences).buttonStyle(.borderedProminent)
                }
            }
        }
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
                    Button("Select shown") { selected.formUnion(ids) }.disabled(ids.isEmpty || loading)
                    Button("Clear") { selected.removeAll() }.disabled(selected.isEmpty)
                    if hidden > 0 && catalogURL == nil {
                        Button("Clear hidden") { selected.formIntersection(ids) }
                            .help("Uncheck only sessions hidden by the current filters")
                    }
                    Spacer()
                    Text("\(rows.count) shown · \(selected.count) selected" + (hidden > 0 ? " · \(hidden) hidden by filters" : ""))
                        .foregroundStyle(.secondary)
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
        selected.removeAll()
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
                    selected.removeAll()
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

    private func selection(_ row: XNATSession) -> some View {
        Toggle("Select " + row.label, isOn: Binding(get: { selected.contains(row.id) }, set: { value in
            if value { selected.insert(row.id) } else { selected.remove(row.id) }
        })).labelsHidden().toggleStyle(.checkbox)
    }

    private func sessionTable(_ rows: [XNATSession]) -> some View {
        // Refresh cells in place to avoid reentrant NSTableView row moves on
        // sort reversal. Checkboxes still track session IDs, never row indices.
        Group {
            if catalogURL != nil {
                Table(of: XNATSession.self, sortOrder: headerSort) {
                    TableColumn("Use", sortUsing: XNATSessionSort(.use)) { selection($0) }.width(48)
                    TableColumn("MR session", sortUsing: XNATSessionSort(.label)) { Text($0.label) }
                    TableColumn("DICOM scans", sortUsing: XNATSessionSort(.scanCount)) { row in
                        Text(row.scans.map { String($0.count) } ?? "All")
                            .help(row.scans?.joined(separator: ", ") ?? "All scans")
                    }
                } rows: {
                    ForEach(rows.indices, id: \.self) { index in TableRow(rows[index]) }
                }
            } else {
                Table(of: XNATSession.self, sortOrder: headerSort, columnCustomization: $columns) {
                    TableColumn("Use", sortUsing: XNATSessionSort(.use)) { selection($0) }.width(48)
                        .customizationID("use").disabledCustomizationBehavior(.all)
                    TableColumn(XNATColumn.label.headerTitle, sortUsing: XNATSessionSort(.label)) { Text($0.label).help($0.label + " · " + $0.id) }
                        .width(min: 96, ideal: 130)
                        .customizationID("label").disabledCustomizationBehavior([.visibility, .reorder])
                    column(.project)
                    column(.scanner)
                    column(.subject)
                    column(.added)
                    column(.scanned)
                    column(.accession)
                    acquisitionColumns
                } rows: {
                    ForEach(rows.indices, id: \.self) { index in TableRow(rows[index]) }
                }
                .overlay {
                    XNATHeaderFilters(filters: $columnFilters, enabled: hasCurrentSessions) {
                        headerFilter = $0
                    }
                }
                .popover(item: $headerFilter, attachmentAnchor: .rect(.rect(headerFilter?.anchor ?? .zero)),
                         arrowEdge: .bottom) { target in
                    XNATFilterPanel(filters: $columnFilters, sessions: sessions, scope: filters, text: search,
                                    layout: columns, shown: rows.count, column: target.column, singleColumn: true)
                }
            }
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

    @TableColumnBuilder<XNATSession, XNATSessionSort>
    private var acquisitionColumns: some TableColumnContent<XNATSession, XNATSessionSort> {
        column(.fieldStrength)
        column(.coil)
        column(.sessionType)
        column(.modality)
        column(.operatorName)
    }

    private func column(_ column: XNATColumn) -> some TableColumnContent<XNATSession, XNATSessionSort> {
        let longTitle = [.accession, .fieldStrength, .sessionType].contains(column)
        return TableColumn(column.headerTitle, sortUsing: XNATSessionSort(column)) { (row: XNATSession) in
            let value = column.value(row)
            Text(value.isEmpty ? "—" : value).lineLimit(1).help(value)
        }
        .width(min: longTitle ? 106 : column.isDate ? 96 : 82, ideal: longTitle ? 124 : 108)
        .customizationID(column.rawValue)
        .defaultVisibility(column.defaultVisibility)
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
                selected = Set(sessions.map(\.id))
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
            loadedQuery = nil; selected = []; sessions = []; loadedFields = []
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
            if !selected.isEmpty { selected.formIntersection(sessions.map(\.id)) }
            previewQuery = nil
            loadedFields = fields
            loadedQuery = query
        } catch {
            if !Task.isCancelled {
                if showingPreview {
                    previewQuery = nil; sessions = []; selected = []; scannerNames = []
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
