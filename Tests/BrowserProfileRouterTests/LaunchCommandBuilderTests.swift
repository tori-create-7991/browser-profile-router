import XCTest
@testable import BrowserProfileRouter

final class LaunchCommandBuilderTests: XCTestCase {
    // Unit: a failure to create the default configuration store is reported instead of crashing the app.
    @MainActor
    func testRouterViewModelReportsConfigurationInitializationFailure() {
        let model = RouterViewModel(defaultStore: {
            throw TargetStoreError.unsupportedConfigurationVersion(2)
        })

        XCTAssertTrue(model.targets.isEmpty)
        XCTAssertTrue(model.rules.isEmpty)
        XCTAssertNil(model.selectedTargetID)
        XCTAssertFalse(model.isConfigurationAvailable)
        XCTAssertNotNil(model.errorMessage)
    }

    // Integration: an unsupported existing configuration is reported instead of appearing as an empty setup.
    @MainActor
    func testRouterViewModelReportsConfigurationLoadingFailure() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TargetStore(directory: directory)
        try "version: 2\ntargets: []\nrules: []\n".write(
            to: directory.appendingPathComponent("config.yaml"),
            atomically: true,
            encoding: .utf8
        )

        let model = RouterViewModel(store: store)

        XCTAssertTrue(model.targets.isEmpty)
        XCTAssertTrue(model.rules.isEmpty)
        XCTAssertNil(model.selectedTargetID)
        XCTAssertFalse(model.isConfigurationAvailable)
        XCTAssertNotNil(model.errorMessage)
    }

    // Unit: Chrome uses the selected profile directory instead of a last-used profile.
    func testChromeTargetBuildsCommandWithProfileDirectoryAndURL() throws {
        let target = BrowserTarget(
            name: "Work",
            applicationName: "Google Chrome",
            kind: .chrome(profileDirectory: "Profile 2")
        )

        let command = try LaunchCommandBuilder.build(
            target: target,
            urlText: "https://example.com/path?q=work"
        )

        XCTAssertEqual(command.executable, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        XCTAssertEqual(command.arguments, ["--profile-directory=Profile 2", "https://example.com/path?q=work"])
    }

    // Unit: Generic targets remain free of Chrome-specific arguments.
    func testGenericTargetBuildsOpenCommand() throws {
        let target = BrowserTarget(name: "Personal", applicationName: "Safari", kind: .generic)

        let command = try LaunchCommandBuilder.build(target: target, urlText: "https://example.com")

        XCTAssertEqual(command.executable, "/usr/bin/open")
        XCTAssertEqual(command.arguments, ["-a", "Safari", "https://example.com"])
    }

    func testChromeTargetOpensLocalFilesInTheSelectedProfile() throws {
        let target = BrowserTarget(name: "Fixture", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Test Profile"))
        for text in ["file:///tmp/some%20file.html", "/tmp/some file.html"] {
            let command = try LaunchCommandBuilder.build(target: target, urlText: text)
            XCTAssertEqual(command.arguments, [
                "--profile-directory=Test Profile",
                "--new-window",
                "file:///tmp/some%20file.html",
            ])
            XCTAssertNil(command.chromeExtensionsPage)
        }
    }

    func testGenericTargetPassesLocalFileURLToTheSelectedApp() throws {
        let target = BrowserTarget(name: "Fixture", applicationName: "Safari", kind: .generic)
        let command = try LaunchCommandBuilder.build(target: target, urlText: "/tmp/example.html")
        XCTAssertEqual(command.arguments, ["-a", "Safari", "file:///tmp/example.html"])
    }

    func testChromeExtensionsPagesUseProfileBoundTabNavigation() throws {
        let target = BrowserTarget(name: "Fixture", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Test Profile"))
        for url in [
            "chrome://extensions/",
            "chrome://extensions/?id=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            "chrome://extensions/shortcuts",
        ] {
            let command = try LaunchCommandBuilder.build(target: target, urlText: url)
            XCTAssertEqual(command.chromeExtensionsPage?.absoluteString, url)
            XCTAssertEqual(command.arguments, ["--profile-directory=Test Profile", "--new-window", url])
        }
    }

    func testChromeExtensionResourceAndBlankPageUseDirectLaunch() throws {
        let target = BrowserTarget(name: "Fixture", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Test Profile"))
        for url in ["about:blank", "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/page.html"] {
            let command = try LaunchCommandBuilder.build(target: target, urlText: url)
            XCTAssertNil(command.chromeExtensionsPage)
            XCTAssertEqual(command.arguments.last, url)
        }
    }

    func testManualLaunchRejectsExternalHandlersAndUnapprovedChromePages() {
        let chrome = BrowserTarget(name: "Fixture Chrome", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Test Profile"))
        let generic = BrowserTarget(name: "Fixture Generic", applicationName: "Safari", kind: .generic)
        for url in [
            "javascript:alert(1)", "data:text/html,test", "mailto:fixture@example.com",
            "custom-app://launch", "chrome://crash/", "chrome://extensions/unknown",
            "chrome://extensions:123/", "chrome-extension://not-an-id/page.html",
            "file://remote.example/tmp/example.html", "//remote.example/example.html",
            "file:relative.html", "relative.html",
        ] {
            for target in [chrome, generic] {
                XCTAssertThrowsError(try LaunchCommandBuilder.build(target: target, urlText: url), url)
            }
        }
        XCTAssertThrowsError(try LaunchCommandBuilder.build(target: generic, urlText: "chrome://extensions/"))
    }

    @MainActor
    func testNonWebURLsCannotMatchRulesOrEnterThroughTheExternalHandler() {
        let rules = [RoutingRule(host: "extensions", targetName: "Fixture")]
        let url = URL(string: "chrome://extensions/")!
        XCTAssertNil(RoutingRuleMatcher.match(urlText: url.absoluteString, rules: rules))
        XCTAssertNil(RuleDraft(urlText: url.absoluteString, targetName: "Fixture"))

        let model = RouterViewModel(defaultStore: {
            throw TargetStoreError.unsupportedConfigurationVersion(2)
        })
        model.urlText = "https://example.com/"
        XCTAssertFalse(model.openIncomingURL(url))
        XCTAssertEqual(model.urlText, "https://example.com/")
    }

    func testPaddedHTTPInputUsesTheSameURLForLaunchingAndRuleMatching() throws {
        let target = BrowserTarget(name: "Fixture", applicationName: "Safari", kind: .generic)
        let rule = RoutingRule(host: "example.com", pathPrefix: "/docs", targetName: target.name)
        let input = "  https://example.com/docs/start  "
        let command = try LaunchCommandBuilder.build(target: target, urlText: input)

        XCTAssertEqual(command.arguments.last, "https://example.com/docs/start")
        XCTAssertEqual(RoutingRuleMatcher.match(urlText: input, rules: [rule]), rule)
        XCTAssertEqual(RuleDraft(urlText: input, targetName: target.name)?.host, "example.com")
    }

    @MainActor
    func testFinishingChromePageKeepsNewUnmatchedLinkAvailableForSelection() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TargetStore(directory: directory)
        let target = BrowserTarget(name: "Fixture", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Fixture"))
        try store.save([target])
        var didTerminate = false
        let model = RouterViewModel(
            store: store,
            openChromePage: { _, _ in },
            terminate: { didTerminate = true }
        )
        let finished = expectation(description: "Chrome page launch completed")
        let observation = model.$isOpeningChromePage.dropFirst(2).sink { _ in finished.fulfill() }

        model.urlText = "chrome://extensions/"
        model.launch()
        XCTAssertTrue(model.isOpeningChromePage)
        XCTAssertTrue(model.openIncomingURL(URL(string: "https://example.com/unmatched")!))

        await fulfillment(of: [finished], timeout: 2)
        XCTAssertFalse(didTerminate)
        XCTAssertEqual(model.urlText, "https://example.com/unmatched")
        withExtendedLifetime(observation) {}
    }

    // Unit: Invalid input is rejected before an executable can be launched.
    func testEmptyChromeProfileIsRejected() {
        let target = BrowserTarget(
            name: "Work",
            applicationName: "Google Chrome",
            kind: .chrome(profileDirectory: "  ")
        )

        XCTAssertThrowsError(try LaunchCommandBuilder.build(target: target, urlText: "https://example.com"))
    }

    // Integration: App-owned configuration persists without touching browser data.
    func testTargetStoreRoundTripsTargetsInItsConfiguredDirectory() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let targets = [
            BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2")),
            BrowserTarget(name: "Personal", applicationName: "Safari", kind: .generic),
        ]
        let store = try TargetStore(directory: directory)

        try store.save(targets)

        XCTAssertEqual(try store.load(), targets)
        let configURL = directory.appendingPathComponent("config.yaml")
        XCTAssertTrue(FileManager.default.fileExists(atPath: configURL.path))
        XCTAssertEqual(
            (try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber)?.intValue,
            0o700
        )
        XCTAssertEqual(
            (try FileManager.default.attributesOfItem(atPath: configURL.path)[.posixPermissions] as? NSNumber)?.intValue,
            0o600
        )
    }

    // Unit: Configuration form values become an explicit Chrome target only when complete.
    func testTargetDraftBuildsChromeTargetFromConfigurationFields() throws {
        let draft = TargetDraft(
            name: "Work",
            applicationName: "Google Chrome",
            usesChromeProfile: true,
            profileDirectory: "Profile 2"
        )

        XCTAssertEqual(
            try draft.buildTarget().kind,
            .chrome(profileDirectory: "Profile 2")
        )
    }

    // Unit: Generic browser configuration still requires a target application.
    func testTargetDraftRejectsEmptyApplicationName() {
        let draft = TargetDraft(
            name: "Personal",
            applicationName: " ",
            usesChromeProfile: false,
            profileDirectory: ""
        )

        XCTAssertThrowsError(try draft.buildTarget())
    }

    // Unit: Editing a target preserves its selection identity while replacing its configuration.
    func testTargetDraftEditsAnExistingTargetWithoutChangingItsID() throws {
        let existing = BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 1"))
        var draft = TargetDraft(target: existing)
        draft.profileDirectory = "Profile 2"

        let updated = try draft.buildTarget(id: existing.id)

        XCTAssertEqual(updated.id, existing.id)
        XCTAssertEqual(updated.kind, .chrome(profileDirectory: "Profile 2"))
    }

    // Unit: Chrome profile metadata is read into selectable names without touching Chrome files.
    func testChromeProfileCatalogExtractsDirectoriesAndDisplayNames() throws {
        let localState = try XCTUnwrap("""
        {
          "profile": {
            "info_cache": {
              "Default": { "name": "Personal" },
              "Profile 2": { "name": "Work" }
            }
          }
        }
        """.data(using: .utf8))

        XCTAssertEqual(
            try ChromeProfileCatalog.profiles(from: localState),
            [
                ChromeProfile(directory: "Default", displayName: "Personal"),
                ChromeProfile(directory: "Profile 2", displayName: "Work"),
            ]
        )
    }

    // Unit: Selecting a detected Chrome profile supplies a usable default target name.
    func testTargetDraftPrefillsAnEmptyNameFromTheSelectedProfile() {
        var draft = TargetDraft(
            applicationName: "Google Chrome",
            usesChromeProfile: true,
            profileDirectory: "Profile 2"
        )

        draft.prefillNameIfEmpty(with: "Work")

        XCTAssertEqual(draft.name, "Work")
        XCTAssertTrue(draft.isValid)
    }

    // Integration: UI changes persist as a human-editable YAML configuration.
    func testTargetStoreWritesTargetsToConfigYAML() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TargetStore(directory: directory)

        try store.save([
            BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2")),
        ])

        let configuration = try String(contentsOf: directory.appendingPathComponent("config.yaml"), encoding: .utf8)
        XCTAssertTrue(configuration.contains("targets:"))
        XCTAssertTrue(configuration.contains("chromeProfile: Profile 2"))
    }

    // Integration: Existing app-private JSON is migrated once instead of being silently ignored.
    func testTargetStoreMigratesLegacyJSONToYAML() throws {
        let rootDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootDirectory) }
        let configurationDirectory = rootDirectory.appendingPathComponent("config", isDirectory: true)
        let legacyURL = rootDirectory.appendingPathComponent("targets.json")
        let targets = [BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2"))]
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(targets).write(to: legacyURL)
        let store = try TargetStore(directory: configurationDirectory, legacyFileURLs: [legacyURL])

        XCTAssertEqual(try store.load(), targets)
        XCTAssertTrue(FileManager.default.fileExists(atPath: configurationDirectory.appendingPathComponent("config.yaml").path))
    }

    // Unit: A host rule selects its named browser target, including subdomains.
    func testRoutingRuleMatcherSelectsTargetForMatchingHost() {
        let rules = [RoutingRule(host: "team.example.com", targetName: "Work")]

        XCTAssertEqual(
            RoutingRuleMatcher.match(urlText: "https://mail.team.example.com/messages", rules: rules),
            rules.first
        )
    }

    // Unit: A host rule does not match an unrelated host with a similar suffix.
    func testRoutingRuleMatcherRejectsUnrelatedHost() {
        let rules = [RoutingRule(host: "team.example.com", targetName: "Work")]

        XCTAssertNil(RoutingRuleMatcher.match(urlText: "https://notteam.example.com", rules: rules))
    }

    // Unit: A more specific path rule overrides a matching host-only fallback.
    func testRoutingRuleMatcherPrefersTheLongestMatchingPathPrefix() {
        let hostFallback = RoutingRule(host: "google.com", targetName: "Work")
        let maps = RoutingRule(host: "google.com", pathPrefix: "/maps", targetName: "Personal")
        let place = RoutingRule(host: "google.com", pathPrefix: "/maps/place", targetName: "Work")

        XCTAssertEqual(
            RoutingRuleMatcher.match(
                urlText: "https://www.google.com/maps/place/Nagano",
                rules: [hostFallback, maps, place]
            ),
            place
        )
    }

    // Unit: Path matching respects a path-segment boundary instead of a text prefix.
    func testRoutingRuleMatcherRejectsPartialPathPrefix() {
        let rule = RoutingRule(host: "google.com", pathPrefix: "/maps", targetName: "Personal")

        XCTAssertNil(
            RoutingRuleMatcher.match(
                urlText: "https://www.google.com/mapsfordays",
                rules: [rule]
            )
        )
    }

    // Unit: Equally specific path rules retain YAML declaration order.
    func testRoutingRuleMatcherPreservesRuleOrderForEqualPathPrefixes() {
        let first = RoutingRule(host: "google.com", pathPrefix: "/maps", targetName: "Personal")
        let second = RoutingRule(host: "google.com", pathPrefix: "/maps", targetName: "Work")

        XCTAssertEqual(
            RoutingRuleMatcher.match(
                urlText: "https://www.google.com/maps/search?q=coffee",
                rules: [first, second]
            ),
            first
        )
    }

    // Unit: The UI label includes an optional path condition so the selected rule is inspectable.
    func testRoutingRuleDisplayPatternIncludesPathPrefix() {
        XCTAssertEqual(
            RoutingRule(host: "google.com", pathPrefix: "/maps", targetName: "Personal").displayPattern,
            "google.com/maps"
        )
    }

    // Integration: Hand-written YAML rules survive target edits made in the UI.
    func testTargetStorePreservesRoutingRulesWhenSavingTargets() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try """
        version: 1
        targets: []
        rules:
          - host: team.example.com
            pathPrefix: /messages
            target: Work
        """.write(to: directory.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let store = try TargetStore(directory: directory)

        try store.save([BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2"))])

        XCTAssertEqual(
            try store.loadRules(),
            [RoutingRule(host: "team.example.com", pathPrefix: "/messages", targetName: "Work")]
        )
    }

    // Unit: An incoming external URL resolves to the target named by its YAML host rule.
    func testRouteResolverFindsTargetForIncomingURL() {
        let work = BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2"))
        let personal = BrowserTarget(name: "Personal", applicationName: "Safari", kind: .generic)

        XCTAssertEqual(
            RouteResolver.target(urlText: "https://team.example.com/", targets: [personal, work], rules: [RoutingRule(host: "team.example.com", targetName: "Work")]),
            work
        )
    }

    // Unit: An incoming URL without a rule remains in the router for manual profile selection.
    func testRouteResolverDoesNotChooseSelectedTargetWhenIncomingURLHasNoRule() {
        let work = BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2"))
        let personal = BrowserTarget(name: "Personal", applicationName: "Safari", kind: .generic)

        XCTAssertEqual(
            RouteResolver.targetForIncomingURL(
                urlText: "https://unmatched.example.com/",
                targets: [personal, work],
                rules: [],
                selectedTargetID: work.id
            ),
            nil
        )
    }

    // Unit: An unmatched incoming URL gets a usable initial profile selection.
    @MainActor
    func testUnmatchedIncomingURLSelectsFirstTargetEvenWhenAnotherTargetWasSelected() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = BrowserTarget(name: "Personal", applicationName: "Safari", kind: .generic)
        let second = BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2"))
        let store = try TargetStore(directory: directory)
        try store.save([first, second])
        let model = RouterViewModel(store: store)
        model.selectedTargetID = second.id

        XCTAssertTrue(model.openIncomingURL(URL(string: "https://unmatched.example.com/")!))
        XCTAssertEqual(model.selectedTargetID, first.id)
    }

    @MainActor
    func testIncomingLinksPreserveOrderAndRepeatedClicksUntilLastSuccess() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TargetStore(directory: directory)
        let target = BrowserTarget(name: "Test", applicationName: "Safari", kind: .generic)
        try store.save(targets: [target], rules: [RoutingRule(host: "auto.example", targetName: target.name)])
        var opened: [String] = []
        let exited = expectation(description: "Last link completed")
        var exits = 0
        let model = RouterViewModel(store: store, start: { opened.append($0.arguments.last!) }, terminate: { exits += 1; exited.fulfill() })
        let first = URL(string: "https://choose.example/1")!
        let automatic = URL(string: "https://auto.example/2")!
        model.openIncomingURL(first)
        model.openIncomingURL(automatic)
        model.openIncomingURL(first)
        XCTAssertTrue(opened.isEmpty)
        model.launch()
        XCTAssertEqual(opened, [first.absoluteString, automatic.absoluteString])
        XCTAssertEqual(exits, 0)
        XCTAssertEqual(model.urlText, first.absoluteString)
        model.launch()
        XCTAssertEqual(opened, [first.absoluteString, automatic.absoluteString, first.absoluteString])
        await fulfillment(of: [exited], timeout: 2)
        XCTAssertEqual(exits, 1)
    }

    @MainActor
    func testFailedAutomaticLaunchKeepsLinkForRetryBeforeNextSelection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TargetStore(directory: directory)
        let target = BrowserTarget(name: "Test", applicationName: "Safari", kind: .generic)
        try store.save(targets: [target], rules: [RoutingRule(host: "auto.example", targetName: target.name)])
        var attempts = 0
        var exits = 0
        let model = RouterViewModel(store: store, start: { _ in
            attempts += 1
            if attempts == 1 { throw CocoaError(.fileNoSuchFile) }
        }, terminate: { exits += 1 })
        let first = URL(string: "https://auto.example/")!
        let next = URL(string: "https://choose.example/")!
        model.openIncomingURL(first)
        XCTAssertNotNil(model.errorMessage)
        model.openIncomingURL(next)
        XCTAssertEqual(model.urlText, first.absoluteString)
        model.launch()
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(model.urlText, next.absoluteString)
        XCTAssertEqual(exits, 0)
    }

    @MainActor
    func testMatchedThenUnmatchedCancelsPendingExit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TargetStore(directory: directory)
        let target = BrowserTarget(name: "Test", applicationName: "Safari", kind: .generic)
        try store.save(targets: [target], rules: [RoutingRule(host: "auto.example", targetName: target.name)])
        let exit = expectation(description: "Should wait for selection")
        exit.isInverted = true
        var launches = 0
        let model = RouterViewModel(store: store, start: { _ in launches += 1 }, terminate: { exit.fulfill() })
        model.openIncomingURL(URL(string: "https://auto.example/")!)
        model.openIncomingURL(URL(string: "https://choose.example/")!)
        await fulfillment(of: [exit], timeout: 0.1)
        XCTAssertEqual(launches, 1)
        XCTAssertEqual(model.urlText, "https://choose.example/")
    }

    @MainActor
    func testFailedChromePageWaitsForExplicitSkip() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TargetStore(directory: directory)
        try store.save([BrowserTarget(name: "Test", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Test"))])
        let model = RouterViewModel(store: store, openChromePage: { _, _ in
            throw CocoaError(.fileNoSuchFile)
        }, terminate: { XCTFail("Still waiting") })
        let failed = expectation(description: "Chrome launch failed")
        let observation = model.$errorMessage.compactMap { $0 }.sink { _ in failed.fulfill() }
        model.urlText = "chrome://extensions/"
        model.launch()
        model.openIncomingURL(URL(string: "https://choose.example/1")!)
        await fulfillment(of: [failed], timeout: 2)
        model.openIncomingURL(URL(string: "https://choose.example/2")!)
        XCTAssertEqual(model.urlText, "chrome://extensions/")
        model.errorMessage = nil
        model.skipCurrent()
        XCTAssertEqual(model.urlText, "https://choose.example/1")
        XCTAssertEqual(model.pendingLinks.count, 1)
        withExtendedLifetime(observation) {}
    }

    @MainActor
    func testIncomingLinkDoesNotReplaceManualDraft() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = RouterViewModel(store: try TargetStore(directory: directory))
        model.urlText = "https://draft"
        model.openIncomingURL(URL(string: "https://choose.example/")!)
        XCTAssertEqual(model.urlText, "https://draft")
        model.skipCurrent()
        XCTAssertEqual(model.urlText, "https://choose.example/")
        XCTAssertTrue(model.pendingLinks.isEmpty)
    }

    // Unit: Keyboard profile navigation follows the displayed order and stays at each boundary.
    func testProfileSelectionMovesInDisplayedOrderAndClampsAtBoundaries() {
        let personal = BrowserTarget(name: "Personal", applicationName: "Safari", kind: .generic)
        let work = BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2"))
        let finance = BrowserTarget(name: "Finance", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 6"))
        let targets = [personal, work, finance]

        XCTAssertEqual(
            ProfileSelection.targetID(currentTargetID: personal.id, targets: targets, direction: .next),
            work.id
        )
        XCTAssertEqual(
            ProfileSelection.targetID(currentTargetID: finance.id, targets: targets, direction: .next),
            finance.id
        )
        XCTAssertEqual(
            ProfileSelection.targetID(currentTargetID: personal.id, targets: targets, direction: .previous),
            personal.id
        )
        XCTAssertEqual(
            ProfileSelection.targetID(currentTargetID: nil, targets: targets, direction: .previous),
            finance.id
        )
    }

    // Unit: A profile can persist one app-local Command-Option number shortcut.
    func testTargetStoreRoundTripsProfileShortcutNumber() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = BrowserTarget(
            name: "Work",
            applicationName: "Google Chrome",
            kind: .chrome(profileDirectory: "Profile 2"),
            shortcutNumber: 3
        )
        let store = try TargetStore(directory: directory)

        try store.save([target])

        XCTAssertEqual(try store.load(), [target])
    }

    // Integration: A local configuration rejects duplicate profile shortcuts so one key maps to one target.
    func testTargetStoreRejectsDuplicateShortcutNumbers() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TargetStore(directory: directory)
        let first = BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2"), shortcutNumber: 1)
        let second = BrowserTarget(name: "Personal", applicationName: "Safari", kind: .generic, shortcutNumber: 1)

        XCTAssertThrowsError(try store.save([first, second])) { error in
            XCTAssertEqual(error as? TargetStoreError, .duplicateShortcutNumber(1))
        }
    }

    // Integration: Profile names are unique because routing rules resolve a target by name.
    func testTargetStoreRejectsDuplicateTargetNames() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TargetStore(directory: directory)
        let first = BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2"))
        let second = BrowserTarget(name: "Work", applicationName: "Safari", kind: .generic)

        XCTAssertThrowsError(try store.save([first, second])) { error in
            XCTAssertEqual(error as? TargetStoreError, .duplicateTargetName("Work"))
        }
    }

    // Integration: Existing duplicate-name YAML is migrated without changing rules that previously resolved to the first target.
    func testTargetStoreMigratesDuplicateTargetNamesFromExistingConfiguration() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let firstID = UUID()
        let secondID = UUID()
        try """
        version: 1
        targets:
          - id: \(firstID.uuidString)
            name: Work
            application: Safari
          - id: \(secondID.uuidString)
            name: Work
            application: Google Chrome
            chromeProfile: Profile 2
        rules:
          - host: work.example.com
            target: Work
        """.write(to: directory.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let store = try TargetStore(directory: directory)

        XCTAssertEqual(try store.load().map(\.name), ["Work", "Work (2)"])
        XCTAssertEqual(try store.loadRules().first?.targetName, "Work")
    }

    // Integration: Legacy JSON with duplicate names keeps its first routing target and migrates later names.
    func testTargetStoreMigratesDuplicateTargetNamesFromLegacyJSON() throws {
        let rootDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootDirectory) }
        let configurationDirectory = rootDirectory.appendingPathComponent("config", isDirectory: true)
        let legacyURL = rootDirectory.appendingPathComponent("targets.json")
        let targets = [
            BrowserTarget(name: "Work", applicationName: "Safari", kind: .generic),
            BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2")),
        ]
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(targets).write(to: legacyURL)
        let store = try TargetStore(directory: configurationDirectory, legacyFileURLs: [legacyURL])

        XCTAssertEqual(try store.load().map(\.name), ["Work", "Work (2)"])
    }

    // Integration: A rejected UI add retains the existing target and selection.
    @MainActor
    func testRouterViewModelRejectsDuplicateTargetAddition() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = BrowserTarget(name: "Work", applicationName: "Safari", kind: .generic)
        let store = try TargetStore(directory: directory)
        try store.save([original])
        let model = RouterViewModel(store: store)

        XCTAssertFalse(model.add(BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2"))))
        XCTAssertEqual(model.targets, [original])
        XCTAssertEqual(model.selectedTargetID, original.id)
        XCTAssertNotNil(model.errorMessage)
    }

    // Integration: A rejected rename retains targets, rules, and selection.
    @MainActor
    func testRouterViewModelRejectsDuplicateTargetRename() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let work = BrowserTarget(name: "Work", applicationName: "Safari", kind: .generic)
        let personal = BrowserTarget(name: "Personal", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2"))
        let rule = RoutingRule(host: "work.example.com", targetName: "Work")
        let store = try TargetStore(directory: directory)
        try store.save(targets: [work, personal], rules: [rule])
        let model = RouterViewModel(store: store)
        let renamedWork = BrowserTarget(id: work.id, name: "Personal", applicationName: work.applicationName, kind: work.kind)

        XCTAssertFalse(model.replace(renamedWork))
        XCTAssertEqual(model.targets, [work, personal])
        XCTAssertEqual(model.rules, [rule])
        XCTAssertEqual(model.selectedTargetID, work.id)
        XCTAssertNotNil(model.errorMessage)
    }

    // Unit: A Chrome target persists its local existing-tab URL prefix without publishing it.
    func testTargetStoreRoundTripsExistingTabURLPrefix() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = BrowserTarget(
            name: "Work",
            applicationName: "Google Chrome",
            kind: .chrome(profileDirectory: "Profile 2"),
            existingTabURLPrefix: "chrome-extension://example-id/index.html"
        )
        let store = try TargetStore(directory: directory)

        try store.save([target])

        XCTAssertEqual(try store.load(), [target])
    }

    // Unit: Existing-tab focus accepts only URL prefixes Chrome can expose safely.
    func testTargetDraftRejectsInvalidExistingTabURLPrefix() {
        let draft = TargetDraft(
            name: "Work",
            applicationName: "Google Chrome",
            usesChromeProfile: true,
            profileDirectory: "Profile 2",
            existingTabURLPrefix: "not a URL"
        )

        XCTAssertThrowsError(try draft.buildTarget())
    }

    // Unit: Saving a current URL as a rule starts safely at the host, with the path available as an opt-in refinement.
    func testRuleDraftExtractsHostAndOptionalPathFromCurrentURL() throws {
        var draft = try XCTUnwrap(RuleDraft(urlText: "https://www.google.com/maps/place/Nagano", targetName: "Personal"))

        XCTAssertEqual(draft.host, "www.google.com")
        XCTAssertEqual(draft.pathPrefix, "/maps/place/Nagano")
        XCTAssertFalse(draft.usesPathPrefix)
        XCTAssertEqual(try draft.buildRule(), RoutingRule(host: "www.google.com", targetName: "Personal"))

        draft.usesPathPrefix = true
        XCTAssertEqual(try draft.buildRule(), RoutingRule(host: "www.google.com", pathPrefix: "/maps/place/Nagano", targetName: "Personal"))
    }

    // Integration: UI-owned rule edits preserve configuration order in the same YAML file as targets.
    func testTargetStoreSavesTargetsAndRulesTogether() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TargetStore(directory: directory)
        let work = BrowserTarget(name: "Work", applicationName: "Google Chrome", kind: .chrome(profileDirectory: "Profile 2"))
        let rules = [
            RoutingRule(host: "first.example.com", targetName: "Work"),
            RoutingRule(host: "second.example.com", targetName: "Work"),
        ]

        try store.save(targets: [work], rules: rules)

        XCTAssertEqual(try store.load(), [work])
        XCTAssertEqual(try store.loadRules(), rules)
    }

    // Integration: An older app refuses an unknown configuration version instead of dropping future fields on save.
    func testTargetStoreRejectsUnsupportedConfigurationVersionWithoutRewritingIt() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let configURL = directory.appendingPathComponent("config.yaml")
        let futureConfiguration = """
        version: 2
        targets: []
        rules: []
        futureField: preserve-me
        """
        try futureConfiguration.write(to: configURL, atomically: true, encoding: .utf8)
        let store = try TargetStore(directory: directory)

        XCTAssertThrowsError(try store.load())
        XCTAssertThrowsError(try store.save([]))
        XCTAssertEqual(try String(contentsOf: configURL, encoding: .utf8), futureConfiguration)
    }

    // Unit: Renaming a profile retains each associated routing decision.
    func testRoutingRuleRetargetsOnlyRulesForTheRenamedProfile() {
        let rules = [
            RoutingRule(host: "work.example.com", targetName: "Work"),
            RoutingRule(host: "personal.example.com", targetName: "Personal"),
        ]

        XCTAssertEqual(
            RoutingRule.retargeting(rules, from: "Work", to: "Company"),
            [
                RoutingRule(host: "work.example.com", targetName: "Company"),
                RoutingRule(host: "personal.example.com", targetName: "Personal"),
            ]
        )
    }

    // Unit: Removing a profile also removes only that profile's rules, leaving no dangling YAML references.
    func testRoutingRuleRemovesRulesForDeletedProfile() {
        let rules = [
            RoutingRule(host: "work.example.com", targetName: "Work"),
            RoutingRule(host: "personal.example.com", targetName: "Personal"),
        ]

        XCTAssertEqual(
            RoutingRule.removing(rules, forTargetNames: ["Work"]),
            [RoutingRule(host: "personal.example.com", targetName: "Personal")]
        )
    }
}
