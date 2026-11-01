import SwiftUI

/// A notice inside Orc: a small card at the top right. Click it to open its app.
struct NoticeToast: View {
    let notice: OrcNotice
    var open: () -> Void
    var dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(notice.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                    if !notice.body.isEmpty {
                        Text(notice.body).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(4)
                    }
                    if let name = notice.appName, notice.title != name, notice.appID != nil {
                        Text(name).font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: dismiss) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: 300, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(WorkspaceChrome.menuColor))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.3), radius: 12, y: 5)
    }
}
