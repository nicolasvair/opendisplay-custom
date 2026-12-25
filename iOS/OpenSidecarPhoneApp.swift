import SwiftUI
import AVFoundation
import UIKit
import Combine

/// "iPad" or "iPhone" — so UI copy names the device the user is holding.
let deviceKind = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"

/// Landing page — hosts the Mac app download and explains the two-app setup.
let macAppURL = URL(string: "https://peetzweg.github.io/opendisplay/")!

@main
struct OpenSidecarPhoneApp: App {
    var body: some Scene {
        WindowGroup {
            ReceiverScreen()
        }
    }
}

// MARK: - Shake to open settings

extension Notification.Name {
    static let deviceDidShake = Notification.Name("deviceDidShake")
}

extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            NotificationCenter.default.post(name: .deviceDidShake, object: nil)
        }
        super.motionEnded(motion, with: event)
    }
}

// MARK: - Root screen

struct ReceiverScreen: View {
    @StateObject private var model = ReceiverModel()
    @StateObject private var versionGate = VersionGate()
    @ObservedObject private var controls = LocalControls.shared
    @State private var showSettings = false
    @State private var showOnboarding = false
    @State private var nagDismissed = false
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("showAnalytics") private var showAnalytics = false
    @AppStorage("metalRenderer") private var metalRenderer = false
    // First-run onboarding (issue #49): explain the Mac app is required.
    // Shown until either the user dismisses it or the device connects once.
    @AppStorage("hasConnectedBefore") private var hasConnectedBefore = false
    @AppStorage("onboardingDismissed") private var onboardingDismissed = false

    // Streaming = connected (or holding the last picture through a reconnect)
    // and the video format is known.
    private var isStreaming: Bool {
        (model.receiver.connected || model.receiver.holdingPicture) && model.receiver.videoSize != .zero
    }

    /// iPhone mirroring gets its own layout, portrait or landscape: the Mac
    /// screen inside a big trackpad (PhoneMirrorLayout). Everything else
    /// keeps the picture-plus-bar layout.
    private var phoneMirror: Bool {
        deviceKind == "iPhone" && isStreaming && model.receiver.senderMode == "mirror"
    }

    // Below the force floor → present the blocking gate (issue #135). The
    // fullScreenCover binding's setter is a no-op so the user can't dismiss it.
    private var requiredUpdate: VersionGate.Update? {
        if case let .required(update) = versionGate.status { return update }
        return nil
    }

    // Soft nag: shown once per launch, dismissible.
    private var recommendedUpdate: VersionGate.Update? {
        if case let .recommended(update) = versionGate.status, !nagDismissed { return update }
        return nil
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if isStreaming {
                    Color.black.ignoresSafeArea()
                    if phoneMirror {
                        PhoneMirrorLayout(receiver: model.receiver, useMetal: metalRenderer)
                    } else {
                        // The picture fills the screen above the local control
                        // bar; the Mac was told the desktop is that much shorter.
                        // The keyboard floats over it without resizing anything.
                        VStack(spacing: 0) {
                            VideoLayerView(displayLayer: model.receiver.displayLayer,
                                           receiver: model.receiver,
                                           useMetal: metalRenderer)
                                .id(metalRenderer)   // rebuild the layer tree on toggle
                                // Slide clear of a docked keyboard ("Décaler").
                                // Before the overlay, so the keys row stays put.
                                .offset(y: -controls.keyboardShift)
                                // Glide when the keyboard comes or goes; track
                                // the cursor frame by frame.
                                .animation(controls.animateShift ? .easeOut(duration: 0.25) : nil,
                                           value: controls.keyboardShift)
                                .overlay(MacKeysRow(), alignment: .bottom)
                            LocalControlBar(receiver: model.receiver)
                                // iPhone: ride above a docked keyboard, else
                                // the bar (and the keyboard toggle) is hidden.
                                .offset(y: LocalControls.barRaisedAboveKeyboard
                                        ? -controls.dockedKeyboardHeight : 0)
                                .animation(.easeOut(duration: 0.25), value: controls.dockedKeyboardHeight)
                        }
                        .ignoresSafeArea()
                    }
                    if model.receiver.interrupted { ReconnectingOverlay() }
                    DictationOverlay()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    if showAnalytics {
                        VStack {
                            Spacer()
                            PerfOverlay(stats: model.receiver.perf,
                                        videoSize: model.receiver.videoSize)
                                .padding(.bottom, 10)
                        }
                        .allowsHitTesting(false)   // never block touch input
                    }
                } else {
                    IdleView(receiver: model.receiver, remote: model.remote,
                             showSettings: $showSettings)
                }
            }
            .onAppear { model.receiver.setOrientation(portrait: geo.size.height > geo.size.width) }
            .onChange(of: geo.size) { size in
                model.receiver.setOrientation(portrait: size.height > size.width)
            }
            .sheet(isPresented: $showOnboarding) {
                OnboardingView { onboardingDismissed = true }
            }
        }
        .ignoresSafeArea(edges: isStreaming ? .all : [])
        .statusBarHidden(isStreaming)
        .systemOverlaysHidden(isStreaming)
        .sheet(isPresented: $showSettings) {
            SettingsView(receiver: model.receiver, remote: model.remote)
        }
        // Below the force floor → blocking gate. Setter is a no-op: the user
        // cannot dismiss it, only update.
        .fullScreenCover(item: Binding(get: { requiredUpdate }, set: { _ in })) { update in
            UpdateRequiredView(update: update)
        }
        // At/above the floor but behind the recommended version → soft nag.
        .alert("Update available",
               isPresented: Binding(get: { recommendedUpdate != nil },
                                    set: { if !$0 { nagDismissed = true } })) {
            Button("Update") {
                if let update = recommendedUpdate { UIApplication.shared.open(update.url) }
            }
            Button("Later", role: .cancel) { nagDismissed = true }
        } message: {
            if let update = recommendedUpdate { Text(update.message) }
        }
        .task { await versionGate.check() }
        // Merge the connected Mac's compatibility signal into the same gate.
        .onReceive(model.receiver.$peerSignal) { versionGate.applyPeer($0) }
        .onReceive(NotificationCenter.default.publisher(for: .deviceDidShake)) { _ in
            showSettings = true
        }
        .onChange(of: scenePhase) { phase in
            Log.info("scenePhase -> \(String(describing: phase))")
            switch phase {
            case .active: model.sceneDidActivate()
            case .background:
                DictationController.shared.stop()
                model.sceneDidBackground()
            default: break
            }
        }
        // The deliberate "screen off" signal: locking the device makes
        // protected data unavailable (a plain app switch doesn't). This is
        // what separates "put the iPhone to sleep — end the session now"
        // from "peeked at a message — keep the session alive".
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            Log.info("protected data will become unavailable (device locking)")
            model.deviceWillLock()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            Log.info("protected data available again (device unlocked)")
            model.deviceDidUnlock()
        }
        // Swiping the app away in the switcher (while we're still running)
        // grants a ~5s notice — enough for a clean goodbye so the Mac ends
        // the session at once. A kill without notice is covered Mac-side:
        // dead apps stop accepting redials, so the silence grace fires.
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.willTerminateNotification)) { _ in
            model.appWillTerminate()
        }
        .onChange(of: model.receiver.connected) { isConnected in
            if !isConnected { DictationController.shared.stop(commit: false) }
            // The first valid connection retires the onboarding hint for good.
            if isConnected {
                hasConnectedBefore = true
                showOnboarding = false
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            model.start()
            // Show the first-run hint unless the device has connected before
            // or the user already dismissed it.
            if !hasConnectedBefore && !onboardingDismissed {
                showOnboarding = true
            }
        }
    }
}

