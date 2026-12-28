import SwiftUI
import CouncilCore

/// Diagnostics window (menu: Council ▸ Environment…): the resolved folder, tool paths and configured members.
struct EnvironmentWindow: View {
    @Environment(AppEnvironment.self) private var env

    var body: some View {
        EnvironmentDetails(root: env.paths?.root.path, loginShell: env.shell?.source == .loginShell,
                           tools: env.toolLocations, members: env.config?.orderedMembers ?? [])
    }
}

struct EnvironmentDetails: View {
    let root: String?
    let loginShell: Bool
    let tools: [String: URL?]
    let members: [CouncilConfig.Member]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SheetStyle.sectionGap) {
                SheetHeading(title: "Environment")
                    .padding(.horizontal, SheetStyle.inset)
                SheetGroup {
                    value("Council folder", root)
                    value("PATH source", loginShell ? "Login shell" : "Fallback")
                }
                SheetGroup(title: "Tools") {
                    ForEach(AppEnvironment.tools, id: \.self) { tool in
                        value(tool, (tools[tool] ?? nil)?.path)
                    }
                }
                SheetGroup(title: "Members in council.toml") {
                    ForEach(members) { member in
                        HStack(spacing: 12) {
                            Avatar(label: member.label, color: Palette.mutedIcon, size: 28,
                                   image: AvatarCatalog.imageName(member: member.name, backend: member.backendName,
                                                                 model: member.model))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: member.label)
                                Text(verbatim: "@\(member.name) · \(member.backendName)")
                                    .font(Typography.callout).foregroundStyle(SheetStyle.detail)
                            }
                            Spacer(minLength: 0)
                            VStack(alignment: .trailing, spacing: 3) {
                                if !member.model.isEmpty {
                                    Text(verbatim: member.model).foregroundStyle(SheetStyle.detail)
                                }
                                if !member.isAvailable {
                                    Text("Unavailable").foregroundStyle(SheetStyle.warning)
                                }
                            }
                            .font(Typography.body).multilineTextAlignment(.trailing)
                        }
                        .textSelection(.enabled)
                        .sheetRow()
                    }
                }
            }
            .padding(SheetStyle.margin)
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 560, minHeight: 380)
        .sheetSurface()
    }

    private func value(_ name: String, _ value: String?) -> some View {
        HStack(spacing: 16) {
            Text(verbatim: name).fixedSize()
            Spacer(minLength: 0)
            Text(verbatim: value ?? "Not found")
                .font(Typography.body)
                .foregroundStyle(value == nil ? SheetStyle.warning : SheetStyle.detail)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .sheetRow()
    }
}
