import Foundation

/// The prompts a member sees: the opening briefing, the resume note, and the delivery wrapper around new chat
/// messages. The templates are byte-for-byte the ones in `chat.py`, so a member briefed by the app and a member
/// briefed by the CLI read exactly the same instructions (`BriefingTests` fails if chat.py drifts).
/// Substitution follows Python's `str.format`: `{key}` is replaced, and the templates contain no literal braces.
public enum Briefing {
    public static let briefingTemplate = """
    You are "{name}" in a live council chat with a human ("user") and other AI agents ({others}). The human types in a shared chat window; new messages are delivered to you here as prompts.

    How it works:
    - Your terminal is private. The chat only sees what you post with:
        council post --as {name} 'your message'
      For anything long, or containing an apostrophe, $, backticks or backslashes, use the heredoc form:
        council post --as {name} - <<'COUNCIL'
        your message, however it is punctuated
        COUNCIL
      In double quotes the shell expands $variables and eats backslashes, which has silently rewritten messages.
    - Address someone with @{others_at} or @user. A message with @mentions is delivered to them and they will reply. A message without mentions is visible to everyone but triggers no reply.
    - Keep messages chat-length: a few sentences, occasionally a short list. Take positions; disagree when you disagree. Don't @mention just to be polite, and stop once an exchange is resolved.
    - Use your tools on the working directory ({cwd}) when the conversation needs facts; say what you actually checked.
    - When the user wraps up, post one final message with your conclusion and no mentions.
    - `council log` prints the whole chat so far.{resume}

    Post a one-line hello now to confirm you're connected.
    """

    public static let resumeTemplate = """

    - This chat resumes an earlier conversation (the session was restarted). Before your hello, read {cdir}/transcript.md so you know what was discussed and decided; don't summarize it unless asked.
    """

    public static let resumedNoteTemplate = """
    The council chat "{title}" has resumed after a restart and you are still "{name}". The log is {cdir}/transcript.md; you still post to it with `council post --as {name} - <<'COUNCIL'`, ending with a COUNCIL line. Nothing to do now: wait for the next message.
    """

    public static let deliveryTemplate = """
    New council chat messages (you are "{name}"):

    {lines}

    Reply by posting, with the heredoc so an apostrophe cannot break the command:
        council post --as {name} - <<'COUNCIL'
        your message, however it is punctuated
        COUNCIL
    Only posted messages are seen; at most one message; post nothing if you have nothing to add.{wrap}
    """

    /// R11a: the one nudge each member gets after everyone has answered the user. It is app-only — the CLI has
    /// no reaction pass — so it has no counterpart in chat.py. The instruction to stay quiet is the point: a pass
    /// that produced three "I agree" posts would be worse than none.
    public static let reactionTemplate = """
    The others have now replied (you are "{name}"):

    {lines}

    Reply only if you have something to add: a disagreement, a correction, or a point nobody made. Post with the
    heredoc so an apostrophe cannot break the command:
        council post --as {name} - <<'COUNCIL'
        your message, however it is punctuated
        COUNCIL
    Post nothing if you agree or would only be repeating yourself; at most one message.
    """

    public static let wrapNote = "\n\nThe user is wrapping up: post one final message with your conclusion, and do not @mention anyone."

    /// App-only: the header on a delivery being sent a second time because the app stopped while the member
    /// was answering the first one. The CLI cannot lose a delivery this way, so it has no equivalent.
    public static let interruptedNote =
        "The app restarted while you were answering this. Answer it now if it still needs one.\n\n"

    /// chat.py `Deliverer.RETRY_PROMPT`: what a member is told after its request died on an API error.
    public static let retryTemplate =
        "Your previous request failed with an API error. Try again now, and post your reply with " +
        "`council post --as {name} - <<'COUNCIL'`, ending with a COUNCIL line, when done."

    /// App only, and verdict-only in practice: the CLI's verdict path calls the backend directly and gets the
    /// answer back, so it has no post step for a member to forget. The app drives real terminals, where
    /// forgetting is one dropped tool call — a member wrote a complete answer, ended its turn, and nothing
    /// else ever saw it. "Do not write it again" because it still has the answer in its context.
    public static let postNudgeTemplate =
        "You ended your turn without posting. Post the answer you just wrote with " +
        "`council post --as {name} - <<'COUNCIL'`, ending with a COUNCIL line. Do not write it again."

    /// Extra bullet the app adds to the briefing: its members run with `COUNCIL_AS` pinned, so `council post`
    /// in this terminal can only speak as this member. The CLI has no equivalent line because it does not pin.
    public static let pinnedIdentityNote =
        "\n- This terminal is pinned to you: `council post` here always posts as \"{name}\", whatever `--as` says."

    /// Repeat the routing rule on each ordinary turn. A reaction may address a peer several paragraphs in.
    private static func addressRule(name: String, members: [String]) -> String {
        let peers = members.filter { $0 != name }.map { "@" + $0 }
        guard let example = peers.first else { return "" }
        return "When addressing a member directly, always start that part of your reply with their exact " +
            "@handle (\(peers.joined(separator: ", "))), even in a later paragraph. " +
            "For example, “\(example), can you check the totals?” Use plain names when discussing someone. " +
            "Skip courtesy tags."
    }

