import SwiftUI
import AVFoundation
import ImageIO
import CaptureCore

// MARK: ライブプレビュー

struct PreviewView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = NSColor.black.cgColor
        v.layer = layer
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: 操作結果の表示（フラッシュ・バッジ・音）

struct FeedbackOverlay: ViewModifier {
    @EnvironmentObject var store: SessionStore
    @State private var flash = 0.0
    @State private var shown: SessionStore.Feedback?

    func body(content: Content) -> some View {
        content
            .overlay(Color.white.opacity(flash).allowsHitTesting(false))
            .overlay(alignment: .top) {
                if let f = shown {
                    Text(f.text)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(color(f.kind).opacity(0.9), in: Capsule())
                        .padding(.top, 10)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: store.feedback) { f in
                guard let f else { return }
                if f.kind == .captured { flash = 0.85; withAnimation(.easeOut(duration: 0.35)) { flash = 0 } }
                withAnimation { shown = f }
                let id = f.id
                DispatchQueue.main.asyncAfter(deadline: .now() + (f.kind == .failed ? 4 : 1.4)) {
                    if shown?.id == id { withAnimation { shown = nil } }
                }
            }
    }

    private func color(_ k: SessionStore.Feedback.Kind) -> Color {
        switch k { case .captured: return .green; case .skipped: return .orange; case .retaken: return .gray; case .failed: return .red }
    }
}

extension View { func feedbackOverlay() -> some View { modifier(FeedbackOverlay()) } }

// MARK: サムネイル

struct Thumbnail: View {
    let url: URL?
    let entry: Entry
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                Rectangle().fill(isSkip ? Color.orange.opacity(0.8) : Color.gray.opacity(0.3))
                if let image { Image(nsImage: image).resizable().scaledToFit() }
                else { Image(systemName: isSkip ? "forward.fill" : "camera").font(.title) }
            }
            .frame(width: 160, height: 90)
            Text("#\(SessionState.seqString(entry.seq))\(isSkip ? " SKIP" : "")")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(isSkip ? .orange : .secondary)
        }
        .task(id: url) { image = url.flatMap { Self.load($0) } }
    }

    private var isSkip: Bool { if case .skip = entry { return true } else { return false } }

    static func load(_ url: URL, maxPixel: Int = 320) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }
}

// MARK: プレビュー（拡大表示）

struct SeqID: Identifiable { let seq: Int; var id: Int { seq } }

extension Entry {
    var isCapture: Bool { if case .capture = self { return true } else { return false } }
}

struct PreviewSheet: View {
    @EnvironmentObject var store: SessionStore
    @Environment(\.dismiss) private var dismiss
    let seq: Int
    let onDelete: () -> Void
    @State private var image: NSImage?

    private var entry: Entry? { store.state.entries.first { $0.seq == seq } }

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Color.black
                if let image { Image(nsImage: image).resizable().scaledToFit() } else { ProgressView() }
            }
            HStack {
                Text("#\(SessionState.seqString(seq))").font(.system(.body, design: .monospaced))
                Spacer()
                Button("削除…", role: .destructive, action: onDelete)
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(12)
        .frame(minWidth: 640, idealWidth: 960, minHeight: 420, idealHeight: 620)
        .task(id: seq) {
            image = entry.flatMap { store.url(for: $0) }.flatMap { Thumbnail.load($0, maxPixel: 3840) }
        }
        .onChange(of: entry) { if $0 == nil { dismiss() } }
    }
}

