import CodexBarCore
import Darwin
import Foundation

enum CodexAppServerDaemonReloadOutcome: Equatable, Sendable {
    case notNeeded
    case notRunning
    case restarted
    case remoteControlRestarted
    case unavailable
    case failed(String)
}

protocol CodexAppServerDaemonReloading: Sendable {
    func reloadAfterAuthPromotion() async -> CodexAppServerDaemonReloadOutcome
}

struct DefaultCodexAppServerDaemonReloader: CodexAppServerDaemonReloading {
    private let baseEnvironment: [String: String]
    private let commandTimeout: TimeInterval

    init(
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        commandTimeout: TimeInterval = 10)
    {
        self.baseEnvironment = baseEnvironment
        self.commandTimeout = commandTimeout
    }

    func reloadAfterAuthPromotion() async -> CodexAppServerDaemonReloadOutcome {
        var env = self.baseEnvironment
        env["PATH"] = PathBuilder.effectivePATH(
            purposes: [.rpc, .tty, .nodeTooling],
            env: env,
            loginPATH: LoginShellPathCache.shared.current)

        guard let executable = BinaryLocator.resolveCodexBinary(
            env: env,
            loginPATH: LoginShellPathCache.shared.current)
        else {
            return .unavailable
        }

        let version = await Self.runCodexCommand(
            executable: executable,
            arguments: ["app-server", "daemon", "version"],
            environment: env,
            timeout: self.commandTimeout)
        guard version.outcome == .success else {
            return .notRunning
        }

        let remoteControlEnabled = Self.remoteControlEnabled(environment: env)
        let restartArguments = remoteControlEnabled
            ? ["remote-control", "start"]
            : ["app-server", "daemon", "restart"]
        let restart = await Self.runCodexCommand(
            executable: executable,
            arguments: restartArguments,
            environment: env,
            timeout: self.commandTimeout)
        guard restart.outcome == .success else {
            return .failed(restart.output)
        }

        return remoteControlEnabled ? .remoteControlRestarted : .restarted
    }

    private static func remoteControlEnabled(
        environment: [String: String])
        -> Bool
    {
        let settingsURL = self.daemonSettingsURL(environment: environment)
        guard FileManager.default.fileExists(atPath: settingsURL.path),
              let data = try? Data(contentsOf: settingsURL),
              let settings = try? JSONDecoder().decode(DaemonSettings.self, from: data)
        else {
            return false
        }
        return settings.remoteControlEnabled == true
    }

    private static func daemonSettingsURL(environment: [String: String]) -> URL {
        self.codexHomeURL(environment: environment)
            .appendingPathComponent("app-server-daemon", isDirectory: true)
            .appendingPathComponent("settings.json", isDirectory: false)
    }

    private static func codexHomeURL(environment: [String: String]) -> URL {
        if let raw = environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return URL(fileURLWithPath: (raw as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
    }

    private static func runCodexCommand(
        executable: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval = 10)
        async -> DaemonCommandResult
    {
        await Task(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [executable] + arguments
            process.environment = environment

            let outputDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("codexbar-daemon-reloader-\(UUID().uuidString)", isDirectory: true)
            let stdoutURL = outputDirectory.appendingPathComponent("stdout.log", isDirectory: false)
            let stderrURL = outputDirectory.appendingPathComponent("stderr.log", isDirectory: false)
            do {
                try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
                FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
            } catch {
                return DaemonCommandResult(
                    outcome: .launchFailed,
                    output: self.limitedOutput(error.localizedDescription))
            }
            defer { try? FileManager.default.removeItem(at: outputDirectory) }

            guard
                let stdout = try? FileHandle(forWritingTo: stdoutURL),
                let stderr = try? FileHandle(forWritingTo: stderrURL)
            else {
                return DaemonCommandResult(
                    outcome: .launchFailed,
                    output: self.limitedOutput("Could not open command output files."))
            }
            process.standardOutput = stdout
            process.standardError = stderr
            defer {
                try? stdout.close()
                try? stderr.close()
            }

            var processGroup: pid_t?
            do {
                try process.run()
                processGroup = self.attachProcessGroup(process)
            } catch {
                return DaemonCommandResult(
                    outcome: .launchFailed,
                    output: self.limitedOutput(error.localizedDescription))
            }

            let timedOut = await self.wait(for: process, timeout: timeout)
            if timedOut {
                self.terminate(process, processGroup: processGroup)
            }

            try? stdout.close()
            try? stderr.close()
            let output = self.combinedOutput(stdoutURL: stdoutURL, stderrURL: stderrURL)
            if timedOut {
                return DaemonCommandResult(outcome: .timedOut, output: output)
            }
            return DaemonCommandResult(
                outcome: process.terminationStatus == 0 ? .success : .failed,
                output: output)
        }.value
    }

    private static func wait(for process: Process, timeout: TimeInterval) async -> Bool {
        await Task(priority: .utility) {
            let deadline = Date().addingTimeInterval(max(0, timeout))
            while process.isRunning, Date() < deadline {
                usleep(50_000)
            }
            return process.isRunning
        }.value
    }

    private static func terminate(_ process: Process, processGroup: pid_t?) {
        if let pgid = processGroup {
            kill(-pgid, SIGTERM)
        }
        if process.isRunning {
            process.terminate()
        }

        let deadline = Date().addingTimeInterval(2.0)
        while process.isRunning, Date() < deadline {
            usleep(100_000)
        }

        if process.isRunning {
            if let pgid = processGroup {
                kill(-pgid, SIGKILL)
            }
            kill(process.processIdentifier, SIGKILL)
        }
    }

    private static func attachProcessGroup(_ process: Process) -> pid_t? {
        let pid = process.processIdentifier
        return setpgid(pid, pid) == 0 ? pid : nil
    }

    private static func combinedOutput(stdoutURL: URL, stderrURL: URL) -> String {
        let stdoutText = self.readLimitedFile(stdoutURL)
        let stderrText = self.readLimitedFile(stderrURL)
        let merged = [stdoutText, stderrText]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return self.limitedOutput(merged)
    }

    private static func readLimitedFile(_ url: URL, maxBytes: Int = 4096) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        return self.decode(handle.readData(ofLength: maxBytes))
    }

    private static func decode(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? ""
    }

    private static func limitedOutput(_ output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = trimmed.prefix(1000)
        return limited.isEmpty ? "No output captured." : String(limited)
    }
}

private struct DaemonCommandResult: Sendable {
    enum Outcome: Equatable, Sendable {
        case success
        case failed
        case timedOut
        case launchFailed
    }

    let outcome: Outcome
    let output: String
}

private struct DaemonSettings: Decodable {
    let remoteControlEnabled: Bool?
}
