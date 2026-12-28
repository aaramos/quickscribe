import AppKit
import QuickScribeCore
import SwiftUI

/// Dedicated native Settings window for Ask mode: opt-in toggle, safe modifier shortcuts,
/// multiple named AI servers (local Mac, Mac Studio over Tailscale, or HTTPS cloud),
/// default thinking effort, and editable Ask prompts.
@MainActor
final class AskSettingsWindow {
    private let askController: AskController
    private var window: NSWindow?

    init(askController: AskController) {
        self.askController = askController
    }

    func show() {
        if window == nil {
            let view = AskSettingsView(controller: askController)
            let hosting = NSHostingView(rootView: view)
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 700, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.title = "QuickScribe Ask Settings"
            win.isReleasedWhenClosed = false
            win.contentView = hosting
            win.center()
            self.window = win
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct AskSettingsView: View {
    @ObservedObject var controller: AskController
    @State private var draft: AskSettings
    @State private var selectedServerID: UUID?
    @State private var keyInput = ""
    @State private var testStatus = ""
    @State private var testing = false
    @State private var selectedMCPID: UUID?
    @State private var mcpTokenInput = ""
    @State private var mcpTestStatus = ""
    @State private var mcpTesting = false
    @State private var promptTab = 0
    @State private var selectedPersonaID: UUID?
    @State private var personaDescription = ""
    @State private var personaDrafting = false
    @State private var personaDraftNote = ""
    @State private var personaTokenInput = ""

    init(controller: AskController) {
        self.controller = controller
        _draft = State(initialValue: controller.settings)
        _selectedServerID = State(initialValue: controller.settings.activeServer?.id)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                generalSection
                Divider()
                timeAndLocationSection
                Divider()
                serversSection
                Divider()
                mcpSection
                Divider()
                personasSection
                Divider()
                promptsSection
            }
            .padding(22)
        }
        .frame(minWidth: 660, minHeight: 580)
        // The shared list changed elsewhere, or a sync tidied it: show that, not the old copy.
        .onChange(of: controller.settings.personas) { _, shared in
            guard draft.personas != shared else { return }
            draft.personas = shared
            if !shared.contains(where: { $0.id == selectedPersonaID }) { selectedPersonaID = shared.first?.id }
        }
        .onAppear {
            controller.ensureDefaultServerSynced()
            draft = controller.settings
            selectedServerID = draft.activeServer?.id ?? draft.servers.first?.id
            selectedMCPID = draft.mcpServers.first?.id
            selectedPersonaID = draft.effectivePersona?.id ?? draft.personas.first?.id
            personaTokenInput = controller.store.mcpToken(for: MCPServerProfile.sharedPersonasID) ?? ""
            controller.syncPersonas()
            loadKeyForSelected()
            loadMCPTokenForSelected()
            controller.refreshModels()
        }
    }

    // MARK: - General

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ask Mode")
                .font(.headline)

            Toggle("Enable Ask mode (opt-in; off keeps only Dictation active)", isOn: Binding(
                get: { draft.enabled },
                set: { val in
                    draft.enabled = val
                    commit()
                }
            ))

            HStack(spacing: 16) {
                Picker("Quick Ask shortcut", selection: Binding(
                    get: { draft.quickChord },
                    set: { val in
                        if val == draft.reviewChord {
                            draft.reviewChord = draft.quickChord
                        }
                        draft.quickChord = val
                        commit()
                    }
                )) {
                    ForEach(ModifierChord.allCases, id: \.self) { chord in
                        Text("Hold \(chord.plainLabel)").tag(chord)
                    }
                }
                .frame(width: 310)

                Picker("Review Ask shortcut", selection: Binding(
                    get: { draft.reviewChord },
                    set: { val in
                        if val == draft.quickChord {
                            draft.quickChord = draft.reviewChord
                        }
                        draft.reviewChord = val
                        commit()
                    }
                )) {
                    ForEach(ModifierChord.allCases, id: \.self) { chord in
                        Text("Hold \(chord.plainLabel)").tag(chord)
                    }
                }
                .frame(width: 310)
            }

            Text("Hold the keys until the recording pill appears, speak, then let go.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)

            HStack(spacing: 24) {
                Picker("Default thinking", selection: Binding(
                    get: { draft.defaultThinking },
                    set: { val in
                        draft.defaultThinking = val
                        commit()
                    }
                )) {
                    ForEach(ThinkingLevel.allCases, id: \.self) { level in
                        Text(level.label).tag(level)
                    }
                }
                .frame(width: 260)

                Picker("Pill position", selection: Binding(
                    get: { draft.pillCorner },
                    set: { val in
                        draft.pillCorner = val
                        commit()
                    }
                )) {
                    ForEach(PillCorner.allCases, id: \.self) { corner in
                        Text(corner.label).tag(corner)
                    }
                }
                .frame(width: 260)
            }

            HStack(spacing: 24) {
                Stepper(value: Binding(
                    get: { Int(draft.polishTimeoutSeconds) },
                    set: { draft.polishTimeoutSeconds = Double($0); commit() }
                ), in: 3...30) {
                    Text("Polish timeout: \(Int(draft.polishTimeoutSeconds))s")
                }

                Picker("Wait for first reply:", selection: Binding(
                    get: { draft.firstTokenTimeoutSeconds },
                    set: { draft.firstTokenTimeoutSeconds = $0; commit() }
                )) {
                    ForEach(Self.timeoutChoices(including: draft.firstTokenTimeoutSeconds), id: \.self) { seconds in
                        Text(Self.timeoutLabel(seconds)).tag(seconds)
                    }
                }
                .fixedSize()
            }
            .font(.system(size: 12.5))

            Text("Local models read web results before they answer, which can take a minute or more. Raise this if answers time out.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The standard waits, plus the saved one when it is something else.
    static func timeoutChoices(including current: Double) -> [Double] {
        Array(Set(AskSettings.firstTokenTimeoutChoices + [current])).sorted()
    }

    static func timeoutLabel(_ seconds: Double) -> String {
        let s = Int(seconds)
        guard s >= 60, s % 60 == 0 else { return "\(s) seconds" }
        return s == 60 ? "1 minute" : "\(s / 60) minutes"
    }

    // MARK: - Time & Location

    private var timeAndLocationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Time & Location")
                .font(.headline)

            Toggle("Share current time and location with Ask", isOn: Binding(
                get: { draft.shareTimeAndLocation },
                set: { val in
                    draft.shareTimeAndLocation = val
                    commit()
                }
            ))

            Text("Off by default. When on, your local time and city go to the active AI server with each question. Unless you type a location or allow Mac Location, the city comes from ipwho.is, which sees your network address.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Text("Location override")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 115, alignment: .leading)
                TextField("Leave blank for automatic (e.g. San Francisco, CA)", text: Binding(
                    get: { draft.customLocation },
                    set: { val in
                        draft.customLocation = val
                        commit()
                    }
                ))
                .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 10) {
                Text(controller.currentLocationSummary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                Button("Use Mac Location") {
                    controller.requestMacLocationPermission()
                }
                .controlSize(.small)
            }
        }
    }

    // MARK: - Named AI Servers

    private var serversSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("AI Models and Servers")
                    .font(.headline)
                Spacer()
                Button("+ Add Server") { addServer() }
            }

            Text("Apple's model works on this Mac with nothing to set up. You can also add a server on this Mac, one over Tailscale, or an HTTPS cloud endpoint. Switching is always manual so requests never silently jump to the cloud.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            HStack(alignment: .top, spacing: 14) {
                // Server list
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(draft.choices) { server in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(server.id == draft.activeServer?.id ? Color.accentColor : Color.secondary.opacity(0.3))
                                .frame(width: 7, height: 7)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(server.name)
                                    .font(.system(size: 12.5, weight: .medium))
                                Text(server.isApple ? "Built in" : server.isLinkedToInferenceServer ? "From Settings" : (server.isCloud ? "Cloud (HTTPS)" : "Local / Tailscale"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(selectedServerID == server.id ? Color.accentColor.opacity(0.14) : Color.clear)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedServerID = server.id
                            testStatus = ""
                            loadKeyForSelected()
                        }
                    }
                }
                .frame(width: 190, alignment: .topLeading)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.primary.opacity(0.04))
                )

