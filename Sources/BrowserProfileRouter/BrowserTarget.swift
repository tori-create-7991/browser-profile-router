import Foundation

struct BrowserTarget: Codable, Equatable, Identifiable {
    enum Kind: Codable, Equatable {
        case generic
        case chrome(profileDirectory: String)
    }

    let id: UUID
    var name: String
    var applicationName: String
    var kind: Kind
    var shortcutNumber: Int?
    var existingTabURLPrefix: String?

    init(
        id: UUID = UUID(),
        name: String,
        applicationName: String,
        kind: Kind,
        shortcutNumber: Int? = nil,
        existingTabURLPrefix: String? = nil
    ) {
        self.id = id
        self.name = name
        self.applicationName = applicationName
        self.kind = kind
        self.shortcutNumber = shortcutNumber
        self.existingTabURLPrefix = existingTabURLPrefix
    }
}

struct LaunchCommand: Equatable {
    let executable: String
    let arguments: [String]
    let chromeExtensionsPage: URL?

    init(executable: String, arguments: [String], chromeExtensionsPage: URL? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.chromeExtensionsPage = chromeExtensionsPage
    }

    @discardableResult
    func start() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        return process
    }
}

enum LaunchCommandError: LocalizedError {
    case invalidURL
    case emptyProfileDirectory

    var errorDescription: String? {
        switch self {
        case .invalidURL: "This URL or file path is unsupported for the selected target."
        case .emptyProfileDirectory: "The Chrome target needs a profile directory."
        }
    }
}

enum TargetDraftError: Error {
    case emptyName
    case emptyApplicationName
    case emptyProfileDirectory
    case invalidExistingTabURLPrefix
}

struct TargetDraft {
    var name: String = ""
    var applicationName: String = ""
    var usesChromeProfile: Bool = false
    var profileDirectory: String = ""
    var shortcutNumber: Int?
    var existingTabURLPrefix: String = ""

    init(
        name: String = "",
        applicationName: String = "",
        usesChromeProfile: Bool = false,
        profileDirectory: String = "",
        shortcutNumber: Int? = nil,
        existingTabURLPrefix: String = ""
    ) {
        self.name = name
        self.applicationName = applicationName
        self.usesChromeProfile = usesChromeProfile
        self.profileDirectory = profileDirectory
        self.shortcutNumber = shortcutNumber
        self.existingTabURLPrefix = existingTabURLPrefix
    }

    init(target: BrowserTarget) {
        name = target.name
        applicationName = target.applicationName
        switch target.kind {
        case .generic:
            usesChromeProfile = false
            profileDirectory = ""
        case .chrome(let directory):
            usesChromeProfile = true
            profileDirectory = directory
        }
        shortcutNumber = target.shortcutNumber
        existingTabURLPrefix = target.existingTabURLPrefix ?? ""
    }

    var isValid: Bool {
        let hasName = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasApplicationName = !applicationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasProfileDirectory = !usesChromeProfile || !profileDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasName && hasApplicationName && hasProfileDirectory
    }

    mutating func prefillNameIfEmpty(with suggestedName: String) {
        guard name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        name = suggestedName
    }

    func buildTarget(id: UUID = UUID()) throws -> BrowserTarget {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw TargetDraftError.emptyName }
        let trimmedApplicationName = applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedApplicationName.isEmpty else { throw TargetDraftError.emptyApplicationName }
        if usesChromeProfile {
            let trimmedProfileDirectory = profileDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedProfileDirectory.isEmpty else { throw TargetDraftError.emptyProfileDirectory }
            let existingTabURLPrefix = try normalizedExistingTabURLPrefix()
            return BrowserTarget(
                id: id,
                name: trimmedName,
                applicationName: trimmedApplicationName,
                kind: .chrome(profileDirectory: trimmedProfileDirectory),
                shortcutNumber: shortcutNumber,
                existingTabURLPrefix: existingTabURLPrefix
            )
        }
        return BrowserTarget(id: id, name: trimmedName, applicationName: trimmedApplicationName, kind: .generic, shortcutNumber: shortcutNumber)
    }

    private func normalizedExistingTabURLPrefix() throws -> String? {
        let trimmedPrefix = existingTabURLPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrefix.isEmpty else { return nil }
        guard let url = URL(string: trimmedPrefix),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "chrome-extension"].contains(scheme),
              url.host != nil else {
            throw TargetDraftError.invalidExistingTabURLPrefix
        }
        return trimmedPrefix
    }
}

enum BrowserURL {
    static func webURL(from text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func manualURL(from text: String, for kind: BrowserTarget.Kind) -> URL? {
        if let url = webURL(from: text) { return url }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("/"), !text.hasPrefix("//") {
            return URL(fileURLWithPath: text)
        }

        guard let components = URLComponents(string: text), let url = components.url,
              components.user == nil, components.password == nil, components.port == nil else { return nil }
        let scheme = components.scheme?.lowercased()
        let host = components.host?.lowercased()
        if scheme == "file", text.lowercased().hasPrefix("file://"),
           [nil, "", "localhost"].contains(host), url.path.hasPrefix("/"), !url.path.hasPrefix("//") {
            return url
        }

        guard case .chrome = kind else { return nil }
        if text == "about:blank" { return url }
        if scheme == "chrome-extension", let host, isExtensionID(host) { return url }
        if scheme == "chrome", host == "extensions",
           ["", "/", "/shortcuts"].contains(components.percentEncodedPath) {
            return url
        }
        return nil
    }

    private static func isExtensionID(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (97...112).contains($0) }
    }
}

enum LaunchCommandBuilder {
    static func build(target: BrowserTarget, urlText: String) throws -> LaunchCommand {
        guard let url = BrowserURL.manualURL(from: urlText, for: target.kind) else {
            throw LaunchCommandError.invalidURL
        }

        switch target.kind {
        case .generic:
            return LaunchCommand(
                executable: "/usr/bin/open",
                arguments: ["-a", target.applicationName, url.absoluteString]
            )
        case .chrome(let profileDirectory):
            let trimmedProfileDirectory = profileDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedProfileDirectory.isEmpty else {
                throw LaunchCommandError.emptyProfileDirectory
            }
            return LaunchCommand(
                executable: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                arguments: ["--profile-directory=\(trimmedProfileDirectory)"]
                    + (BrowserURL.webURL(from: url.absoluteString) == nil ? ["--new-window"] : [])
                    + [url.absoluteString],
                chromeExtensionsPage: url.scheme?.lowercased() == "chrome" ? url : nil
            )
        }
    }
}
