import SwiftUI
import CouncilCore

struct UsageButton: View {
    let vm: SessionViewModel
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: { Image(systemName: "chart.bar") }
            .buttonStyle(QuietButtonStyle(active: showing))
            .accessibilityLabel("Chat usage")
            .accessibilityValue(showing ? "Open" : "Closed")
            .help("Show reported tokens and cost by member")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                UsageView(vm: vm).id(vm.summary.id)
            }
    }
}

struct UsageView: View {
    let vm: SessionViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var usage: ChatUsage?
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Chat usage").font(Typography.title2)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(QuietButtonStyle(size: 22))
                    .accessibilityLabel("Close usage")
            }
            if let usage {
                let total = usage.total
                if total.tokens == nil && total.costs.isEmpty && usage.members.values.allSatisfy({ $0.context == nil }) {
                    Text("No usage reports yet. Counts appear after members finish a turn and report usage. Earlier turns without reports are excluded.")
                        .font(Typography.body).foregroundStyle(Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    summary(total, priced: usage.members.values.filter { !$0.costs.isEmpty }.count)
                    Divider()
                    ViewThatFits(in: .vertical) {
                        rows(usage).fixedSize(horizontal: false, vertical: true)
                        ScrollView { rows(usage) }
                    }
                    .frame(maxHeight: 282)
                    Divider()
                    Text("Totals cover reported activity in this chat, including setup and cached input. A dash means no price was reported.")
                        .font(Typography.callout).foregroundStyle(Palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                    .accessibilityLabel("Loading usage")
            }
        }
        .foregroundStyle(Palette.ink)
        .padding(18).frame(width: 386)
        .onReceive(NotificationCenter.default.publisher(for: UsageRecorder.didChange)) { note in
            if note.object as? URL == vm.summary.directory { revision += 1 }
        }
        .task(id: revision) {
            let snapshot = await UsageRecorder.snapshot(from: vm.summary.directory)
            if !Task.isCancelled { usage = snapshot }
        }
    }

    private func summary(_ total: ChatUsage.Member, priced: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Reported tokens").font(Typography.calloutMedium).foregroundStyle(Palette.secondaryText)
                Text(total.tokens?.total.formatted() ?? "Unavailable").font(Typography.tabular(21, .semibold))
                if let tokens = total.tokens { detail(tokens) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                Text("Reported cost").font(Typography.calloutMedium).foregroundStyle(Palette.secondaryText)
                Text(price(total) ?? "Unavailable").font(Typography.tabular(16, .medium))
                    .multilineTextAlignment(.trailing)
                if priced > 0 {
                    Text("\(priced) of \(vm.baseAgents.count) members").font(Typography.callout)
                        .foregroundStyle(Palette.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func rows(_ usage: ChatUsage) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(vm.baseAgents) { member in
                let record = usage.members[member.name]
                HStack(alignment: .top, spacing: 10) {
                    Avatar(label: member.label, color: Palette.member(member.colorIndex), size: 26, image: member.avatar)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(member.label).font(Typography.headline).lineLimit(1).help(member.label)
                        if let counts = record?.tokens {
                            detail(counts)
                        } else {
                            Text("No tokens reported").font(Typography.callout).foregroundStyle(Palette.secondaryText)
                        }
                        if let context = record?.context {
                            Text("Last context · \(context.used.formatted()) of \(context.size.formatted())")
                                .font(Typography.tabular(11)).foregroundStyle(Palette.secondaryText)
                        }
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 3) {
                        if let counts = record?.tokens {
                            Text("\(counts.total.formatted()) tokens").font(Typography.tabular(13, .medium))
                        }
                        let cost = price(record)
                        Text(cost ?? "—").font(Typography.tabular(12)).foregroundStyle(Palette.secondaryText)
                            .multilineTextAlignment(.trailing).accessibilityLabel(cost ?? "Cost unavailable")
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityHint(source(member.backend))
                .help(source(member.backend))
            }
        }
    }

    private func source(_ backend: String) -> String {
        switch backend {
        case "claude": "Usage from this member’s Claude Code session."
        case "codex": "Usage from this member’s Codex session."
        case "agy": "Antigravity reports token counts and context use. Check your Google AI Pro quota with agy usage."
        case "dsh": "DeepSeek Harness reports. Last context shows how full the context window was."
        default: "Usage reports are unavailable for this member."
        }
    }

    private func detail(_ counts: ChatUsage.Tokens) -> some View {
        Text("\(counts.input.formatted()) in · \(counts.output.formatted()) out")
            .font(Typography.tabular(12)).foregroundStyle(Palette.secondaryText)
            .accessibilityLabel("\(counts.input.formatted()) input, \(counts.output.formatted()) output")
    }

    private func price(_ record: ChatUsage.Member?) -> String? {
        guard let costs = record?.costs, !costs.isEmpty else { return nil }
        return costs.keys.sorted().compactMap { code -> String? in
            guard let value = costs[code] else { return nil }
            let number = value.formatted(.number.precision(.fractionLength(2...8)))
            return "\(code) \(value > 0 && value < 0.00000001 ? "<0.00000001" : number)"
        }.joined(separator: "\n")
    }
}
