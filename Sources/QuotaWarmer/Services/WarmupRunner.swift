import Foundation

enum WarmupError: LocalizedError {
    case cliNotFound(String)
    case authenticationRequired(String)
    case exitCode(Int32, String)
    /// The CLI rejected the `--model` value (retired, unknown, or no access).
    case invalidModel(String, String)
    /// Every warm-up model in the catalog was rejected.
    case noValidModel([String])
    case timeout
    case workspaceUnavailable

    var errorDescription: String? {
        switch self {
        case .cliNotFound(let cmd): return "CLI not found: \(cmd)"
        case .authenticationRequired(let message): return message
        case .invalidModel(let model, let detail):
            return "Warm-up model \(model) was rejected: \(detail)"
        case .noValidModel(let models):
            return "No warm-up model was accepted (tried \(models.joined(separator: ", "))). Update the CLI; Quota Warmer+ picks up a new model list automatically."
        case .exitCode(let code, let detail):
            return detail.isEmpty
                ? "Process exited with code \(code)"
                : "Process exited with code \(code): \(detail)"
        case .timeout:              return "Warmup timed out after 60s"
        case .workspaceUnavailable: return "Could not prepare isolated warmup directory"
        }
    }
}

struct WarmupResult {
    let date: Date
    let command: String
    let output: String
    /// Tokens the CLI reported for this run; nil when it reported none.
    var tokens: Int? = nil
    /// The user's chosen model when the CLI rejected it and a catalog model
    /// was used instead.
    var rejectedModel: String? = nil
}

enum CLIAuthenticationStatus: Equatable {
    case authenticated(String?)
    case notAuthenticated(String)
    case unknown(String)

    var isAuthenticated: Bool {
        if case .authenticated = self { return true }
        return false
    }
}

struct ClaudeCLIAuthSnapshot {
    let loggedIn: Bool
    let authMethod: String?
    let apiProvider: String?

    static func parse(_ text: String) -> ClaudeCLIAuthSnapshot? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loggedIn = object["loggedIn"] as? Bool else {
            return nil
        }
        return ClaudeCLIAuthSnapshot(
            loggedIn: loggedIn,
            authMethod: object["authMethod"] as? String,
            apiProvider: object["apiProvider"] as? String
        )
    }
}

class WarmupRunner {
    static let claudeLoginRequiredMessage = "Claude Code is not logged in. Run `claude auth login` in Terminal, then retry warmup."

    func warmup(_ provider: ProviderID) async throws -> WarmupResult {
        let tool = provider.kind
        let cliName = tool.cliName
        guard let cliURL = await resolveCLI(named: cliName) else {
            throw WarmupError.cliNotFound(cliName)
        }
        let pathPrefix = cliURL.deletingLastPathComponent().path

        let workspaceURL = try warmupWorkspaceURL()
        // Codex's built-in system prompt is ~4K tokens of coding guidance; a
        // one-line file replaces it for the warm-up. Best effort: without the
        // file the command simply keeps the built-in prompt.
        var instructionsFile: String?
        if tool == .codex {
            let url = workspaceURL.appendingPathComponent("warmup-instructions.md")
            if (try? "Reply with one word.\n".write(to: url, atomically: true, encoding: .utf8)) != nil {
                instructionsFile = url.path
            }
        }
        let preferred = AppSettings.shared.warmupModel(provider.storageKey)
        return try await Self.runCatalogWarmup(store: .shared(for: tool), preferred: preferred) { model in
            try await self.runWithOptionFallback(
                primary: Self.invocation(tool.warmupArguments(model: model, instructionsFile: instructionsFile), for: provider),
                fallback: tool.legacyWarmupArguments(model: model).map { Self.invocation($0, for: provider) },
                tool: tool,
                cliName: cliName,
                pathPrefix: pathPrefix,
                workspaceURL: workspaceURL
            )
        }
    }