                // Detail editor
                if selectedServerID == AskServerProfile.apple.id {
                    appleDetail
                } else if let idx = selectedIndex {
                    serverDetailEditor(index: idx)
                } else {
                    Text("Click + Add Server to configure your first AI endpoint.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .padding(.top, 16)
                }
            }
        }
    }

    private var appleDetail: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(AskServerProfile.apple.name).font(.system(size: 13, weight: .medium))
                Spacer()
                if draft.activeServer?.isApple == true {
                    activeBadge
                } else {
                    Button("Set Active") {
                        draft.activeServerID = AskServerProfile.apple.id
                        draft.activeModel = ""
                        commit()
                    }
                }
            }
            if let problem = controller.appleProblem {
                Text(problem).foregroundStyle(.orange)
            } else {
                Text("Ready. Questions are answered on this Mac.").foregroundStyle(.green)
            }
            Text("Good for quick questions, rewriting and explaining. It can get facts wrong, and it can hold only a few pages at once. Tools you turn on, such as web search, still send what they look up to their own servers.")
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 11.5))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var activeBadge: some View {
        Text("Active")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.accentColor))
    }

    private var selectedIndex: Int? {
        guard let selectedServerID else { return nil }
        return draft.servers.firstIndex(where: { $0.id == selectedServerID })
    }

    private func serverDetailEditor(index: Int) -> some View {
        let server = draft.servers[index]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Server name (e.g. Mac Studio)", text: Binding(
                    get: { draft.servers[index].name },
                    set: { draft.servers[index].name = $0; commit() }
                ))
                .textFieldStyle(.roundedBorder)

                if draft.activeServer?.id != server.id {
                    Button("Set Active") {
                        draft.activeServerID = server.id
                        draft.activeModel = server.defaultModel
                        commit()
                    }
                } else {
                    activeBadge
                }

                if !server.isLinkedToInferenceServer {
                    Button(role: .destructive) {
                        removeServer(server.id)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                }
            }

            if server.isLinkedToInferenceServer {
                Text("Automatically linked to your Inference server in main Settings. Add more servers anytime using + Add Server.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            TextField("Base URL (e.g. http://your-host.ts.net:8000/v1)", text: Binding(
                get: { draft.servers[index].address },
                set: { draft.servers[index].address = $0; commit() }
            ))
            .textFieldStyle(.roundedBorder)
            .disabled(server.isLinkedToInferenceServer)

            if let problem = server.addressProblem {
                Text(problem)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
            } else if server.isCloud {
                Text("Requests sent to \(server.hostName) leave your private network over HTTPS.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else if server.isLocalOrTailscale {
                Text("Private local / Tailscale address detected.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.green)
            }

            SecureField(
                server.isLinkedToInferenceServer ? "API key (inherits from Settings if blank)" : "API key (stored securely in Keychain)",
                text: $keyInput
            )
                .textFieldStyle(.roundedBorder)
                .onSubmit { saveKey(for: server.id) }
                .onChange(of: keyInput) { _, _ in saveKey(for: server.id) }

            let availableChatModels = (controller.cachedModels[server.id] ?? [])
                .filter { ModelCatalog.kind(of: $0) == .cleanup }
            if !availableChatModels.isEmpty {
                Picker("Model", selection: Binding(
                    get: { draft.servers[index].defaultModel },
                    set: {
                        draft.servers[index].defaultModel = $0
                        if draft.activeServerID == server.id { draft.activeModel = $0 }
                        commit()
                    }
                )) {
                    ForEach(availableChatModels, id: \.id) { entry in
                        let visionTag = entry.isVisionCapable(override: server.visionOverrides[entry.id]) ? " (Vision)" : ""
                        Text(entry.id + visionTag).tag(entry.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            TextField("Default model ID", text: Binding(
                get: { draft.servers[index].defaultModel },
                set: {
                    draft.servers[index].defaultModel = $0
                    if draft.activeServerID == server.id { draft.activeModel = $0 }
                    commit()
                }
            ))
            .textFieldStyle(.roundedBorder)

            if !server.defaultModel.isEmpty {
                let modelID = server.defaultModel
                let override = server.visionOverrides[modelID]
                let autoDetected = controller.cachedModels[server.id]?.first(where: { $0.id == modelID })?.isVisionCapable(override: nil) ?? false
                Toggle(
                    "Model supports images (auto-detected: \(autoDetected ? "Yes" : "No"))",
                    isOn: Binding(
                        get: { override ?? autoDetected },
                        set: { val in
                            draft.servers[index].visionOverrides[modelID] = val
                            commit()
                        }
                    )
                )
                .font(.system(size: 12))
            }

            Picker("Server default thinking", selection: Binding(
                get: { draft.servers[index].defaultThinking },
                set: { draft.servers[index].defaultThinking = $0; commit() }
            )) {
                Text("Use global default (\(draft.defaultThinking.label))").tag(Optional<ThinkingLevel>.none)
                ForEach(ThinkingLevel.allCases, id: \.self) { level in
                    Text(level.label).tag(Optional<ThinkingLevel>.some(level))
                }
            }
            .frame(width: 280)

            HStack {
                Button(testing ? "Testing…" : "Test Connection") {
                    runTest(for: server)
                }
                .disabled(testing)

                if !testStatus.isEmpty {
                    Text(testStatus)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - MCP Tools (Web Router & More)

    private var mcpSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("MCP Tools (Web Router & More)")
                    .font(.headline)
                Spacer()
                Button("+ Add MCP Server") { addMCPServer() }
            }

            Toggle("Allow AI to use MCP tools (web search, page reading, and more)", isOn: Binding(
                get: { draft.mcpToolsEnabled },
                set: { draft.mcpToolsEnabled = $0; commit() }
            ))
            .font(.system(size: 12.5))

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    if draft.mcpServers.isEmpty {
                        Text("No MCP servers configured.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(10)
                    } else {
                        ForEach(draft.mcpServers) { mcp in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(mcp.enabled ? Color.green : Color.secondary.opacity(0.35))
                                    .frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(mcp.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(mcp.enabled ? (mcp.isLocalOrTailscale ? "Local / Tailscale" : "HTTPS") : "Disabled")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(selectedMCPID == mcp.id ? Color.accentColor.opacity(0.14) : Color.clear)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                selectedMCPID = mcp.id
                                mcpTestStatus = ""
                                loadMCPTokenForSelected()
                            }
                        }
                    }
                }
                .frame(width: 190, alignment: .topLeading)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.primary.opacity(0.04))
                )

                if let idx = selectedMCPIndex {
                    mcpDetailEditor(index: idx)
                } else {
                    Text("Click + Add MCP Server to connect an MCP endpoint.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .padding(.top, 16)
                }
            }
        }
    }

    private var selectedMCPIndex: Int? {
        guard let selectedMCPID else { return nil }
        return draft.mcpServers.firstIndex(where: { $0.id == selectedMCPID })
    }

    private func mcpDetailEditor(index: Int) -> some View {
        let server = draft.mcpServers[index]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("MCP name (e.g. Web Router)", text: Binding(
                    get: { draft.mcpServers[index].name },
                    set: { draft.mcpServers[index].name = $0; commit() }
                ))
                .textFieldStyle(.roundedBorder)

                Toggle("On", isOn: Binding(
                    get: { draft.mcpServers[index].enabled },
                    set: { draft.mcpServers[index].enabled = $0; commit() }
                ))
                .toggleStyle(.switch)
                .labelsHidden()

                Button(role: .destructive) {
                    removeMCPServer(server.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
            }

            TextField("MCP URL (e.g. http://127.0.0.1:8101/mcp)", text: Binding(
                get: { draft.mcpServers[index].address },
                set: { draft.mcpServers[index].address = $0; commit() }
            ))
            .textFieldStyle(.roundedBorder)

            if server.id == MCPServerProfile.defaultWebRouterID {
                Text("Local: \(MCPServerProfile.defaultWebRouterLocalURL)  |  Tailscale: \(MCPServerProfile.defaultWebRouterTailscaleURL)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            } else if server.id == MCPServerProfile.defaultWeatherMCPID {
                Text("Local Weather MCP (no token required): \(MCPServerProfile.defaultWeatherMCPLocalURL)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            if let problem = server.addressProblem {
                Text(problem)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
            }

            SecureField("Bearer token (stored securely in Keychain)", text: $mcpTokenInput)
                .textFieldStyle(.roundedBorder)
                .onSubmit { saveMCPToken(for: server.id) }
                .onChange(of: mcpTokenInput) { _, _ in saveMCPToken(for: server.id) }

            if server.id == MCPServerProfile.defaultWebRouterID {
                Text("Create a QuickScribe client key in your Web Router console and paste it above.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else if server.id == MCPServerProfile.defaultWeatherMCPID {
                Text("Powered by Open-Meteo and NOAA/NWS weather alerts. Leave the token blank.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Text("Optional bearer token stored securely in macOS Keychain.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button(mcpTesting ? "Testing…" : "Test & List Tools") {
                    runMCPTest(for: server)
                }
                .disabled(mcpTesting)

                if !mcpTestStatus.isEmpty {
                    Text(mcpTestStatus)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func addMCPServer() {
        let profile = MCPServerProfile(name: "MCP \(draft.mcpServers.count + 1)", address: "http://127.0.0.1:8101/mcp")
        draft.mcpServers.append(profile)
        selectedMCPID = profile.id
        mcpTokenInput = ""
        mcpTestStatus = ""
        commit()
    }

    private func removeMCPServer(_ id: UUID) {
        try? controller.store.deleteMCPToken(for: id)
        draft.mcpServers.removeAll { $0.id == id }
        selectedMCPID = draft.mcpServers.first?.id
        loadMCPTokenForSelected()
        commit()
    }

    private func loadMCPTokenForSelected() {
        guard let id = selectedMCPID else { mcpTokenInput = ""; return }
        mcpTokenInput = controller.store.mcpToken(for: id) ?? ""
    }

    private func saveMCPToken(for id: UUID) {
        try? controller.store.setMCPToken(mcpTokenInput, for: id)
    }

    private func runMCPTest(for server: MCPServerProfile) {
        mcpTesting = true
        mcpTestStatus = "Connecting…"
        let token = controller.store.mcpToken(for: server.id)
        Task {
            let result = await MCPClient().testServer(profile: server, apiKey: token, timeout: 10)
            mcpTesting = false
            mcpTestStatus = result.summary
            if result.ok {
                controller.refreshMCPTools(for: server.id)
            }
        }
    }

    // MARK: - Personas

    private var personasSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Personas")
                    .font(.headline)
                Spacer()
                Button("+ Add Persona") { addPersona() }
            }

            Text("A persona adds your instructions to how Ask answers. It never turns off web search or the accuracy rules. Pick one for your answers from the persona button in the Ask window. Every persona here can be changed, the starters too.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            sharedPersonasRow

            HStack(spacing: 8) {
                TextField("Describe a persona, or paste a prompt you liked", text: $personaDescription)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { draftPersona() }
                Button(personaDrafting ? "Drafting…" : "Draft") { draftPersona() }
                    .disabled(personaDrafting || personaDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !personaDraftNote.isEmpty {
                Text(personaDraftNote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    if draft.personas.isEmpty {
                        Text("No personas yet.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(10)
                    } else {
                        ForEach(draft.personas) { persona in
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(persona.name.isEmpty ? "Untitled" : persona.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .lineLimit(1)
                                    if persona.id == draft.defaultPersonaID {
                                        Text("Default")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                                    }
                                }
                                Text(AskPersonaRules.detail(persona))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(selectedPersonaID == persona.id ? Color.accentColor.opacity(0.14) : Color.clear)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { selectedPersonaID = persona.id }
                        }
                    }
                }
                .frame(width: 220, alignment: .topLeading)
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.primary.opacity(0.04))
                )

                if let idx = draft.personas.firstIndex(where: { $0.id == selectedPersonaID }) {
                    personaEditor(index: idx)
                } else {
                    Text("Click + Add Persona, or describe one above and click Draft.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .padding(.top, 16)
                }
            }
        }
    }

    /// Where the shared list lives. Empty keeps personas on this Mac only.
    private var sharedPersonasRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("Shared list address, e.g. \(MCPServerProfile.sharedPersonasLocalURL) (empty: this Mac only)", text: Binding(
                    get: { draft.personaServerAddress },
                    set: { draft.personaServerAddress = $0; commit() }
                ))
                .textFieldStyle(.roundedBorder)
                SecureField("Token, if it needs one", text: $personaTokenInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
                    .onChange(of: personaTokenInput) { _, _ in
                        try? controller.store.setMCPToken(personaTokenInput, for: MCPServerProfile.sharedPersonasID)
                    }
                Button("Sync Now") { controller.syncPersonas() }
                    .disabled(!controller.usesSharedPersonas)
            }
            let problem = MCPServerProfile.sharedPersonas(address: draft.personaServerAddress).addressProblem
            Text(problem ?? (controller.usesSharedPersonas
                ? (controller.personaSyncStatus.isEmpty ? "Reading the shared list…" : controller.personaSyncStatus)
                : "With an address, these personas are one list shared with every app that uses the personas server. Changes here go there, and changes made elsewhere show up here."))
                .font(.system(size: 11.5))
                .foregroundStyle(problem == nil ? Color.secondary : Color.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func personaEditor(index: Int) -> some View {
        let persona = draft.personas[index]
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Name", text: Binding(
                get: { draft.personas[safe: index]?.name ?? "" },
                set: { draft.personas[index].name = String($0.prefix(AskPersona.maxNameLength)); commit() }
            ))
            .textFieldStyle(.roundedBorder)

            TextField("One line for the menu (optional)", text: Binding(
                get: { draft.personas[safe: index]?.tagline ?? "" },
                set: { draft.personas[index].tagline = String($0.prefix(AskPersona.maxTaglineLength)); commit() }
            ))
            .textFieldStyle(.roundedBorder)

            Picker("Visuals", selection: Binding(
                get: { draft.personas[safe: index]?.visuals ?? .auto },
                set: { draft.personas[index].visuals = $0; commit() }
            )) {
                ForEach(AskPersonaVisuals.allCases) { Text($0.label).tag($0) }
            }
            .frame(width: 260)

            TextEditor(text: Binding(
                get: { draft.personas[safe: index]?.instructions ?? "" },
                set: { draft.personas[index].instructions = String($0.prefix(AskPersona.maxInstructionsLength)); commit() }
            ))
            .font(.system(size: 12.5))
            .frame(height: 130)
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
            )

            HStack {
                Toggle("Use by default", isOn: Binding(
                    get: { draft.defaultPersonaID == persona.id },
                    set: { draft.defaultPersonaID = $0 ? persona.id : nil; commit() }
                ))
                .font(.system(size: 12.5))
                Spacer()
                Button("Delete", role: .destructive) { removePersona(persona.id) }
            }
        }
    }

    private func addPersona() {
        let persona = AskPersona(name: "New Persona", instructions: "")
        draft.personas.append(persona)
        selectedPersonaID = persona.id
        commit()
    }

    /// Chats that used it go back to following the default, and a deleted default leaves none.
    private func removePersona(_ id: UUID) {
        draft.personas.removeAll { $0.id == id }
        if draft.defaultPersonaID == id { draft.defaultPersonaID = nil }
        if draft.personaChoice == id.uuidString { draft.personaChoice = nil }
        selectedPersonaID = draft.personas.first?.id
        commit()
    }

    private func draftPersona() {
        let description = personaDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !description.isEmpty, !personaDrafting else { return }
        personaDrafting = true
        personaDraftNote = ""
        Task {
            let result = await controller.draftPersona(from: description)
            personaDrafting = false
            draft = controller.settings
            draft.personas.append(result.persona)
            selectedPersonaID = result.persona.id
            personaDescription = ""
            personaDraftNote = result.usedFallback
                ? "The model could not draft this one, so here is a plain version to edit."
                : "Drafted. Check it and change anything you like."
            commit()
        }
    }

    // MARK: - Ask Prompts

    private var promptsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Ask Prompts")
                    .font(.headline)
                Spacer()
                Button("Reset to Default") { resetCurrentPrompt() }
            }

            Picker("", selection: $promptTab) {
                Text("Quick Ask Polish").tag(0)
                Text("Review Ask Expand").tag(1)
                Text("Answer Style").tag(2)
            }
            .pickerStyle(.segmented)

            TextEditor(text: currentPromptBinding)
                .font(.system(size: 12.5))
                .frame(height: 120)
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                )
        }
    }

    private var currentPromptBinding: Binding<String> {
        switch promptTab {
        case 0:
            return Binding(
                get: { draft.quickPolishPrompt },
                set: { draft.quickPolishPrompt = $0; commit() }
            )
        case 1:
            return Binding(
                get: { draft.reviewExpandPrompt },
                set: { draft.reviewExpandPrompt = $0; commit() }
            )
        default:
            return Binding(
                get: { draft.answerSystemPrompt },
                set: { draft.answerSystemPrompt = $0; commit() }
            )
        }
    }

    private func resetCurrentPrompt() {
        switch promptTab {
        case 0: draft.quickPolishPrompt = AskPrompts.quickPolish
        case 1: draft.reviewExpandPrompt = AskPrompts.reviewExpand
        default: draft.answerSystemPrompt = AskPrompts.answerSystem
        }
        commit()
    }

    private func addServer() {
        let profile = AskServerProfile(name: "Server \(draft.servers.count + 1)", address: "http://127.0.0.1:8000/v1")
        draft.servers.append(profile)
        selectedServerID = profile.id
        keyInput = ""
        testStatus = ""
        commit()
    }

    private func removeServer(_ id: UUID) {
        try? controller.store.deleteAPIKey(for: id)
        draft.servers.removeAll { $0.id == id }
        if draft.activeServerID == id {
            draft.activeServerID = draft.servers.first?.id
            draft.activeModel = draft.activeServer?.defaultModel ?? ""
        }
        selectedServerID = draft.activeServerID ?? draft.servers.first?.id
        loadKeyForSelected()
        commit()
    }

    private func loadKeyForSelected() {
        guard let id = selectedServerID, id != AskServerProfile.apple.id else { keyInput = ""; return }
        keyInput = controller.store.apiKey(for: id) ?? ""
    }

    private func saveKey(for id: UUID) {
        try? controller.store.setAPIKey(keyInput, for: id)
    }

    private func commit() {
        controller.updateSettings(draft)
        draft.activeServerID = controller.settings.activeServerID   // Apple is written down on first use
    }

    private func runTest(for server: AskServerProfile) {
        testing = true
        testStatus = "Checking…"
        let key = controller.resolvedAPIKey(for: server)
        Task {
            let result = await AskLLMClient().testProfile(profile: server, apiKey: key, timeout: 10)
            testing = false
            testStatus = result.summary
            if result.ok {
                controller.refreshModels(for: server.id)
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