/// Shown over a picture that is not live: the link went silent, or the Mac is
/// reconnecting. Dims it so a frozen desktop is never mistaken for a live one.
struct ReconnectingOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            HStack(spacing: 10) {
                ProgressView().tint(.white)
                Text("Reconnexion…").font(.headline).foregroundColor(.white)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color.black.opacity(0.75), in: Capsule())
            .accessibilityElement(children: .combine)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Idle view (no Mac connected) — regular iOS look, follows light/dark

struct IdleView: View {
    @ObservedObject var receiver: StreamReceiver
    @ObservedObject var remote: RemoteConnector
    @Binding var showSettings: Bool

    var body: some View {
        VStack(spacing: 28) {
            Spacer()

            Image("AppLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 132)

            VStack(spacing: 6) {
                Text("OpenDisplay")
                    .font(.largeTitle.bold())
                HStack(spacing: 8) {
                    Circle()
                        .fill(receiver.connected ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                    Text(receiver.status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                // Remote access in progress (or stopped with a reason).
                if let host = remote.activeHost, remote.status != .idle {
                    Label("\(host.name) à distance : \(remote.status.text)", systemImage: "network")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            VStack(alignment: .leading, spacing: 14) {
                Label("Plug in the USB cable and start the Mac app",
                      systemImage: "cable.connector")
                Label("Or choose this \(deviceKind) under WiFi in the Mac app",
                      systemImage: "wifi")
                Label("Keep this app open — streaming starts automatically",
                      systemImage: "play.circle")
            }
            .font(.subheadline)
            .padding(20)
            .frame(maxWidth: 420)
            .background(Color(.secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 16))

            Spacer()

            Button {
                showSettings = true
            } label: {
                Label("Settings & Help", systemImage: "gearshape")
            }
            .buttonStyle(.bordered)

            Text("Tip: shake the \(deviceKind) to open settings anytime")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .padding(.bottom, 8)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
    }
}

// MARK: - First-run onboarding (the Mac app is required to connect)

/// Shown on first launch / while the device has never connected: OpenDisplay
/// is two apps, and the iOS side is useless without the Mac app running.
struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    let onClose: () -> Void

    var body: some View {
        AdaptiveNavigation {
            ScrollView {
                VStack(spacing: 28) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 56, weight: .light))
                        .foregroundStyle(.tint)
                        .padding(.top, 24)

                    VStack(spacing: 10) {
                        Text("One more app to go")
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                        Text("OpenDisplay turns this \(deviceKind) into a second screen for your Mac — but it needs the **OpenDisplay Mac app** running on a Mac connected by the same USB cable or on the same WiFi network.")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        Label("Install the OpenDisplay Mac app on your Mac", systemImage: "1.circle.fill")
                        Label("Connect the \(deviceKind) by USB, or join the same WiFi", systemImage: "2.circle.fill")
                        Label("Keep this app open — streaming starts on its own", systemImage: "3.circle.fill")
                    }
                    .font(.subheadline)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 16))

                    Link(destination: macAppURL) {
                        Label("Get the Mac app", systemImage: "arrow.down.circle")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)

                    Text("You can find this link again anytime in Settings — shake the \(deviceKind) to open it.")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
                .padding()
            }
            .navigationTitle("Welcome")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") {
                        onClose()
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Settings / help sheet

struct SettingsView: View {
    @ObservedObject var receiver: StreamReceiver
    @ObservedObject var remote: RemoteConnector
    @StateObject private var pairing = PairingResponder()
    @StateObject private var remotePairing = RemotePairingResponder()
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showAnalytics") private var showAnalytics = false
    @AppStorage("metalRenderer") private var metalRenderer = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    var body: some View {
        AdaptiveNavigation {
            Form {
                Section("Status") {
                    LabeledRow("Listening", value: "Port 9000")
                    LabeledRow("Connection",
                               value: receiver.connected ? "Connected" : "Waiting for Mac")
                    if receiver.videoSize != .zero {
                        LabeledRow("Stream",
                                   value: "\(Int(receiver.videoSize.width))×\(Int(receiver.videoSize.height)) @ \(receiver.fps) fps")
                    }
                }

                Section {
                    // Isolated from the receiver: the Status section above
                    // re-renders on every stream update, and a TextField that
                    // rebuilds mid-tap loses focus (the "tap twice to edit"
                    // bug). This subview owns its focus and doesn't observe
                    // the receiver, so it survives those rebuilds.
                    DeviceNameField { receiver.setServiceName($0) }
                } header: {
                    Text("Name")
                } footer: {
                    Text("Shown in the Mac app's WiFi connection menu. iOS hides this \(deviceKind)'s real name from apps, so set it here once.")
                }

                Section {
                    ForEach(pairing.pairedMacs) { mac in
                        HStack {
                            Label(mac.peerName, systemImage: "lock.fill")
                            Spacer()
                            Button("Oublier", role: .destructive) { pairing.forget(mac) }
                                .buttonStyle(.borderless)
                        }
                    }
                    NavigationLink {
                        PairingResponderView(responder: pairing,
                                             serviceName: receiver.currentServiceName)
                            .navigationTitle("Appairer un Mac")
                    } label: {
                        Label("Appairer un Mac", systemImage: "key")
                    }
                } header: {
                    Text("Sécurité")
                } footer: {
                    Text(pairing.pairedMacs.isEmpty
                         ? "Aucun Mac appairé : seul l'USB fonctionne. Appaire ton Mac pour te connecter en WiFi (chiffré)."
                         : "WiFi chiffré : seuls les Mac appairés peuvent se connecter sans câble. L'USB reste ouvert.")
                }
                .onAppear { pairing.onPairingsChanged = { [weak receiver] in receiver?.pairingsDidChange() } }

                Section {
                    if SecureEnclaveIdentity.shared == nil {
                        Label("Indisponible : cet appareil n'a pas de Secure Enclave utilisable.",
                              systemImage: "lock.slash")
                            .foregroundStyle(.secondary)
                    } else {
                        if let error = remote.storeError {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .foregroundColor(.orange)
                        }
                        ForEach(remote.hosts) { host in
                            RemoteHostRow(host: host, remote: remote)
                        }
                        NavigationLink {
                            RemotePairingView(responder: remotePairing,
                                              deviceName: receiver.currentServiceName)
                                .navigationTitle("Appairage USB")
                        } label: {
                            Label("Autoriser l'appairage USB", systemImage: "cable.connector")
                        }
                    }
                } header: {
                    Text("Accès à distance")
                } footer: {
                    Text("L'accès à distance s'appaire uniquement par le câble USB : branche ce \(deviceKind) au Mac, puis lance l'appairage sur les deux appareils. Ensuite ce \(deviceKind) se connecte au Mac depuis n'importe quel réseau. Depuis l'extérieur, la box du Mac doit autoriser les connexions IPv6 entrantes vers son port (ou utilise Tailscale sur les deux appareils).")
                }
                .onAppear { remotePairing.onPaired = { [weak remote] in remote?.reloadHosts() } }

                Section {
                    Toggle("Performance overlay", isOn: $showAnalytics)
                    Toggle("Metal renderer (experimental)", isOn: $metalRenderer)
                } header: {
                    Text("Analytics")
                } footer: {
                    Text("The overlay shows FPS, bitrate, frame timing, stalls, and latency graphs at the bottom of the screen while streaming. The experimental Metal renderer decodes and presents frames manually — it adds decode and true on-glass latency metrics to the overlay, but in our measurements the system video layer displays frames faster. Leave it off unless you're debugging.")
                }

                Section {
                    Button("Open iOS Settings for OpenDisplay") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                } header: {
                    Text("Permissions")
                } footer: {
                    Text("WiFi mode needs Local Network access. If your Mac can't find this \(deviceKind), enable it under Settings → Privacy & Security → Local Network → OpenDisplay. USB mode works without it.")
                }

                Section {
                    NavigationLink {
                        DiagnosticsLogView()
                    } label: {
                        Label("Connection log", systemImage: "doc.text.magnifyingglass")
                    }
                } header: {
                    Text("Diagnostics")
                } footer: {
                    Text("What this \(deviceKind) saw while connecting: sessions, restarts, decoder trouble. No screen content and nothing leaves the \(deviceKind) unless you share it. Attach it to a GitHub issue if a connection won't come up.")
                }

                Section {
                    Label("USB: plug in the cable, run the Mac app — it connects automatically through the wire (lowest latency).",
                          systemImage: "cable.connector")
                    Label("WiFi: both devices on the same network, then pick this \(deviceKind) in the Mac app's Connection menu.",
                          systemImage: "wifi")
                    Label("Rotate the \(deviceKind) for a vertical second monitor.",
                          systemImage: "rectangle.portrait.rotate")
                    Label("Touch: tap to click, drag to drag, two-finger pan to scroll.",
                          systemImage: "hand.tap")
                } header: {
                    Text("How to connect")
                }

                Section {
                    Link(destination: macAppURL) {
                        Label("Get the Mac app", systemImage: "arrow.down.circle")
                    }
                } footer: {
                    Text("OpenDisplay needs the Mac app running on a Mac on the same cable or WiFi network. Download it here if you haven't yet.")
                }

                Section("About") {
                    LabeledRow("Version", value: version)
                    Link(destination: URL(string: "https://github.com/peetzweg/opendisplay")!) {
                        Label("GitHub — peetzweg/opendisplay", systemImage: "link")
                    }
                    Link(destination: macAppURL) {
                        Label("Website", systemImage: "globe")
                    }
                }
            }
            .navigationTitle("OpenDisplay")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            // A remote session just came up: get out of the way so the
            // stream shows, as it does when a local Mac connects.
            .onChange(of: remote.status) { status in
                if status == .connected { dismiss() }
            }
        }
    }
}

/// One Mac paired for remote access: connect/disconnect, status, forget.
private struct RemoteHostRow: View {
    let host: RemoteHost
    @ObservedObject var remote: RemoteConnector

    private var isShown: Bool { remote.activeHostID == host.id }

    private var detail: String {
        if isShown, remote.status != .idle { return remote.status.text }
        if host.addresses.isEmpty {
            return "Aucune adresse connue — branche ce \(deviceKind) au Mac par câble pour la recevoir"
        }
        return "\(host.addresses.count) adresse(s), port \(host.port)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(host.name, systemImage: "network")
                Spacer()
                if isShown && remote.status.isEngaged {
                    Button("Déconnecter") { remote.disconnect() }
                        .buttonStyle(.borderless)
                } else {
                    Button("Se connecter à distance") { remote.connect(host) }
                        .buttonStyle(.borderless)
                        .disabled(host.addresses.isEmpty)
                }
            }
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Oublier", role: .destructive) { remote.forget(host) }
                .buttonStyle(.borderless)
                .font(.footnote)
        }
        .padding(.vertical, 2)
    }
}

/// `NavigationStack` where it exists (iOS 16), a single-column
/// `NavigationView` on the iOS 15 floor. Both sheets here are one level deep,
/// so the two behave the same; this keeps the modern API where it is available.
struct AdaptiveNavigation<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        if #available(iOS 16, *) {
            NavigationStack { content() }
        } else {
            NavigationView { content() }
                .navigationViewStyle(.stack)
        }
    }
}