// MARK: メイン画面

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SessionStore
    @Environment(\.openWindow) private var openWindow
    @State private var showKeys = false
    @State private var previewSeq: Int?
    @State private var deleteSeq: Int?

    var body: some View {
        HSplitView {
            settingsPanel.frame(minWidth: 290, idealWidth: 300, maxWidth: 340)
            VStack(spacing: 0) {
                PreviewView(session: model.service.session)
                    .feedbackOverlay()
                    .frame(minHeight: 180, idealHeight: 260)
                thumbnails
                logView
            }.frame(minWidth: 480)
        }
        .frame(minWidth: 820, minHeight: 580)
        .safeAreaInset(edge: .bottom) {
            HStack { Text(model.statusText).lineLimit(1); Spacer() }
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.bar)
        }
        .sheet(isPresented: $showKeys) { KeyBindingSheet().environmentObject(model) }
        .sheet(item: Binding(get: { previewSeq.map(SeqID.init) }, set: { previewSeq = $0?.seq })) { id in
            PreviewSheet(seq: id.seq) { deleteSeq = id.seq }.environmentObject(store)
        }
        .confirmationDialog(
            deleteSeq.map { "#\(SessionState.seqString($0)) を削除しますか？" } ?? "",
            isPresented: Binding(get: { deleteSeq != nil }, set: { if !$0 { deleteSeq = nil } }),
            titleVisibility: .visible
        ) {
            Button("削除", role: .destructive) {
                if let seq = deleteSeq { store.delete(seq: seq) }
                if deleteSeq == previewSeq { previewSeq = nil }
                deleteSeq = nil
            }
            Button("キャンセル", role: .cancel) { deleteSeq = nil }
        } message: { Text("PNG ファイルも削除します。元に戻せません。") }
        .alert("カメラ権限が必要です", isPresented: $model.cameraDenied) {
            Button("システム設定を開く") { DeviceAccess.openSystemSettings() }
            Button("閉じる", role: .cancel) {}
        } message: { Text("システム設定 → プライバシーとセキュリティ → カメラ で許可してから再起動してください。") }
    }

    private var settingsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                GroupBox("入力デバイス") {
                    VStack(alignment: .leading) {
                        Picker("", selection: $model.deviceID) {
                            ForEach(model.devices) { Text($0.name).tag($0.id) }
                        }.labelsHidden().disabled(store.isActive)
                        Button("デバイス一覧を更新") { model.refreshDevices() }.disabled(store.isActive)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("キャプチャ設定") {
                    VStack(alignment: .leading) {
                        Picker("形式", selection: $model.formatIndex) {
                            ForEach(model.formats) { Text($0.label).tag(Optional($0.index)) }
                        }
                        Picker("fps", selection: $model.fps) {
                            ForEach(model.fpsChoices, id: \.self) { Text(FormatOption.fpsLabel($0)).tag($0) }
                        }
                        Stepper("予定枚数: \(store.expected == 0 ? "無制限" : "\(store.expected)")",
                                value: Binding(get: { store.expected }, set: { model.setExpected($0) }), in: 0...999)
                    }.disabled(store.isActive)
                }
                GroupBox("出力先") {
                    VStack(alignment: .leading) {
                        Text(model.baseDirectory.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        Button("フォルダを選択…") { model.chooseDirectory() }.disabled(store.isActive)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("セッション") {
                    VStack(alignment: .leading) {
                        HStack {
                            Button("▶ 開始") { model.startSession() }.disabled(store.isActive)
                            Button("■ 終了") { model.endSession() }.disabled(!store.isActive)
                        }
                        Button("コントローラを開く") { openWindow(id: "controller") }
                        ProgressSection()
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("OCR") {
                    OCRControls().frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("自動撮影") {
                    AutoCaptureControls().frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("キャプチャ操作") {
                    VStack(alignment: .leading) {
                        ActionButtons()
                        Button("キー設定…") { showKeys = true }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(10)
        }
        .onChange(of: model.deviceID) { _ in Task { await model.deviceChanged() } }
        .onChange(of: model.formatIndex) { _ in Task { await model.applyConfiguration() } }
        .onChange(of: model.fps) { _ in Task { await model.applyConfiguration() } }
    }

    private var thumbnails: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 164))], alignment: .leading) {
                    ForEach(store.state.entries, id: \.seq) { entry in
                        Thumbnail(url: store.url(for: entry), entry: entry).id(entry.seq)
                            .contentShape(Rectangle())
                            .onTapGesture { if entry.isCapture { previewSeq = entry.seq } }
                            .contextMenu {
                                if entry.isCapture {
                                    Button("プレビュー") { previewSeq = entry.seq }
                                    Divider()
                                    Button("削除…", role: .destructive) { deleteSeq = entry.seq }
                                }
                            }
                    }
                }.padding(6)
            }
            .onChange(of: store.state.entries.count) { _ in
                if let last = store.state.entries.last { proxy.scrollTo(last.seq) }
            }
        }
        .frame(minHeight: 120)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(store.logLines) { line in
                        Text(line.text)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(color(line.level))
                            .id(line.id)
                    }
                }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: store.logLines.count) { _ in
                if let last = store.logLines.last { proxy.scrollTo(last.id) }
            }
        }
        .frame(height: 110)
        .background(Color.black.opacity(0.85))
    }

    private func color(_ level: LogLevel) -> Color {
        switch level { case .error: return .red; case .warn: return .orange; case .info: return Color(white: 0.75) }
    }
}

struct ProgressSection: View {
    @EnvironmentObject var store: SessionStore
    var emphasized = false
    var body: some View {
        let font: Font = emphasized ? .system(size: 13, weight: .medium) : .caption
        let style: HierarchicalShapeStyle = emphasized ? .primary : .secondary
        if let p = store.progress {
            ProgressView(value: p).tint(.green)
            Text("\(store.state.captureCount) / \(store.expected)  (\(Int(p * 100))%)").font(font).foregroundStyle(style)
        } else {
            Text("\(store.state.captureCount) PNG").font(font).foregroundStyle(style)
        }
    }
}

