import SwiftUI
import CouncilCore

/// The member's words and the cited turns are separate. Never turn an arbitrary
/// URL in model output into a command to jump to or act on a chat.
struct DiscussionAnswer<Original: View>: View {
    let vm: SessionViewModel
    let request: CrossCheck
    let message: Message
    let index: Int
    @ViewBuilder let original: () -> Original
    @State private var showOriginal = false
    private var expanded: Bool { vm.expandedReports.contains(request.id) }

    private func toggleDetails() {
        if expanded {
            showOriginal = false
            vm.expandedReports.remove(request.id)
        } else {
            vm.expandedReports.insert(request.id)
        }
    }

    var body: some View {
        let report = DiscussionReport(text: message.text, request: request, messages: vm.messages)
        let summary = request.method == .summary
        let title = summary ? request.method.title : "Challenge to the consensus"
        VStack(alignment: .leading, spacing: 9) {
            Button(action: toggleDetails) {
                HStack(spacing: 7) {
                    Image(systemName: summary ? "text.alignleft" : "exclamationmark.bubble")
                        .foregroundStyle(Palette.accent)
                    Text(title).font(Typography.title3)
                    Spacer(minLength: 0)
                    if !report.points.isEmpty {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.secondaryText)
                    }
                }
                .foregroundStyle(Palette.ink).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(report.points.isEmpty)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if showOriginal || report.points.isEmpty {
                original()
            } else {
                let count = expanded ? report.points.count : 1
                ForEach(0..<count, id: \.self) { i in
                    let point = report.points[i]
                    if expanded && !point.title.isEmpty && (i == 0 || report.points[i - 1].title != point.title) {
                        Text(point.title).font(Typography.calloutSemibold).foregroundStyle(Palette.secondaryText)
                            .padding(.top, 3)
                    }
                    pointView(point)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { controls(report, summary: summary) }.fixedSize()
                VStack(alignment: .leading, spacing: 6) { controls(report, summary: summary) }
            }
            .padding(.top, 2).buttonStyle(.plain)
            .font(Typography.calloutMedium).foregroundStyle(Palette.accent)
        }
    }

    @ViewBuilder private func controls(_ report: DiscussionReport, summary: Bool) -> some View {
        if !report.points.isEmpty {
            Button(expanded ? "Show less" : "Show details", action: toggleDetails)
            if expanded {
                Button(showOriginal ? "Show linked view" : "Original reply") { showOriginal.toggle() }
            }
        }
        if summary {
            Button { vm.saveSummaryDecision(report, at: index) } label: {
                Label("Save decision", systemImage: "checkmark.seal")
            }
        }
    }

    private func pointView(_ point: DiscussionReport.Point) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            MessageMarkdown(text: point.text, members: vm.config?.order ?? [], onMention: { name in
                if vm.baseAgents.contains(where: { $0.name == name }) { vm.toggleTerminal(for: name) }
            })
            .foregroundStyle(Palette.prose)
            if !point.references.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { sources(point) }.fixedSize()
                    VStack(alignment: .leading, spacing: 5) { sources(point) }
                }
                .buttonStyle(.plain).font(Typography.calloutMedium)
                .foregroundStyle(Palette.accent)
            }
            if point.missingReference {
                Text(point.references.isEmpty ? "No matching message cited" : "Some citations could not be matched")
                    .font(Typography.callout).foregroundStyle(Palette.faintText)
            }
        }
    }

    @ViewBuilder private func sources(_ point: DiscussionReport.Point) -> some View {
        ForEach(point.references, id: \.index) { ref in
            if let source = ref.resolve(in: vm.messages) {
                Button {
                    guard ref.resolve(in: vm.messages) != nil else { return }
                    vm.jump(to: ref.index)
                } label: {
                    HStack(spacing: 3) {
                        Text("\(vm.displayName(ref.sender)) · \(ref.index + 1)").lineLimit(1)
                        Image(systemName: "arrow.up.left").font(.system(size: 9))
                    }
                }.help(source.momentExcerpt)
            }
        }
    }
}