/// `LabeledContent` where it exists (iOS 16, with its VoiceOver pairing of
/// label and value); the equivalent HStack on the iOS 15 floor.
struct LabeledRow: View {
    let title: String
    let value: String
    init(_ title: String, value: String) { self.title = title; self.value = value }
    var body: some View {
        if #available(iOS 16, *) {
            LabeledContent(title, value: value)
        } else {
            HStack {
                Text(title)
                Spacer()
                Text(value)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

extension View {
    /// Hide the home indicator while streaming. `persistentSystemOverlays`
    /// is iOS 16; on iOS 15 the indicator simply stays, which is what the
    /// app did before it existed.
    @ViewBuilder
    func systemOverlaysHidden(_ hidden: Bool) -> some View {
        if #available(iOS 16, *) {
            persistentSystemOverlays(hidden ? .hidden : .automatic)
        } else {
            self
        }
    }
}

/// The device-name editor, deliberately kept out of any high-frequency
/// @ObservedObject so streaming updates can't rebuild it and steal focus.
private struct DeviceNameField: View {
    @AppStorage("deviceName") private var deviceName = UIDevice.current.name
    @FocusState private var focused: Bool
    let onChange: (String) -> Void

    var body: some View {
        TextField("Device name", text: $deviceName)
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .focused($focused)
            .onChange(of: deviceName) { name in onChange(name) }
    }
}

// MARK: - Model

@MainActor
final class ReceiverModel: ObservableObject {
    let receiver: StreamReceiver
    /// Remote access: dials a Mac paired over USB (iOS/RemoteConnector.swift).
    let remote: RemoteConnector
    private var started = false
    private var cancellables = Set<AnyCancellable>()

    init() {
        receiver = StreamReceiver(displayLayer: AVSampleBufferDisplayLayer(),
                                  deviceKind: deviceKind,
                                  fallbackServiceName: UIDevice.current.name)
        remote = RemoteConnector(receiver: receiver)
        // The control bar, keyboard and trackpad are local (custom build).
        receiver.localControls = true
        receiver.keepsPictureAcrossReconnects = true
        receiver.reservedBottomPoints = Double(LocalControls.barHeight)
        // Announce the native panel size to the Mac.
        let native = UIScreen.main.nativeBounds.size   // portrait pixels
        receiver.setNativePanel(long: Int(max(native.width, native.height)),
                                short: Int(min(native.width, native.height)),
                                scale: Double(UIScreen.main.nativeScale))
        receiver.setDisplayMaxFrameRate(UIScreen.main.maximumFramesPerSecond)
        if let budget = DecodeBudget.maxPixelsPerSecond(model: DecodeBudget.currentModel) {
            receiver.setDecodeBudget(maxPixelsPerSecond: budget)
        }
        let savedName = UserDefaults.standard.string(forKey: "deviceName")
        receiver.serviceName = (savedName?.isEmpty == false) ? savedName! : UIDevice.current.name
        // A Mac's new remote addresses, from any session; the connector
        // checks the Mac's signature before using them.
        receiver.onRemoteHostUpdate = { [weak remote = self.remote] update in
            remote?.applyHostUpdate(update)
        }
        receiver.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func start() {
        guard !started else { return }
        started = true
        #if DEBUG
        // `-previewStream mirror|extend`: pretend a Mac is streaming so the
        // streaming layouts can be looked at in the simulator without one.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-previewStream"), i + 1 < args.count {
            receiver.videoSize = CGSize(width: 2880, height: 1800)
            receiver.senderMode = args[i + 1]
            receiver.startPreview(size: receiver.videoSize)
            // `-previewDisplays` adds a second Mac screen (the display menu).
            if args.contains("-previewDisplays") {
                receiver.macDisplays = [
                    MirrorDisplayInfo(id: "d1", name: "Built-in Retina Display", w: 2880, h: 1800, main: true),
                    MirrorDisplayInfo(id: "d2", name: "LG UltraFine", w: 3840, h: 2160, main: false),
                ]
            }
            receiver.connected = true
            // `-previewInterrupted` shows the reconnecting notice.
            receiver.interrupted = args.contains("-previewInterrupted")
            return
        }
        #endif
        receiver.start(port: 9000)
    }

    // MARK: - Lock vs app switch vs app quit

    // A plain app switch keeps the session (and the Mac's virtual display,
    // and therefore the user's window arrangement) alive INDEFINITELY. The
    // assertion buys ~30s of live pings; after iOS suspends us the kernel
    // still accepts the Mac's redials, so the session survives untouched
    // until we return. Only a device lock (deliberate "screen off") or the
    // app being quit ends the session. Known hole: a lock that happens
    // after we're already suspended is undetectable — no code runs and the
    // kernel behaves identically — so the display stays up until the user
    // returns or the app dies.
    private var backgroundToken: UIBackgroundTaskIdentifier = .invalid

    func sceneDidBackground() {
        // No remote dialing off-screen; a live session lingers like a local one.
        remote.suspend()
        // Known limitation: lock detection rides the protected-data signal,
        // which only fires when a passcode is set AND "Require Passcode" is
        // Immediately (the Face ID default). Other configurations make a
        // lock indistinguishable from an app switch, so those keep the
        // session like a backgrounded app would.
        if !UIApplication.shared.isProtectedDataAvailable {
            // Backgrounded because the device locked, not an app switch.
            Log.info("backgrounded by device lock — sleeping now")
            goToSleep()
            return
        }
        Log.info("app switched away — keeping the session, rendering paused")
        beginBackgroundAssertion()
        receiver.setRenderingPaused(true)
    }

    func sceneDidActivate() {
        endBackgroundAssertion()
        receiver.setRenderingPaused(false)
        receiver.ensureListening()
        remote.resume()
    }

    func deviceWillLock() {
        Log.info("device locking — sleeping now")
        goToSleep()
    }

    /// Unlock arrives via the protected-data notification, which also fires
    /// when the user unlocks into ANOTHER app while we sit in the background
    /// — don't re-arm the listener or unpause rendering off-screen there;
    /// the real return still comes through scenePhase.
    func deviceDidUnlock() {
        guard UIApplication.shared.applicationState == .active else {
            Log.info("unlocked while backgrounded — staying dormant")
            return
        }
        sceneDidActivate()
    }

    /// User swiped the app away (or iOS terminates us while still running):
    /// ~5s of runtime remain, plenty for the "closing" goodbye that lets the
    /// Mac end the session immediately instead of after its silence grace.
    func appWillTerminate() {
        Log.info("app terminating — closing session")
        remote.suspend()
        receiver.shutDown()
    }

    private func goToSleep() {
        remote.suspend()   // before the close, so it does not read as a drop
        receiver.enterSleep { [weak self] in
            DispatchQueue.main.async { self?.endBackgroundAssertion() }
        }
    }

    private func beginBackgroundAssertion() {
        guard backgroundToken == .invalid else { return }
        backgroundToken = UIApplication.shared.beginBackgroundTask { [weak self] in
            // Suspension takes us now; the session stays up by design (the
            // kernel keeps accepting for us) — just release the assertion.
            self?.endBackgroundAssertion()
        }
    }

    private func endBackgroundAssertion() {
        guard backgroundToken != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundToken)
        backgroundToken = .invalid
    }
}

// MARK: - Touch sampling

extension UIEvent {
    /// Every position UIKit recorded for `touch` in this update, oldest first.
    ///
    /// The panel samples faster than UIKit delivers, so a single `touchesMoved`
    /// stands for several real positions. This batch is that whole history and
    /// its *last* entry is `touch` itself, so forward the list as it comes:
    /// sending `touch` alongside it puts the newest sample ahead of its own
    /// history and emits it twice, which reads as backtracking on fast strokes.
    /// Falls back to the touch alone when UIKit coalesced nothing.
    func samples(for touch: UITouch) -> [UITouch] {
        let batch = coalescedTouches(for: touch) ?? []
        return batch.isEmpty ? [touch] : batch
    }
}

// MARK: - Video layer host view

/// UIView whose backing layer is the AVSampleBufferDisplayLayer.
/// Forwards touches as normalized video-space coordinates (touchscreen mode).
struct VideoLayerView: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer
    let receiver: StreamReceiver
    let useMetal: Bool
    /// iPhone mirror layout: a zoomable picture that follows the cursor. Nil
    /// aspect-fits the picture in the view.
    var viewport: PictureViewport? = nil

