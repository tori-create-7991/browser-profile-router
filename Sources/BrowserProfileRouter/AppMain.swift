import AppKit
import SwiftUI

enum ProfileSelection {
    enum Direction {
        case next
        case previous
    }

    static func targetID(
        currentTargetID: UUID?,
        targets: [BrowserTarget],
        direction: Direction
    ) -> UUID? {
        guard !targets.isEmpty else { return nil }
        guard let currentTargetID,
              let currentIndex = targets.firstIndex(where: { $0.id == currentTargetID }) else {
            return direction == .next ? targets.first?.id : targets.last?.id
        }

        switch direction {
        case .next:
            return targets[min(currentIndex + 1, targets.count - 1)].id
        case .previous:
            return targets[max(currentIndex - 1, 0)].id
        }
    }
}

@main
struct BrowserProfileRouterApp: App {
    var body: some Scene {
        Window("Browser Profile Router", id: "router") {
            RouterView()
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
        }
    }
}

@MainActor
final class RouterViewModel: ObservableObject {
    @Published var urlText = ""
    @Published private(set) var targets: [BrowserTarget] = []
    @Published private(set) var matchedRule: RoutingRule?
    @Published private(set) var rules: [RoutingRule] = []
    @Published var selectedTargetID: UUID?
    @Published var errorMessage: String?
    @Published private(set) var isOpeningChromePage = false

    private let store: TargetStore?
    private let openChromePage: @Sendable (URL, LaunchCommand) throws -> Void
    private let start: (LaunchCommand) throws -> Void
    private let terminate: @MainActor () -> Void
    @Published private(set) var pendingLinks: [URL] = []
    @Published private(set) var selectionRequest = 0
    private var hasActiveLink = false
    private var pendingExit: Task<Void, Never>?

    var isConfigurationAvailable: Bool {
        store != nil
    }

    init(
        store: TargetStore? = nil,
        defaultStore: () throws -> TargetStore = { try TargetStore.defaultStore() },
        openChromePage: @escaping @Sendable (URL, LaunchCommand) throws -> Void = {
            try ChromePageLauncher.open($0, with: $1)
        },
        start: @escaping (LaunchCommand) throws -> Void = { _ = try $0.start() },
        terminate: (@MainActor () -> Void)? = nil
    ) {
        self.openChromePage = openChromePage
        self.start = start
        self.terminate = terminate ?? { NSApplication.shared.terminate(nil) }
        do {
            let resolvedStore = try store ?? defaultStore()
            let loadedTargets = try resolvedStore.load()
            let loadedRules = try resolvedStore.loadRules()
            self.store = resolvedStore
            targets = loadedTargets
            rules = loadedRules
            selectedTargetID = loadedTargets.first?.id
        } catch {
            self.store = nil
            errorMessage = "Could not initialize configuration: \(error.localizedDescription) Check \(TargetStore.defaultDirectory().path) and restart the app."
        }
    }

    var selectedTarget: BrowserTarget? {
        targets.first { $0.id == selectedTargetID }
    }

    var commandPreview: String? {
        guard let selectedTarget else { return nil }
        guard let command = try? LaunchCommandBuilder.build(target: selectedTarget, urlText: urlText) else { return nil }
        if let url = command.chromeExtensionsPage {
            return "Open \(url.absoluteString) in \(selectedTarget.name) via Chrome Automation."
        }
        return ([command.executable] + command.arguments).map(shellQuoted).joined(separator: " ")
    }

    @discardableResult
    func add(_ target: BrowserTarget) -> Bool {
        guard !targets.contains(where: { $0.name == target.name }) else {
            errorMessage = "A browser target named \(target.name) already exists."
            return false
        }
        targets.append(target)
        selectedTargetID = target.id
        persist()
        return true
    }

    @discardableResult
    func replace(_ target: BrowserTarget) -> Bool {
        guard let index = targets.firstIndex(where: { $0.id == target.id }) else { return false }
        guard !targets.enumerated().contains(where: { $0.offset != index && $0.element.name == target.name }) else {
            errorMessage = "A browser target named \(target.name) already exists."
            return false
        }
        let previousTarget = targets[index]
        targets[index] = target
        rules = RoutingRule.retargeting(rules, from: previousTarget.name, to: target.name)
        persist()
        return true
    }

    func delete(at offsets: IndexSet) {
        let targetNames = offsets.map { targets[$0].name }
        targets.remove(atOffsets: offsets)
        rules = RoutingRule.removing(rules, forTargetNames: targetNames)
        if selectedTarget == nil { selectedTargetID = targets.first?.id }
        persist()
    }

    func rules(for target: BrowserTarget) -> [RoutingRule] {
        rules.filter { $0.targetName == target.name }
    }

