import SwiftUI

struct AdvancedConnectionSettingsView: View {
    @ObservedObject var store: UsageStore
    @State private var showingDiagnostics = false
    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            Label("高级", systemImage: "gearshape.2").font(.title2.weight(.semibold))
            GroupBox("Codex 连接") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("当前状态")
                        Spacer()
                        Text(store.connectionLabel).foregroundStyle(.secondary)
                    }
                    Text(store.codexExecutablePath.isEmpty ? "尚未检测到 Codex" : store.codexExecutablePath)
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Button("选择 Codex…") { store.chooseCodexExecutable() }
                        Button("自动检测") { store.useAutomaticallyDetectedExecutable() }
                    }.buttonStyle(.bordered)
                    Text("连接失败或安装位置改变时再调整；正常使用无需修改。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(8)
            }
            DisclosureGroup("诊断信息", isExpanded: $showingDiagnostics) {
                VStack(alignment: .leading, spacing: 9) {
                    if let agent = store.snapshot?.serverUserAgent {
                        Text(agent).font(.caption.monospaced()).textSelection(.enabled)
                    } else {
                        Text("尚无版本信息").font(.caption).foregroundStyle(.secondary)
                    }
                    if let error = store.errorMessage { Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
                    Link("查看官方 App Server 文档 ↗", destination: URL(string: "https://developers.openai.com/codex/app-server")!)
                        .font(.caption)
                }.padding(.top, 8)
            }.font(.caption)
        }.padding(20).frame(width: 490).fixedSize(horizontal: false, vertical: true)
        }.frame(width: 490, height: 350)
    }
}
