import SwiftUI

/// 版本更新说明。
///
/// 升级后首次打开应用时自动出现一次，关闭后不再重复弹出，
/// 直到下一个版本发布。
struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss

    let note: ReleaseNote
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header

                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(note.highlights) { item in
                            highlightRow(item)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .navigationTitle("更新内容")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button {
                    onDismiss()
                    dismiss()
                } label: {
                    Text("开始使用")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.wlocAccent)
                .foregroundStyle(.wlocOnAccent)
                .controlSize(.large)
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
                .background(.bar)
            }
        }
        .interactiveDismissDisabled()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("xixi " + note.version)
                .font(.largeTitle.bold())

            Text("版本 " + note.version + " · 构建 " + note.build)
                .font(.footnote)
                .foregroundStyle(.secondary)

            Text(note.summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }

    private func highlightRow(_ item: ReleaseNote.Highlight) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: item.symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.wlocAccentDeep)
                .frame(width: 30, height: 28)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))

                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
