import SwiftUI
import PhotosUI
import OneVoiceCore

@main
struct OneVoiceApp: App {
    @StateObject private var model = AppModel()
    init() { Glasses.configure() }         // Meta wearables toolkit, once, before anything uses it
    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView()
                PocketOverlay()                    // black cover while the phone is in a pocket (Wake.swift)
            }
            .environmentObject(model)
            .task { await model.start() }
            .onOpenURL { model.glasses.handle($0) }   // Meta AI app callbacks (registration, camera permission)
            .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var m: AppModel
    @State private var typed = ""
    @State private var showCamera = false
    @State private var photo: PhotosPickerItem?
    @State private var showLog = false
    @State private var showRules = false

    var body: some View {
        VStack(spacing: 10) {
            header
            Picker("Language", selection: $m.inputLang) {
                ForEach(InputLang.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(!m.canStart)
            .padding(.horizontal)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(m.lines) { line in bubble(line).id(line.id) }
                        if !m.partial.isEmpty { Text(m.partial).foregroundStyle(.secondary).italic().frame(maxWidth: .infinity, alignment: .trailing) }
                        if m.thinking || m.looking { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
                    }
                    .padding(.horizontal)
                }
                .onChange(of: m.lines.count) { _, _ in if let last = m.lines.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } } }
            }

            Text(m.status).font(.caption2).foregroundStyle(.secondary).lineLimit(2).padding(.horizontal)

            Button {
                if m.conversationActive { m.endConversation() }
                else if m.transcribing { m.cancelTranscription() }
                else { m.startConversation() }
            } label: {
                Label(m.conversationActive ? "End conversation" : (m.transcribing ? "Cancel transcription" : "Start conversation"),
                      systemImage: m.conversationActive || m.transcribing ? "stop.circle.fill" : "waveform")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(m.conversationActive || m.transcribing ? .red : .accentColor)
            .disabled(!m.conversationActive && !m.transcribing && !m.canStart)
            .padding(.horizontal)
            .accessibilityHint(m.conversationActive || m.transcribing ? "Stops listening and discards unfinished speech" : "Listens again after every reply until you stop or stay silent")

            HStack(spacing: 8) {
                TextField("Type instead of talking", text: $typed)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(sendTyped)
                Button(m.queuedText.isEmpty ? "Send" : "Send (\(m.queuedText.count) queued)", action: sendTyped)
                    .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !m.canType)
            }
            .padding(.horizontal)

            HStack(spacing: 12) {
                PhotosPicker(selection: $photo, matching: .images) {
                    Image(systemName: "photo.on.rectangle")
                        .font(.title3).frame(width: 40, height: 44)
                }
                .accessibilityLabel("Analyze a photo on this phone")
                .disabled(!m.canStart)
                .onChange(of: photo) { _, item in
                    guard let item else { return }
                    Task { @MainActor in
                        let data = try? await item.loadTransferable(type: Data.self)
                        guard item == photo else { return }
                        photo = nil
                        guard let data, let image = UIImage(data: data) else {
                            m.status = "Couldn’t open that photo. Try another image."
                            return
                        }
                        m.look(image, source: "photo library")
                    }
                }
                lookButton
                micButton
                    .allowsHitTesting(!m.conversationActive && !m.selfTestRunning)
                Button { showLog = true } label: { Label("Cloud log", systemImage: "icloud.and.arrow.up").font(.headline) }
                    .disabled(m.conversationActive)
            }
            .padding(.bottom, 8)
        }
        .sheet(isPresented: $showCamera) { CameraPicker { m.look($0) }.ignoresSafeArea() }
        .sheet(isPresented: $showLog) { CloudLogView().environmentObject(m) }
        .sheet(isPresented: $showRules) { RulesView().environmentObject(m) }
        // R1: a saved secret appears here after Face ID, for 10 seconds. It is never spoken.
        .overlay(alignment: .top) {
            if let s = m.revealed {
                VStack(spacing: 10) {
                    Label("Your \(s.label)", systemImage: "lock.open.fill").font(.headline)
                    Text(s.value)
                        .font(.system(size: 44, weight: .bold, design: .monospaced))
                        .minimumScaleFactor(0.4)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    Text("Shown only on this screen. Hides in 10 seconds.").font(.caption).foregroundStyle(.secondary)
                    Button("Hide now") { m.hideSecret() }.buttonStyle(.borderedProminent)
                }
                .padding(20)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.orange, lineWidth: 3))
                .shadow(radius: 12)
                .padding()
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: m.revealed)
    }

    private func sendTyped() {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard m.canType, !t.isEmpty else { return }
        m.sendTyped(t)
        typed = ""
    }

    var header: some View {
        VStack(spacing: 6) {
            HStack {
                Text("One Voice").font(.title2.bold())
                Spacer()
                Menu {
                    Toggle("Wake word (Bandhu / One Voice)", isOn: Binding(get: { m.wake.enabled }, set: { m.wake.enabled = $0 }))
                    Toggle("Pocket mode", isOn: Binding(get: { m.pocket.on }, set: { m.pocket.set($0) }))
                    Button("Rules…") { showRules = true }
                    Divider()
                    Button("New chat (keep memory)") { m.resetChat() }
                    Button("Reload policy.json") { m.reloadPolicy() }
                    Button("Clear memory and vault", role: .destructive) { m.clearAll() }
                } label: { Image(systemName: "ellipsis.circle").font(.title2) }
                .disabled(!m.canStart)
            }
            HStack(spacing: 8) {
                chip(m.online ? "ONLINE" : "OFFLINE", m.online ? .green : .orange)
                if let r = m.lastRoute, r != .offlineLive || m.online {
                    let label = routeLabel(r)
                    ViewThatFits(in: .horizontal) {
                        chip(label, routeColor(r)).fixedSize()
                        chip(String(label.prefix { $0 != "·" }).trimmingCharacters(in: .whitespaces), routeColor(r))
                    }
                    .accessibilityLabel(label)
                }
                if m.wake.enabled {
                    Image(systemName: m.wake.state == "listening" || m.wake.state == "heard" ? "ear.fill" : "ear")
                        .font(.caption.bold())
                        .foregroundStyle(m.wake.state == "listening" || m.wake.state == "heard" ? Color.green : Color.gray)
                        .accessibilityLabel("Wake word \(m.wake.state)")
                }
                Spacer()
                Text(String(format: "₹%.3f / ₹1.00", m.totalCost)).font(.subheadline.monospacedDigit().bold())
                    .foregroundStyle(m.totalCost < 1 ? .primary : Color.red)
                    .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
            }
            if m.pendingSearchCount > 0 || m.checkingQueuedSearch { searchStatus }
            glassesBar
        }
        .padding(.horizontal).padding(.top, 8)
    }

    private var searchDetail: String {
        if !m.online { return "I’ll check and read the answers when online" }
        if m.waitingForPermission { return "Waiting for your reply" }
        if m.needsNewConnection { return "Waiting for a new connection" }
        if m.waitingToRetry { return "Connection interrupted · retrying shortly" }
        return "I’ll read the answers between turns"
    }

    private var searchStatus: some View {
        let count = m.pendingSearchCount
        let checking = m.checkingQueuedSearch
        let accent = m.online ? Color.accentColor : .orange
        return HStack(spacing: 8) {
            Group {
                if checking { ProgressView().controlSize(.small).tint(accent) }
                else { Image(systemName: m.online ? "clock" : "wifi.slash").foregroundStyle(accent) }
            }
            .frame(width: 22)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                if checking { Text("Checking online…").font(.caption.bold()) }
                if count > 0 {
                    Text(count == 1 ? "1 search pending" : "\(count) searches pending")
                        .font(checking ? .caption2 : .caption.bold()).monospacedDigit()
                }
                if !checking {
                    Text(searchDetail)
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
            .accessibilityElement(children: .combine)
            if !checking && count > 0 {
                if m.online && m.waitingToRetry && !m.waitingForPermission {
                    Button("Retry") { m.retryQueuedSearches() }
                        .font(.caption.bold()).frame(minWidth: 44, minHeight: 44).disabled(!m.canStart)
                }
                Button(role: .destructive) {
                    guard m.canStart, !m.checkingQueuedSearch else { return }
                    m.cancelQueuedSearches()
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .disabled(!m.canStart)
                .accessibilityLabel(count == 1 ? "Cancel pending search" : "Cancel all pending searches")
            }
        }
        .padding(.leading, 10)
        .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Ray-Ban Meta status: connected / not connected, plus a register button when the Meta AI app needs it.
    var glassesBar: some View {
        let g = m.glasses
        return HStack(spacing: 8) {
            chip(g.connected ? "GLASSES · CONNECTED" : "GLASSES · NOT CONNECTED", g.connected ? .green : .gray)
            Text(g.connected ? (g.lastEvent.isEmpty ? "double-tap to talk · capture to look" : g.lastEvent) : g.summary)
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if g.needsRegistration && !g.registered {
                Button("Register glasses") { g.register() }.font(.caption.bold()).buttonStyle(.bordered)
            }
            if let img = m.lastGlassesFrame {
                Image(uiImage: img).resizable().scaledToFill().frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("Last picture from the glasses")
            }
        }
    }

    /// Look uses the glasses camera when the glasses are connected, the phone camera otherwise.
    /// Long-press it to pick the phone camera even while the glasses are connected.
    var lookButton: some View {
        let viaGlasses = m.glasses.connected
        return Button {
            if viaGlasses { m.lookThroughGlasses() } else { showCamera = true }
        } label: {
            Label("Look", systemImage: viaGlasses ? "eyeglasses" : "camera.viewfinder").font(.headline)
        }
        .disabled(!m.canStart)
        .contextMenu {
            Button { showCamera = true } label: { Label("Phone camera", systemImage: "camera") }
            if viaGlasses { Button { m.lookThroughGlasses() } label: { Label("Glasses camera", systemImage: "eyeglasses") } }
        }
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
            if !l.supportingFactIDs.isEmpty {
                DisclosureGroup("Why this answer?") {
                    let facts = m.assistant.supportingFacts(for: l.supportingFactIDs)
                    if facts.isEmpty {
                        Text("The original links are no longer available.").foregroundStyle(.secondary)
                    } else {
                        ForEach(facts.indices, id: \.self) { i in
                            HStack(alignment: .firstTextBaseline) {
                                Image(systemName: "\(i + 1).circle.fill").foregroundStyle(Color.accentColor)
                                Text(facts[i]).frame(maxWidth: .infinity, alignment: .leading)
                            }.padding(.vertical, 2)
                        }
                    }
                }.font(.subheadline).padding(.horizontal, 8)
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
