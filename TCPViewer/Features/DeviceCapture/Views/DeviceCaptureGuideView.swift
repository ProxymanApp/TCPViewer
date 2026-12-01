//
//  DeviceCaptureGuideView.swift
//  TCPViewer
//
//  Created by Proxyman LLC on 30/11/26.
//

import SwiftUI

/// Which guide the Device page shows.
enum DeviceCapturePlatform: Equatable {
    case apple
    case android
}

/// What the Device page draws; rebuilt by `DeviceCaptureViewController` whenever a view model changes.
struct DeviceCaptureGuideModel: Equatable {
    var platform: DeviceCapturePlatform = .apple
    var stage: DeviceCaptureStage
    var devices: [IOSDevice]
    var selectedUDID: String?
    var androidStage: AndroidCaptureStage = .loading
    var androidDevices: [AndroidDevice] = []

    static let loading = DeviceCaptureGuideModel(stage: .loading, devices: [], selectedUDID: nil)
}

/// The page's buttons, handed back to its controller.
struct DeviceCaptureGuideActions {
    var startCapture: () -> Void = {}
    var stopCapture: () -> Void = {}
    var showPackets: () -> Void = {}
    var reconnect: () -> Void = {}
    var selectDevice: (String) -> Void = { _ in }
    var openXcode: () -> Void = {}
    var downloadXcode: () -> Void = {}
    var downloadPlatformTools: () -> Void = {}
}