    /// Tries the catalog's warm-up models in order. Only a model the CLI or API
    /// rejects moves on to the next one; the first rejection also refreshes the
    /// catalog early, so a model list published after a retirement is used in
    /// the same warm-up. Any other failure is thrown as-is (no extra requests).
    ///
    /// `preferred` is the model the user picked for the account. It is tried
    /// first; if it is rejected the catalog models follow, and the result
    /// names the rejected model so History can show it.
    static func runCatalogWarmup(
        store: ModelCatalogStore,
        preferred: String? = nil,
        run: (String) async throws -> WarmupResult
    ) async throws -> WarmupResult {
        var tried: [String] = []
        var refreshedCatalog = false
        var rejectedPreferred: String?
        if let preferred, ModelCatalog.isSafeWarmupModel(preferred) {
            tried.append(preferred)
            do {
                return try await run(preferred)
            } catch WarmupError.invalidModel(let rejected, _) {
                DiagnosticLogger.append("warmup_model_invalid tool=\(store.tool.rawValue) model=\(rejected) source=user")
                rejectedPreferred = preferred
            }
        }
        while let model = store.warmupModels.first(where: { !tried.contains($0) }) {
            tried.append(model)
            guard ModelCatalog.isSafeWarmupModel(model) else { continue }
            do {
                var result = try await run(model)
                store.rememberWorkingWarmupModel(model)
                result.rejectedModel = rejectedPreferred
                return result
            } catch WarmupError.invalidModel(let rejected, _) {
                DiagnosticLogger.append("warmup_model_invalid tool=\(store.tool.rawValue) model=\(rejected) catalog=\(store.summary)")
                if !refreshedCatalog {
                    refreshedCatalog = true
                    await store.refreshIfNeeded(early: true)
                }
            }
        }
        throw WarmupError.noValidModel(tried)
    }

    private func runWithOptionFallback(
        primary: CLIInvocation,
        fallback: CLIInvocation?,
        tool: ToolID,
        cliName: String,
        pathPrefix: String,
        workspaceURL: URL
    ) async throws -> WarmupResult {
        do {
            return try await runWarmupCommand(
                primary,
                cliName: cliName,
                pathPrefix: pathPrefix,
                workspaceURL: workspaceURL
            )
        } catch WarmupError.exitCode(let code, let detail) {
            // Only a CLI that predates one of the primary command's flags gets
            // the fallback; any other failure (network, rate limit) must not
            // send a second request.
            guard let fallback, Self.isUnsupportedOptionFailure(detail) else {
                throw WarmupError.exitCode(code, detail)
            }
            DiagnosticLogger.append("warmup_fallback tool=\(tool.rawValue) reason=unsupportedOption")
            return try await runWarmupCommand(
                fallback,
                cliName: cliName,
                pathPrefix: pathPrefix,
                workspaceURL: workspaceURL
            )
        }
    }

    static func isUnsupportedOptionFailure(_ output: String) -> Bool {
        let text = output.lowercased()
        return text.contains("unknown option") || text.contains("unknown argument")
            || text.contains("unknown feature flag")
    }

    /// A retired, misspelled, or inaccessible `--model`, as each CLI reports it
    /// (with exit 1):
    /// - Claude Code 2.1.x: "There's an issue with the selected model (X). It
    ///   may not exist or you may not have access to it." Its
    ///   `unrecognized_model` warning alone is not a failure — a model newer
    ///   than the CLI still runs.
    /// - Codex 0.156: "The 'X' model is not supported when using Codex with a
    ///   ChatGPT account." Its "Model metadata for `X` not found" warning alone
    ///   is not a failure either.
    /// - agy 1.5.11: "invalid model selection (--model "X" …): model X is not
    ///   recognized as a known model or custom model in settings".
    static func isInvalidModelFailure(_ output: String) -> Bool {
        let text = output.lowercased()
        return text.contains("issue with the selected model")
            || text.contains("not recognized as a known model")
            || text.contains("may not exist or you may not have access")
            || text.contains("model is not supported when using codex")
            || text.contains("model_not_found")
    }