struct ActionButtons: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SessionStore

    var body: some View {
        let kb = model.keyBindings
        Button { model.perform(.capture) } label: {
            Label("キャプチャ [\(KeyName.display(kb.capture))]", systemImage: "camera").frame(maxWidth: .infinity)
        }.disabled(!store.canCapture)
        HStack {
            Button { model.perform(.retake) } label: {
                Label("再撮り [\(KeyName.display(kb.retake))]", systemImage: "arrow.uturn.backward").frame(maxWidth: .infinity)
            }.disabled(!store.canRetake)
            Button { model.perform(.skip) } label: {
                Label("スキップ [\(KeyName.display(kb.skip))]", systemImage: "forward").frame(maxWidth: .infinity)
            }.disabled(!store.canSkip)
        }
    }
}

/// 自動撮影の開始・停止と、間隔（T）・PC側の開始待ち（D）の設定。
struct AutoCaptureControls: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SessionStore
    @EnvironmentObject var auto: AutoCaptureScheduler

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button { model.startAuto() } label: { Label("自動撮影 開始", systemImage: "timer") }
                    .disabled(!store.isActive || auto.isRunning)
                Button { auto.stop() } label: { Label("停止", systemImage: "stop.circle") }
                    .disabled(!auto.isRunning)
            }
            Stepper("間隔 T: \(FormatOption.fpsLabel(model.autoInterval)) 秒",
                    value: Binding(get: { model.autoInterval }, set: { model.setAutoInterval($0) }),
                    in: AutoCaptureScheduler.Configuration.minimumInterval...600, step: 0.5)
                .disabled(auto.isRunning)
            Stepper("PC側の開始待ち D: \(FormatOption.fpsLabel(model.autoStartDelay)) 秒",
                    value: Binding(get: { model.autoStartDelay }, set: { model.setAutoStartDelay($0) }),
                    in: 0...600, step: 1)
                .disabled(auto.isRunning)
            if auto.isRunning {
                AutoCountdown(delay: model.autoStartDelay, expectedPageDowns: max(store.expected - 1, 0))
            }
            Text(auto.isRunning
                 ? "撮影中: \(auto.firedCount) 回目まで実行（失敗時は自動で撮り直します）"
                 : "開始の \(FormatOption.fpsLabel(model.autoFirstShotDelay)) 秒後に1枚目、以降 T 秒ごと。PC側のスクリプトと同時に開始してください。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 自動撮影のカウントダウン。PC側スクリプトの表示と見比べて、開始のずれを確かめる。
/// 経過時間は「開始ボタンを押した時刻 = PC側で Enter を押した時刻」を 0 とする。
/// PC側の PageDown は、経過 D + j×T 秒（j = 0 から）。Mac側の撮影は、経過 D − T/2 + k×T 秒（k = 0 から）。
struct AutoCountdown: View {
    @EnvironmentObject var auto: AutoCaptureScheduler
    let delay: Double                 // PC側の開始待ち D
    let expectedPageDowns: Int        // PC側の PageDown 回数（予定枚数 − 1）。0 なら上限なし扱い

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.1)) { _ in
            if let origin = auto.origin, let c = auto.activeConfiguration {
                let t = auto.now() - origin
                let shot = Self.next(after: t, first: c.initialDelay, interval: c.interval, limit: nil)!
                let pc = Self.next(after: t, first: delay, interval: c.interval,
                                   limit: expectedPageDowns > 0 ? expectedPageDowns : nil)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("経過").font(.caption).foregroundStyle(.secondary)
                        Text(Self.clock(t)).font(.system(size: 22, weight: .semibold, design: .monospaced))
                        Spacer(minLength: 0)
                    }
                    row("Mac 次の撮影", icon: "camera", color: .accentColor,
                        remain: shot.at - t, span: shot.span, index: shot.index + 1, label: "枚目")
                    if let pc {
                        row("PC 次の PageDown", icon: "arrow.down.to.line", color: .blue,
                            remain: pc.at - t, span: pc.span, index: pc.index + 1, label: "回目")
                    } else {
                        Text("PC 次の PageDown: 予定回数を終えました").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func row(_ title: String, icon: String, color: Color, remain: Double, span: Double, index: Int, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Label(title, systemImage: icon).font(.caption)
                Text("\(index) \(label)").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(String(format: "%.1f 秒", max(remain, 0)))
                    .font(.system(size: 20, weight: .semibold, design: .monospaced))
                    .foregroundStyle(remain <= 1 ? color : .primary)
            }
            ProgressView(value: min(max(1 - remain / max(span, 0.001), 0), 1)).tint(color)
        }
    }

    /// t より後で最初の予定時刻。`span` は直前の予定からの間隔（最初は開始からの時間）。
    static func next(after t: Double, first: Double, interval: Double, limit: Int?) -> (at: Double, index: Int, span: Double)? {
        let k = t <= first ? 0 : Int(((t - first) / interval).rounded(.up))
        if let limit, k >= limit { return nil }
        let at = first + Double(k) * interval
        return (at, k, k == 0 ? max(first, 0.001) : interval)
    }

    static func clock(_ t: Double) -> String {
        let m = Int(t) / 60
        return String(format: "%02d:%04.1f", m, t - Double(m * 60))
    }
}