/// iPhone ─ USB ─ this Mac, then what to do next: plug it in, trust this Mac, turn on Developer Mode (a checklist
/// that stays through the restart it takes), and capture. Ported from Device MCP's connection guide.
/// The Android guide draws the same picture: USB debugging, Allow, root, then capture.
struct DeviceCaptureGuideView: View {
    let model: DeviceCaptureGuideModel
    let actions: DeviceCaptureGuideActions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.colorScheme) private var colorScheme
    /// What's drawn: follows the stage, starting from `.waiting` so a device plugs in on screen.
    @State private var shown: GuidePhase = .waiting
    /// Bumped each time the cable plugs in: the port's ripple and the device's bump.
    @State private var plugs = 0
    /// The checklist's step to do now; `DeveloperModeChecklist.count` while all show done.
    @State private var step = 0
    /// The checklist just opened: its first step waits for it to be on screen.
    @State private var opening = false
    @State private var hovering = false
    /// The looping hints (the cable reaching, dots on the line) rest a minute after the window becomes active.
    @State private var loopsRun = true
    // Each delayed update carries the token it was scheduled with; a newer schedule makes it stale.
    @State private var phaseToken = 0
    @State private var advanceToken = 0
    @State private var loopToken = 0

    private var stage: DeviceCaptureStage { model.stage }
    private var isAndroid: Bool { model.platform == .android }
    /// Where the active guide is: the picture follows it.
    private var phase: GuidePhase { isAndroid ? model.androidStage.guidePhase : stage.guidePhase }
    private var deviceName: String? { isAndroid ? model.androidStage.device?.name : stage.device?.name }
    private var deviceCount: Int { isAndroid ? model.androidDevices.count : model.devices.count }

    var body: some View {
        GeometryReader { geo in
            let available = geo.size.width - 2 * Fit.margin
            let scale = Fit.scale(available: available, height: geo.size.height, guide: shown == .guide)
            // Scrolls in a window too short for the checklist, instead of cutting off its buttons.
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    if deviceCount > 1 {
                        devicePicker
                            .padding(.bottom, 28)
                    }
                    // Laid out at its own size, then scaled to the column as one picture.
                    row
                        .frame(width: Fit.width, height: Fit.rowHeight)
                        .scaleEffect(scale)
                        .frame(width: Fit.width * scale, height: Fit.rowHeight * scale)
                        .background {
                            // A soft pool of light under the picture.
                            Rectangle()
                                .fill(EllipticalGradient(colors: [colorScheme == .dark ? .white.opacity(0.06) : .black.opacity(0.025),
                                                                  .clear]))
                                .frame(width: Fit.width * 1.5 * scale, height: Fit.rowHeight * 1.6 * scale)
                                .allowsHitTesting(false)
                        }
                    ZStack(alignment: .top) {
                        if shown == .guide {
                            checklist(arrowX: Fit.phone / 2 * scale)
                                .frame(width: Fit.width * scale)
                                .onHover { hovering = $0 }
                                .transition(.asymmetric(
                                    insertion: .opacity.combined(with: .offset(y: -10))
                                        .animation(.easeOut(duration: 0.35).delay(reduceMotion ? 0 : 0.6)),
                                    removal: .opacity.animation(.easeIn(duration: 0.15))))
                        } else {
                            VStack(spacing: 8) {
                                // What the page is for, right under the picture where the eye already is.
                                Text("Capture TCP, UDP and more from iPhone and Android over USB")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                if isAndroid {
                                    AndroidCaptureCaption(stage: model.androidStage, actions: actions)
                                } else {
                                    DeviceCaptureCaption(stage: stage, actions: actions)
                                }
                            }
                            .frame(maxWidth: 420)
                            .padding(.top, 20)
                            .transition(.asymmetric(insertion: .opacity.animation(.easeInOut(duration: 0.3).delay(0.2)),
                                                    removal: .opacity.animation(.easeIn(duration: 0.15))))
                        }
                    }
                    .padding(.top, Fit.belowRow * scale)
                }
                .padding(.vertical, 24)
                .frame(width: geo.size.width)
                .frame(minHeight: geo.size.height)
                // The one animation for where things are; the parts animate only their own looks.
                .animation(.easeInOut(duration: 0.5).delay(shown == .guide ? 0.45 : 0), value: shown)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        // A scaled picture never draws over the sidebar.
        .clipped()
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            followPhase(phase)
            if let pinnedStep { step = pinnedStep }
            restLoops()
        }
        .onChange(of: phase) { _, target in followPhase(target) }
        .onChange(of: pinnedStep) { _, pinned in
            if let pinned { step = pinned }
        }
        .onChange(of: shown) { _, shown in
            guard shown != .guide else { return }
            step = pinnedStep ?? 0
            // Removed under the pointer, the checklist never hears it leave.
            hovering = false
        }
        .onChange(of: isAndroid ? model.androidStage.device?.serial : stage.device?.udid) {
            step = pinnedStep ?? 0
        }
        // Walks through the steps until the device restarts; after that only the last one is left.
        .onChange(of: AdvanceKey(shown: shown, step: step, paused: hovering || pinnedStep != nil), initial: true) {
            scheduleAdvance()
        }
        .onChange(of: appearsActive) { restLoops() }
    }

    // MARK: Timing

    // A device that's already there still plugs in on screen, a moment after the view is up.
    private func followPhase(_ target: GuidePhase) {
        phaseToken += 1
        let token = phaseToken
        let apply = {
            guard token == phaseToken else { return }
            if !shown.isPlugged, target.isPlugged { plugs += 1 }
            if target == .guide, shown != .guide { opening = true }
            shown = target
        }
        if shown == .waiting, target != .waiting, !reduceMotion {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: apply)
        } else {
            apply()
        }
    }

    private func scheduleAdvance() {
        advanceToken += 1
        let token = advanceToken
        guard shown == .guide, !hovering, pinnedStep == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (opening ? 2.8 : 2.2)) {
            // The device started restarting just as the timer fired: stay on the pinned step.
            guard token == advanceToken, pinnedStep == nil else { return }
            opening = false
            withAnimation(.easeInOut(duration: 0.25)) { step = (step + 1) % (DeveloperModeChecklist.count + 1) }
        }
    }

    // The guide can stay up all day waiting for a device, and each looping frame lays the window out.
    private func restLoops() {
        loopToken += 1
        let token = loopToken
        loopsRun = appearsActive
        guard appearsActive else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            guard token == loopToken else { return }
            loopsRun = false
        }
    }

    // MARK: Row

    private var devicePicker: some View {
        Menu {
            if isAndroid {
                ForEach(model.androidDevices, id: \.serial) { device in
                    Button(device.name) { actions.selectDevice(device.serial) }
                }
            } else {
                ForEach(model.devices, id: \.udid) { device in
                    Button(device.name) { actions.selectDevice(device.udid) }
                }
            }
        } label: {
            Label(deviceName ?? "Choose a Device", systemImage: isAndroid ? "smartphone" : "iphone")
        }
        .menuStyle(.button)
        .fixedSize()
        .help("Several devices are plugged in: choose the one to capture")
    }

    private var row: some View {
        HStack(spacing: 0) {
            phoneNode
                .frame(width: Fit.phone)
            ConnectionLine(filled: lineFilled, flow: lineFlow, running: loopsRun)
                .overlay(alignment: .bottom) {
                    HStack(spacing: 4) {
                        Image(systemName: "cable.connector")
                        Text("USB")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .offset(y: -18)
                }
                .frame(width: Fit.line)
                .padding(.horizontal, Fit.linePadding)
            macNode
                .frame(width: Fit.mac)
        }
        .accessibilityHidden(true)
    }

    private var phoneNode: some View {
        PhoneArt(isIPad: !isAndroid && stage.device?.isIPad == true, isAndroid: isAndroid,
                 attention: shown == .guide || (isAndroid ? model.androidStage.needsAttention : stage.needsAttention)) {
            PhoneScreen(glyph: screenGlyph, lead: opening ? 0.6 : 0)
        }
        .overlay(alignment: .topTrailing) {
            DeveloperModeBadge()
                .animation(.spring(response: 0.35, dampingFraction: 0.5).delay(shown == .guide ? 0.4 : 0)) {
                    $0.scaleEffect(shown == .guide ? 1 : 0.01).opacity(shown == .guide ? 1 : 0)
                }
                .offset(x: 13, y: -11)
        }
        .keyframeAnimator(initialValue: 0.0, trigger: plugs) { content, y in
            content.offset(y: y)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(0, duration: 0.3)
                CubicKeyframe(-3, duration: 0.12)
                CubicKeyframe(0, duration: 0.18)
            }
        }
        .background(alignment: .top) {
            Cable(plugged: shown.isPlugged, running: loopsRun)
                .offset(y: PhoneArt<EmptyView>.height - 10)
                .transition(.opacity)
        }
        .overlay(alignment: .bottom) { PortRipple(trigger: plugs) }
        .overlay(alignment: .top) {
            Text(deviceName ?? (isAndroid ? "Android device" : "iPhone or iPad"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .offset(y: -26)
        }
    }

    private var macNode: some View {
        MacArt(kind: MacKind.current, ready: shown == .capturing)
            .overlay(alignment: .bottom) {
                Text("This Mac")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .offset(y: 28)
            }
    }

    private func checklist(arrowX: CGFloat) -> some View {
        DeveloperModeChecklist(
            name: stage.device?.name ?? stage.device?.kindName ?? "The device",
            step: step,
            arrowX: arrowX,
            waiting: waitingText,
            hasDevice: !isRestarting,
            openXcode: actions.openXcode,
            reconnect: actions.reconnect
        )
    }

    private var waitingText: String {
        guard let name = stage.device?.name else { return "Waiting…" }
        return isRestarting ? "Waiting for \(name) to restart…" : "Waiting for \(name)…"
    }

    // MARK: State

    private var isRestarting: Bool { if case .restarting = stage { true } else { false } }

    /// Restarting, or back from the restart: the first three steps are done.
    private var pinnedStep: Int? {
        switch stage {
        case .restarting, .developerMode(_, afterRestart: true): DeveloperModeChecklist.count - 1
        default: nil
        }
    }

    private var lineFilled: Bool {
        switch shown {
        case .waiting: false
        case .guide: !isRestarting
        case .connected: isAndroid ? model.androidStage.isLinkUp : stage.isTrustedAndSupported
        case .capturing: true
        }
    }

    private var lineFlow: ConnectionLine.Flow {
        switch shown {
        case .waiting: .invite
        case .capturing: .data
        case .connected: isStarting ? .data : .none
        case .guide: .none
        }
    }

    private var isStarting: Bool {
        if isAndroid { if case .starting = model.androidStage { return true } else { return false } }
        if case .starting = stage { return true }
        return false
    }

    private var screenGlyph: PhoneScreen.Glyph {
        if isAndroid { return model.androidStage.screenGlyph }
        return switch stage {
        case .loading, .waiting, .toolsMissing: .clock
        case .issue(_, .notTrusted): .trust
        case .issue(_, .osTooOld): .update
        case .issue(_, .developerModeOff), .developerMode: .step(min(step, DeveloperModeChecklist.count - 1))
        case .restarting: .restarting
        case .ready: .connected
        case .starting: .connecting
        case .capturing: .capturing
        case .failed: .failed
        }
    }
}

/// What the picture shows: waiting for a cable, plugged in, the Developer Mode checklist, or capturing.
private enum GuidePhase: Equatable {
    case waiting, connected, guide, capturing
    var isPlugged: Bool { self != .waiting }
}

private extension DeviceCaptureStage {
    var guidePhase: GuidePhase {
        switch self {
        case .loading, .toolsMissing, .waiting: .waiting
        case .issue, .ready, .starting, .failed: .connected
        case .developerMode, .restarting: .guide
        case .capturing: .capturing
        }
    }

    var needsAttention: Bool {
        if case .issue = self { true } else { false }
    }

    var isTrustedAndSupported: Bool {
        if case .issue = self { false } else { true }
    }
}

private extension AndroidCaptureStage {
    var guidePhase: GuidePhase {
        switch self {
        case .loading, .adbMissing, .waiting: .waiting
        case .issue, .ready, .starting, .failed: .connected
        case .capturing: .capturing
        }
    }

    var needsAttention: Bool {
        if case .issue = self { true } else { false }
    }

    /// adb reaches the device: the line fills even when root or the cable is still missing.
    var isLinkUp: Bool {
        switch self {
        case .issue(_, .unauthorized), .issue(_, .offline), .issue(_, .unavailable): false
        default: true
        }
    }

    var screenGlyph: PhoneScreen.Glyph {
        switch self {
        case .loading, .adbMissing, .waiting: .clock
        case .issue(_, .unauthorized): .allow
        case .issue(_, .offline), .issue(_, .unavailable), .issue(_, .wireless): .failed
        case .issue(_, .needsRoot): .root
        case .ready: .connected
        case .starting: .connecting
        case .capturing: .capturing
        case .failed: .failed
        }
    }
}

private struct AdvanceKey: Equatable {
    var shown: GuidePhase
    var step: Int
    var paused: Bool
}

/// The row at its own compact size; a narrower column scales it down as one picture.
private enum Fit {
    static let margin: CGFloat = 32
    static let width: CGFloat = 370
    static let rowHeight: CGFloat = 190
    static let phone: CGFloat = 90
    static let mac: CGFloat = 120
    static let linePadding: CGFloat = 8
    static var line: CGFloat { width - phone - mac - 2 * linePadding }
    /// From the row to what's under it, clear of the cable.
    static let belowRow: CGFloat = 36

    /// Fits the column's width; with room to spare it grows a little, unless the checklist needs the height.
    static func scale(available: CGFloat, height: CGFloat, guide: Bool) -> CGFloat {
        let roomy = guide ? 1 : min(1.3, max(1, height * 0.4 / rowHeight))
        return max(0.6, min(roomy, available / width))
    }
}

private enum GuideColor {
    static let outline = Color.primary.opacity(0.32)
    static let dash = Color.primary.opacity(0.2)
    static let tip = Color.primary.opacity(0.48)
    static let screen = Color(nsColor: .controlBackgroundColor)
    /// Connected and data moving (orange is Developer Mode's, even with an orange system accent).
    static let link = Color.blue
}

// MARK: - Caption

/// A caption's layout, shared by the iPhone and Android guides: what's going on, the next step's buttons,
/// a footnote, and a spinner while waiting on the device.
struct GuideCaption<Buttons: View>: View {
    var title: String
    var detail: String?
    var footnote: String? = nil
    var waitingLabel: String?
    @ViewBuilder var buttons: Buttons

    var body: some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.title2.weight(.semibold))
            if let detail {
                Text(detail)
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
            }
            buttons
                .controlSize(.large)
                .padding(.top, 14)
            if let waitingLabel {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(waitingLabel)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 6)
            }
            if let footnote {
                Text(footnote)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 10)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Under the picture when the checklist isn't up: what's going on, and the button for what's next.