    /// The result object of `claude --output-format json`: one line of JSON,
    /// possibly with CLI warnings on other lines around it.
    static func claudeJSONResult(in output: String) -> [String: Any]? {
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("{"), let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["usage"] != nil else { continue }
            return object
        }
        return nil
    }

    /// The failure text worth showing for a non-zero exit. Claude's JSON result
    /// puts the actual error (`result`, e.g. a usage-limit message) after a
    /// long `usage` object, so the plain sanitized output cut it off; lead with
    /// it (plus `api_error_status` when present) and fall back to the output.
    static func failureDetail(_ output: String) -> String {
        guard let object = claudeJSONResult(in: output) else {
            return sanitizedFailureDetail(output)
        }
        var parts: [String] = []
        // Claude puts the error in `result`, agy in `error`.
        for key in ["result", "error"] {
            if let message = object[key] as? String,
               !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append(sanitizedFailureDetail(message, limit: 400))
                break
            }
        }
        if let status = object["api_error_status"], !(status is NSNull) {
            parts.append("api_error_status=\(status)")
        }
        if let reason = object["terminal_reason"] as? String {
            parts.append("terminal_reason=\(reason)")
        }
        return parts.isEmpty ? sanitizedFailureDetail(output) : parts.joined(separator: " · ")
    }

    /// Tokens a warm-up used, as the CLI reported it: the `usage` object of
    /// Claude's JSON result (input + cache write + cache read + output), or the
    /// number after Codex's "tokens used" line.
    static func warmupTokens(in output: String) -> Int? {
        if let usage = claudeJSONResult(in: output)?["usage"] as? [String: Any] {
            // Claude's keys, plus agy's `cache_read_tokens` and `thinking_tokens`.
            let keys = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens",
                        "cache_read_tokens", "thinking_tokens"]
            let total = keys.reduce(0) { $0 + ((usage[$1] as? NSNumber)?.intValue ?? 0) }
            return total > 0 ? total : nil
        }
        guard let regex = try? NSRegularExpression(pattern: #"(?i)tokens used\s*([0-9][0-9,]*)"#),
              let match = regex.firstMatch(in: output, range: NSRange(output.startIndex..<output.endIndex, in: output)),
              let range = Range(match.range(at: 1), in: output) else { return nil }
        return Int(output[range].replacingOccurrences(of: ",", with: ""))
    }

    /// What the warm-up log shows: the reply text (Claude's `result`, agy's
    /// `response`) instead of the raw JSON result; any other output unchanged.
    static func displayOutput(_ output: String) -> String {
        let object = claudeJSONResult(in: output)
        return (object?["result"] as? String) ?? (object?["response"] as? String) ?? output
    }

    /// Output of `agy -p /usage` (`ToolID.antigravityUsageArguments`). Runs in
    /// an empty folder; throws when agy is missing or exits non-zero.
    func antigravityUsageOutput() async throws -> String {
        guard let cliURL = await resolveCLI(named: ToolID.antigravity.cliName) else {
            throw WarmupError.cliNotFound(ToolID.antigravity.cliName)
        }
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("QuotaWarmerAntigravityUsage", isDirectory: true)
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let result = await runCLI(
            ToolID.antigravityUsageArguments,
            pathPrefix: cliURL.deletingLastPathComponent().path,
            currentDirectoryURL: workspace,
            timeout: 40
        )
        guard result.exitCode == 0 else {
            throw WarmupError.exitCode(result.exitCode, Self.failureDetail(result.output))
        }
        return result.output
    }

    /// The model named by `--model` in a warm-up command line.
    static func modelArgument(in command: String) -> String? {
        let parts = command.split(separator: " ")
        guard let index = parts.firstIndex(of: "--model"), index + 1 < parts.count else { return nil }
        return String(parts[index + 1])
    }

    func cliAuthenticationStatus(for provider: ProviderID) async -> CLIAuthenticationStatus {
        guard provider.kind == .claude else { return .authenticated(nil) }
        guard let cliURL = await resolveCLI(named: "claude") else {
            return .unknown("Claude CLI not found")
        }
        return await claudeAuthenticationStatus(
            pathPrefix: cliURL.deletingLastPathComponent().path,
            environmentArguments: Self.environmentArguments(for: provider)
        )
    }

    /// Runs `ToolID.claudeTokenRefreshCommand` so the CLI refreshes and stores
    /// its own expired token (QuotaWarmer never spends the rotating refresh
    /// token itself). True when the CLI exited cleanly; the next fetch is the proof.
    func refreshClaudeCLIToken(for provider: ProviderID) async -> Bool {
        await claudeUsageOutput(for: provider) != nil
    }

    /// Reuse the no-model guard and isolated /usage invocation. Never log
    /// usage output, which may include account or local session information.
    func claudeUsageOutput(for provider: ProviderID) async -> String? {
        guard provider.kind == .claude, let cliURL = await resolveCLI(named: "claude") else { return nil }
        let workspace = FileManager.default.temporaryDirectory.appendingPathComponent("QuotaWarmerTokenRefresh", isDirectory: true)
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let result = await runCLI(
            Self.environmentArguments(for: provider) + ToolID.claudeTokenRefreshArguments,
            pathPrefix: cliURL.deletingLastPathComponent().path,
            currentDirectoryURL: workspace,
            timeout: 30
        )
        return result.exitCode == 0 ? result.output : nil
    }

    /// Reads the installed Claude Code version (`claude --version`, e.g.
    /// `"2.1.334 (Claude Code)"` → `"2.1.334"`). Used to build the CLI
    /// User-Agent required by Anthropic's `cedar_ember` endpoint.
    func claudeCLIVersion() async -> String? {
        guard let cliURL = await resolveCLI(named: "claude") else { return nil }
        let result = await runCLI(
            [cliURL.path, "--version"],
            pathPrefix: cliURL.deletingLastPathComponent().path,
            currentDirectoryURL: nil,
            timeout: 5
        )
        guard result.exitCode == 0 else { return nil }
        return Self.parseClaudeCLIVersion(result.output)
    }

    static func parseClaudeCLIVersion(_ output: String) -> String? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token = trimmed.split(whereSeparator: \.isWhitespace).first else { return nil }
        let version = String(token)
        let parts = version.split(separator: ".")
        guard parts.count >= 2, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) else {
            return nil
        }
        return version
    }

    /// A CLI run: the argument vector that is executed and the one-line form
    /// shown in the warm-up log and History.
    struct CLIInvocation {
        let arguments: [String]
        let display: String
    }

    static func invocation(_ arguments: [String], for provider: ProviderID) -> CLIInvocation {
        CLIInvocation(
            arguments: environmentArguments(for: provider) + arguments,
            display: environmentPrefix(for: provider) + ToolID.commandLine(arguments)
        )
    }

    /// Every CLI launch goes through a login shell so the user's profile
    /// supplies PATH and proxy settings, but the shell source is this fixed
    /// string: it replaces the shell with the arguments it was handed. No
    /// model name, path or account value is ever parsed as shell code.
    static let execScript = "exec \"$@\""

    /// `/bin/zsh` arguments that run `arguments` as given.
    static func shellArguments(_ arguments: [String]) -> [String] {
        ["-lc", execScript, "zsh"] + arguments
    }

    /// `["/usr/bin/env", "CLAUDE_CONFIG_DIR=/Users/me/.claude-work"]` for an
    /// added account, empty for the default one. Applied after the login
    /// profile has run, so the profile cannot override it.
    static func environmentArguments(for provider: ProviderID) -> [String] {
        let pairs = provider.cliEnvironment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return pairs.isEmpty ? [] : ["/usr/bin/env"] + pairs
    }

    /// Display form of `environmentArguments`:
    /// `CLAUDE_CONFIG_DIR='/Users/me/.claude-work' `, or empty.
    static func environmentPrefix(for provider: ProviderID) -> String {
        provider.cliEnvironment
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\(ProviderID.shellQuoted($0.value)) " }
            .joined()
    }

    private func runWarmupCommand(_ invocation: CLIInvocation, cliName: String, pathPrefix: String, workspaceURL: URL) async throws -> WarmupResult {
        let command = invocation.display
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = Self.shellArguments(invocation.arguments)
            process.currentDirectoryURL = workspaceURL
            process.environment = environment(prependingPath: pathPrefix)
            // The CLI (e.g. `codex exec`) reads stdin when it is not a tty and a
            // prompt is also provided. A GUI agent app inherits an arbitrary
            // stdin that can block forever, turning a fast warm-up into a 60s
            // timeout — which throws `.timeout` and never reaches the exit-code
            // fallback. Feed EOF immediately so the run is deterministic.
            process.standardInput = FileHandle.nullDevice

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError  = errPipe
            // Drain output incrementally rather than reading to EOF on exit:
            // `codex exec` can leave a lingering child that inherits the pipe's
            // write end, so EOF never arrives and `readDataToEndOfFile()` would
            // block the continuation forever — orphaning it, sticking `isWarming`
            // on (a permanent "warming" in the menu bar), and defeating the
            // timeout below. The collector lets termination/timeout resume
            // immediately with whatever was buffered.
            let collector = ProcessOutputCollector(out: outPipe, err: errPipe)
            let gate = WarmupContinuationGate()

            let timeoutWork = DispatchWorkItem {
                process.terminate()
                if gate.tryResume() {
                    collector.stop()
                    continuation.resume(throwing: WarmupError.timeout)
                }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeoutWork)

            process.terminationHandler = { p in
                timeoutWork.cancel()
                guard gate.tryResume() else { return }

                let combined = collector.stop()

                if p.terminationStatus == 0 {
                    let shown = Self.displayOutput(combined)
                    continuation.resume(returning: WarmupResult(
                        date: Date(), command: command,
                        output: shown.isEmpty ? "(no output)" : shown,
                        tokens: Self.warmupTokens(in: combined)
                    ))
                } else if cliName == "claude", Self.isClaudeAuthenticationFailure(combined) {
                    continuation.resume(throwing: WarmupError.authenticationRequired(Self.claudeLoginRequiredMessage))
                } else if Self.isInvalidModelFailure(combined) {
                    // Classified on the raw output: the CLI's long model-catalog
                    // warning comes first and would be cut from the sanitized detail.
                    continuation.resume(throwing: WarmupError.invalidModel(
                        Self.modelArgument(in: command) ?? "unknown",
                        Self.sanitizedFailureDetail(combined, limit: 200)
                    ))
                } else {
                    continuation.resume(throwing: WarmupError.exitCode(
                        p.terminationStatus,
                        Self.failureDetail(combined)
                    ))
                }
            }

            do {
                try process.run()
            } catch {
                timeoutWork.cancel()
                if gate.tryResume() {
                    collector.stop()
                    continuation.resume(throwing: WarmupError.cliNotFound(cliName))
                }
            }
        }
    }

    func cliMissing(_ tool: ToolID) async -> Bool {
        await resolveCLI(named: tool.cliName) == nil
    }

    /// Resolved CLI path plus `--version` output (nil when the CLI is missing).
    /// Used by the welcome guide; shares `resolveCLI` with warm-ups.
    func cliInfo(_ tool: ToolID) async -> (path: String, version: String?)? {
        let name = tool.cliName
        guard let url = await resolveCLI(named: name) else { return nil }
        let result = await runCLI(
            [name, "--version"],
            pathPrefix: url.deletingLastPathComponent().path,
            currentDirectoryURL: nil,
            timeout: 10
        )
        let line = result.output.split(separator: "\n").first.map { String($0).trimmingCharacters(in: .whitespaces) }
        return (url.path, result.exitCode == 0 ? line : nil)
    }

    private func claudeAuthenticationStatus(pathPrefix: String, environmentArguments: [String]) async -> CLIAuthenticationStatus {
        let result = await runCLI(
            environmentArguments + ["claude", "auth", "status"],
            pathPrefix: pathPrefix,
            currentDirectoryURL: nil,
            timeout: 15
        )

        if let snapshot = ClaudeCLIAuthSnapshot.parse(result.output) {
            return snapshot.loggedIn
                ? .authenticated(snapshot.authMethod)
                : .notAuthenticated(Self.claudeLoginRequiredMessage)
        }

        if result.exitCode != 0, Self.isClaudeAuthenticationFailure(result.output) {
            return .notAuthenticated(Self.claudeLoginRequiredMessage)
        }

        if result.exitCode != 0 {
            return .unknown("Claude auth status failed")
        }

        return .authenticated(nil)
    }

    private static func isClaudeAuthenticationFailure(_ output: String) -> Bool {
        let text = output.lowercased()
        return text.contains("not logged in")
            || text.contains("please run /login")
            || text.contains("run claude auth login")
    }

    static func sanitizedFailureDetail(_ output: String, limit: Int = 600) -> String {
        var text = output
        let patterns = [
            #"(?i)(authorization|proxy-authorization)(:\s*|=)(bearer\s+)?[^\s,;]+"#,
            #"(?i)\bbearer\s+[^\s,;]+"#,
            #"(?i)["'](api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|token)["']\s*:\s*["'][^"']+["']"#,
            #"(?i)\b(api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|token)(\s*[:=]\s*)["']?[^"'\s,;}]+"#,
            #"(?i)\b(sk-[a-z0-9_-]{8,})\b"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "[REDACTED]")
        }
        text = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " | ")
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "…"
    }

    private struct ShellCommandResult {
        let exitCode: Int32
        let output: String
    }

    private func runCLI(
        _ arguments: [String],
        pathPrefix: String?,
        currentDirectoryURL: URL?,
        timeout: TimeInterval
    ) async -> ShellCommandResult {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = Self.shellArguments(arguments)
            process.currentDirectoryURL = currentDirectoryURL
            process.environment = environment(prependingPath: pathPrefix)
            process.standardInput = FileHandle.nullDevice

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            // Same incremental drain as runWarmupCommand: never block on EOF, so a
            // child that holds the pipe open can't orphan the continuation.
            let collector = ProcessOutputCollector(out: outPipe, err: errPipe)

            let gate = WarmupContinuationGate()
            let timeoutWork = DispatchWorkItem {
                process.terminate()
                if gate.tryResume() {
                    collector.stop()
                    continuation.resume(returning: ShellCommandResult(exitCode: -1, output: "timeout"))
                }
            }

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timeoutWork)

            process.terminationHandler = { p in
                timeoutWork.cancel()
                guard gate.tryResume() else { return }
                let combined = collector.stop()
                continuation.resume(returning: ShellCommandResult(exitCode: p.terminationStatus, output: combined))
            }

            do {
                try process.run()
            } catch {
                timeoutWork.cancel()
                if gate.tryResume() {
                    collector.stop()
                    continuation.resume(returning: ShellCommandResult(exitCode: -1, output: error.localizedDescription))
                }
            }
        }
    }

    private func resolveCLI(named name: String) async -> URL? {
        for url in candidateCLIURLs(named: name) {
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return url
            }
        }

        if let shellURL = await commandPath(named: name) {
            return shellURL
        }

        return nil
    }

    private func commandPath(named name: String) async -> URL? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", "command -v \"$1\"", "zsh", name]
            process.environment = environment(prependingPath: nil)

            let outPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError  = FileHandle.nullDevice
            process.terminationHandler = { p in
                guard p.terminationStatus == 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                let path = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let path, !path.isEmpty {
                    continuation.resume(returning: URL(fileURLWithPath: path))
                } else {
                    continuation.resume(returning: nil)
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: nil)
            }
        }
    }

    private func candidateCLIURLs(named name: String) -> [URL] {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        var dirs: [URL] = [
            URL(fileURLWithPath: "/opt/homebrew/bin"),
            URL(fileURLWithPath: "/usr/local/bin"),
            home.appendingPathComponent(".local/bin"),
            home.appendingPathComponent(".npm-global/bin"),
            home.appendingPathComponent(".bun/bin")
        ]

        let nvmRoot = home.appendingPathComponent(".nvm/versions/node")
        if let versions = try? fileManager.contentsOfDirectory(
            at: nvmRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            dirs.append(contentsOf: versions.map { $0.appendingPathComponent("bin") })
        }

        let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { URL(fileURLWithPath: String($0)) }
        dirs.append(contentsOf: pathDirs)

        var seen = Set<String>()
        return dirs.compactMap { dir in
            let candidate = dir.appendingPathComponent(name)
            guard seen.insert(candidate.path).inserted else { return nil }
            return candidate
        }
    }

    private func environment(prependingPath pathPrefix: String?) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        var components: [String] = []
        if let pathPrefix, !pathPrefix.isEmpty {
            components.append(pathPrefix)
        }
        components.append(contentsOf: [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin",
            "\(FileManager.default.homeDirectoryForCurrentUser.path)/.bun/bin"
        ])
        if let existing = env["PATH"], !existing.isEmpty {
            components.append(existing)
        }
        env["PATH"] = uniquePath(components).joined(separator: ":")
        return env
    }

    private func uniquePath(_ components: [String]) -> [String] {
        var seen = Set<String>()
        return components.filter { component in
            guard !component.isEmpty else { return false }
            return seen.insert(component).inserted
        }
    }

    private func warmupWorkspaceURL() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("QuotaWarmerWarmup", isDirectory: true)
        let fileManager = FileManager.default

        do {
            if fileManager.fileExists(atPath: url.path) {
                let contents = try fileManager.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: nil,
                    options: []
                )
                for item in contents {
                    try fileManager.removeItem(at: item)
                }
            } else {
                try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
            }
            return url
        } catch {
            throw WarmupError.workspaceUnavailable
        }
    }
}

