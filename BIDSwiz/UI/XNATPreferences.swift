// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

struct XNATPreferences: View {
    private struct SignInRequest: Identifiable {
        let id = UUID()
        let site: XNATSite?
    }

    @ObservedObject var settings = XNATSettings.shared
    @State private var signInRequest: SignInRequest?
    @State private var error: String?
    @State private var removing: XNATSite?
    @AppStorage(XNATDownloads.keepKey) private var keepZIPs = false
    @AppStorage(XNATDownloads.checkSizeKey) private var checkSize = false
    @AppStorage(XNATDownloads.concurrencyKey) private var concurrency = XNATDownloads.defaultConcurrency
    @AppStorage(XNATDownloads.folderKey) private var downloadFolder = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroup {
                HStack {
                    if settings.sites.isEmpty {
                        SettingsLabel(title: "Servers", detail: "No servers configured")
                    } else {
                        Text("Servers").font(.headline)
                    }
                    Spacer()
                    Button("Add server…") { signInRequest = SignInRequest(site: nil) }
                }
                ForEach(settings.sites) { site in
                    Divider()
                    server(site)
                }
            }
            Label {
                SettingsLabel(title: "Read-only access",
                              detail: "Browse sessions and download scans. BIDSwiz blocks uploads, edits and deletions of XNAT study data.")
            } icon: { Image(systemName: "checkmark.shield.fill").foregroundStyle(Color.settingsTeal) }
            SettingsGroup(title: "Downloads") {
                XNATDownloadConcurrencyPicker(value: $concurrency)
                Text("Download 1–6 sessions at once. Scans within each session download in order.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Toggle("Check download size", isOn: $checkSize).toggleStyle(.switch)
                Text("Optionally estimate working space and check available storage before downloading. Off by default.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Toggle(isOn: $keepZIPs) {
                    SettingsLabel(title: "Keep DICOM ZIPs after conversion",
                                  detail: "One ZIP per scan. DICOMs can contain identifying information.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.toggleStyle(.switch)
                .accessibilityLabel("Keep DICOM ZIPs after conversion")
                Divider()
                folderControls
                Text("The Downloaded tab searches this folder for saved XNAT sessions.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack(alignment: .top) {
                DisclosureGroup("About connections") {
                    Text("Connections are shared across windows. Sign out to clear the local token. Revoke tokens in your XNAT account.")
                        .font(.callout).foregroundStyle(.secondary).padding(.top, 6)
                }.foregroundStyle(Color.accentColor)
                Spacer()
                XNATLogButton().controlSize(.small)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .disabled(settings.changing)
        .sheet(item: $signInRequest) { request in
            XNATSignIn(site: request.site, settings: settings)
        }
        .confirmationDialog("Remove this server, its saved searches and its saved token?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing
        ) { site in Button("Remove server", role: .destructive) { disconnect(site, remove: true) } }
    }

    private func server(_ site: XNATSite) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(site.name).bold()
                Spacer()
                Text(site.remembered ? "Token in Keychain" : settings.available(site) ? "This launch only" : "Signed out")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: site.account + " · " + site.base.absoluteString).font(.callout).textSelection(.enabled)
            if settings.available(site) {
                Toggle("Keep me signed in on this Mac", isOn: Binding(get: { site.remembered }, set: { value in
                    error = nil
                    Task {
                        do { try await settings.remember(value, for: site) }
                        catch { self.error = error.localizedDescription }
                    }
                }))
            }
            HStack {
                Button(settings.available(site) ? "Update sign-in…" : "Sign in…") {
                    signInRequest = SignInRequest(site: site)
                }
                if settings.available(site) { Button("Sign out") { disconnect(site, remove: false) } }
                Spacer()
                Button("Remove…") { removing = site }
            }.buttonStyle(.bordered)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(site.name)
    }

    private var folderControls: some View {
        HStack {
            let folder = XNATDownloads.directory(downloadFolder)
            Text("Save to")
            Text(verbatim: (folder.path as NSString).abbreviatingWithTildeInPath)
                .lineLimit(1).truncationMode(.middle).help(folder.path)
            Spacer()
            Button("Open") {
                error = nil
                do {
                    try XNATDownloads.prepare(folder)
                    NSWorkspace.shared.open(folder)
                } catch { self.error = error.localizedDescription }
            }
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = true
                panel.directoryURL = folder
                if panel.runModal() == .OK, let url = panel.url {
                    downloadFolder = url.path
                    error = nil
                }
            }
            Button("Reset") { downloadFolder = ""; error = nil }
                .disabled(downloadFolder.isEmpty).help("Use ~/Downloads/BIDSwiz")
        }.controlSize(.small)
    }

    private func disconnect(_ site: XNATSite, remove: Bool) {
        error = nil
        Task {
            do { try await settings.signOut(site, remove: remove) }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct XNATSignIn: View {
    private enum Method { case password, alias }

    let site: XNATSite?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings: XNATSettings
    @State private var name: String
    @State private var address: String
    @State private var method = Method.password
    @State private var username: String
    @State private var password = ""
    @State private var alias = ""
    @State private var secret = ""
    @State private var remember: Bool
    @FocusState private var passwordFocused: Bool
    @State private var error: String?
    @State private var job: Task<Void, Never>?

    init(site: XNATSite?, settings: XNATSettings) {
        self.site = site
        self.settings = settings
        _name = State(initialValue: site?.name ?? "")
        _address = State(initialValue: site?.base.absoluteString ?? "")
        _username = State(initialValue: site?.account ?? "")
        _remember = State(initialValue: site?.remembered ?? false)
    }

    private var ready: Bool {
        guard !settings.changing, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch method {
        case .password: return !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
        case .alias: return !alias.isEmpty && !secret.isEmpty
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Connect to XNAT").font(.title2.bold())
            Form {
                TextField("Server URL", text: $address, prompt: Text("https://xnat.example.org")).disabled(site != nil)
                TextField("Server name", text: $name, prompt: Text("Optional"))
                Picker("Sign in with", selection: $method) {
                    Text("Password").tag(Method.password)
                    Text("Alias token").tag(Method.alias)
                }.pickerStyle(.segmented)
                if method == .password {
                    TextField("Username", text: $username)
                    SecureField("Password", text: $password).focused($passwordFocused)
                } else {
                    if let site { Text("Account: " + site.account) }
                    TextField("Alias", text: $alias)
                    SecureField("Secret", text: $secret)
                }
                Toggle("Keep me signed in on this Mac", isOn: $remember)
            }.textFieldStyle(.roundedBorder).disabled(settings.changing)
            Text(method == .password
                 ? "BIDSwiz uses your password once to request an alias token from XNAT. It never saves your password."
                 : "In your XNAT web account, open Manage Alias Tokens and paste the alias and secret here.")
            Text(remember ? "Keychain saves the token on this Mac. Sign in again when it expires." :
                    "The token stays in memory until you quit. BIDSwiz saves the server and account name on this Mac.")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if settings.changing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { job?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sign in", action: signIn).keyboardShortcut(.defaultAction).disabled(!ready)
            }
        }
        .padding(24).frame(width: 480)
        .onAppear { if site != nil { passwordFocused = true } }
        .onChange(of: method) {
            password = ""
            secret = ""
            error = nil
        }
        .onDisappear {
            job?.cancel()
            password = ""
            secret = ""
        }
        .interactiveDismissDisabled(settings.changing)
    }

    private func signIn() {
        let credentials: XNATCredentials
        switch method {
        case .password:
            credentials = .password(username: username, password: password)
            password = ""
        case .alias:
            credentials = .alias(XNATToken(alias: alias.trimmingCharacters(in: .whitespacesAndNewlines),
                                           secret: secret.trimmingCharacters(in: .whitespacesAndNewlines)))
            secret = ""
        }
        error = nil
        job = Task {
            do {
                try await settings.connect(site, name: name, address: address, credentials: credentials, remember: remember)
                dismiss()
            } catch is CancellationError {
                return
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct XNATDownloadConcurrencyPicker: View {
    @Binding var value: Int
    var body: some View {
        Picker("Simultaneous sessions", selection: Binding(get: { XNATDownloads.concurrencyLimit(value) }, set: { value = $0 })) {
            ForEach(1...6, id: \.self) { Text(String($0)).tag($0) }
        }.fixedSize().help("Maximum sessions downloading at once. Default: 2. Use 1 for sequential downloads.")
    }
}