    func makeUIView(context: Context) -> VideoView {
        let view = VideoView()
        view.viewport = viewport
        view.backgroundColor = viewport == nil ? .black : .clear
        view.clipsToBounds = viewport != nil
        view.isMultipleTouchEnabled = true
        view.receiver = receiver

        Log.info("video view: metal=\(useMetal)")
        if useMetal, let renderer = MetalVideoRenderer() {
            Log.info("metal renderer active")
            view.metalRenderer = renderer
            view.layer.addSublayer(renderer.metalLayer)
            receiver.onDecodedFrame = { [weak renderer] pixelBuffer, captureMs in
                renderer?.render(pixelBuffer, captureMs: captureMs)
            }
            renderer.onPresented = { [weak receiver] presentedTime, captureMs in
                receiver?.recordPresented(presentedTime: presentedTime, captureMs: captureMs)
            }
        } else {
            receiver.onDecodedFrame = nil   // route frames back to AVSBDL
            displayLayer.frame = view.bounds
            view.layer.addSublayer(displayLayer)
        }

        view.inputEngine.normalize = { [weak view] point in view?.normalized(point) }
        view.inputEngine.onPencil = { [weak receiver] phase, x, y, pressure, azimuth, altitude in
            receiver?.sendPencil(phase: phase, x: x, y: y,
                                 pressure: pressure, azimuth: azimuth,
                                 altitude: altitude)
        }
        view.inputEngine.onProximity = { [weak receiver] entering, x, y in
            receiver?.sendProximity(entering: entering, x: x, y: y)
        }
        view.inputEngine.install(on: view)

        let pan = UIPanGestureRecognizer(target: view, action: #selector(VideoView.didTwoFingerPan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        view.addGestureRecognizer(pan)
        // Pinch runs alongside the pan; the view lets them recognize together
        // and suppresses scroll once the pinch dominates.
        let pinch = UIPinchGestureRecognizer(target: view, action: #selector(VideoView.didPinch(_:)))
        pinch.delegate = view
        pan.delegate = view
        view.addGestureRecognizer(pinch)
        view.installLocalControls(pan: pan, pinch: pinch)

        // Local cursor echo: position updates ride the ~2ms control path
        // instead of the ~30ms video path, so the pointer feels native.
        receiver.onCursor = { [weak view] x, y, visible in
            view?.moveCursor(x: x, y: y, visible: visible)
        }
        receiver.onCursorImage = { [weak view] image, anchor, normSize in
            view?.setCursorSprite(image, anchor: anchor, normSize: normSize)
        }
        // Replay the sprite/position that arrived before this view existed
        // (first frames land after the connect-time sprite) or that the
        // previous view held (metal-renderer toggle rebuilds the view tree).
        if let sprite = receiver.cursorSprite {
            view.setCursorSprite(sprite.image, anchor: sprite.anchor, normSize: sprite.normSize)
        }
        let state = receiver.cursorState
        view.moveCursor(x: state.x, y: state.y, visible: state.visible)
        return view
    }

    func updateUIView(_ uiView: VideoView, context: Context) {
        uiView.setViewport(viewport)
        // videoSize arrives after the format description — re-fit the layers.
        uiView.setNeedsLayout()
    }

    final class VideoView: UIView, UIGestureRecognizerDelegate {
        weak var receiver: StreamReceiver?
        var metalRenderer: MetalVideoRenderer?
        let inputEngine = InputCaptureEngine()
        private let trackpad = TrackpadEngine()
        private let keyInput = MacKeyInputView()
        private var localCancellables = Set<AnyCancellable>()

        // MARK: Zoomable picture (iPhone mirror layout)

        fileprivate var viewport: PictureViewport?
        /// Where the picture is now, when there is a viewport.
        private var pictureFrame: CGRect?

        func setViewport(_ new: PictureViewport?) {
            guard new != viewport else { return }
            // The keyboard came or went: glide. A rotation is laid out anew.
            let glide = new?.fillsWidth == viewport?.fillsWidth
            viewport = new
            followCursor(animated: glide)
        }

        /// Places the picture for the current zoom, sliding it only as far as
        /// needed to keep the cursor clear of the edges.
        private func followCursor(animated: Bool = false) {
            guard let viewport, let video = receiver?.videoSize, video != .zero,
                  bounds.width > 0, bounds.height > 0 else { return }
            let old = pictureFrame
            let new = viewport.frame(video: video, in: bounds.size,
                                     zoom: LocalControls.shared.pictureZoom.value,
                                     cursor: cursorNorm, previous: old)
            guard new != old else { return }
            pictureFrame = new
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let picture = metalRenderer?.metalLayer ?? layer.sublayers?.first
            picture?.frame = new
            updateCursorLayout()
            if animated, let old, old.size == new.size {
                // Additive, so cursor moves during the glide just add up.
                for target in [picture, cursorLayer].compactMap({ $0 }) {
                    let glide = CABasicAnimation(keyPath: "position")
                    glide.isAdditive = true
                    glide.fromValue = CGPoint(x: old.minX - new.minX, y: old.minY - new.minY)
                    glide.toValue = CGPoint.zero
                    glide.duration = 0.25
                    glide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    target.add(glide, forKey: nil)
                }
            }
            CATransaction.commit()
        }

        /// Hooks the local keyboard and trackpad to the shared bar state.
        func installLocalControls(pan: UIPanGestureRecognizer, pinch: UIPinchGestureRecognizer) {
            let controls = LocalControls.shared
            trackpad.receiver = receiver
            controls.receiver = receiver
            receiver?.clickMods = { controls.takeMods() }
            trackpad.pointsPerVideoPixel = { [weak self] in
                guard let self, let video = self.receiver?.videoSize, video != .zero else { return 1 }
                return min(self.bounds.width / video.width, self.bounds.height / video.height)
            }
            keyInput.receiver = receiver
            keyInput.onDismiss = { if controls.keyboardVisible { controls.keyboardVisible = false } }
            controls.pictureZoom
                .sink { [weak self] _ in self?.followCursor() }
                .store(in: &localCancellables)
            addSubview(keyInput)   // zero-size; only there to own the keyboard
            controls.$keyboardVisible
                .removeDuplicates()
                .sink { [weak self] visible in
                    guard let self else { return }
                    if visible { _ = self.keyInput.becomeFirstResponder() }
                    else if self.keyInput.isFirstResponder { _ = self.keyInput.resignFirstResponder() }
                }
                .store(in: &localCancellables)
            // @Published fires before the value changes: read it next turn.
            controls.$dockedKeyboardHeight.map { _ in () }
                .merge(with: controls.$keyboardVisible.map { _ in () },
                       controls.$followKeyboard.map { _ in () })
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.updateKeyboardShift() }
                .store(in: &localCancellables)
            controls.$mode
                .sink { [weak self] mode in
                    // Trackpad mode reads raw touches; the pan recognizer
                    // would cancel them to scroll on its own.
                    pan.isEnabled = mode == .touch
                    pinch.isEnabled = mode == .touch   // trackpad mode detects pinch itself
                    self?.trackpad.reset()
                    controls.rightClickArmed = false
                }
                .store(in: &localCancellables)
        }

        private let cursorLayer: CALayer = {
            let layer = CALayer()
            layer.isHidden = true
            layer.zPosition = 10
            // Position updates arrive at 120Hz — implicit animations would
            // smear the cursor behind every move.
            layer.actions = ["position": NSNull(), "contents": NSNull(),
                             "bounds": NSNull(), "hidden": NSNull()]
            return layer
        }()
        private var cursorNormSize = CGSize.zero
        private var cursorNorm = CGPoint(x: 0.5, y: 0.5)
        private var cursorVisible = false

        private var lastLoggedLayout = ""

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if viewport != nil {
                followCursor()
            } else if let renderer = metalRenderer {
                // The metal layer scales its drawable to fill its frame, so
                // the frame itself must be the aspect-fit rect.
                renderer.metalLayer.frame = videoRect() ?? bounds
            } else {
                // AVSBDL aspect-fits internally (videoGravity) — full bounds.
                layer.sublayers?.first?.frame = bounds
            }
            if cursorLayer.superlayer == nil { layer.addSublayer(cursorLayer) }
            updateCursorLayout()
            CATransaction.commit()
            // Rotation diagnostics — one line per layout change.
            let video = receiver?.videoSize ?? .zero
            let line = "layout: bounds=\(Int(bounds.width))x\(Int(bounds.height))"
                + " video=\(Int(video.width))x\(Int(video.height))"
                + " layer=\(Int(layer.sublayers?.first?.frame.width ?? -1))x\(Int(layer.sublayers?.first?.frame.height ?? -1))"
            if line != lastLoggedLayout {
                lastLoggedLayout = line
                Log.info(line)
            }
        }

        /// Aspect-fit rect of the video inside the view (inverse of normalized()).
        private func videoRect() -> CGRect? {
            if viewport != nil { return pictureFrame }
            guard let video = receiver?.videoSize, video != .zero,
                  bounds.width > 0, bounds.height > 0 else { return nil }
            let scale = min(bounds.width / video.width, bounds.height / video.height)
            let size = CGSize(width: video.width * scale, height: video.height * scale)
            return CGRect(x: (bounds.width - size.width) / 2,
                          y: (bounds.height - size.height) / 2,
                          width: size.width, height: size.height)
        }

        func moveCursor(x: Double, y: Double, visible: Bool) {
            cursorNorm = CGPoint(x: x, y: y)
            cursorVisible = visible
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cursorLayer.isHidden = !visible || cursorLayer.contents == nil
            followCursor()
            updateCursorLayout()
            CATransaction.commit()
            if LocalControls.shared.mode == .trackpad { updateKeyboardShift(animated: false) }
        }

        // MARK: Keyboard shift

        /// Past this fraction of the visible height from either edge, the
        /// picture follows the cursor.
        private let followMargin: CGFloat = 0.4

        /// Works out how far to slide the picture so the cursor stays in view
        /// above a docked keyboard; ReceiverScreen applies it as an offset
        /// (bounds, and so the cursor's position here, are unaffected by it).
        /// Trackpad mode calls this on every cursor move; touch mode only when
        /// the keyboard comes or goes, so the picture holds still under taps.
        func updateKeyboardShift(animated: Bool = true) {
            let controls = LocalControls.shared
            let current = controls.keyboardShift
            var target: CGFloat = 0
            if controls.followKeyboard, controls.keyboardVisible, controls.dockedKeyboardHeight > 0 {
                let hidden = LocalControls.pictureCovered(byKeyboard: controls.dockedKeyboardHeight)
                    + LocalControls.keysRowHeight
                let visible = bounds.height - hidden
                if visible > 0, let rect = videoRect() {
                    // The keyboard first covers the black letterbox bar under
                    // the picture, so shift only as far as the picture itself
                    // needs: its bottom edge must clear the keyboard (low),
                    // and never slide further than its top edge reaching the
                    // screen top (high) - that would only hide picture.
                    let low = rect.maxY - visible
                    let high = rect.minY
                    if rect.height <= visible {
                        // The whole picture fits above the keyboard: the
                        // minimal shift (often none) and no cursor following.
                        target = max(0, low)
                    } else {
                        // Taller than the visible part: the shift range is
                        // [rect.minY, rect.maxY - visible] (both >= 0). Like
                        // RealVNC, the cursor roams freely in the middle of
                        // the visible part; within 40% of its top or bottom
                        // edge, the picture is pushed along with it.
                        let cursorY = rect.minY + cursorNorm.y * rect.height
                        let margin = visible * followMargin
                        target = current
                        if cursorY < target + margin { target = cursorY - margin }
                        if cursorY > target + visible - margin { target = cursorY - visible + margin }
                        target = min(max(target, high), low)
                    }
                    target = min(max(target, 0), hidden)
                }
            }
            guard abs(target - current) > 0.5 || (target == 0 && current != 0) else { return }
            if abs(target - current) > 20 || target == 0 {
                Log.info("keyboard shift: \(Int(current)) -> \(Int(target))"
                         + " docked=\(Int(controls.dockedKeyboardHeight))"
                         + " windowY=\(Int(convert(bounds, to: nil).minY))")
            }
            controls.animateShift = animated
            controls.keyboardShift = target
        }

        func setCursorSprite(_ image: CGImage, anchor: CGPoint, normSize: CGSize) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cursorLayer.contents = image
            cursorLayer.anchorPoint = anchor
            cursorNormSize = normSize
            cursorLayer.isHidden = !cursorVisible
            updateCursorLayout()
            CATransaction.commit()
        }

