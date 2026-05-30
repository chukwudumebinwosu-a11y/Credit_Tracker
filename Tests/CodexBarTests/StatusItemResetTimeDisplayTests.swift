import AppKit
import CodexBarCore
import Testing
@testable import CodexBar

@Suite(.serialized)
@MainActor
struct StatusItemResetTimeDisplayTests {
    private func makeStatusBarForTesting() -> NSStatusBar {
        let env = ProcessInfo.processInfo.environment
        if env["GITHUB_ACTIONS"] == "true" || env["CI"] == "true" { return .system }
        return NSStatusBar()
    }

    @Test
    func `reset time mode displays local time label when resetsAt is available`() throws {
        let (store, controller) = self.makeController(
            suiteName: "StatusItemResetTimeDisplayTests-has-resetsAt",
            provider: .claude,
            preference: .resetTime)
        let resetsAt = Date(timeIntervalSinceNow: 3 * 3600 + 42 * 60)
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 42, windowMinutes: 300, resetsAt: resetsAt, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        store._setSnapshotForTesting(snapshot, provider: .claude)
        store._setErrorForTesting(nil, provider: .claude)
        let displayText = controller.menuBarDisplayText(for: .claude, snapshot: snapshot)
        #expect(displayText != nil)
        #expect(try #require(displayText?.hasPrefix("↻ ")))
        #expect(try !#require(displayText?.hasSuffix("%")))
    }

    @Test
    func `reset time mode falls back to percent when resetsAt is nil`() {
        let (store, controller) = self.makeController(
            suiteName: "StatusItemResetTimeDisplayTests-nil-resetsAt",
            provider: .claude,
            preference: .resetTime)
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 42, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        store._setSnapshotForTesting(snapshot, provider: .claude)
        store._setErrorForTesting(nil, provider: .claude)
        let displayText = controller.menuBarDisplayText(for: .claude, snapshot: snapshot)
        #expect(displayText == "42%")
    }

    @Test
    func `default menu bar behavior is unchanged with automatic preference`() {
        let (store, controller) = self.makeController(
            suiteName: "StatusItemResetTimeDisplayTests-automatic-default",
            provider: .claude,
            preference: .automatic)
        let resetsAt = Date(timeIntervalSinceNow: 3600)
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 42, windowMinutes: 300, resetsAt: resetsAt, resetDescription: nil),
            secondary: nil,
            updatedAt: Date())
        store._setSnapshotForTesting(snapshot, provider: .claude)
        store._setErrorForTesting(nil, provider: .claude)
        let displayText = controller.menuBarDisplayText(for: .claude, snapshot: snapshot)
        #expect(displayText == "42%")
    }

    private func makeController(
        suiteName: String,
        provider: UsageProvider,
        preference: MenuBarMetricPreference = .resetTime) -> (UsageStore, StatusItemController)
    {
        let suite = suiteName.replacingOccurrences(of: "/", with: "-")
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsStore(
            userDefaults: defaults,
            configStore: testConfigStore(suiteName: suiteName),
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())
        settings.statusChecksEnabled = false
        settings.refreshFrequency = .manual
        settings.mergeIcons = true
        settings.selectedMenuProvider = provider
        settings.menuBarDisplayMode = .percent
        settings.usageBarsShowUsed = true
        settings.setMenuBarMetricPreference(preference, for: provider)
        let registry = ProviderRegistry.shared
        if let metadata = registry.metadata[provider] { settings.setProviderEnabled(
            provider: provider,
            metadata: metadata,
            enabled: true) }
        let fetcher = UsageFetcher()
        let store = UsageStore(fetcher: fetcher, browserDetection: BrowserDetection(cacheTTL: 0), settings: settings)
        let controller = StatusItemController(
            store: store,
            settings: settings,
            account: fetcher.loadAccountInfo(),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            statusBar: self.makeStatusBarForTesting())
        return (store, controller)
    }
}