private struct DeviceCaptureCaption: View {
    let stage: DeviceCaptureStage
    let actions: DeviceCaptureGuideActions

    var body: some View {
        GuideCaption(title: title, detail: detail, waitingLabel: waitingLabel) { buttons }
    }

    private var title: String {
        switch stage {
        case .loading: "Looking for Devices…"
        case .toolsMissing(.xcodeNotSetUp): "Open Xcode Once"
        case .toolsMissing(.devicectlFailed): "Can't Read Your Devices"
        case .toolsMissing: "Install Xcode"
        case .waiting: "Connect a Device"
        case .issue(let device, .notTrusted): "Trust This Mac on \(device.name)"
        case .issue(let device, .osTooOld(let version)): "\(device.platformName) \(version) Isn't Supported"
        case .issue, .developerMode, .restarting: "Turn On Developer Mode"
        case .ready(let device): "\(device.name) Is Ready"
        case .starting(let device): "Starting Capture on \(device.name)…"
        case .capturing(let device, _): "Capturing \(device.name)"
        case .failed: "Couldn't Start Capturing"
        }
    }

    private var detail: String? {
        switch stage {
        case .loading:
            nil
        case .toolsMissing(.xcodeNotSetUp):
            "Xcode installs Apple's device tools the first time it opens. Open Xcode, let it finish, then come back."
        case .toolsMissing(.devicectlFailed(let message)):
            "Xcode's device tool didn't answer: \(message) Open Xcode once so it can finish setting up (accept its license if it asks), then check again."
        case .toolsMissing:
            "TCP Viewer captures an iPhone's traffic with Apple's developer tools, which come with Xcode. Install Xcode and open it once."
        case .waiting:
            "Plug in an iPhone or iPad with iOS \(IOSDeviceSupport.minimumMajorVersion) or later, unlock it and tap Trust."
        case .issue(let device, .notTrusted):
            "Unlock \(device.name), tap Trust and enter its passcode. No prompt? Unplug the cable and plug it back in."
        case .issue(let device, .osTooOld):
            "TCP Viewer captures from \(device.platformName) \(IOSDeviceSupport.minimumMajorVersion) or later. Update the \(device.kindName) in Settings › General › Software Update, then plug it in again."
        case .issue, .developerMode, .restarting:
            nil
        case .ready(let device):
            [device.modelName, device.osVersion.map { "\(device.platformName) \($0)" }].compactMap { $0 }.joined(separator: " · ")
        case .starting:
            "Starting the device's capture interface."
        case .capturing(let device, let interfaceName):
            "TCP, UDP and every other packet from the apps on \(device.name) shows up in Packets, captured on \(interfaceName)."
        case .failed(_, let message):
            message
        }
    }

