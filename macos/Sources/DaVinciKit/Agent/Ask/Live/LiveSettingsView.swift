import SwiftUI

/// The Live group in Settings › Ask daVinci. It writes `ask.live.enabled`,
/// `ask.live.provider` and `ask.live.model` through the config file and keeps
/// the provider key in the Keychain, and says plainly where voice and screen
/// go while Live is on.
struct LiveSettingsGroup: View {
    @ObservedObject var model: SettingsModel

    @State private var enabled: Bool
    @State private var provider: LiveProviderKind?
    @State private var modelName: String
    @State private var apiKey = ""
    @State private var keyStored = false
    @State private var availableModels: [BrainModel] = []
    @State private var loadingModels = false
    @State private var note: String?
    @State private var loadError: String?

    init(model: SettingsModel) {
        self.model = model
        _enabled = State(initialValue: model.config.ask.liveEnabled)
        _provider = State(initialValue: LiveProviderKind(configValue: model.config.ask.liveProvider))
        _modelName = State(initialValue: model.config.ask.liveModel)
    }

    private var modelChoices: [BrainModel] {
        var choices = availableModels
        if !modelName.isEmpty, !choices.contains(where: { $0.id == modelName }) {
            choices.insert(BrainModel(id: modelName, displayName: modelName), at: 0)
        }
        return choices
    }

    private var providerNote: String {
        let destination = provider?.title ?? "the provider you choose"
        return "While Live is on, your voice and screen go to \(destination). Nothing is stored by daVinci."
    }

    var body: some View {
        SettingsSection("Live") {
            SettingsToggleRow(
                isOn: $enabled,
                title: "Live mode",
                detail: "Hear you and see your screen, and act while you are still talking. Preview."
            )
            .onChange(of: enabled) { _, value in
                save([.boolean("ask.live.enabled", value)])
            }

            SettingsControlRow(
                title: "Provider",
                detail: "The realtime model that receives your voice and screen."
            ) {
                Picker("Provider", selection: $provider) {
                    Text("Choose…").tag(LiveProviderKind?.none)
                    ForEach(LiveProviderKind.allCases) { kind in
                        Text(kind.title).tag(Optional(kind))
                    }
                }
                .labelsHidden()
                .fixedSize()
                .onChange(of: provider) { _, kind in
                    save([.string("ask.live.provider", kind?.rawValue ?? "")])
                    availableModels = []
                    loadError = nil
                    Task { await refreshKeyAndModels() }
                }
            }

            if let provider {
                SettingsControlRow(
                    title: "Model",
                    detail: loadError ?? (loadingModels ? "Listing models from the provider…" : "Models come from the provider.")
                ) {
                    Picker("Model", selection: $modelName) {
                        if modelChoices.isEmpty {
                            Text("No models listed").tag("")
                        }
                        ForEach(modelChoices, id: \.id) { item in
                            Text(item.displayName).tag(item.id)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: modelName) { _, value in
                        save([.string("ask.live.model", value)])
                    }
                }

                SettingsControlRow(
                    title: "API key",
                    detail: keyStored ? "Stored in the Keychain." : "Stored in the Keychain, never in config."
                ) {
                    SecureField("API key", text: $apiKey)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: DesignTokens.Settings.searchWidth)
                        .onSubmit { saveKey(for: provider) }
                    Button("Save") {
                        saveKey(for: provider)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Save the \(provider.title) API key")
                }
            }
        } footer: {
            SettingsFooterNote(providerNote, icon: "info.circle")
            if let note {
                SettingsFooterNote(note, icon: "checkmark.circle")
            }
        }
        .task {
            await refreshKeyAndModels()
        }
        .onChange(of: model.config) { _, config in
            enabled = config.ask.liveEnabled
            let next = LiveProviderKind(configValue: config.ask.liveProvider)
            if next != provider { provider = next }
            if config.ask.liveModel != modelName { modelName = config.ask.liveModel }
        }
    }

    private func save(_ edits: [ConfigEdit]) {
        let url = model.fileURL
        Task {
            let result = await Task.detached { ConfigWriter.write(edits, to: url) }.value
            switch result {
            case .success:
                note = nil
            case .failure(let error):
                loadError = error.description
            }
        }
    }

    private func saveKey(for kind: LiveProviderKind) {
        let value = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        Task {
            do {
                try await Task.detached {
                    try LiveKeyStore.save(value, for: kind)
                }.value
                apiKey = ""
                keyStored = true
                loadError = nil
                note = "Saved the \(kind.title) key in the Keychain."
                await loadModels(for: kind, key: value)
            } catch {
                loadError = "The key could not be saved in the Keychain."
            }
        }
    }

    private func refreshKeyAndModels() async {
        guard let kind = provider else {
            keyStored = false
            availableModels = []
            return
        }
        let existing = await Task.detached { LiveKeyStore.key(for: kind) }.value
        keyStored = existing != nil
        if let existing {
            await loadModels(for: kind, key: existing)
        } else {
            availableModels = []
        }
    }

    private func loadModels(for kind: LiveProviderKind, key: String) async {
        loadingModels = true
        loadError = nil
        let listed = await Task.detached {
            try await LiveModelCatalog.listModels(kind: kind, apiKey: key)
        }.result
        loadingModels = false
        guard provider == kind else { return }
        switch listed {
        case .success(let models):
            availableModels = models
            if modelName.isEmpty, let first = models.first {
                modelName = first.id
                save([.string("ask.live.model", first.id)])
            }
            if models.isEmpty {
                loadError = "The provider listed no realtime models for this key."
            }
        case .failure(let error):
            loadError = LiveModeController.describe(error)
        }
    }
}