        private func updateCursorLayout() {
            guard let rect = videoRect(), cursorNormSize != .zero else { return }
            cursorLayer.bounds = CGRect(x: 0, y: 0,
                                        width: cursorNormSize.width * rect.width,
                                        height: cursorNormSize.height * rect.height)
            cursorLayer.position = CGPoint(x: rect.minX + cursorNorm.x * rect.width,
                                           y: rect.minY + cursorNorm.y * rect.height)
        }

        // The video is aspect-fit inside the view; map view coords into the
        // displayed video rect and normalize to [0,1].
        fileprivate func normalized(_ point: CGPoint) -> (x: Double, y: Double)? {
            guard let video = receiver?.videoSize, video != .zero,
                  bounds.width > 0, bounds.height > 0 else { return nil }
            let scale = min(bounds.width / video.width, bounds.height / video.height)
            let size = CGSize(width: video.width * scale, height: video.height * scale)
            let origin = CGPoint(x: (bounds.width - size.width) / 2,
                                 y: (bounds.height - size.height) / 2)
            let x = (point.x - origin.x) / size.width
            let y = (point.y - origin.y) / size.height
            return (min(max(x, 0), 1), min(max(y, 0), 1))
        }

        private func isFinger(_ touch: UITouch) -> Bool {
            switch touch.type {
            case .direct, .indirectPointer: return true
            default: return false
            }
        }

