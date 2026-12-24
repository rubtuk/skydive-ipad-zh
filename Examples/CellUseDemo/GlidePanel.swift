import SwiftUI
import CellUse

struct GlidePanel: View {
    let model: ProbeModel
    @State private var vision = false
    @State private var command = "向下滚动"
    @State private var key = ""
    @State private var confirm = false
    @FocusState private var editing: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("控制模式", selection: $vision) {
                Text("本地").tag(false)
                Text("OpenAI 视觉").tag(true)
            }.pickerStyle(.segmented)
            Text("要我做什么？").font(.title2.bold())
            TextField("输入或口述命令", text: $command, axis: .vertical)
                .lineLimit(1...4).focused($editing).textFieldStyle(.roundedBorder)
            if vision {
                SecureField("OpenAI API 密钥", text: $key)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .textFieldStyle(.roundedBorder).privacySensitive().focused($editing)
                Text("最多 3 个操作。每一步都会把你的命令和完整截图发送给 OpenAI，并产生 API 费用。仅用于非敏感测试画面，点按可能不准。")
            } else {
                HStack {
                    ForEach(["向下滚动", "点按 通用", "输入 Hello"], id: \.self) { sample in
                        Button(sample) { command = sample }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
                Text("可口述「向上滚动/向下滚动」、「点按」加唯一的可见标签，或「输入」加文本。输入最多接受 32 个可打印 ASCII 字符。本地模式下 Skydive 将屏幕图像保留在本机。")
            }
            Text("请先准备好目标应用。开始后在 4 秒内切换过去，回到此处即可停止。")
                .font(.callout.bold())
            if let run = model.agentRun {
                Text("\(run.report.runner.status.rawValue.capitalized) · 已接受 \(run.report.runner.acceptedInputCount) 次输入").bold()
                if let reason = run.report.runner.stopReason { Text(reason) }
                Text(model.glideStatus)
                Text("关闭此面板并重新连接以运行其他任务。")
            } else {
                Button {
                    editing = false
                    confirm = true
                } label: {
                    Label("开始任务", systemImage: "play.fill").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!model.canArmControlDemo || (vision ? key.isEmpty || command.isEmpty : GlideCommand.local(command) == nil && LabelAgent.label(command) == nil))
                if !model.canArmControlDemo { Text("返回手机设置进行连接。").foregroundStyle(.secondary) }
            }
        }
        .font(.subheadline)
        .padding().background(.indigo.opacity(0.07), in: RoundedRectangle(cornerRadius: 22))
        .confirmationDialog(vision ? "将截图发送给 OpenAI 并允许最多 3 个操作？" : "允许在下一个应用中执行一个操作？", isPresented: $confirm, titleVisibility: .visible) {
            Button("开始并切换应用") {
                model.armGlide(goal: command, key: vision ? key.trimmingCharacters(in: .whitespacesAndNewlines) : nil)
                key = ""
            }
        }
    }
}