private final class WarmupContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func tryResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !resumed else { return false }
        resumed = true
        return true
    }
}

/// Accumulates a process's stdout+stderr incrementally via readability handlers
/// so the termination/timeout path never calls the *blocking*
/// `readDataToEndOfFile()`. Without this, a warm-up CLI that leaves a lingering
/// child holding the pipe's write end (observed with `codex exec`) never reaches
/// EOF, the read hangs, the `withCheckedContinuation` is orphaned, and the
/// owning state (`isWarming`) sticks forever. `stop()` detaches the handlers,
/// does a final *non-blocking* drain so the last chunk a CLI prints right before
/// exiting (e.g. an auth-failure line) isn't lost to a race with termination,
/// and returns the captured text. It is idempotent and safe to call from either
/// the termination or the timeout thread (the caller gates it).
private final class ProcessOutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var stopped = false
    private let outHandle: FileHandle
    private let errHandle: FileHandle

    init(out: Pipe, err: Pipe) {
        outHandle = out.fileHandleForReading
        errHandle = err.fileHandleForReading
        let sink: (FileHandle) -> Void = { [weak self] handle in
            guard let self else { handle.readabilityHandler = nil; return }
            // Hold the lock across the *read and the append* so a concurrent
            // stop() drain can't interleave reads on the same descriptor and
            // split/reorder the output (which would corrupt the auth-failure
            // tail this collector exists to capture). Once stopped, stop() owns
            // the final drain — this handler must not touch the fd again.
            self.lock.lock()
            defer { self.lock.unlock() }
            if self.stopped { handle.readabilityHandler = nil; return }
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil   // EOF
            } else {
                self.buffer.append(data)
            }
        }
        outHandle.readabilityHandler = sink
        errHandle.readabilityHandler = sink
    }

    @discardableResult
    func stop() -> String {
        // Whole operation is under the lock: detaching the handlers, the final
        // non-blocking drain, and reading the buffer. This serialises against any
        // in-flight readability callback (which reads + appends under the same
        // lock), so the two never read the fd concurrently.
        lock.lock()
        defer { lock.unlock() }
        if !stopped {
            stopped = true
            outHandle.readabilityHandler = nil
            errHandle.readabilityHandler = nil
            // Capture bytes that landed between the last readability callback and
            // process exit. Non-blocking, so a child still holding the write end
            // can't make this hang.
            let tail = Self.drainNonBlocking(outHandle) + Self.drainNonBlocking(errHandle)
            if !tail.isEmpty { buffer.append(tail) }
        }
        return (String(data: buffer, encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reads everything currently buffered on `handle` without blocking: flips the
    /// descriptor to non-blocking and reads until `EAGAIN`/EOF. A lingering child
    /// holding the write end yields `EAGAIN` (no data) rather than hanging.
    private static func drainNonBlocking(_ handle: FileHandle) -> Data {
        let fd = handle.fileDescriptor
        guard fd >= 0 else { return Data() }
        let flags = fcntl(fd, F_GETFL)
        if flags != -1 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        var collected = Data()
        let size = 65_536
        var buf = [UInt8](repeating: 0, count: size)
        while true {
            let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, size) }
            if n > 0 {
                collected.append(contentsOf: buf[0..<n])
            } else {
                break   // 0 = EOF, -1 = EAGAIN/error → nothing more available now
            }
        }
        return collected
    }
}