    func add(_ rule: RoutingRule) {
        rules.append(rule)
        persist()
    }

    func replace(_ rule: RoutingRule, replacing previousRule: RoutingRule) {
        guard let index = rules.firstIndex(of: previousRule) else { return }
        rules[index] = rule
        persist()
    }

    func delete(_ rule: RoutingRule) {
        guard let index = rules.firstIndex(of: rule) else { return }
        rules.remove(at: index)
        persist()
    }

    func launch() {
        guard !isOpeningChromePage, pendingExit == nil else { return }
        hasActiveLink = true
        if startCurrent() { advance() }
    }

    func skipCurrent() {
        guard !isOpeningChromePage, !pendingLinks.isEmpty else { return }
        advance()
    }

    // Only a successful synchronous launch can advance immediately.
    private func startCurrent() -> Bool {
        guard let selectedTarget else {
            errorMessage = "Choose a browser target first."
            return false
        }
        do {
            let command = try LaunchCommandBuilder.build(target: selectedTarget, urlText: urlText)
            errorMessage = nil
            if let url = command.chromeExtensionsPage {
                openChromeExtensionsPage(url, with: command)
                return false
            }
            try start(command)
            return true
        } catch {
            errorMessage = "Could not open URL. \(error.localizedDescription)"
            return false
        }
    }

    private func openChromeExtensionsPage(_ url: URL, with command: LaunchCommand) {
        isOpeningChromePage = true
        let openChromePage = self.openChromePage
        Task {
            do {
                try await Task.detached {
                    try openChromePage(url, command)
                }.value
                isOpeningChromePage = false
                advance()
            } catch {
                isOpeningChromePage = false
                errorMessage = "Could not open Chrome page. \(error.localizedDescription)"
            }
        }
    }

    func moveSelection(_ direction: ProfileSelection.Direction) {
        selectedTargetID = ProfileSelection.targetID(
            currentTargetID: selectedTargetID,
            targets: targets,
            direction: direction
        )
    }

    func performShortcut(for target: BrowserTarget) {
        selectedTargetID = target.id
        launch()
    }

    func applyMatchingRule() {
        guard let rule = RoutingRuleMatcher.match(urlText: urlText, rules: rules),
              let target = RouteResolver.target(urlText: urlText, targets: targets, rules: rules) else {
            matchedRule = nil
            return
        }
        matchedRule = rule
        selectedTargetID = target.id
    }

    @discardableResult
    func openIncomingURL(_ url: URL) -> Bool {
        guard BrowserURL.webURL(from: url.absoluteString) != nil else { return false }
        // Preserve a manual draft, but not the URL we just finished launching.
        if pendingExit == nil && !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            hasActiveLink = true
        }
        pendingExit?.cancel()
        pendingExit = nil
        pendingLinks.append(url)
        guard !hasActiveLink, !isOpeningChromePage else { return true }
        advance()
        return true
    }

    private func advance() {
        hasActiveLink = false
        while !pendingLinks.isEmpty {
            urlText = pendingLinks.removeFirst().absoluteString
            applyMatchingRule()
            hasActiveLink = true
            guard matchedRule != nil else {
                selectedTargetID = targets.first?.id
                selectionRequest += 1
                return
            }
            guard startCurrent() else { return }
            hasActiveLink = false
        }
        // Give other URL events in this delivery a chance to cancel shutdown.
        pendingExit = Task { [weak self] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            self?.terminate()
        }
    }

    private func persist() {
        guard let store else {
            errorMessage = "Could not save targets: configuration is unavailable."
            return
        }
        do {
            try store.save(targets: targets, rules: rules)
        } catch {
            errorMessage = "Could not save targets: \(error.localizedDescription)"
        }
    }
}