    @ViewBuilder private var buttons: some View {
        switch stage {
        case .toolsMissing(.xcodeNotSetUp), .toolsMissing(.devicectlFailed):
            HStack(spacing: 10) {
                Button("Open Xcode", action: actions.openXcode)
                    .buttonStyle(.borderedProminent)
                Button("Check Again", action: actions.reconnect)
            }
        case .toolsMissing:
            HStack(spacing: 10) {
                Button("Download Xcode", action: actions.downloadXcode)
                    .buttonStyle(.borderedProminent)
                    .help("Opens Xcode in the Mac App Store")
                Button("Check Again", action: actions.reconnect)
            }
        case .ready:
            Button(action: actions.startCapture) {
                Label("Start Capturing", systemImage: "record.circle")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        case .capturing:
            HStack(spacing: 10) {
                Button("Show Packets", action: actions.showPackets)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                Button("Stop Capture", action: actions.stopCapture)
            }
        case .failed:
            Button("Try Again", action: actions.startCapture)
                .buttonStyle(.borderedProminent)
        default:
            EmptyView()
        }
    }

    private var waitingLabel: String? {
        switch stage {
        case .issue(let device, .notTrusted): "Waiting for \(device.name)…"
        case .starting: "Starting…"
        default: nil
        }
    }
}

// MARK: - Drawing

/// A dashed line that fills in as the device connects, with dots moving along it.
private struct ConnectionLine: View {
    enum Flow { case none, invite, data }