        private func isPencil(_ touch: UITouch) -> Bool {
            touch.type == .pencil
        }

        private var twoFingerActive = false
        private var lastPan = CGPoint.zero
        private var lastNorm: (x: Double, y: Double) = (0.5, 0.5)

        @objc func didTwoFingerPan(_ recognizer: UIPanGestureRecognizer) {
            guard let video = receiver?.videoSize, video != .zero else { return }
            switch recognizer.state {
            case .began:
                twoFingerActive = true
                lastPan = .zero
                // macOS delivers scroll to whatever sits under the cursor, and
                // the cursor no longer follows the fingers now that a press is
                // withheld until it commits. Put it on the gesture once, up
                // front, so the scroll lands on the window being touched. Once
                // only: a real trackpad does not drag the cursor while
                // scrolling, and moving it mid-gesture would change the target.
                if let n = normalized(recognizer.location(in: self)) {
                    lastNorm = n
                    receiver?.sendTouch(phase: "moved", x: n.x, y: n.y)
                }
            case .changed:
                let t = recognizer.translation(in: self)
                let scale = min(bounds.width / video.width, bounds.height / video.height)
                // Deltas in video pixels, natural-scrolling direction. A
                // dominant pinch owns the gesture: no scroll alongside zoom.
                if !pinchDominant {
                    receiver?.sendScroll(dx: (t.x - lastPan.x) / scale,
                                         dy: (t.y - lastPan.y) / scale)
                }
                lastPan = t
            default:
                twoFingerActive = false
            }
        }

