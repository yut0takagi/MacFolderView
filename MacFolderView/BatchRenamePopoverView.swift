import SwiftUI

struct BatchRenamePopoverView: View {
    @ObservedObject var viewModel: FolderViewModel
    @State private var prefix = ""
    @State private var suffix = ""
    @State private var startNumber = 1
    @State private var digitCount = 3
    @FocusState private var isPrefixFocused: Bool

    private var targets: [FileItem] {
        viewModel.batchRenameTargets()
    }

    private var pattern: BatchRenamePattern {
        var p = BatchRenamePattern()
        p.prefix = prefix
        p.suffix = suffix
        p.startNumber = startNumber
        p.digitCount = digitCount
        return p
    }

    private var previewPairs: [(from: URL, to: URL)] {
        let urls = targets.map(\.url)
        return pattern.apply(to: urls, existingNames: viewModel.existingNamesExcluding(urls))
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.3)
                .onTapGesture { viewModel.showBatchRename = false }

            VStack(alignment: .leading, spacing: 12) {
                Text("一括リネーム (\(targets.count)件)")
                    .font(.system(size: 14, weight: .semibold))

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("接頭辞").font(.system(size: 11)).foregroundStyle(.secondary)
                        TextField("Photo_", text: $prefix)
                            .textFieldStyle(.roundedBorder)
                            .focused($isPrefixFocused)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("接尾辞").font(.system(size: 11)).foregroundStyle(.secondary)
                        TextField("_final", text: $suffix)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("開始番号").font(.system(size: 11)).foregroundStyle(.secondary)
                        TextField("1", value: $startNumber, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("桁数").font(.system(size: 11)).foregroundStyle(.secondary)
                        TextField("3", value: $digitCount, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                    }
                }

                Divider()

                Text("プレビュー").font(.system(size: 11)).foregroundStyle(.secondary)

                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(previewPairs.enumerated()), id: \.offset) { _, pair in
                            HStack(spacing: 6) {
                                Text(pair.from.lastPathComponent)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.tertiary)
                                Text(pair.to.lastPathComponent)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .frame(maxHeight: 160)

                HStack {
                    Spacer()
                    Button("キャンセル") { viewModel.showBatchRename = false }
                        .keyboardShortcut(.escape, modifiers: [])
                    Button("リネーム") {
                        viewModel.performBatchRename(pattern)
                    }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .buttonStyle(.borderedProminent)
                    .disabled(digitCount < 1 || digitCount > 10 || targets.count < 2)
                }
            }
            .padding(16)
            .frame(width: 360)
            .background(.ultraThickMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.2), radius: 20, y: 10)
        }
        .onAppear { isPrefixFocused = true }
    }
}
