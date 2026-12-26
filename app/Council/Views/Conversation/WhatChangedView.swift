import SwiftUI
import CouncilCore

struct WhatChangedView: View {
    let vm: SessionViewModel

    var body: some View {
        let questions = Discussion.questions(in: vm.messages)
        let selected = vm.selectedQuestion.flatMap { questions.contains($0) ? $0 : nil } ?? questions.last
        if let index = selected,
           let discussion = Discussion(messages: vm.messages, question: index,
                                       members: vm.baseAgents.map(\.name), checks: vm.checks.records,
                                       greetings: vm.greetings) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    questionHeader(index, questions: questions)
                    ForEach(discussion.voices) { voice in
                        PositionView(vm: vm, voice: voice, discussion: discussion)
                    }
                }
                .councilReadingWidth()
                .padding(.bottom, 12)
            }
            .id(index)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "arrow.left.arrow.right").font(.system(size: 22)).foregroundStyle(Palette.accent)
                Text("No questions yet").font(Typography.title2)
                Text("Ask the council a question to compare the first answers with later updates.")
                    .font(Typography.body).multilineTextAlignment(.center).foregroundStyle(Palette.secondaryText)
                    .frame(maxWidth: 320)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func questionHeader(_ index: Int, questions: [Int]) -> some View {
        let number = questions.firstIndex(of: index) ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(questions.reversed(), id: \.self) { i in
                        if vm.messages.indices.contains(i) {
                            Button {
                                vm.selectedQuestion = i
                            } label: {
                                let title = String(vm.messages[i].text.prefix(90))
                                if i == index { Label(title, systemImage: "checkmark") } else { Text(title) }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("Question \(number + 1) of \(questions.count)")
                        Image(systemName: "chevron.down").font(.system(size: 10))
                    }
                    .foregroundStyle(Palette.secondaryText).font(Typography.calloutMedium)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                Spacer()
                Button { vm.jump(to: index) } label: { Image(systemName: "arrow.up.left") }
                    .buttonStyle(QuietButtonStyle()).help("Show question in conversation")
                    .accessibilityLabel("Show question in conversation")
                Button { vm.toggleBookmark(index) } label: {
                    Image(systemName: vm.isBookmarked(index) ? "bookmark.fill" : "bookmark")
                }
                .buttonStyle(QuietButtonStyle(active: vm.isBookmarked(index)))
                .help("Bookmark question")
                .accessibilityLabel(vm.isBookmarked(index) ? "Remove bookmark" : "Bookmark question")
            }
            Text(vm.messages.indices.contains(index) ? vm.messages[index].text : "")
                .font(Typography.font(18, .semibold)).foregroundStyle(Palette.ink)
                .lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 4)
    }
}

private struct PositionView: View {
    let vm: SessionViewModel
    let voice: Discussion.Voice
    let discussion: Discussion
    @State private var expanded = false

    private var latest: Int? {
        if let explicit = voice.update?.position?.index { return explicit }
        return voice.latest == voice.first ? nil : voice.latest
    }

    private var marked: (position: CrossCheck.Position, explanation: String)? {
        guard let reply = voice.update?.position?.resolve(in: vm.messages) else { return nil }
        return CrossCheck.Position.read(reply.text)
    }

    private var status: String {
        if let marked { return marked.position.rawValue }
        if voice.first == nil { return "No reply" }
        return latest == nil ? "First answer" : "Later reply"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                ReviewAuthor(vm: vm, name: voice.id)
                Spacer(minLength: 4)
                if marked?.position == .revised {
                    Circle().fill(Palette.gold).frame(width: 6, height: 6).accessibilityHidden(true)
                }
                Text(status).font(Typography.calloutMedium)
                    .foregroundStyle(marked?.position == .revised ? Palette.ink : Palette.secondaryText)
            }
            if let first = voice.first, vm.messages.indices.contains(first) {
                position("Initially", index: first, text: vm.messages[first].text)
                if let latest, vm.messages.indices.contains(latest) {
                    let text = marked?.explanation ?? vm.messages[latest].text
                    position(marked == nil ? "Latest reply" : "Now", index: latest,
                             text: text.isEmpty ? vm.messages[latest].text : text)
                }
                actions(first)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(Palette.bubble, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Palette.bubbleEdge).allowsHitTesting(false)
        }
    }

    private func position(_ label: String, index: Int, text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { vm.jump(to: index) } label: {
                HStack(spacing: 5) {
                    Text(label)
                    Image(systemName: "arrow.up.left").font(.system(size: 10))
                }
                .font(Typography.calloutMedium)
            }
            .buttonStyle(.plain).foregroundStyle(Palette.faintText).help("Show the original message")
            if expanded {
                MessageMarkdown(text: text, members: vm.config?.order ?? [], onMention: { vm.toggleTerminal(for: $0) })
            } else {
                Text(Self.preview(text)).font(Typography.font(14)).foregroundStyle(Palette.prose)
                    .lineSpacing(4).lineLimit(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Keep links and emphasis legible without laying out an entire long answer for four lines.
    private static func preview(_ text: String) -> AttributedString {
        let excerpt = String(text.prefix(900))
        return (try? AttributedString(markdown: excerpt, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(excerpt)
    }

    private func actions(_ first: Int) -> some View {
        let otherReplies = discussion.voices.filter { $0.id != voice.id }.compactMap(\.latest)
        let check = voice.update ?? voice.review
        let pending = vm.checks.pending.first { $0.source.index == first || $0.source.index == voice.latest }
        return HStack(spacing: 10) {
            Button { expanded.toggle() } label: {
                Text(expanded ? "Show less" : "Full text")
            }
            if let pending {
                Button("In progress") { vm.inspect(pending) }
            } else if let check {
                Button(check.method == .reflection ? "Reconsideration" : "See evidence") { vm.inspect(check) }
            } else if !otherReplies.isEmpty {
                Button("Ask to revisit") { vm.revisit(first, after: otherReplies) }
                    .help("Ask \(vm.displayName(voice.id)) to revisit this answer after reading the other members’ replies")
            }
            Spacer(minLength: 0)
            Button { vm.crossCheck(latest ?? first) } label: { Image(systemName: "viewfinder") }
                .buttonStyle(QuietButtonStyle()).accessibilityLabel("Cross-check").help("Cross-check this answer")
            Button { vm.saveDecision(latest ?? first) } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(QuietButtonStyle()).accessibilityLabel("Save decision").help("Save a project decision")
        }
        .buttonStyle(.plain).font(Typography.calloutMedium).foregroundStyle(Palette.accent)
    }
}
