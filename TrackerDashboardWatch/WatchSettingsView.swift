import SwiftUI

struct WatchSettingsView: View {
    let store: WatchTrackerStore
    @State private var address = AppSettings.shared.apiBaseURL
    @State private var token = ""
    @State private var checking = false

    var body: some View {
        Form {
            Section("Sync") {
                if store.direct {
                    Button("Use iPhone") { Task { await store.select(direct: false) } }
                } else {
                    Text("Open Pumpkin Planner on your paired iPhone to sync.")
                    if AppSettings.shared.usesLocalTestData {
                        Button("Try local demo") { Task { await store.select(direct: true) } }
                    }
                }
            }
            Section("Direct connection") {
                TextField("HTTPS address", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(checking ? "Checking…" : "Connect") {
                    Task {
                        checking = true
                        defer { checking = false }
                        let url = address.trimmingCharacters(in: .whitespacesAndNewlines)
                        let key = token.trimmingCharacters(in: .whitespacesAndNewlines)
                        do {
                            guard let parsed = URL(string: url), parsed.scheme == "https", parsed.host != nil,
                                  !key.isEmpty else { throw WatchIssue.invalid }
                            let api = TrackerAPIClient(usesTestData: false, tokenOverride: key, baseURLOverride: url)
                            _ = try await api.fetchSnapshot(timeout: 12)
                            try AppSettings.shared.connectToBackend(baseURL: url, token: key)
                            await store.select(direct: true)
                        } catch { store.error = "Check your address and token." }
                    }
                }
            }
        }
        .disabled(checking || store.busy)
        .navigationTitle("Connection")
    }
}
