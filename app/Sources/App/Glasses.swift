import MWDATCamera
import MWDATCore
import MWDATInputs
import SwiftUI
import UIKit

/// Ray-Ban Meta glasses through Meta's Wearables Device Access Toolkit (developer mode, no cloud):
/// - a touchpad double-tap talks (tap once to start, again to stop);
/// - the capture button "looks": one frame from the glasses camera over Bluetooth (works on a free Apple team).
/// The phone mic and phone camera stay available whatever state the glasses are in.
@MainActor
final class Glasses: ObservableObject {
    @Published private(set) var registration = "not registered"
    @Published private(set) var registered = false
    @Published private(set) var needsRegistration = false
    @Published private(set) var activeDevice = false
    @Published private(set) var sessionState = "—"
    @Published private(set) var connected = false          // session started: taps and camera usable
    @Published private(set) var cameraState = "—"
    @Published private(set) var lastEvent = ""

    var onTalkTap: (() -> Void)?
    var onCaptureButton: (() -> Void)?
    var onLog: (([String: Any]) -> Void)?

    private var session: DeviceSession?
    private var selector: AutoDeviceSelector?
    private var inputs: Inputs?
    private var inputTask: Task<Void, Never>?
    private var sessionBag = ListenerTokenBag()
    private var retryPending = false
    private var started = false
    private var grabbing = false
    private var lastTalkTap = Date.distantPast
    private var lastCapture = Date.distantPast
    private static var configureError: String?

    /// Call once, at launch, before anything else touches the toolkit.
    static func configure() {
        do { try Wearables.configure() } catch { configureError = "\(error)" }
    }

    var summary: String {
        if connected { return "connected" }
        if !registered { return needsRegistration ? "not registered" : registration }
        if !activeDevice { return "registered · put the glasses on" }
        return "connecting… (\(sessionState))"
    }

    private func log(_ event: String, _ extra: [String: Any] = [:]) {
        var o: [String: Any] = ["event": event, "registration": registration, "device": activeDevice,
                                "session": sessionState, "connected": connected]
        o.merge(extra) { _, new in new }
        onLog?(o)
    }

    /// Watches registration and the glasses themselves; a session starts only once the glasses are
    /// active (on, near the phone, connected in the Meta AI app) and restarts if they drop out.
    func start() {
        guard !started else { return }
        started = true
        if let e = Glasses.configureError { log("glasses_configure_failed", ["error": e]) }
        let sel = AutoDeviceSelector(wearables: Wearables.shared)
        selector = sel
        log("glasses_start")
        Task {
            for await s in Wearables.shared.registrationStateStream() {
                registration = s.description
                registered = (s == .registered)
                needsRegistration = (s == .available || s == .unavailable)
                log("glasses_registration", ["state": s.description])
                if !registered, session == nil { sessionState = "not connected" }
                startSessionIfPossible()
            }
        }
        Task {
            for await id in sel.activeDeviceStream() {
                activeDevice = (id != nil)
                log("glasses_device", ["id": id ?? "none"])
                if !activeDevice, session == nil { sessionState = "waiting for glasses" }
                startSessionIfPossible()
            }
        }
    }

    func startSessionIfPossible() {
        if registered, activeDevice, session == nil { startSession() }
    }

    func register() {
        log("glasses_register_tapped")
        Task {
            do { try await Wearables.shared.startRegistration() }
            catch {
                registration = "register failed: \(error)"
                log("glasses_register_failed", ["error": "\(error)"])
            }
        }
    }

    /// Callback from the Meta AI app (registration and permission flows).
    func handle(_ url: URL) {
        log("glasses_url", ["url": url.scheme ?? ""])
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true else { return }
        Task {
            do {
                let ok = try await Wearables.shared.handleUrl(url)
                log("glasses_url_handled", ["ok": ok])
            } catch {
                log("glasses_url_failed", ["error": "\(error)"])
            }
        }
    }

    private func retry(after secs: Double) {
        guard !retryPending else { return }
        retryPending = true
        Task {
            try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            retryPending = false
            startSessionIfPossible()
        }
    }

    private func dropSession(retryAfter secs: Double) {
        inputTask?.cancel()
        inputTask = nil
        inputs = nil
        session = nil
        sessionBag.clear()
        sessionBag = ListenerTokenBag()
        connected = false
        retry(after: secs)
    }

    func startSession() {
        guard session == nil, let sel = selector else { return }
        do {
            let s = try Wearables.shared.createSession(deviceSelector: sel)
            session = s
            s.statePublisher.listen { [weak self] st in
                Task { @MainActor in self?.sessionChanged(st, of: s) }
            }.store(in: sessionBag)
            s.errorPublisher.listen { [weak self] e in
                Task { @MainActor in self?.sessionError(e, of: s) }
            }.store(in: sessionBag)
            try s.start()
            log("glasses_session_starting")
        } catch {
            sessionState = "error: \(error)"
            log("glasses_session_failed", ["error": "\(error)"])
            session = nil
            retry(after: 3)
        }
    }

