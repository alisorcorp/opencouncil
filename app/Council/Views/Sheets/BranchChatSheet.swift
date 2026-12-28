import SwiftUI
import CouncilCore

extension BranchPoint {
    @MainActor
    init?(vm: SessionViewModel, index: Int) {
        self.init(source: vm.summary, messages: vm.messages, index: index)
    }
}

struct BranchChatSheet: View {
    let point: BranchPoint
    let sessions: SessionsModel
    let writer: String?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var available: [CouncilConfig.Member] = []
    @State private var additions = Set<String>()
    @State private var rosterError: String?
    @State private var creating = false
    @State private var error: String?

    init(point: BranchPoint, sessions: SessionsModel, writer: String?) {
        self.point = point
        self.sessions = sessions
        self.writer = writer
        _name = State(initialValue: "\(point.source.displayTitle) · Branch \(point.messageCount)")
    }

    var body: some View {
        SheetForm(title: "Branch from here",
                  detail: "Everyone gets the conversation through this message. The original chat stays unchanged.",
                  width: 620, error: error) {
            SheetGroup {
                preview
                SheetNameField(label: "Branch name", prompt: "Name this branch", text: $name)
                    .disabled(creating)
                currentMembers
            }
            if let rosterError {
                Text(rosterError).font(Typography.body).foregroundStyle(SheetStyle.detail)
                    .padding(.horizontal, SheetStyle.inset)
            } else if !available.isEmpty {
                SheetGroup(title: "Add members", detail: writer.map {
                    "Only @\($0) can edit. New members join as reviewers."
                }, trailing: additions.isEmpty ? nil : "\(additions.count) selected") {
                    MemberChoices(members: available, selected: $additions, adding: true)
                        .disabled(creating)
                }
            }
        } actions: {
            SheetActions(title: "Create branch", summary: "Members start when you send.", busy: creating,
                         disabled: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, action: create)
        }
        .onAppear {
            do {
                let roster = try CouncilConfig.load(from: sessions.paths.configFile)
                available = point.availableAdditions(in: roster)
            } catch {
                rosterError = "Can’t load additional members from council.toml. You can still branch with the current group."
            }
        }
        .interactiveDismissDisabled(creating)
    }

    private var currentMembers: some View {
        let current = point.source.memberOrder
        let labels = current.map { point.source.memberLabels[$0] ?? $0 }.joined(separator: ", ")
        return HStack(spacing: 10) {
            HStack(spacing: -5) {
                ForEach(current.prefix(5), id: \.self) { name in
                    Avatar(label: point.source.memberLabels[name] ?? name, color: Palette.mutedIcon, size: 23,
                           image: AvatarCatalog.imageName(member: name))
                        .overlay(Circle().stroke(SheetStyle.panel, lineWidth: 1.5))
                }
            }
            .accessibilityHidden(true)
            Text(verbatim: labels)
                .font(Typography.body).foregroundStyle(SheetStyle.detail)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .help(labels)
                .accessibilityLabel("Current members, \(labels)")
        }
        .sheetRow()
    }

    private var preview: some View {
        let message = point.message
        let sender = message.isFromUser ? "You" : point.source.memberLabels[message.sender] ?? message.sender
        return HStack(spacing: 12) {
            VStack(spacing: 0) {
                Circle().strokeBorder(lineWidth: 1.5).frame(width: 9, height: 9)
                Rectangle().frame(width: 1)
            }
            .padding(.top, 4).padding(.bottom, 3)
            .foregroundStyle(Palette.accent).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(point.source.displayTitle).lineLimit(1)
                    Spacer(minLength: 2)
                    Text("Message \(point.messageCount)").fixedSize()
                }
                .font(Typography.body).foregroundStyle(SheetStyle.detail)
                Text(sender).font(Typography.font(14, .medium)).lineLimit(1)
                Text(verbatim: String(message.text.prefix(500)))
                    .foregroundStyle(Palette.prose).lineSpacing(3)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, SheetStyle.inset).padding(.vertical, 20)
    }

    private func create() {
        guard !creating else { return }
        creating = true
        error = nil
        Task { [name, point, additions, paths = sessions.paths] in
            do {
                let directory = try await Task.detached(priority: .userInitiated) {
                    try point.create(title: name, in: paths, adding: additions)
                }.value
                dismiss()
                if sessions.selectedID == point.source.id {
                    await sessions.select(newSessionAt: directory)
                } else {
                    await sessions.refresh()
                }
            } catch {
                creating = false
                self.error = error.localizedDescription
            }
        }
    }
}

/// Also usable in a session menu. Deleting the parent leaves a readable breadcrumb.
struct BranchOriginLink: View {
    let origin: BranchOrigin
    let sessions: SessionsModel

    var body: some View {
        let parent = origin.parent(in: sessions.sessions)
        let title = parent?.displayTitle ?? origin.parentTitle
        Button {
            if let parent { sessions.selectedID = parent.id }
        } label: {
            Label("From \(title)", systemImage: "arrow.triangle.branch")
                .font(Typography.calloutMedium)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.accent)
        .disabled(parent == nil)
        .help(parent == nil ? "The original chat is unavailable" : "Open \(title) · Branched at message \(origin.messageCount)")
        .accessibilityLabel("Branched from \(title) at message \(origin.messageCount)")
    }
}
