import SwiftUI

struct OnlineEditorSettings: View {
    let provider: OnlineEditor
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var model: String
    @State private var base: String
    @State private var newKey = ""
    @State private var error = ""
    private let hasKey: Bool

    init(provider: OnlineEditor, changed: @escaping () -> Void) {
        self.provider = provider
        self.changed = changed
        _model = State(initialValue: provider.modelID)
        _base = State(initialValue: provider.savedBase)
        hasKey = provider.hasKey
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(provider == .openai ? "OpenAI API 设置" : "\(provider.name) 文字剪辑助手").font(.headline)
            LabeledContent("模型 ID") {
                TextField(provider == .doubao ? "方舟模型 ID 或 ep- 接入点 ID" : "支持工具调用的模型 ID", text: $model)
                    .accessibilityLabel("模型 ID")
            }
            if provider == .qwen {
                LabeledContent("服务地址") { TextField("百炼兼容接口 Base URL", text: $base) }
            }
            LabeledContent("API 密钥") {
                SecureField(hasKey ? "已保存，留空沿用" : "输入服务商密钥", text: $newKey)
                    .accessibilityLabel("API 密钥")
            }
            if provider == .openai, let url = URL(string: "https://platform.openai.com/api-keys") {
                Link("管理 OpenAI API Key", destination: url)
            }
            Text("密钥保存在本机钥匙串。开始剪辑时，剪辑要求和工具读取的工程文字会发送给\(provider.name)。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                if hasKey {
                    Button("移除密钥", role: .destructive) {
                        save { try provider.disconnect() }
                    }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存配置") {
                    save { try provider.configure(model: model, base: base, newKey: newKey) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(22).frame(width: 420)
    }

    private func save(_ action: () throws -> Void) {
        do {
            try action()
            newKey = ""
            changed()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