    private func sessionError(_ e: DeviceSessionError, of s: DeviceSession) {
        guard s === session else { return }
        sessionState = "error: \(e.description)"
        log("glasses_session_error", ["error": e.description])
        if e == .noEligibleDevice || e == .deviceNotWorn || e == .notRegistered || e == .sessionAlreadyStopped {
            dropSession(retryAfter: 3)       // retried when the glasses come back
        }
    }

    private func sessionChanged(_ st: DeviceSessionState, of s: DeviceSession) {
        guard s === session else { return }
        sessionState = st.description
        switch st {
        case .started:
            connected = true
            startInputs()
        case .stopped:
            dropSession(retryAfter: 2)
        case .paused, .stopping:
            connected = false
        default: break
        }
        log("glasses_session", ["state": st.description])
    }

    private func startInputs() {
        guard let session, inputs == nil else { return }
        do {
            guard let inp = try session.addInputs() else {
                lastEvent = "taps unavailable"
                log("glasses_inputs_unavailable")
                return
            }
            inputs = inp
            let events = inp.events
            inputTask = Task { [weak self] in
                for await ev in events { self?.handle(ev) }
            }
            log("glasses_inputs_ready")
        } catch {
            lastEvent = "taps error: \(error)"
            log("glasses_inputs_failed", ["error": "\(error)"])
        }
    }

    private func handle(_ ev: InputEvent) {
        switch ev {
        case .select, .button:
            // Ignore a duplicate tap delivered by two sources within 400 ms.
            guard Date().timeIntervalSince(lastTalkTap) > 0.4 else { return }
            lastTalkTap = Date()
            lastEvent = "double-tap → talk"
            log("glasses_input", ["input": "\(ev)", "action": "talk"])
            onTalkTap?()
        case .capture(let kind, _, _):
            guard Date().timeIntervalSince(lastCapture) > 1.0 else { return }
            lastCapture = Date()
            lastEvent = "capture button (\(kind)) → look"
            log("glasses_input", ["input": "\(ev)", "action": "look"])
            onCaptureButton?()
        default:
            break
        }
    }

    /// One frame from the glasses camera: start a short stream, keep a frame once exposure
    /// settles (the 6th), stop. Returns nil if the glasses aren't connected or after the timeout.
    func grabFrame(timeout: Double = 8) async -> UIImage? {
        guard let session, connected else { cameraState = "glasses not connected"; return nil }
        guard !grabbing else { return nil }
        grabbing = true
        defer { grabbing = false }
        let t0 = Date()
        do {
            if try await Wearables.shared.checkPermissionStatus(.camera) != .granted {
                log("glasses_camera_permission_request")
                guard try await Wearables.shared.requestPermission(.camera) == .granted else {
                    cameraState = "camera permission denied"
                    log("glasses_frame", ["result": cameraState])
                    return nil
                }
            }
        } catch {
            cameraState = "permission error: \(error)"
            log("glasses_frame", ["result": cameraState])
            return nil
        }
        let config = StreamConfiguration(videoCodec: .raw, resolution: .medium, frameRate: 15)
        let cam: Camera
        do {
            guard let c = try session.addCamera(config: config) else {
                cameraState = "no camera"
                log("glasses_frame", ["result": cameraState])
                return nil
            }
            cam = c
        } catch {
            cameraState = "camera error: \(error)"
            log("glasses_frame", ["result": cameraState])
            return nil
        }
        let camBag = ListenerTokenBag()
        cam.stream.statePublisher.listen { [weak self] st in
            Task { @MainActor in self?.cameraState = "\(st)" }
        }.store(in: camBag)
        cam.stream.errorPublisher.listen { [weak self] e in
            Task { @MainActor in self?.cameraState = "error: \(e.description)" }
        }.store(in: camBag)
        let box = FrameBox()
        let image: UIImage? = await withCheckedContinuation { cont in
            box.cont = cont
            cam.stream.videoFramePublisher.listen { frame in
                guard box.count(), let ui = frame.makeUIImage() else { return }
                box.finish(ui)
            }.store(in: camBag)
            cam.stream.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { box.finish(nil) }
        }
        cam.stop()
        camBag.clear()
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        if let image {
            cameraState = "frame \(Int(image.size.width))×\(Int(image.size.height))"
        } else {
            cameraState = "no frame (\(cameraState))"
        }
        log("glasses_frame", ["result": cameraState, "ms": ms])
        return image
    }
}

/// Thread-safe one-shot hand-off of a camera frame.
private final class FrameBox: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = 0
    private var done = false
    var cont: CheckedContinuation<UIImage?, Never>?

    /// True once enough frames have arrived for exposure to settle.
    func count() -> Bool {
        lock.lock(); defer { lock.unlock() }
        seen += 1
        return !done && seen >= 6
    }

    func finish(_ img: UIImage?) {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        let c = cont; cont = nil
        lock.unlock()
        c?.resume(returning: img)
    }
}