        private var pinchDominant = false
        private var pinchLastScale: CGFloat = 1
        /// Scale change (fraction) before a pinch counts as deliberate; smaller
        /// finger-spread drift during a two-finger scroll is ignored.
        private let pinchThreshold: CGFloat = 0.06

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer)
                || (g is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
        }

        @objc func didPinch(_ recognizer: UIPinchGestureRecognizer) {
            switch recognizer.state {
            case .began:
                pinchDominant = false
                pinchLastScale = 1
            case .changed:
                if !pinchDominant {
                    guard abs(recognizer.scale - 1) > pinchThreshold else { return }
                    pinchDominant = true
                    pinchLastScale = recognizer.scale   // the dead zone is not sent
                }
                guard pinchLastScale > 0 else { return }
                receiver?.sendMagnify(delta: Double(recognizer.scale / pinchLastScale - 1))
                pinchLastScale = recognizer.scale
            default:
                if pinchDominant { receiver?.sendMagnify(delta: 0) }
                pinchDominant = false
            }
        }

        // A press is only a click once we know a second finger is not coming.
        // Sending `began` on contact posted a mouse-down we then had to take
        // back, and taking it back only works when UIKit happens to deliver
        // `cancelled`; when the pan recognizer misses and we get a plain
        // `ended` instead, that down/up pair *is* a click, which is why every
        // other two-finger scroll opened whatever sat under the first finger.
        // So hold the down until the gesture commits to being one.
        private var pendingDown: (x: Double, y: Double)?
        private var downSent = false
        private var holdTimer: DispatchWorkItem?

        /// Movement (in points) that turns a held press into a drag.
        private let dragSlop: CGFloat = 10
        /// A press this long with no second finger is a deliberate hold, so
        /// commit it: press-and-hold menus and drag handles need the button.
        private let holdDelay: TimeInterval = 0.12
        private var pendingDownPoint: CGPoint = .zero

        /// Emit the withheld `began`, at the point the finger first landed so a
        /// drag starts where the user touched rather than where slop was crossed.
        private func commitPendingDown() {
            guard let p = pendingDown, !downSent else { return }
            downSent = true
            holdTimer?.cancel()
            holdTimer = nil
            receiver?.sendTouch(phase: "began", x: p.x, y: p.y)
        }

        /// Drop the press without a trace. Nothing reached the Mac, so there is
        /// no button to release and no click to suppress.
        private func discardPendingDown() {
            pendingDown = nil
            downSent = false
            holdTimer?.cancel()
            holdTimer = nil
        }

        private func send(_ phase: String, _ touches: Set<UITouch>, _ event: UIEvent?) {
            let fingers = touches.filter { isFinger($0) }
            guard !fingers.isEmpty else { return }
            // Ignore single-finger events while a two-finger gesture runs,
            // and end the click if a second finger joins mid-press.
            if twoFingerActive || (event?.allTouches?.filter { isFinger($0) }.count ?? 1) > 1 {
                if downSent {
                    receiver?.sendTouch(phase: "cancelled", x: lastNorm.x, y: lastNorm.y)
                }
                discardPendingDown()
                return
            }
            guard let touch = fingers.first,
                  let norm = normalized(touch.location(in: self)) else { return }
            lastNorm = norm

            // Armed from the bar: this tap is a right click where it lands.
            if LocalControls.shared.rightClickArmed {
                if phase == "ended" {
                    receiver?.sendButton(right: true, down: true, at: norm)
                    receiver?.sendButton(right: true, down: false, at: norm)
                    LocalControls.shared.rightClickArmed = false
                }
                return
            }

            switch phase {
            case "began":
                let location = touch.location(in: self)
                pendingDown = norm
                pendingDownPoint = location
                downSent = false
                let work = DispatchWorkItem { [weak self] in self?.commitPendingDown() }
                holdTimer = work
                DispatchQueue.main.asyncAfter(deadline: .now() + holdDelay, execute: work)
                return
            case "ended":
                // A tap: nothing was posted yet, so post the whole click now.
                if pendingDown != nil, !downSent { commitPendingDown() }
                // No down means the press was already discarded (a second
                // finger took it), so there is nothing to release.
                if downSent { receiver?.sendTouch(phase: "ended", x: norm.x, y: norm.y) }
                discardPendingDown()
                return
            case "cancelled":
                if downSent {
                    receiver?.sendTouch(phase: "cancelled", x: norm.x, y: norm.y)
                }
                discardPendingDown()
                return
            case "moved":
                if pendingDown != nil, !downSent {
                    let moved = hypot(touch.location(in: self).x - pendingDownPoint.x,
                                      touch.location(in: self).y - pendingDownPoint.y)
                    // Below slop the finger is still deciding: track the cursor
                    // (the Mac turns a move without a down into mouseMoved) but
                    // keep the button up so a second finger can still cancel.
                    if moved > dragSlop { commitPendingDown() }
                }
            default:
                break
            }

            if phase == "moved", let event {
                // Forward every coalesced sample so the Mac gets the full-rate
                // drag, then UIKit's predicted touch so the cursor leads toward
                // where the finger will be (~1 frame of perceived latency back;
                // corrected by the next real sample).
                for t in event.samples(for: touch) {
                    if let n = normalized(t.location(in: self)) {
                        lastNorm = n
                        receiver?.sendTouch(phase: "moved", x: n.x, y: n.y)
                    }
                }
                if let predicted = event.predictedTouches(for: touch)?.last,
                   let n = normalized(predicted.location(in: self)) {
                    receiver?.sendTouch(phase: "moved", x: n.x, y: n.y)
                }
                return
            }
            receiver?.sendTouch(phase: phase, x: norm.x, y: norm.y)
        }

        private func sendPencilAsTouch(_ phase: String, _ touches: Set<UITouch>, _ event: UIEvent?) {
            guard let touch = touches.first,
                  let norm = normalized(touch.location(in: self)) else { return }
            lastNorm = norm
            if phase == "moved", let event {
                for t in event.samples(for: touch) {
                    if let n = normalized(t.location(in: self)) {
                        lastNorm = n
                        receiver?.sendTouch(phase: "moved", x: n.x, y: n.y)
                    }
                }
                if let predicted = event.predictedTouches(for: touch)?.last,
                   let n = normalized(predicted.location(in: self)) {
                    receiver?.sendTouch(phase: "moved", x: n.x, y: n.y)
                }
                return
            }
            receiver?.sendTouch(phase: phase, x: norm.x, y: norm.y)
        }

        private func routeTouches(_ phase: String, _ touches: Set<UITouch>, _ event: UIEvent?, ended: Bool) {
            let pencil = touches.filter { isPencil($0) }
            let finger = touches.filter { isFinger($0) }
            let usePencilWire = receiver?.macSupportsPencilWire ?? false

            if !pencil.isEmpty {
                if usePencilWire {
                    inputEngine.handle(pencil, event: event, ended: ended)
                } else {
                    sendPencilAsTouch(phase, pencil, event)
                }
            }
            // Palm rejection: ignore resting fingers while the pen is down.
            if !finger.isEmpty && !inputEngine.hasActivePen {
                if LocalControls.shared.mode == .trackpad {
                    switch phase {
                    case "began": trackpad.began(finger, all: event?.allTouches ?? finger)
                    case "moved": trackpad.moved(finger, event: event)
                    default: trackpad.ended(finger, cancelled: phase == "cancelled")
                    }
                } else {
                    send(phase, finger, event)
                }
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            routeTouches("began", touches, event, ended: false)
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            routeTouches("moved", touches, event, ended: false)
        }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            routeTouches("ended", touches, event, ended: true)
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            routeTouches("cancelled", touches, event, ended: true)
        }
    }
}

