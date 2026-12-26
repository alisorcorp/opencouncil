import Foundation

/// An app-launched reviewer can inspect the live tree while the writer works. The terminal's
/// posting command and hooks still need to append to the bus, even when the project is Council.
enum ReviewerAccess {
    enum Failure: LocalizedError {
        case noSandbox, invalidFolder, invalidRuntime, unsupportedChatPath

        var errorDescription: String? {
            switch self {
            case .noSandbox: return "This Mac cannot start a read-only reviewer. The reviewer stayed offline."
            case .invalidFolder: return "Cannot verify the project or chat folder for read-only access."
            case .invalidRuntime: return "Cannot verify this reviewer’s private session folder."
            case .unsupportedChatPath: return "Codex cannot safely use this chat folder for review. Choose a Council folder without quotes, backslashes or control characters."
            }
        }
    }

    static func arguments(for member: MemberLaunchSpec, effort: String?) -> [String] {
        var args: [String] = []
        switch member.backend {
        case .claude:
            args = ["--permission-mode", "manual", "--strict-mcp-config",
                    "--tools", "Read,Glob,Grep,Bash,WebSearch,WebFetch",
                    "--allowedTools", "WebSearch", "WebFetch"]
        case .codex:
            args = ["-a", "never"]
            // A Codex model can also be set in chat_args instead of the roster's model field.
            let flags = member.chatArgs
            let model = flags.lastIndex(where: { $0 == "--model" || $0 == "-m" })
                .flatMap { flags.dropFirst($0 + 1).first } ?? member.model
            if !model.isEmpty { args += ["--model", model] }
        case .pi:
            args = ["--tools", "read,grep,find,ls,bash", "--offline", "--no-mcp"]
            if let provider = member.provider, !provider.isEmpty { args += ["--provider", provider] }
            if !member.model.isEmpty { args += ["--model", member.model] }
        case .kimi, .dsh, .openai:
            break
        }
        if let effort, effort != "default", let flags = ChatSessionFactory.effortArgs[member.backend] {
            args += flags(effort)
        }
        return args
    }

    /// Resolve aliases before building either policy. Launch from that same physical directory.
    private static func folder(_ url: URL) throws -> URL {
        var isDirectory: ObjCBool = false
        guard url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue, let path = realpath(url.path, nil) else { throw Failure.invalidFolder }
        defer { free(path) }
        guard let resolved = String(validatingCString: path) else { throw Failure.invalidFolder }
        return URL(fileURLWithPath: resolved, isDirectory: true)
    }

    static func protect(_ plan: inout LaunchPlan, context: LaunchContext) throws {
        let sandbox = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        guard FileManager.default.isExecutableFile(atPath: sandbox.path) else { throw Failure.noSandbox }
        let project = try folder(context.cwd)
        let session = try folder(context.sessionDir)
        plan.currentDirectory = project
        plan.environment["COUNCIL_CHAT"] = session.path
        if plan.backend == .codex && !context.tools.redirected {
            try protectCodex(&plan, session: session)
            return
        }

        // sandbox-exec takes paths as data through -D, including quotes, spaces and non-ASCII names.
        // Both a profile compilation error and a failed sandbox_apply abort before exec.
        var profile = """
        (version 1)
        (allow default)
        (deny file-write* (subpath (param "PROJECT")) (subpath (param "SESSION")))
        (allow file-write-create file-write-data
            (literal (string-append (param "SESSION") "/chat.jsonl"))
            (literal (string-append (param "SESSION") "/events.jsonl")))
        """
        var args = ["-D", "PROJECT=\(project.path)", "-D", "SESSION=\(session.path)"]
        if plan.backend == .kimi, let home = context.kimiHome {
            let name = plan.environment["COUNCIL_AS"] ?? ""
            let expected = session.appendingPathComponent("kimi").appendingPathComponent(name)
            guard !name.isEmpty, !name.contains("/"), name != ".", name != "..",
                  try folder(home).path == expected.path else { throw Failure.invalidRuntime }
            profile += "\n(allow file-write* (subpath (param \"KIMI_HOME\")))"
            args += ["-D", "KIMI_HOME=\(expected.path)"]
        }
        plan.arguments = args + ["-p", profile, plan.executable.path] + plan.arguments
        plan.executable = sandbox
    }

    /// macOS rejects a second Seatbelt sandbox inside the first. Codex runs every shell
    /// command under its own Seatbelt policy, including the command that posts an answer.
    /// Give it a read-only filesystem with two explicit writable files and refuse escalation.
    private static func protectCodex(_ plan: inout LaunchPlan, session: URL) throws {
        // The installed Codex converts writable roots into a Seatbelt profile. A quote
        // survives the TOML round-trip but is then parsed as profile syntax.
        guard session.path.rangeOfCharacter(from: CharacterSet.controlCharacters.union(
            CharacterSet(charactersIn: "\"\\"))) == nil else { throw Failure.unsupportedChatPath }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let grants = try ["chat.jsonl", "events.jsonl"].map { name in
            let path = try encoder.encode(session.appendingPathComponent(name).path)
            return String(decoding: path, as: UTF8.self) + "=\"write\""
        }
        let profile = "default_permissions=\"council_reviewer\""
        let rules = "permissions.council_reviewer.filesystem={\":root\"=\"read\"," + grants.joined(separator: ",") + "}"

        // Check the effective default profile in this exact directory before starting the TUI.
        // Older CLIs may ignore unknown config keys. Check both positive and negative access,
        // and require an explicit success marker. No probe writes, model call or UI-thread wait.
        let launch = """
        tool=$1
        profile=$2
        rules=$3
        shift 3
        if ! result=$("$tool" sandbox -c "$profile" -c "$rules" -- /bin/sh -c '
          [ -r . ] && [ ! -w . ] && [ ! -w "$1" ] && [ -w "$1/chat.jsonl" ] && printf verified
        ' council-check "$COUNCIL_CHAT") || [ "$result" != verified ]; then
          echo 'Cannot verify read-only access. Codex reviewer stayed offline.' >&2
          exit 1
        fi
        exec "$tool" "$@" -c "$profile" -c "$rules"
        """
        plan.arguments = ["-c", launch, "council-reviewer", plan.executable.path, profile, rules] + plan.arguments
        plan.executable = URL(fileURLWithPath: "/bin/sh")
    }
}
