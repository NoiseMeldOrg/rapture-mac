import SwiftUI

/// Settings → Phone → "Also save texts from other people": the allowlist. A
/// person is picked from Contacts (with macOS's own picker, so Rapture never
/// gets to see the address book) or typed.
struct SettingsAllowlistView: View {
    @Environment(AppState.self) private var appState

    @State private var draftEntry = ""
    @State private var picksContact = false

    private var handles: [String] { appState.settings.settings.allowedHandles }

    var body: some View {
        Section {
            if handles.isEmpty {
                SettingHelp("Nobody yet. Only the texts you send yourself are saved.")
            }
            ForEach(handles, id: \.self) { handle in
                personRow(handle)
            }
            HStack {
                TextField("Phone number or email", text: $draftEntry, prompt: Text("Phone number or email"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addDraft)
                Button("Add", action: addDraft)
                    .disabled(AllowlistInput.normalize(draftEntry) == nil)
                Button("Choose from Contacts…") { picksContact = true }
                    .background(ContactPickerAnchor(isPresented: $picksContact) { picked in
                        appState.settings.update { AllowlistInput.add(picked.handle, name: picked.name, to: &$0) }
                    })
            }
            if let cleaned = AllowlistInput.normalize(draftEntry), !AllowlistMatch.looksLikeHandle(cleaned) {
                SettingStatus(tone: .problem, text: "That isn't a phone number or an email address, so it may never match a text.")
            }
        } header: {
            Text("Also save texts from other people")
        } footer: {
            SettingHelp("Everything they text you becomes a note, so add only people you trust.")
        }
    }

    @ViewBuilder
    private func personRow(_ handle: String) -> some View {
        let name = appState.settings.settings.allowedNames[handle]
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(name ?? handle)
                    .textSelection(.enabled)
                if name != nil {
                    SettingHelp(handle)
                }
            }
            Spacer()
            Button("Remove") {
                appState.settings.update { AllowlistInput.remove(handle, from: &$0) }
            }
            .accessibilityLabel("Remove \(name ?? handle)")
        }
    }

    private func addDraft() {
        appState.settings.update { AllowlistInput.add(draftEntry, name: nil, to: &$0) }
        draftEntry = ""
    }
}