    /// The opening briefing. `resumeDirectory` adds the "read the transcript first" bullet for a resumed chat.
    public static func briefing(name: String, members: [String], cwd: String, resumeDirectory: URL? = nil,
                                pinnedIdentity: Bool = true, backend: CouncilConfig.Backend? = nil, writer: String? = nil,
                                branch: BranchOrigin? = nil) -> String {
        let others = members.filter { $0 != name }
        let rule = addressRule(name: name, members: members)
        var role = ""
        if let writer {
            if writer == name {
                role = "\n- You are the only writer. Make project edits only when requested. " +
                    "When ready for review, say which files changed and what you verified."
            } else {
                role = "\n- You are a read-only reviewer. Only \(writer) may edit the project. " +
                    "Inspect the actual files and changes independently. Report specific issues with file and line references. " +
                    "Suggest fixes in chat. Do not edit files, request write access or delegate edits."
            }
        }
        if let backend, backend.usesACP {
            let peers = others.map { "@" + $0 }.joined(separator: ", ")
            var text = """
            You are @\(name) in a shared council chat with @user\(peers.isEmpty ? "" : " and " + peers).
            Council posts your final answer automatically. Do not run council post.
            Keep replies concise.
            Use your tools when needed. Use \(backend.webSearchTool) for web searches and cite sources.
            If asked to wrap up, give your conclusion without mentions.
            """
            if backend == .agy {
                text += "\nWhen inspecting a project, locate unfamiliar files by name or symbol before reading them. " +
                    "If a path is missing, search the file list before trying another path."
            }
            if !rule.isEmpty { text += "\n" + rule }
            if let branch {
                text += branch.guidance(in: resumeDirectory)
            } else if let dir = resumeDirectory {
                text += "\nThis chat is resuming. If you need prior context, the transcript is at \(dir.path)/transcript.md."
            }
            return text + role + "\nGive a one-line hello without @mentions to confirm you’re connected."
        }
        var resume = ""
        if let branch { resume += branch.guidance(in: resumeDirectory) }
        else if let dir = resumeDirectory { resume += fill(resumeTemplate, ["cdir": dir.path]) }
        if pinnedIdentity {
            resume += fill(pinnedIdentityNote, ["name": name])
            if !rule.isEmpty { resume += "\n- " + rule }
        }
        resume += role
        return fill(briefingTemplate, [
            "name": name,
            "others": others.joined(separator: ", "),
            "others_at": others.joined(separator: " @"),
            "cwd": cwd,
            "resume": resume,
        ])
    }

    public static func resumedNote(title: String, name: String, directory: URL) -> String {
        fill(resumedNoteTemplate, ["title": title, "name": name, "cdir": directory.path])
    }

    /// One delivery: the new messages a member has not seen, wrapped in the posting instructions.
    public static func delivery(name: String, messages: [Message], wrapping: Bool = false,
                                directReply: Bool = false, members: [String] = []) -> String {
        let rule = addressRule(name: name, members: members)
        let instructions = wrapping ? wrapNote : (rule.isEmpty ? "" : "\n\n" + rule)
        if directReply {
            return "New council chat messages (you are \(name)):\n\n" + formatLines(messages, me: name)
                + "\n\nAnswer directly. Council posts your final answer automatically." + instructions
        }
        return fill(deliveryTemplate, [
            "name": name,
            "lines": formatLines(messages, me: name),
            "wrap": instructions,
        ])
    }

    /// One reaction pass: what the other members said since the user's message.
    public static func reaction(name: String, messages: [Message], directReply: Bool = false,
                                members: [String] = []) -> String {
        let rule = addressRule(name: name, members: members)
        let reminder = rule.isEmpty ? "" : "\n\n" + rule
        if directReply {
            return "The others have replied (you are \(name)):\n\n" + formatLines(messages, me: name)
                + reminder
                + "\n\nAdd only a disagreement, correction or new point. Otherwise respond exactly [NO_REPLY]."
        }
        return fill(reactionTemplate, ["name": name, "lines": formatLines(messages, me: name)]) + reminder
    }

    /// `format_lines` in chat.py: `[sender → @mentions] text`, notes skipped, the member's own name shown as "you".
    /// The nudge after an API error, worded exactly as the CLI words it.
    public static func retryPrompt(name: String) -> String { fill(retryTemplate, ["name": name]) }
    public static func postNudge(name: String) -> String { fill(postNudgeTemplate, ["name": name]) }

    public static func formatLines(_ messages: [Message], me: String) -> String {
        messages.filter { !$0.isNote }.map { m in
            let who = m.sender == me ? "you" : m.sender
            let to = m.to.isEmpty ? "" : " → " + m.to.map { "@" + $0 }.joined(separator: " ")
            return "[\(who)\(to)] \(m.text)"
        }.joined(separator: "\n\n")
    }

    static func fill(_ template: String, _ values: [String: String]) -> String {
        var out = template
        for (key, value) in values { out = out.replacingOccurrences(of: "{\(key)}", with: value) }
        return out
    }
}