    var filled: Bool
    var flow: Flow
    /// Off: no dots.
    var running: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A shape, not a path drawn in a GeometryReader: it stretches along with layout animations.
        HorizontalLine()
            .stroke(GuideColor.dash, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 5]))
            .frame(height: 8)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(GuideColor.link)
                        .animation(.easeOut(duration: 0.5).delay(filled ? 0.4 : 0)) {
                            $0.frame(width: filled ? geo.size.width : 0, height: 2)
                        }
                        .frame(maxHeight: .infinity)
                }
            }
            .overlay {
                if flow != .none, running, !reduceMotion {
                    FlowingDots(invite: flow == .invite)
                }
            }
    }
}

private struct HorizontalLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

/// The looping hints move slowly: 30 frames a second is plenty (each frame lays the window out).
private let guideFrameRate = 1.0 / 30

private struct FlowingDots: View {
    /// One slow grey dot (plug a device in) instead of quick blue ones (data moving).
    var invite: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: guideFrameRate)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            Canvas { gc, size in
                let period = invite ? 2.4 : 1.4
                for offset in invite ? [0.0] : [0.0, 0.5] {
                    var progress = (time / period + offset).truncatingRemainder(dividingBy: 1)
                    if invite { progress = 0.5 - cos(progress * .pi) / 2 }
                    let alpha = min(1, min(progress, 1 - progress) / 0.15)
                    let rect = CGRect(x: progress * (size.width - 8), y: 0, width: 8, height: 8)
                    let color = invite ? Color.primary.opacity(0.35 * alpha) : GuideColor.link.opacity(alpha)
                    gc.fill(Path(ellipseIn: rect), with: .color(color))
                }
            }
        }
    }
}

/// An iPhone (or iPad) outline with its screen.
private struct PhoneArt<Screen: View>: View {
    static var height: CGFloat { 120 }
    var isIPad: Bool
    var isAndroid = false
    /// Something to do on the device: an orange outline.
    var attention: Bool
    @ViewBuilder var screen: Screen

    var body: some View {
        let radius: CGFloat = isIPad ? 11 : 15
        let outline = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack(alignment: .top) {
            // Opaque, so the cable's tip disappears into the port.
            RoundedRectangle(cornerRadius: radius - 3, style: .continuous)
                .fill(GuideColor.screen)
                .padding(3)
            screen
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: radius - 3, style: .continuous))
                .padding(3)
            if isIPad {
                Circle().fill(GuideColor.outline).frame(width: 4, height: 4).padding(.top, 7)
            } else if isAndroid {
                Circle().fill(.black).frame(width: 6, height: 6).padding(.top, 8)
            } else {
                Capsule().fill(.black).frame(width: 18, height: 5).padding(.top, 8)
            }
            outline.strokeBorder(GuideColor.outline, lineWidth: 3)
            outline.strokeBorder(Color.orange, lineWidth: 3)
                .animation(.easeInOut(duration: 0.4)) { $0.opacity(attention ? 1 : 0) }
        }
        .frame(width: isIPad ? 86 : 60, height: Self.height)
        .overlay(alignment: .bottom) {
            // The port, where the cable goes.
            Capsule()
                .fill(.black.opacity(0.55))
                .frame(width: 12, height: 2.5)
                .padding(.bottom, 0.5)
        }
        .overlay(alignment: .topLeading) {
            VStack(spacing: 6) {
                Capsule().frame(width: 3, height: 13)
                Capsule().frame(width: 3, height: 13)
            }
            .foregroundStyle(GuideColor.outline)
            .offset(x: -6, y: 28)
        }
        .overlay(alignment: .topTrailing) {
            Capsule()
                .fill(GuideColor.outline)
                .frame(width: 3, height: 22)
                .offset(x: 6, y: 36)
        }
    }
}

/// This Mac as it is: a MacBook, an iMac, or a Mac mini, Mac Studio or Mac Pro next to its display.
/// Its screen lights up while it captures the device.
private struct MacArt: View {
    var kind: MacKind
    var ready: Bool

