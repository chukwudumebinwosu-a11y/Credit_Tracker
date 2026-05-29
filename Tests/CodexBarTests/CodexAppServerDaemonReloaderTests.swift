import Darwin
import Foundation
import Testing
@testable import CodexBar

@Suite(.serialized)
struct CodexAppServerDaemonReloaderTests {
    @Test
    func `daemon reload returns not running without attempting restart when version fails`() async throws {
        let fixture = try Self.makeFakeCodexFixture(
            script: """
            #!/bin/sh
            printf '%s\\n' "$*" >> "$CODEX_DAEMON_RELOADER_LOG"
            if [ "$1 $2 $3" = "app-server daemon version" ]; then
              exit 1
            fi
            exit 9
            """)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let outcome = await DefaultCodexAppServerDaemonReloader(baseEnvironment: fixture.environment)
            .reloadAfterAuthPromotion()

        #expect(outcome == .notRunning)
        #expect(try Self.loggedCommands(at: fixture.logURL) == ["app-server daemon version"])
    }

    @Test
    func `daemon reload restarts when daemon version succeeds`() async throws {
        let fixture = try Self.makeFakeCodexFixture(
            script: """
            #!/bin/sh
            printf '%s\\n' "$*" >> "$CODEX_DAEMON_RELOADER_LOG"
            if [ "$1 $2 $3" = "app-server daemon version" ]; then
              exit 0
            fi
            if [ "$1 $2 $3" = "app-server daemon restart" ]; then
              exit 0
            fi
            exit 9
            """)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let outcome = await DefaultCodexAppServerDaemonReloader(baseEnvironment: fixture.environment)
            .reloadAfterAuthPromotion()

        #expect(outcome == .restarted)
        #expect(try Self.loggedCommands(at: fixture.logURL) == [
            "app-server daemon version",
            "app-server daemon restart",
        ])
    }

    @Test
    func `daemon reload preserves remote control mode when enabled`() async throws {
        let fixture = try Self.makeFakeCodexFixture(
            script: """
            #!/bin/sh
            printf '%s\\n' "$*" >> "$CODEX_DAEMON_RELOADER_LOG"
            if [ "$1 $2 $3" = "app-server daemon version" ]; then
              exit 0
            fi
            if [ "$1 $2" = "remote-control start" ]; then
              exit 0
            fi
            exit 9
            """)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try Self.writeRemoteControlSettings(enabled: true, codexHomeURL: fixture.codexHomeURL)

        let outcome = await DefaultCodexAppServerDaemonReloader(baseEnvironment: fixture.environment)
            .reloadAfterAuthPromotion()

        #expect(outcome == .remoteControlRestarted)
        #expect(try Self.loggedCommands(at: fixture.logURL) == [
            "app-server daemon version",
            "remote-control start",
        ])
    }

    @Test
    func `daemon reload returns restart output when restart fails`() async throws {
        let fixture = try Self.makeFakeCodexFixture(
            script: """
            #!/bin/sh
            printf '%s\\n' "$*" >> "$CODEX_DAEMON_RELOADER_LOG"
            if [ "$1 $2 $3" = "app-server daemon version" ]; then
              exit 0
            fi
            if [ "$1 $2 $3" = "app-server daemon restart" ]; then
              echo "restart exploded" >&2
              exit 3
            fi
            exit 9
            """)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let outcome = await DefaultCodexAppServerDaemonReloader(baseEnvironment: fixture.environment)
            .reloadAfterAuthPromotion()

        #expect(outcome == .failed("restart exploded"))
        #expect(try Self.loggedCommands(at: fixture.logURL) == [
            "app-server daemon version",
            "app-server daemon restart",
        ])
    }

    @Test
    func `daemon reload does not block when restart writes more than pipe capacity`() async throws {
        let fixture = try Self.makeFakeCodexFixture(
            script: """
            #!/bin/sh
            printf '%s\\n' "$*" >> "$CODEX_DAEMON_RELOADER_LOG"
            if [ "$1 $2 $3" = "app-server daemon version" ]; then
              exit 0
            fi
            if [ "$1 $2 $3" = "app-server daemon restart" ]; then
              i=0
              while [ "$i" -lt 20000 ]; do
                printf 'restart noise %s\\n' "$i"
                i=$((i + 1))
              done
              exit 0
            fi
            exit 9
            """)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let startedAt = Date()
        let outcome = await DefaultCodexAppServerDaemonReloader(
            baseEnvironment: fixture.environment,
            commandTimeout: 2.0)
            .reloadAfterAuthPromotion()

        #expect(outcome == .restarted)
        #expect(Date().timeIntervalSince(startedAt) < 2)
        #expect(try Self.loggedCommands(at: fixture.logURL) == [
            "app-server daemon version",
            "app-server daemon restart",
        ])
    }

    @Test
    func `daemon reload times out without waiting for hung version command`() async throws {
        let fixture = try Self.makeFakeCodexFixture(
            script: """
            #!/bin/sh
            printf '%s\\n' "$*" >> "$CODEX_DAEMON_RELOADER_LOG"
            if [ "$1 $2 $3" = "app-server daemon version" ]; then
              exec sleep 30
            fi
            exit 9
            """)
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let startedAt = Date()
        let outcome = await DefaultCodexAppServerDaemonReloader(
            baseEnvironment: fixture.environment,
            commandTimeout: 0.2)
            .reloadAfterAuthPromotion()

        #expect(outcome == .notRunning)
        #expect(Date().timeIntervalSince(startedAt) < 2)
        #expect(try Self.loggedCommands(at: fixture.logURL) == ["app-server daemon version"])
    }

    @Test
    func `daemon reload does not wait for restart child inheriting output pipes`() async throws {
        let fixture = try Self.makeFakeCodexFixture(
            script: """
            #!/bin/sh
            printf '%s\\n' "$*" >> "$CODEX_DAEMON_RELOADER_LOG"
            if [ "$1 $2 $3" = "app-server daemon version" ]; then
              exit 0
            fi
            if [ "$1 $2 $3" = "app-server daemon restart" ]; then
              sleep 30 &
              printf '%s\\n' "$!" > "$CODEX_DAEMON_RELOADER_CHILD"
              exit 0
            fi
            exit 9
            """)
        defer {
            Self.terminateChild(at: fixture.childPIDURL)
            try? FileManager.default.removeItem(at: fixture.root)
        }

        let startedAt = Date()
        let outcome = await DefaultCodexAppServerDaemonReloader(
            baseEnvironment: fixture.environment,
            commandTimeout: 2.0)
            .reloadAfterAuthPromotion()

        #expect(outcome == .restarted)
        #expect(Date().timeIntervalSince(startedAt) < 2)
        #expect(try Self.loggedCommands(at: fixture.logURL) == [
            "app-server daemon version",
            "app-server daemon restart",
        ])
    }

    private static func makeFakeCodexFixture(script: String) throws -> FakeCodexFixture {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-daemon-reloader-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let codexURL = root.appendingPathComponent("codex")
        try script.write(to: codexURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codexURL.path)

        let logURL = root.appendingPathComponent("commands.log")
        let childPIDURL = root.appendingPathComponent("child.pid")
        let codexHomeURL = root.appendingPathComponent("codex-home", isDirectory: true)
        try FileManager.default.createDirectory(at: codexHomeURL, withIntermediateDirectories: true)
        return FakeCodexFixture(
            root: root,
            codexHomeURL: codexHomeURL,
            logURL: logURL,
            childPIDURL: childPIDURL,
            environment: [
                "CODEX_CLI_PATH": codexURL.path,
                "CODEX_DAEMON_RELOADER_CHILD": childPIDURL.path,
                "CODEX_DAEMON_RELOADER_LOG": logURL.path,
                "CODEX_HOME": codexHomeURL.path,
                "HOME": root.path,
                "PATH": "/usr/bin:/bin",
                "SHELL": "/bin/sh",
            ])
    }

    private static func loggedCommands(at url: URL) throws -> [String] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return []
        }
        return try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
    }

    private static func terminateChild(at url: URL) {
        guard
            let text = try? String(contentsOf: url, encoding: .utf8),
            let rawPID = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            return
        }
        let pid = pid_t(rawPID)
        kill(pid, SIGTERM)
        usleep(100_000)
        if kill(pid, 0) == 0 {
            kill(pid, SIGKILL)
        }
    }

    private static func writeRemoteControlSettings(enabled: Bool, codexHomeURL: URL) throws {
        let settingsDirectory = codexHomeURL.appendingPathComponent("app-server-daemon", isDirectory: true)
        try FileManager.default.createDirectory(at: settingsDirectory, withIntermediateDirectories: true)
        let settingsURL = settingsDirectory.appendingPathComponent("settings.json", isDirectory: false)
        let body = #"{"remoteControlEnabled": \#(enabled)}"#
        try body.write(to: settingsURL, atomically: true, encoding: .utf8)
    }
}

private struct FakeCodexFixture {
    let root: URL
    let codexHomeURL: URL
    let logURL: URL
    let childPIDURL: URL
    let environment: [String: String]
}