// MARK: - Apple Pencil capture

/// Captures Apple Pencil hover and stroke on a host view.
/// Finger touches stay on VideoView's existing `touch` wire path.
///
/// TODO: Capture Apple Pencil Pro barrel roll (UIKit rollAngle, iOS 17.5+) once
/// hardware is available for testing.
final class InputCaptureEngine: NSObject {
    var onPencil: ((_ phase: String, _ x: Double, _ y: Double,
                    _ pressure: Double, _ azimuth: Double, _ altitude: Double) -> Void)?
    var onProximity: ((_ entering: Bool, _ x: Double, _ y: Double) -> Void)?

    /// True while at least one pen contact is on the glass (palm rejection).
    var hasActivePen: Bool { !activePens.isEmpty }

    /// Map a point in the host view to normalized video coordinates.
    var normalize: ((CGPoint) -> (x: Double, y: Double)?)?

    private weak var hostView: UIView?
    private var activePens: Set<UInt64> = []
    private var proximityActive = false

    func install(on view: UIView) {
        hostView = view
        view.isMultipleTouchEnabled = true

        // Hover tilt/azimuth on the recognizer is iOS 16.4. Pencil hover needs
        // an M2 iPad Pro or newer, which never runs anything older, so
        // skipping the recognizer below 16.4 loses nothing on those devices.
        if #available(iOS 16.4, *) {
            let hover = UIHoverGestureRecognizer(target: self, action: #selector(hoverChanged(_:)))
            hover.allowedTouchTypes = [UITouch.TouchType.pencil.rawValue as NSNumber]
            view.addGestureRecognizer(hover)
        }
    }

    @objc private func hoverChanged(_ gr: UIHoverGestureRecognizer) {
        guard #available(iOS 16.4, *) else { return }
        guard activePens.isEmpty, let view = hostView else { return }
        guard let n = normalize?(gr.location(in: view)) else { return }
        switch gr.state {
        case .began:
            openProximity(x: n.x, y: n.y)
            fallthrough
        case .changed:
            let azimuth = Double(gr.azimuthAngle(in: view))
            let altitude = Double(gr.altitudeAngle)
            onPencil?("hover", n.x, n.y, 0, azimuth, altitude)
        case .ended, .cancelled, .failed:
            guard activePens.isEmpty else { return }
            closeProximity(x: n.x, y: n.y)
        default:
            break
        }
    }

    func handle(_ touches: Set<UITouch>, event: UIEvent?, ended: Bool) {
        guard hostView != nil else { return }
        for touch in touches where touch.type == .pencil {
            emitPen(touch, event: event, ended: ended)
        }
    }

    private func openProximity(x: Double, y: Double) {
        guard !proximityActive else { return }
        proximityActive = true
        onProximity?(true, x, y)
    }

    private func closeProximity(x: Double, y: Double) {
        guard proximityActive else { return }
        proximityActive = false
        onProximity?(false, x, y)
    }

    private func emitPen(_ touch: UITouch, event: UIEvent?, ended: Bool) {
        guard let view = hostView else { return }
        let id = UInt64(bitPattern: Int64(ObjectIdentifier(touch).hashValue))
        let loc = touch.location(in: view)
        guard let n = normalize?(loc) else { return }
        let (nx, ny) = (n.x, n.y)

        let pressure = min(Double(touch.force), 1.0)
        let azimuth = Double(touch.azimuthAngle(in: view))
        let altitude = Double(touch.altitudeAngle)

        if !ended && !activePens.contains(id) {
            activePens.insert(id)
            openProximity(x: nx, y: ny)
            emitPencil("down", x: nx, y: ny, pressure: pressure,
                       azimuth: azimuth, altitude: altitude)
            return
        }

        if !ended {
            for c in event?.samples(for: touch) ?? [touch] {
                guard let cn = normalize?(c.location(in: view)) else { continue }
                emitPencil("move", x: cn.x, y: cn.y,
                           pressure: min(Double(c.force), 1.0),
                           azimuth: Double(c.azimuthAngle(in: view)),
                           altitude: Double(c.altitudeAngle))
            }
            return
        }

        defer { activePens.remove(id) }
        emitPencil("up", x: nx, y: ny, pressure: 0,
                   azimuth: azimuth, altitude: altitude)
        closeProximity(x: nx, y: ny)
    }

    private func emitPencil(_ phase: String, x: Double, y: Double,
                            pressure: Double, azimuth: Double, altitude: Double) {
        onPencil?(phase, x, y, pressure, azimuth, altitude)
    }
}