    var body: some View {
        switch kind {
        case .laptop:
            VStack(spacing: 0) {
                ScreenFace(ready: ready, outline: UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6,
                                                                         style: .continuous))
                    .frame(width: 102, height: 67)
                UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4, style: .continuous)
                    .fill(GuideColor.outline)
                    .frame(width: 120, height: 6)
            }
        case .iMac:
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    ScreenFace(ready: ready, outline: UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6,
                                                                             style: .continuous), stroked: false)
                        .frame(height: 58)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(GuideColor.outline, lineWidth: 2.5)
                    // The chin.
                    Rectangle()
                        .fill(GuideColor.outline)
                        .frame(height: 2)
                        .padding(.top, 57)
                        .padding(.horizontal, 2)
                }
                .frame(width: 102, height: 70)
                Stand(neck: 21)
            }
        case .mini, .studio, .pro:
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    ScreenFace(ready: ready, outline: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .frame(width: 90, height: 58)
                    Stand(neck: 16)
                }
                .offset(x: -12)
                DesktopBox(kind: kind)
                    .offset(x: 35)
            }
        }
    }
}

/// A display's screen: blank, then packets arriving from the device.
private struct ScreenFace<Outline: InsettableShape>: View {
    var ready: Bool
    var outline: Outline
    var stroked = true

    var body: some View {
        outline
            .fill(GuideColor.link.opacity(0.18))
            .animation(.easeInOut(duration: 0.4).delay(ready ? 0.3 : 0)) { $0.opacity(ready ? 1 : 0) }
            .overlay {
                if stroked { outline.strokeBorder(GuideColor.outline, lineWidth: 2.5) }
            }
            .overlay {
                // A packet list: a few rows arriving.
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(0..<4, id: \.self) { index in
                        Capsule()
                            .fill(GuideColor.link.opacity(index == 0 ? 0.9 : 0.45))
                            .frame(width: [36, 28, 40, 22][index], height: 3)
                    }
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.6).delay(ready ? 0.5 : 0)) {
                    $0.scaleEffect(ready ? 1 : 0.5).opacity(ready ? 1 : 0)
                }
            }
    }
}

/// A display's neck and foot.
private struct Stand: View {
    var neck: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(GuideColor.dash)
                .frame(width: neck, height: 10)
            Capsule()
                .fill(GuideColor.outline)
                .frame(width: neck * 2, height: 4)
        }
    }
}

/// The Mac mini, Mac Studio or Mac Pro on the desk, in front of its display.
private struct DesktopBox: View {
    var kind: MacKind

