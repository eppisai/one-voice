import SwiftUI
import OneVoiceCore

@main
struct OneVoiceApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .task { await model.start() }
                .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var m: AppModel
    @State private var typed = ""
    @State private var showCamera = false
    @State private var showLog = false

    var body: some View {
        VStack(spacing: 10) {
            header
            Picker("Language", selection: $m.inputLang) {
                ForEach(InputLang.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(m.lines) { line in bubble(line).id(line.id) }
                        if !m.partial.isEmpty { Text(m.partial).foregroundStyle(.secondary).italic().frame(maxWidth: .infinity, alignment: .trailing) }
                        if m.thinking { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    .padding(.horizontal)
                }
                .onChange(of: m.lines.count) { _, _ in if let last = m.lines.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } } }
            }

            Text(m.status).font(.caption2).foregroundStyle(.secondary).lineLimit(2).padding(.horizontal)

            HStack(spacing: 8) {
                TextField("Type instead of talking", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(sendTyped)
                Button("Send", action: sendTyped).disabled(typed.isEmpty || !m.ready)
            }
            .padding(.horizontal)

            HStack(spacing: 24) {
                Button { showCamera = true } label: { Label("Look", systemImage: "camera.viewfinder").font(.headline) }
                    .disabled(!m.ready)
                micButton
                Button { showLog = true } label: { Label("Cloud log", systemImage: "icloud.and.arrow.up").font(.headline) }
            }
            .padding(.bottom, 8)
        }
        .sheet(isPresented: $showCamera) { CameraPicker { m.look($0) }.ignoresSafeArea() }
        .sheet(isPresented: $showLog) { CloudLogView().environmentObject(m) }
        .alert("Saved secret", isPresented: Binding(get: { m.revealText != nil }, set: { if !$0 { m.revealText = nil } })) {
            Button("Hide", role: .cancel) { m.revealText = nil }
        } message: { Text(m.revealText ?? "") }
    }

    private func sendTyped() {
        let t = typed
        typed = ""
        Task { await m.ask(t) }
    }

    var header: some View {
        VStack(spacing: 6) {
            HStack {
                Text("One Voice").font(.title2.bold())
                Spacer()
                Menu {
                    Button("New chat (keep memory)") { m.resetChat() }
                    Button("Reload policy.json") { m.reloadPolicy() }
                    Button("Clear memory and vault", role: .destructive) { m.clearAll() }
                } label: { Image(systemName: "ellipsis.circle").font(.title2) }
            }
            HStack(spacing: 8) {
                chip(m.online ? "ONLINE" : "OFFLINE", m.online ? .green : .orange)
                if let r = m.lastRoute { chip(routeLabel(r), routeColor(r)) }
                Spacer()
                Text(String(format: "₹%.3f / ₹1.00", m.totalCost)).font(.subheadline.monospacedDigit().bold())
                    .foregroundStyle(m.totalCost < 1 ? .primary : Color.red)
            }
        }
        .padding(.horizontal).padding(.top, 8)
    }

    var micButton: some View {
        Circle()
            .fill(m.listening ? Color.red : (m.ready ? Color.accentColor : Color.gray))
            .frame(width: 84, height: 84)
            .overlay(Image(systemName: m.listening ? "waveform" : "mic.fill").font(.system(size: 34)).foregroundStyle(.white))
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !m.listening { m.pressMic() } }
                .onEnded { _ in m.releaseMic() })
            .accessibilityLabel("Hold to talk")
    }

    func bubble(_ l: ChatLine) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(l.user).padding(10).background(Color.accentColor.opacity(0.15)).clipShape(RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .trailing)
            Text(l.reply).padding(10).background(Color(.secondarySystemBackground)).clipShape(RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 6) {
                chip(routeLabel(l.route), routeColor(l.route))
                Text(l.reason).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let fw = l.firstWordMs { Text("first word \(fw) ms").font(.caption2.monospacedDigit()) }
                if l.costINR > 0 { Text(String(format: "₹%.3f", l.costINR)).font(.caption2.monospacedDigit()) }
            }
        }
    }

    func chip(_ t: String, _ c: Color) -> some View {
        Text(t).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3).background(c.opacity(0.2)).foregroundStyle(c).clipShape(Capsule())
    }

    func routeLabel(_ r: RouteKind) -> String {
        switch r {
        case .cloud: return "CLOUD"
        case .vault: return "VAULT · ON PHONE"
        case .memory, .memorySave: return "MEMORY · ON PHONE"
        case .camera: return "CAMERA · ON PHONE"
        case .offlineLive: return "OFFLINE"
        case .blocked: return "BLOCKED · KEPT ON PHONE"
        case .confirm: return "ASKING FIRST"
        case .budget: return "BUDGET"
        case .local: return "ON-DEVICE"
        }
    }

    func routeColor(_ r: RouteKind) -> Color {
        switch r {
        case .cloud: return .blue
        case .vault, .blocked: return .purple
        case .offlineLive, .budget: return .orange
        case .confirm: return .yellow
        default: return .green
        }
    }
}

struct CloudLogView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(String(format: "%d cloud calls · total ₹%.3f · goal under ₹1 for 15 turns", m.cloudLog.count, m.totalCost)).font(.headline)
                    Text("Only these requests left the phone. Never sent: audio, camera images, memory, the vault, conversation history.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(m.cloudLog) { e in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(e.host).font(.caption.bold())
                            Spacer()
                            Text(String(format: "₹%.4f · %d ms", e.costINR, e.latencyMs)).font(.caption.monospacedDigit())
                        }
                        Text(e.body).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                        Text(e.note).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Sent to cloud")
        }
    }
}