private struct RouterView: View {
    @StateObject private var model = RouterViewModel()
    @FocusState private var isProfileListFocused: Bool
    @State private var isPresentingEditor = false
    @State private var editingTarget: BrowserTarget?
    @State private var isPresentingRuleEditor = false
    @State private var editingRule: RoutingRule?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Browser Profile Router").font(.title2)
            if !model.isConfigurationAvailable {
                Text("Configuration is unavailable. Fix the configuration directory permissions, then restart the app.")
                    .foregroundStyle(.red)
            }
            ForEach(model.targets.filter { $0.shortcutNumber != nil }) { target in
                Button("Open \(target.name)") {
                    model.performShortcut(for: target)
                }
                .keyboardShortcut(
                    KeyEquivalent(Character(String(target.shortcutNumber!))),
                    modifiers: [.command, .option]
                )
                .hidden()
            }
            Text("Paste a URL or absolute file path, then choose where to open it.")
                .foregroundStyle(.secondary)
            if !model.pendingLinks.isEmpty {
                HStack {
                    Text("Additional links waiting: \(model.pendingLinks.count)")
                    Button("Skip Current Link") { model.skipCurrent() }
                        .disabled(model.isOpeningChromePage)
                }
            }
            TextField("https://example.com", text: $model.urlText)
                .textFieldStyle(.roundedBorder)
                .disabled(model.isOpeningChromePage)
                .onChange(of: model.urlText) { _, _ in
                    model.applyMatchingRule()
                }
            Picker("Browser target", selection: $model.selectedTargetID) {
                Text("Choose a target").tag(UUID?.none)
                ForEach(model.targets) { target in
                    Text(target.name).tag(Optional(target.id))
                }
            }
            if let matchedRule = model.matchedRule {
                Text("Rule matched: \(matchedRule.displayPattern) → \(matchedRule.targetName)")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Add Target") {
                    editingTarget = nil
                    isPresentingEditor = true
                }
                Button("Edit Target") {
                    editingTarget = model.selectedTarget
                    isPresentingEditor = true
                }
                .disabled(model.selectedTarget == nil)
                Button("Delete Target", role: .destructive) {
                    guard let selectedTargetID = model.selectedTargetID,
                          let index = model.targets.firstIndex(where: { $0.id == selectedTargetID }) else { return }
                    model.delete(at: IndexSet(integer: index))
                }
                .disabled(model.selectedTarget == nil)
                Button("Open URL with Selected Profile") { model.launch() }
                    .disabled(model.commandPreview == nil || model.isOpeningChromePage)
                Button("Add Rule for This URL") {
                    editingRule = nil
                    isPresentingRuleEditor = true
                }
                .disabled(model.selectedTarget == nil || RuleDraft(urlText: model.urlText, targetName: model.selectedTarget?.name ?? "") == nil)
            }
            GroupBox("Launch preview") {
                Text(model.isOpeningChromePage ? "Opening Chrome page…" : model.commandPreview ?? "Choose a target and enter a supported URL or an absolute file path.")
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading) {
                    Text("Profiles").font(.headline)
                    List(selection: $model.selectedTargetID) {
                        ForEach(model.targets) { target in
                            VStack(alignment: .leading) {
                                Text(target.name)
                                Text(targetDescription(target)).foregroundStyle(.secondary)
                            }
                            .tag(Optional(target.id))
                        }
                        .onDelete(perform: model.delete)
                    }
                    .focused($isProfileListFocused)
                    .onKeyPress(.upArrow) {
                        model.moveSelection(.previous)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        model.moveSelection(.next)
                        return .handled
                    }
                    .onKeyPress(.return) {
                        guard model.commandPreview != nil else { return .ignored }
                        model.launch()
                        return .handled
                    }
                    .frame(minWidth: 220, minHeight: 180)
                    Text("For an unmatched URL, use ↑/↓ to select and Return to open.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading) {
                    Text(model.selectedTarget.map { "Rules for \($0.name)" } ?? "Rules")
                        .font(.headline)
                    if let target = model.selectedTarget {
                        List {
                            ForEach(model.rules(for: target)) { rule in
                                HStack {
                                    Text(rule.displayPattern)
                                    Spacer()
                                    Button("Edit") {
                                        editingRule = rule
                                        isPresentingRuleEditor = true
                                    }
                                    Button("Delete", role: .destructive) {
                                        model.delete(rule)
                                    }
                                }
                            }
                        }
                        .frame(minWidth: 300, minHeight: 180)
                    } else {
                        Text("Choose a profile to manage its rules.").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding()
        .frame(minWidth: 560, minHeight: 420)
        .disabled(!model.isConfigurationAvailable)
        .alert("Browser Profile Router", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $isPresentingEditor) {
            TargetEditor(target: editingTarget) { target in
                let saved: Bool
                if editingTarget == nil {
                    saved = model.add(target)
                } else {
                    saved = model.replace(target)
                }
                if saved {
                    isPresentingEditor = false
                }
            }
        }
        .sheet(isPresented: $isPresentingRuleEditor) {
            if let target = model.selectedTarget {
                RuleEditor(
                    rule: editingRule,
                    targetName: target.name,
                    suggestedURL: model.urlText
                ) { rule in
                    if let editingRule {
                        model.replace(rule, replacing: editingRule)
                    } else {
                        model.add(rule)
                    }
                    isPresentingRuleEditor = false
                }
            }
        }
        .onOpenURL { model.openIncomingURL($0) }
        .onChange(of: model.selectionRequest) { _, _ in
            isProfileListFocused = true
        }
    }
}

private struct RuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: RuleDraft
    @State private var errorMessage: String?
    private let existingRule: RoutingRule?
    let onSave: (RoutingRule) -> Void

    init(rule: RoutingRule?, targetName: String, suggestedURL: String, onSave: @escaping (RoutingRule) -> Void) {
        existingRule = rule
        self.onSave = onSave
        _draft = State(initialValue: rule.map { RuleDraft(rule: $0, targetName: targetName) }
            ?? RuleDraft(urlText: suggestedURL, targetName: targetName)
            ?? RuleDraft(targetName: targetName))
    }

    var body: some View {
        Form {
            Text("Profile: \(draft.targetName)").foregroundStyle(.secondary)
            TextField("Host", text: $draft.host)
            Toggle("Use a path prefix", isOn: $draft.usesPathPrefix)
            if draft.usesPathPrefix {
                TextField("Path prefix (for example: /maps)", text: $draft.pathPrefix)
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
            HStack {
                Button("Cancel") { dismiss() }
                Button(existingRule == nil ? "Add Rule" : "Save Rule") {
                    do {
                        onSave(try draft.buildRule())
                    } catch {
                        errorMessage = "Enter a valid host and, if used, a path prefix beginning with /."
                    }
                }
                .disabled(!draft.isValid)
            }
        }
        .padding()
        .frame(width: 460)
    }
}

private struct TargetEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TargetDraft
    @State private var errorMessage: String?
    @State private var chromeProfiles: [ChromeProfile] = []
    private let existingTarget: BrowserTarget?
    let onSave: (BrowserTarget) -> Void

    init(target: BrowserTarget?, onSave: @escaping (BrowserTarget) -> Void) {
        existingTarget = target
        self.onSave = onSave
        _draft = State(initialValue: target.map(TargetDraft.init(target:)) ?? TargetDraft())
    }

    var body: some View {
        Form {
            TextField("Name", text: $draft.name)
            Picker("Application", selection: $draft.applicationName) {
                Text("Choose an app").tag("")
                if !draft.applicationName.isEmpty && !BrowserApplicationCatalog.names.contains(draft.applicationName) {
                    Text(draft.applicationName).tag(draft.applicationName)
                }
                ForEach(BrowserApplicationCatalog.names, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            Toggle("Use a Chrome profile", isOn: $draft.usesChromeProfile)
            Picker("Shortcut", selection: $draft.shortcutNumber) {
                Text("None").tag(Int?.none)
                ForEach(1...9, id: \.self) { number in
                    Text("⌘⌥\(number)").tag(Optional(number))
                }
            }
            if draft.usesChromeProfile {
                if chromeProfiles.isEmpty {
                    TextField("Chrome profile directory (for example: Profile 2)", text: $draft.profileDirectory)
                    Text("No Chrome profiles were found; enter the directory from chrome://version.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Chrome profile", selection: $draft.profileDirectory) {
                        Text("Choose a Chrome profile").tag("")
                        ForEach(chromeProfiles) { profile in
                            Text("\(profile.displayName) (\(profile.directory))").tag(profile.directory)
                        }
                    }
                }
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
            HStack {
                Button("Cancel") { dismiss() }
                Button("Save") {
                    do {
                        onSave(try draft.buildTarget(id: existingTarget?.id ?? UUID()))
                    } catch {
                        errorMessage = "Complete the name, application, and Chrome profile fields."
                    }
                }
                .disabled(!draft.isValid)
            }
        }
        .padding()
        .frame(width: 460)
        .onAppear {
            chromeProfiles = ChromeProfileCatalog.profiles()
            prefillNameFromSelectedChromeProfile()
        }
        .onChange(of: draft.usesChromeProfile) { _, usesChromeProfile in
            if usesChromeProfile {
                draft.applicationName = "Google Chrome"
            }
        }
        .onChange(of: draft.profileDirectory) { _, _ in
            prefillNameFromSelectedChromeProfile()
        }
    }

    private func prefillNameFromSelectedChromeProfile() {
        guard let profile = chromeProfiles.first(where: { $0.directory == draft.profileDirectory }) else { return }
        draft.prefillNameIfEmpty(with: profile.displayName)
    }
}

private enum BrowserApplicationCatalog {
    static let names = ["Google Chrome", "Safari", "Firefox", "Microsoft Edge", "Arc"]
        .filter { FileManager.default.fileExists(atPath: "/Applications/\($0).app") }
}

private func targetDescription(_ target: BrowserTarget) -> String {
    switch target.kind {
    case .generic:
        return "Generic: \(target.applicationName)"
    case .chrome(let profileDirectory):
        return "Chrome profile: \(profileDirectory)"
    }
}

private func shellQuoted(_ value: String) -> String {
    "'\(value.replacingOccurrences(of: "'", with: "'\\\"'\\\"'"))'"
}