    var body: some View {
        let size: CGSize = switch kind {
        case .mini: CGSize(width: 40, height: 14)
        case .studio: CGSize(width: 35, height: 23)
        default: CGSize(width: 30, height: 53)
        }
        let shape = RoundedRectangle(cornerRadius: kind == .mini ? 5 : 6, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            // Opaque: it stands in front of the display's foot.
            shape.fill(Color(nsColor: .windowBackgroundColor))
            shape.strokeBorder(GuideColor.outline, lineWidth: 2.5)
            if kind == .pro {
                // The lattice grille.
                VStack(spacing: 3.5) {
                    ForEach(0..<7, id: \.self) { _ in
                        HStack(spacing: 3.5) {
                            ForEach(0..<4, id: \.self) { _ in
                                Circle().fill(GuideColor.dash).frame(width: 3, height: 3)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // The status light.
                Circle()
                    .fill(GuideColor.tip)
                    .frame(width: 3, height: 3)
                    .padding(.leading, 6)
                    .padding(.bottom, kind == .mini ? 5 : 6)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

/// A short USB-C lead coming up from below; it reaches for the port until a device is connected.
private struct Cable: View {
    var plugged: Bool
    /// Off: it rests just below the port.
    var running: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var reaching: Bool { !plugged && running && !reduceMotion }

    var body: some View {
        TimelineView(.animation(minimumInterval: guideFrameRate, paused: !reaching)) { context in
            let reach = 9 * cos(context.date.timeIntervalSinceReferenceDate * 2 * .pi / 2.2)
            VStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(GuideColor.tip)
                    .frame(width: 10, height: 10)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(GuideColor.outline)
                    .frame(width: 16, height: 24)
                    .padding(.top, -3)
                Capsule()
                    .fill(GuideColor.outline)
                    .frame(width: 5, height: 40)
                    .mask {
                        LinearGradient(stops: [.init(color: .black, location: 0.2), .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .padding(.top, -2)
            }
            // Snaps in when it plugs; follows the clock (no animation) while reaching.
            .animation(reaching ? nil : .spring(response: 0.35, dampingFraction: 0.55)) {
                $0.offset(y: plugged ? 0 : reaching ? 19 + reach : 12)
            }
        }
    }
}

private struct PortRipple: View {
    var trigger: Int

    private struct Ring {
        var scale = 0.3
        var opacity = 0.0
    }

    var body: some View {
        Circle()
            .strokeBorder(GuideColor.link, lineWidth: 2)
            .frame(width: 24, height: 24)
            .keyframeAnimator(initialValue: Ring(), trigger: trigger) { content, ring in
                content.scaleEffect(ring.scale).opacity(ring.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.scale) {
                    LinearKeyframe(0.3, duration: 0.35)
                    CubicKeyframe(2.4, duration: 0.7)
                }
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(0, duration: 0.35)
                    LinearKeyframe(0.9, duration: 0.01)
                    LinearKeyframe(0, duration: 0.69)
                }
            }
            .offset(y: 12)
            .allowsHitTesting(false)
    }
}

private struct DeveloperModeBadge: View {
    var body: some View {
        Image(systemName: "hammer.fill")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.orange)
            .frame(width: 24, height: 24)
            .background(Color.orange.opacity(0.18), in: Circle())
            .background(Color(nsColor: .windowBackgroundColor), in: Circle())
            .overlay { Circle().strokeBorder(Color.orange.opacity(0.45), lineWidth: 0.5) }
    }
}

/// What the drawn device's screen shows: the time, then what to do on it.
private struct PhoneScreen: View {
    enum Glyph: Hashable {
        case clock, trust, update, connecting, step(Int), restarting, connected, capturing, failed
        /// Android: allow USB debugging, and root.
        case allow, root
    }

    var glyph: Glyph
    /// Seconds before a step's animation starts (the checklist is still opening).
    var lead: Double

    var body: some View {
        ZStack {
            content
                .id(glyph)
                .transition(AnyTransition.opacity.combined(with: .scale(scale: 0.9))
                    .animation(.easeInOut(duration: 0.3)))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var content: some View {
        switch glyph {
        case .clock:
            VStack(spacing: 3) {
                Image(systemName: "lock.fill").font(.system(size: 9))
                TimelineView(.everyMinute) { context in
                    Text(context.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                }
            }
            .foregroundStyle(.primary)
        case .trust:
            labeled("Trust") { tile(Image(systemName: "lock.shield.fill")) }
        case .update:
            labeled("Update") { tile(Image(systemName: "arrow.down.circle.fill")) }
        case .allow:
            labeled("Allow") { tile(Image(systemName: "checkmark.shield.fill")) }
        case .root:
            labeled("Root") { tile(Image(systemName: "number")) }
        case .connecting:
            ProgressView().controlSize(.small)
        case .step(0):
            labeled("Settings") { tile(Image(systemName: "gearshape.fill")) }
        case .step(1):
            labeled("Developer\nMode") { MiniToggle(width: 26, delay: lead + 0.7) }
        case .step(2):
            labeled("Restart") { tile(SpinningSymbol(name: "arrow.clockwise")) }
        case .step:
            labeled("Passcode") { PasscodeDots(size: 6, spacing: 4, lead: lead + 0.3) }
        case .restarting:
            ZStack {
                Color.black
                ProgressView().controlSize(.small).environment(\.colorScheme, .dark)
            }
        case .connected:
            labeled("Connected") {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.green)
                    .frame(width: 26, height: 26)
                    .background(Color.green.opacity(0.16), in: Circle())
            }
        case .capturing:
            labeled("Capturing") {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(GuideColor.link)
                    .frame(width: 26, height: 26)
                    .background(GuideColor.link.opacity(0.16), in: Circle())
            }
        case .failed:
            labeled("Try Again") { tile(Image(systemName: "exclamationmark.triangle.fill")) }
        }
    }

    private func labeled<Icon: View>(_ title: String, @ViewBuilder icon: () -> Icon) -> some View {
        VStack(spacing: 6) {
            icon()
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func tile(_ icon: some View) -> some View {
        icon
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .frame(width: 26, height: 26)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - The checklist

/// The steps to turn on Developer Mode, in a callout under the device: done ones ticked, the one to
/// do now highlighted.
private struct DeveloperModeChecklist: View {
    static let count = 4

    let name: String
    /// The step to do now; `count` when all show done.
    let step: Int
    var arrowX: CGFloat
    var waiting: String
    /// Connected: its actions show (not while it restarts).
    var hasDevice: Bool
    var openXcode: () -> Void
    var reconnect: () -> Void

    var body: some View {
        let callout = Callout(arrowX: arrowX)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "hammer.fill")
                    .foregroundStyle(.orange)
                    .frame(width: 18)
                Text("Turn On Developer Mode")
                    .font(.headline)
            }
            Text("\(name) needs it before this Mac can capture its traffic.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 26)
                .padding(.top, 2)
            VStack(spacing: 2) {
                ForEach(0..<Self.count, id: \.self) { index in
                    ChecklistRow(index: index, state: index < step ? .done : index == step ? .current : .pending)
                }
            }
            .padding(.top, 10)
            Divider()
                .padding(.vertical, 10)
            if hasDevice {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { xcodeButton; reconnectButton }
                    VStack(alignment: .leading, spacing: 8) { xcodeButton; reconnectButton }
                }
                .padding(.bottom, 8)
                Text("No Developer Mode in Settings? It shows up once Xcode sees the device: open Xcode with it plugged in.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 8)
            }
            waitingLabel
        }
        .padding(EdgeInsets(top: 14 + Callout.arrowHeight, leading: 14, bottom: 12, trailing: 14))
        .background {
            // Opaque, with a tint over it, as a popover.
            callout
                .fill(Color(nsColor: .windowBackgroundColor))
                .overlay { callout.fill(.quaternary.opacity(0.5)) }
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        }
        .overlay { callout.stroke(.separator, lineWidth: 1) }
    }

    private var xcodeButton: some View {
        Button("Open Xcode", action: openXcode)
            .help("Developer Mode stays hidden in Settings until a developer tool like Xcode sees the device")
    }

    private var reconnectButton: some View {
        Button("Reconnect", action: reconnect)
    }

    private var waitingLabel: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text(waiting)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

private struct ChecklistRow: View {
    enum StepState { case pending, current, done }

    let index: Int
    let state: StepState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Step 2's switch turns on a moment after the step comes up.
    @State private var switchedOn = false
    /// Step 3's arrow turns once as the step comes up.
    @State private var turned = false
    @State private var token = 0

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .strokeBorder(state == .current ? GuideColor.link : GuideColor.dash, lineWidth: 1)
                    .opacity(state == .done ? 0 : 1)
                Circle()
                    .fill(Color.green.opacity(0.18))
                    .opacity(state == .done ? 1 : 0)
                if state == .done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.green)
                } else {
                    Text("\(index + 1)")
                        .font(.caption)
                }
            }
            .frame(width: 20, height: 20)
            label
            Spacer(minLength: 4)
            accessory
        }
        .foregroundStyle(state == .current ? AnyShapeStyle(GuideColor.link) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(state == .current ? GuideColor.link.opacity(0.14) : .clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityValue(state == .done ? "Done" : state == .current ? "Now" : "")
        .onChange(of: state, initial: true) { _, state in animate(for: state) }
    }

    private func animate(for state: StepState) {
        token += 1
        let current = token
        switchedOn = state == .done
        turned = false
        guard state == .current else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard current == token else { return }
            withAnimation(.snappy(duration: 0.3)) { switchedOn = true }
            if !reduceMotion { withAnimation(.easeInOut(duration: 0.9)) { turned = true } }
        }
    }

    @ViewBuilder private var label: some View {
        switch index {
        case 0:
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    Text("Open")
                    Text("Settings › Privacy & Security")
                        .font(.callout.monospaced())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .fixedSize()
                Text("Open Settings › Privacy & Security")
            }
        case 1: Text("Scroll down, turn on Developer Mode")
        case 2: Text("Tap Restart")
        default: Text("Unlock, tap Turn On, enter the passcode")
        }
    }

    @ViewBuilder private var accessory: some View {
        switch index {
        case 1:
            SwitchGlyph(on: switchedOn, width: 26)
        case 2:
            Image(systemName: "arrow.clockwise")
                .rotationEffect(.degrees(turned ? 360 : 0))
        default:
            EmptyView()
        }
    }
}

/// A rounded rectangle with an arrow on top, pointing up at the device.
private struct Callout: Shape {
    static let arrowHeight: CGFloat = 8
    /// The arrow's tip, from the left edge.
    var arrowX: CGFloat
    var radius: CGFloat = 12

    func path(in rect: CGRect) -> Path {
        let top = rect.minY + Self.arrowHeight
        let tip = rect.minX + min(max(arrowX, radius + Self.arrowHeight), rect.width - radius - Self.arrowHeight)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + radius, y: top))
        path.addLine(to: CGPoint(x: tip - Self.arrowHeight, y: top))
        path.addLine(to: CGPoint(x: tip, y: rect.minY))
        path.addLine(to: CGPoint(x: tip + Self.arrowHeight, y: top))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: top), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: top), radius: radius)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: top), tangent2End: CGPoint(x: rect.maxX, y: top), radius: radius)
        path.closeSubpath()
        return path
    }
}

/// A Settings switch.
private struct SwitchGlyph: View {
    var on: Bool
    var width: CGFloat

