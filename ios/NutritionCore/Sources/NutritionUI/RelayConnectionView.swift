import SwiftUI
import NutritionJournal

/// The person's own receiver: what is sent to it, connecting, a new token and disconnecting.
struct RelayConnectionView: View {
    @ObservedObject var model: RelayConnectionViewModel
    let appBundleID: String

    static let sentText = "Each entry you log after connecting is sent to your receiver: its name and item names, "
        + "category, serving, nutrients and amounts, time and time zone, the ids of the Apple Health samples "
        + "written for it, and ids for this app and installation. Later edits and deletes of those entries are sent too."
    static let limitsText = "Entries logged before you connected are not sent. Disconnect stops sending and removes "
        + "the token from this phone. What was already sent stays on your receiver, and later changes to it are "
        + "not sent."

    private var isConnected: Bool {
        switch model.state {
        case .connected, .paused: return true
        case .notConnected, .unreadable: return false
        }
    }

    var body: some View {
        Form {
            Section {
                Text(model.statusMessage)
                if let host = model.receiverHost {
                    LabeledContent("Receiver", value: host)
                }
                if let message = model.errorMessage {
                    Text(message).foregroundStyle(TokenColors.textSecondary)
                }
            }
            Section("What is sent") {
                Text(Self.sentText)
                Text(Self.limitsText)
            }
            Section {
                LabeledContent("Producer id", value: RelayDeliveryRunner.producerID)
                    .textSelection(.enabled)
                LabeledContent("Writer bundle id", value: appBundleID)
                    .textSelection(.enabled)
            } header: {
                Text("Receiver setup")
            } footer: {
                Text("Set your receiver up with these two values. It then gives you a token.")
            }
            if model.state == .unreadable {
                Section {
                    Button("Try again") { model.refresh() }
                }
            } else if isConnected {
                Section("New token") {
                    LabeledField("Token", spokenTitle: true) { focus in
                        SecureField("Paste the token", text: $model.tokenInput)
                            .focused(focus)
                    }
                    Button("Replace token") { Task { await model.replaceToken() } }
                        .disabled(model.isWorking || model.tokenInput.isEmpty)
                }
            } else {
                Section("Connect") {
                    LabeledField("Receiver address", spokenTitle: true) { focus in
                        TextField("https://", text: $model.addressInput)
                            .focused(focus)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            #endif
                    }
                    LabeledField("Token", spokenTitle: true) { focus in
                        SecureField("Paste the token", text: $model.tokenInput)
                            .focused(focus)
                    }
                    Button("Connect") { Task { await model.connect() } }
                        .disabled(model.isWorking || model.addressInput.isEmpty || model.tokenInput.isEmpty)
                }
            }
            if isConnected || model.state == .unreadable || model.tokenMayRemain {
                Section {
                    Button(isConnected ? "Disconnect" : "Remove token", role: .destructive) {
                        Task { await model.disconnect() }
                    }
                    .disabled(model.isWorking)
                }
            }
        }
        .navigationTitle(ConnectionsPrivacyViewModel.healthRelayTitle)
        .onAppear { model.refresh() }
        .onDisappear { model.tokenInput = "" }
    }
}