/// 撮影のたびにOCRして、セッションの `ocr/` に保存する（端末内で処理し、ネットワークには出ない）。
struct OCRControls: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var ocr: OCRService

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("撮影後にOCRして ocr/ に保存", isOn: Binding(get: { ocr.isEnabled }, set: { model.setOCREnabled($0) }))
            Text(ocr.isEnabled && !ocr.isWarm
                 ? "OCR を準備しています…（初回は十数秒かかります）"
                 : ocr.pendingCount > 0
                 ? "OCR 待ち \(ocr.pendingCount) 件"
                 : "結果は最終版ではありません。固有名詞・数値・条番号は目視で確認してください。")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct KeyBindingSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var kb = KeyBindings.defaults
    @State private var error = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("キー設定").font(.headline)
            Grid(alignment: .leading) {
                GridRow { Text("キャプチャ"); TextField("", text: $kb.capture).frame(width: 110) }
                GridRow { Text("再撮り"); TextField("", text: $kb.retake).frame(width: 110) }
                GridRow { Text("スキップ"); TextField("", text: $kb.skip).frame(width: 110) }
            }
            Text("例: space / return / r / s / f1〜f8").font(.caption).foregroundStyle(.secondary)
            if error { Text("空欄や同じキーの重複は設定できません").foregroundStyle(.red).font(.caption) }
            HStack {
                Button("リセット") { kb = .defaults }
                Spacer()
                Button("キャンセル") { dismiss() }
                Button("適用") { if model.updateKeyBindings(kb) { dismiss() } else { error = true } }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(width: 300)
        .onAppear { kb = model.keyBindings }
    }
}

// MARK: コントローラ小窓

struct ControllerView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SessionStore
    @State private var topmost = true
    @State private var alpha = 1.0
    var body: some View {
        VStack(spacing: 8) {
            // ライブ映像（窓を広げると大きくなる）
            PreviewView(session: model.service.session)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .background(Color.black)
                .feedbackOverlay()
                .clipShape(RoundedRectangle(cornerRadius: 4))
            HStack {
                Button("▶ 開始") { model.startSession() }.disabled(store.isActive)
                Button("■ 終了") { model.endSession() }.disabled(!store.isActive)
                Spacer()
                Toggle("最前面", isOn: $topmost)
                Slider(value: $alpha, in: 0.2...1.0) { Text("透明度") }.frame(width: 90)
            }
            ActionButtons()
            ControllerAutoRow()
            // 状況は1行にまとめる（直前の連番・枚数・ステータス）
            HStack(spacing: 10) {
                Text(store.state.entries.last.map { "直前 #" + SessionState.seqString($0.seq) } ?? "直前 —")
                    .font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(.primary)
                ProgressSection(emphasized: true)
                Spacer(minLength: 0)
                Text(model.statusText).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary).lineLimit(1)
            }
        }
        .padding(12)
        .frame(minWidth: 360, idealWidth: 560, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
        .background(WindowConfigurator(topmost: topmost, alpha: alpha))
        .onAppear { topmost = model.settings.controllerTopmost; alpha = model.settings.controllerAlpha }
        .onChange(of: topmost) { model.settings.controllerTopmost = $0 }
        .onChange(of: alpha) { model.settings.controllerAlpha = $0 }
    }
}

/// コントローラ小窓の自動撮影の操作（設定は本窓で行う）。
struct ControllerAutoRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: SessionStore
    @EnvironmentObject var auto: AutoCaptureScheduler

    var body: some View {
        HStack {
            Button { model.startAuto() } label: { Label("自動撮影", systemImage: "timer").frame(maxWidth: .infinity) }
                .disabled(!store.isActive || auto.isRunning)
            Button { auto.stop() } label: { Label("停止", systemImage: "stop.circle").frame(maxWidth: .infinity) }
                .disabled(!auto.isRunning)
            Text("T \(FormatOption.fpsLabel(model.autoInterval)) 秒").font(.caption).foregroundStyle(.secondary)
        }
        if auto.isRunning {
            AutoCountdown(delay: model.autoStartDelay, expectedPageDowns: max(store.expected - 1, 0))
        }
    }
}

struct WindowConfigurator: NSViewRepresentable {
    let topmost: Bool
    let alpha: Double

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            view.window?.level = topmost ? .floating : .normal
            view.window?.alphaValue = alpha
        }
    }
}