    var body: some View {
        Capsule()
            .fill(on ? Color.green : GuideColor.dash)
            .frame(width: width, height: width * 0.6)
            .overlay(alignment: on ? .trailing : .leading) {
                Circle()
                    .fill(.white)
                    .padding(2)
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
            }
    }
}

/// A switch that turns on after `delay`.
private struct MiniToggle: View {
    var width: CGFloat
    var delay: Double
    @State private var on = false

    var body: some View {
        SwitchGlyph(on: on, width: width)
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    withAnimation(.snappy(duration: 0.3)) { on = true }
                }
            }
    }
}

/// Passcode dots filling one by one.
private struct PasscodeDots: View {
    var count = 4
    var size: CGFloat
    var spacing: CGFloat
    var lead: Double
    @State private var filled = 0

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(index < filled ? Color.secondary : .clear)
                    .overlay { Circle().strokeBorder(.secondary, lineWidth: 1) }
                    .frame(width: size, height: size)
            }
        }
        .onAppear {
            for index in 1...count {
                DispatchQueue.main.asyncAfter(deadline: .now() + lead + 0.3 * Double(index - 1)) {
                    withAnimation(.easeOut(duration: 0.1)) { filled = index }
                }
            }
        }
    }
}

private struct SpinningSymbol: View {
    var name: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        TimelineView(.animation(minimumInterval: guideFrameRate, paused: reduceMotion || !appearsActive)) { context in
            let degrees = (context.date.timeIntervalSinceReferenceDate * 300).truncatingRemainder(dividingBy: 360)
            Image(systemName: name)
                .rotationEffect(.degrees(reduceMotion ? 0 : degrees))
        }
    }
}
