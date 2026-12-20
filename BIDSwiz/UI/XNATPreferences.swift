// Developed by P. Molfese, National Institutes of Health (NIH).
// A work of the US Government (17 U.S.C. § 105). International copyrights may apply.
import SwiftUI

struct XNATPreferences: View {
    @ObservedObject private var settings = XNATSettings.shared
    @State private var editing: XNATSite?
    @State private var showingEditor = false
    @State private var error: String?
    @State private var removing: XNATSite?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("XNAT", systemImage: "server.rack").font(.title2.bold())
                Spacer()
                Button("Add server…") { editing = nil; showingEditor = true }
            }
            Text("Browse MR sessions and import DICOM scans from XNAT. Connections are shared across windows on this Mac.")
                .foregroundStyle(.secondary)
            List(settings.sites) { site in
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
                            editing = site; showingEditor = true
                        }
                        if settings.available(site) { Button("Sign out") { disconnect(site, remove: false) } }
                        Spacer()
                        Button("Remove…") { removing = site }
                    }.buttonStyle(.bordered)
                }.padding(.vertical, 6)
            }
            .overlay {
                if settings.sites.isEmpty { ContentUnavailableView("No XNAT servers", systemImage: "server.rack") }
            }
            Text("Sign out to clear this connection’s saved token. Revoke tokens in your XNAT account.")
                .font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
        }
        .disabled(settings.changing)
        .sheet(isPresented: $showingEditor) { XNATSignIn(site: editing) }
        .confirmationDialog("Remove this server and its saved token?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing
        ) { site in Button("Remove server", role: .destructive) { disconnect(site, remove: true) } }
    }

    private func disconnect(_ site: XNATSite, remove: Bool) {
        error = nil
        Task {
            do { try await settings.signOut(site, remove: remove) }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct XNATSignIn: View {
    let site: XNATSite?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = XNATSettings.shared
    @State private var name = ""
    @State private var address = ""
    @State private var alias = ""
    @State private var secret = ""
    @State private var remember = false
    @State private var error: String?
    @State private var job: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Connect to XNAT").font(.title2.bold())
            Form {
                TextField("Server name", text: $name, prompt: Text("Imaging lab"))
                TextField("Server URL", text: $address, prompt: Text("https://xnat.example.org")).disabled(site != nil)
                if let site { Text("Account: " + site.account) }
                TextField("Alias", text: $alias)
                SecureField("Secret", text: $secret)
                Toggle("Keep me signed in on this Mac", isOn: $remember)
            }.textFieldStyle(.roundedBorder).disabled(settings.changing)
            Text("Use Manage Alias Tokens in your XNAT account to create an alias and secret. Leave your account password out of these fields.")
            Text(remember ? "Keychain stores the alias and secret until you sign out. You’ll need a new token when this one expires." :
                    "The token stays in memory for this launch. The server address, name and account are saved on this Mac.")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if settings.changing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { job?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Sign in") {
                    error = nil
                    job = Task {
                        do {
                            let token = XNATToken(alias: alias.trimmingCharacters(in: .whitespacesAndNewlines),
                                                  secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
                            try await settings.connect(site, name: name, address: address, token: token, remember: remember)
                            secret = ""; alias = ""
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction).disabled(settings.changing || alias.isEmpty || secret.isEmpty || address.isEmpty)
            }
        }
        .padding(24).frame(width: 480)
        .onAppear {
            name = site?.name ?? ""
            address = site?.base.absoluteString ?? ""
            remember = site?.remembered ?? false
        }
        .interactiveDismissDisabled(settings.changing)
    }
}
