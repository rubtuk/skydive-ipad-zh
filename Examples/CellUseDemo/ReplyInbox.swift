// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
import AVKit
import ActivityKit
import SwiftUI
import UIKit

// Only explicit text replies belong here. Never save progress, input or diagnostics.
@MainActor @Observable final class ReplyInbox {
    static let shared = ReplyInbox()
    var path: [UUID] = []
    var presented = false
    private(set) var items: [SavedReply] = []
    private(set) var storageError = false
    private let file = URL.applicationSupportDirectory.appending(path:"Replies/history.json")
    private let storage = ReplyStorage()
    private var loaded = false
    private var saveTicket: UInt64 = 0

    init() { load() }

    func load() {
        guard !loaded else { return }
        do {
            items = try storage.load(from:file)
            loaded = true
            storageError = false
        } catch CocoaError.fileReadNoSuchFile { loaded = true }
        catch { storageError = true }
    }

    private func save(_ snapshot: [SavedReply]) {
        guard loaded else { return }
        saveTicket &+= 1
        let ticket = saveTicket
        storage.saveAsync(snapshot,to:file) { [weak self] ok in
            Task { @MainActor [weak self] in
                guard let self, self.saveTicket == ticket else { return }
                self.storageError = !ok
            }
        }
    }

    func open(_ id: UUID? = nil) {
        load()
        path = id.map { [$0] } ?? []
        presented = true
    }

    func receive(_ entry: SavedReply) {
        load()
        ReplyPipeline.receive(entry,into:&items,persist:{ save($0) })
    }

    func remove(_ offsets: IndexSet) {
        items.remove(atOffsets:offsets)
        save(items)
    }

    func clear() {
        items = []
        path = []
        saveTicket &+= 1
        do {
            try storage.clearSync(file:file)
        } catch { storageError = true; return }
        loaded = true
        storageError = false
    }

}

struct ReplyHistory: View {
    let live: GlideLive
    @Bindable var inbox: ReplyInbox
    @State private var confirmClear = false
    var body: some View {
        NavigationStack(path:$inbox.path) {
            List {
                if inbox.storageError { Text("无法访问已保存的回复。请解锁这台 \(deviceLabel) 后重试。") }
                ForEach(inbox.items) { item in
                    NavigationLink(value:item.id) {
                        VStack(alignment:.leading,spacing:6) {
                            Text(item.date,format:.dateTime.month().day().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                            Text(verbatim:item.note.preview.text).lineLimit(3).privacySensitive()
                        }.padding(.vertical,5)
                    }
                }.onDelete(perform:inbox.remove)
                if !inbox.items.isEmpty {
                    Section {} footer: { Text("最近 30 条回复保存在这台 \(deviceLabel) 上，直到你删除它们或退出登录。") }
                }
            }
            .overlay {
                if inbox.items.isEmpty && !inbox.storageError {
                    ContentUnavailableView("暂无回复",systemImage:"bubble.left.and.text.bubble.right",
                        description:Text("在会话中向 Skydive 提问，答案将显示在这里。"))
                }
            }
            .navigationTitle("回复记录")
            .toolbar {
                if !inbox.items.isEmpty {
                    ToolbarItem(placement:.topBarLeading) {
                        Button("全部删除",systemImage:"trash",role:.destructive) { confirmClear = true }
                    }
                }
            }
            .confirmationDialog("删除全部回复？",isPresented:$confirmClear,titleVisibility:.visible) {
                Button("删除全部回复",role:.destructive) { inbox.clear() }
            }
            .navigationDestination(for:UUID.self) { id in
                if let item = inbox.items.first(where:{ $0.id == id }) {
                    ScrollView {
                        VStack(alignment:.leading,spacing:18) {
                            Text(item.date,format:.dateTime.month().day().hour().minute()).font(.subheadline).foregroundStyle(.secondary)
                            Text(verbatim:item.note.text).textSelection(.enabled).privacySensitive().lineSpacing(4)
                            HStack(spacing:18) {
                                Button("复制",systemImage:"doc.on.doc") {
                                    UIPasteboard.general.setItems([["public.utf8-plain-text":item.note.text]],options:[.localOnly:true])
                                }
                                ShareLink(item:item.note.text)
                            }.buttonStyle(.bordered)
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(22)
                    }.navigationTitle("回复").navigationBarTitleDisplayMode(.inline)
                } else {
                    ContentUnavailableView("回复不可用",systemImage:"bubble.left")
                }
            }
        }
        .safeAreaInset(edge:.bottom) {
            HStack {
                if live.active {
                    if live.streaming { Button("暂停共享") { live.pause() } }
                    Button("停止会话",role:.destructive) { live.stop() }
                }
                Spacer()
                Button("完成") { inbox.presented = false }.bold()
            }.padding().background(.bar)
        }
    }
}

struct ReplyPreferences: View {
    @AppStorage("replies.private") private var hide = false
    @AppStorage("replies.retainInActivity") private var retain = false
    var body: some View {
        Section {
            Toggle("在实时活动中保留最近回复",isOn:$retain)
            Toggle("隐藏对话预览",isOn:$hide)
            if deviceLabel == "iPad" { CaptionPreference() }
            if !ActivityAuthorizationInfo().areActivitiesEnabled {
                Label("系统已关闭实时活动，可在回复记录中查看。",systemImage:"info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("会话提示")
        } footer: {
            VStack(alignment:.leading,spacing:6) {
                Text("开启后，锁定屏幕的实时活动会保留最近回复，暂停或结束时收起。横幅停留时间由系统决定。隐藏预览时只显示状态。")
                if deviceLabel == "iPad" {
                    Text(AVPictureInPictureController.isPictureInPictureSupported()
                         ? "共享时点「悬浮对话」，可在其他应用上方查看字幕。画中画可能出现在共享画面中，遮挡按钮时可拖动。"
                         : "此设备不支持画中画，可点对话气泡查看本次对话。")
                    Text("开启本机中文转写后，使用当前麦克风在 iPad 上识别语音，暂停或结束时清除转写。关闭时只显示服务端返回的内容。")
                }
            }
        }
    }
}
