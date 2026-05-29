import AppKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@Suite(.serialized)
@MainActor
struct StatusMenuCodexSystemPromotionTests {
    @Test
    func `codex system account submenu action promotes managed account to system account`() async throws {
        let container = try CodexAccountPromotionTestContainer(
            suiteName: "StatusMenuCodexSystemPromotionTests-system-promotion")
        defer { container.tearDown() }

        let target = try container.createManagedAccount(
            persistedEmail: "managed@example.com",
            authAccountID: "acct-managed")
        try container.persistAccounts([target])
        try container.writeLiveOAuthAuthFile(email: "live@example.com", accountID: "acct-live")
        container.settings.codexActiveSource = .liveSystem
        let daemonReloader = RecordingCodexAppServerDaemonReloader(outcome: .restarted)
        let promotionCoordinator = CodexAccountPromotionCoordinator(
            service: container.makeService(appServerDaemonReloader: daemonReloader))
        let controller = StatusItemController(
            store: container.usageStore,
            settings: container.settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            codexAccountPromotionCoordinator: promotionCoordinator,
            statusBar: .system)
        defer {
            StatusItemController.setLoginAlertHandlerForTesting(nil)
            controller.releaseStatusItemsForTesting()
        }

        var presentedAlerts: [(title: String, message: String)] = []
        StatusItemController.setLoginAlertHandlerForTesting { title, message in
            presentedAlerts.append((title, message))
        }

        let menu = controller.makeMenu()
        controller.menuWillOpen(menu)
        controller.openMenus[ObjectIdentifier(menu)] = menu
        let promotionItem = try #require(Self.systemAccountSubmenuItem(in: menu, title: "managed@example.com"))
        #expect(NSStringFromSelector(try #require(promotionItem.action)) == "requestCodexSystemPromotionFromMenu:")
        #expect(promotionItem.menu?.supermenu === menu)
        #expect(controller.openMenus[ObjectIdentifier(menu)] === menu)

        controller.requestCodexSystemPromotionFromMenu(promotionItem)
        #expect(controller.openMenus[ObjectIdentifier(menu)] == nil)

        for _ in 0..<20 where daemonReloader.reloadCallCount == 0 {
            await Task.yield()
        }
        for _ in 0..<20 where presentedAlerts.isEmpty {
            await Task.yield()
        }

        #expect(presentedAlerts.map(\.title) == ["System account switched"])
        #expect(presentedAlerts.first?.message.contains("quit and reopen") == true)
        #expect(try container.liveAuthData() == container.managedAuthData(for: target))
        #expect(container.settings.codexActiveSource == .liveSystem)
        #expect(daemonReloader.reloadCallCount == 1)
    }

    @Test
    func `codex system account submenu promotion failure presents feedback`() async throws {
        StatusItemController.setMenuRefreshEnabledForTesting(true)
        let container = try CodexAccountPromotionTestContainer(
            suiteName: "StatusMenuCodexSystemPromotionTests-system-promotion-failure")
        defer { container.tearDown() }

        let target = try container.createManagedAccount(
            persistedEmail: "managed@example.com",
            authAccountID: "acct-managed")
        try container.persistAccounts([target])
        try container.writeLiveOAuthAuthFile(email: "live@example.com", accountID: "acct-live")
        container.settings.codexActiveSource = .liveSystem
        let daemonReloader = RecordingCodexAppServerDaemonReloader(outcome: .failed("restart exploded"))
        let promotionCoordinator = CodexAccountPromotionCoordinator(
            service: container.makeService(appServerDaemonReloader: daemonReloader))
        let controller = StatusItemController(
            store: container.usageStore,
            settings: container.settings,
            account: AccountInfo(email: nil, plan: nil),
            updater: DisabledUpdaterController(),
            preferencesSelection: PreferencesSelection(),
            codexAccountPromotionCoordinator: promotionCoordinator,
            statusBar: .system)
        defer {
            StatusItemController.resetMenuRefreshEnabledForTesting()
            StatusItemController.setLoginAlertHandlerForTesting(nil)
            controller.releaseStatusItemsForTesting()
        }

        var presentedAlerts: [(title: String, message: String)] = []
        StatusItemController.setLoginAlertHandlerForTesting { title, message in
            presentedAlerts.append((title, message))
        }

        let menu = controller.makeMenu()
        controller.menuWillOpen(menu)
        controller.openMenus[ObjectIdentifier(menu)] = menu
        let promotionItem = try #require(Self.systemAccountSubmenuItem(in: menu, title: "managed@example.com"))
        #expect(NSStringFromSelector(try #require(promotionItem.action)) == "requestCodexSystemPromotionFromMenu:")
        #expect(promotionItem.menu?.supermenu === menu)
        #expect(controller.openMenus[ObjectIdentifier(menu)] === menu)

        controller.requestCodexSystemPromotionFromMenu(promotionItem)
        #expect(controller.openMenus[ObjectIdentifier(menu)] == nil)

        for _ in 0..<20 where presentedAlerts.isEmpty {
            await Task.yield()
        }

        #expect(presentedAlerts.map(\.title) == ["System account switched"])
        #expect(presentedAlerts.first?.message.contains("configured Codex background service") == true)
        #expect(presentedAlerts.first?.message.contains("quit and reopen") == true)
        #expect(try container.liveAuthData() == container.managedAuthData(for: target))
        #expect(container.settings.codexActiveSource == .liveSystem)
        #expect(daemonReloader.reloadCallCount == 1)
    }

    private static func systemAccountSubmenuItem(in menu: NSMenu, title: String) -> NSMenuItem? {
        menu.items
            .first(where: { $0.title == "System Account" })?
            .submenu?
            .items
            .first(where: { $0.title == title })
    }
}
