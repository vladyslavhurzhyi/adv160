import Combine
import CoreBluetooth
import Foundation
import UIKit
import AVFoundation
import MediaPlayer

struct LogLine: Identifiable {
    let id = UUID()
    let time = Date()
    let text: String
    let isError: Bool
}

struct ScannedScooter: Identifiable {
    let peripheral: CBPeripheral
    var name: String
    var rssi: Int
    var isHonda: Bool
    var id: UUID { peripheral.identifier }
}

struct ButtonPress: Identifiable {
    let id = UUID()
    let time = Date()
    let raw: UInt8
    var function: ButtonFunction? { ButtonFunction(rawValue: raw) }
}

/// Connects to a Honda RoadSync dashboard, runs the RoadSync security handshake and button
/// assignments, then reports every handlebar press. Everything runs on the main queue.
final class SABClient: NSObject, ObservableObject {
    enum Phase: String {
        case idle = "Not connected"
        case scanning = "Scanning…"
        case connecting = "Connecting…"
        case discovering = "Discovering services…"
        case securing = "Pairing (security)…"
        case assigning = "Setting up buttons…"
        case ready = "Ready: press handlebar buttons"
        case failed = "Stopped (see log)"
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var devices: [ScannedScooter] = []
    @Published private(set) var log: [LogLine] = []
    @Published private(set) var presses: [ButtonPress] = []
    @Published private(set) var connectedName: String?
    @Published var showAllDevices = false
    @Published var registerColors = true
    @Published var setupBeforeSecurity = false
    @Published private(set) var vehicleSummary = "Vehicle capabilities not read"
    private var displayCapability: UInt8?
    private var writeReadyWaiter: CheckedContinuation<Void, Error>?
    @Published private(set) var theme = Theme.load()
    let screenColors = ScreenColors.theme
    @Published private(set) var dashScreen: LiveScreen?
    enum DashMode: String { case unknown = "?", phone = "Phone screen", scooter = "Scooter screen" }
    @Published private(set) var dashMode: DashMode = .unknown
    private var phoneScreenAttempts = 0
    private var lastPhoneScreenRequest: Date?
    private var readyAt: Date?
    private var setupTask: UIBackgroundTaskIdentifier = .invalid
    let ride = RideState()
    @Published var displayEnabled = true
    @Published var dashPage: DashPage = .music
    @Published var menuOpen = false
    @Published var menuSelection: DashPage = .music
    /// Rider switch for a dash whose up/down codes are the other way round.
    @Published var swapUpDown = ButtonDirection.swapped {
        didSet { ButtonDirection.swapped = swapUpDown }
    }
    /// Song + artist on the dash (experimental, off by default; see MediaControl).
    @Published var showTrackInfo = MediaControl.trackInfoEnabled {
        didSet {
            MediaControl.trackInfoEnabled = showTrackInfo
            loggedTrackSource = false
            if !showTrackInfo { ride.track = nil }
            #if os(iOS)
            if showTrackInfo, MPMediaLibrary.authorizationStatus() == .notDetermined {
                // Apple Music fallback only; other apps do not need this permission.
                MPMediaLibrary.requestAuthorization { _ in }
            }
            #endif
            Task { @MainActor in self.pushScreen(force: true) }
        }
    }
    private var loggedTrackSource = false
    private var lastTitleRequest = Date.distantPast
    private var titleRequestGeneration = 0
    private var volumeObservation: NSKeyValueObservation?
    private var screenRefreshTask: Task<Void, Never>?
    private var screenRetryTask: Task<Void, Never>?
    private var screenWriteTask: Task<Void, Never>?

    @MainActor
    func selectDashPage(_ page: DashPage) {
        dashPage = page
        menuSelection = page
        menuOpen = false
        ride.feedbackUntil = .distantPast
        enableDisplay()
    }

    @MainActor
    func openDashMenu() {
        menuSelection = dashPage
        menuOpen = true
        trackGesture.cancel()
        enableDisplay()
    }

    @MainActor
    func handleDashButton(_ function: ButtonFunction) {
        if function == .menu || function == .back { openDashMenu(); return }
        if menuOpen {
            switch function {
            case .next, .previous:
                let pages = DashPage.availablePages
                let index = pages.firstIndex(of: menuSelection) ?? 0
                // Physical down moves down the list, whichever code the dash sends for it.
                let down = ButtonDirection.physical(function, swapped: swapUpDown) == .next
                let offset = down ? 1 : pages.count - 1
                menuSelection = pages[(index + offset) % pages.count]
                pushScreen()
            case .select: selectDashPage(menuSelection)
            default: break
            }
            return
        }
        if let action = DashButtonRouting.mediaAction(function, volumePage: dashPage == .volume, swapped: swapUpDown) {
            note("Route button: \(function.label) → \(action.label), page=\(dashPage.rawValue)")
            performMediaAction(action)
        }
    }

    @MainActor
    func enableDisplay() {
        displayEnabled = true
        ensurePhoneScreen()
        pushScreen(force: true)
    }

    @MainActor
    func performMediaAction(_ action: ButtonFunction) {
        ButtonActions.handle(action) { [weak self] result in
            self?.note("   ↳ \(result)")
            let feedback: String
            if result.contains("unconfirmed") {
                feedback = "See phone"
            } else if result.contains("unavailable") || result.contains("not available") || result.contains("REFUSED") {
                feedback = "No control"
            } else {
                switch action {
                case .previous: feedback = "Previous"
                case .next: feedback = "Next"
                case .volumeUp, .volumeDown: feedback = "Volume"
                default: feedback = "Play/pause"
                }
            }
            self?.ride.showFeedback(feedback)
            self?.scheduleMediaRefresh()
        }
    }

    @MainActor
    private func scheduleMediaRefresh() {
        screenRefreshTask?.cancel()
        screenRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            self.pushScreen()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self.pushScreen()
        }
    }

    @MainActor
    func setNavigationScreen(_ screen: LiveScreen?) {
        ride.navigationScreen = screen
        ride.navigationUpdatedAt = Date()
        pushScreen()
    }

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var pendingServices = Set<CBUUID>()
    private var restoredConnectionPending = false
    @Published private(set) var discoveryFailures = 0
    /// When the link came up. The Bluetooth unit accepts the link at ignition-on before its
    /// RoadSync services answer; asking at once was the likely discovery hang.
    private var connectedAt: Date?
    private static let settleSeconds: TimeInterval = 2.5

    // Continuations for the async GATT helpers; each slot holds one outstanding request.
    private var readWaiters: [CBUUID: CheckedContinuation<Data, Error>] = [:]
    private var writeWaiters: [CBUUID: CheckedContinuation<Void, Error>] = [:]
    private var notifyStateWaiters: [CBUUID: CheckedContinuation<Void, Error>] = [:]
    private var notificationWaiters: [CBUUID: CheckedContinuation<Data, Error>] = [:]
    private var notificationBuffer: [CBUUID: [Data]] = [:]
    private var discoveryWaiter: CheckedContinuation<Void, Error>?
    private var flow: Task<Void, Never>?
    private var requestId: UInt8 = 0
    private var lastSentScreen: LiveScreen?
    private var lastSentAt = Date.distantPast
    private var awaitingReceipt: (id: UInt8, since: Date)?
    private var receiptsLogged = 0
    private var autoPickFirstHonda = false
    private var buttonRepeatGate = ButtonRepeatGate()
    private let trackGesture = TrackPressGesture()
    private var userDisconnected = false
    private var connectionTimer: Timer?
    private var reconnectAttempt = 0
    private var retryBlockedByPairing = false
    private var reconnectTask: Task<Void, Never>?
    private var connectionGeneration = 0

    private static let lastDeviceKey = "lastScooterIdentifier"

    struct GATTError: Error, CustomStringConvertible {
        let description: String
    }

    override init() {
        super.init()
        if MediaControl.recoverFromCrashedLookup() {
            showTrackInfo = false
            note("Song info was switched off: the previous run stopped while reading it from iOS.", error: true)
        }
        volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.ride.refresh()
                self.ride.showFeedback("Vol \(self.ride.volumePercent)%")
                self.pushScreen()
                self.scheduleMediaRefresh()
            }
        }
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: true,
                                             CBCentralManagerOptionRestoreIdentifierKey: "adv160link.central"])
    }

    // MARK: Public actions

    var canResetSearch: Bool { peripheral?.state != .connected }

    /// Discard the remembered target, not the scooter's security key or iOS bond.
    /// Only available before a live connection, so no handshake is interrupted.
    func resetTargetAndScan() {
        guard canResetSearch else { return }
        userDisconnected = true
        connectionTimer?.invalidate()
        autoPickFirstHonda = false
        let oldPeripheral = peripheral
        peripheral = nil
        oldPeripheral?.delegate = nil
        if let oldPeripheral { central.cancelPeripheralConnection(oldPeripheral) }
        UserDefaults.standard.removeObject(forKey: Self.lastDeviceKey)
        connectedName = nil
        phase = .idle
        showAllDevices = true
        note("Saved target cleared; security keys preserved. Select your scooter from the new scan.")
        startScan()
    }

    func startScan() {
        guard peripheral?.state != .connected else {
            note("Already connected. Use Disconnect before a new scan.")
            return
        }
        userDisconnected = true
        reconnectTask?.cancel()
        connectionGeneration += 1
        flow?.cancel()
        failAllWaiters(CancellationError())
        guard central.state == .poweredOn else { note("Bluetooth is not on yet (\(central.state.rawValue))", error: true); return }
        // A manual scan must not leave a cached connection competing with discovery.
        connectionTimer?.invalidate()
        if let old = peripheral, old.state != .connected {
            peripheral = nil
            old.delegate = nil
            central.cancelPeripheralConnection(old)
        }
        devices = []
        phase = .scanning
        // A scooter already linked at the OS level doesn't advertise; list it too.
        for p in central.retrieveConnectedPeripherals(withServices: SAB.customServices) {
            devices.append(ScannedScooter(peripheral: p, name: p.name ?? "Connected device", rssi: 0, isHonda: true))
            note("Already connected at system level: \(p.name ?? p.identifier.uuidString)")
        }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        note("Scanning. Turn the scooter on (ignition) and keep the phone close.")
    }

    func stopScan() {
        central.stopScan()
        if phase == .scanning { phase = .idle }
    }

    func connect(_ device: ScannedScooter, automatic: Bool = false) {
        trackGesture.cancel()
        buttonRepeatGate = ButtonRepeatGate()
        central.stopScan()
        connectionTimer?.invalidate()
        if let old = peripheral, old.identifier != device.id {
            old.delegate = nil
            central.cancelPeripheralConnection(old)
        }
        if peripheral?.identifier == device.id,
           peripheral?.state == .connecting || peripheral?.state == .connected { return }
        reconnectTask?.cancel()
        if !automatic {
            reconnectAttempt = 0; retryBlockedByPairing = false
            discoveryFailures = 0
        }
        connectionGeneration += 1
        flow?.cancel()
        failAllWaiters(CancellationError())
        userDisconnected = false
        autoPickFirstHonda = false
        peripheral = device.peripheral
        device.peripheral.delegate = self
        connectedName = device.name
        phase = .connecting
        note("Connecting to \(device.name)…")
        if device.peripheral.state == .connected {
            startSetup(device.peripheral)
            return
        }
        central.connect(device.peripheral)
        // A known scooter may stay off for hours. Let CoreBluetooth hold a pending
        // connection rather than cancel it after 25 seconds while ignition is off.
        if automatic { return }
        connectionTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: false) { [weak self] _ in
            guard let self, self.peripheral?.identifier == device.id,
                  self.phase == .connecting else { return }
            self.userDisconnected = !self.isVerifiedTarget(device.peripheral)
            self.phase = .failed
            self.note("Connection timed out after 25s. Known scooters retry automatically; no pairing keys were changed.", error: true)
            self.central.cancelPeripheralConnection(device.peripheral)
        }
    }

    /// Connects to the scooter as soon as it's around: picks up an iOS-level connection,
    /// otherwise leaves a pending connect (iOS completes it when the ignition comes on,
    /// even with the app in the background). Without a remembered scooter, scans for one.
    func autoConnect() {
        guard !userDisconnected, !retryBlockedByPairing, central.state == .poweredOn, peripheral?.state != .connected, peripheral?.state != .connecting else { return }
        let savedID = UserDefaults.standard.string(forKey: Self.lastDeviceKey)
        if let p = central.retrieveConnectedPeripherals(withServices: SAB.customServices)
            .first(where: { $0.identifier.uuidString == savedID }) {
            note("Scooter already linked by iOS, attaching")
            connect(ScannedScooter(peripheral: p, name: p.name ?? "Scooter", rssi: 0, isHonda: true), automatic: true)
        } else if let string = UserDefaults.standard.string(forKey: Self.lastDeviceKey),
                  let uuid = UUID(uuidString: string),
                  let p = central.retrievePeripherals(withIdentifiers: [uuid]).first {
            note("Waiting for the scooter (turn the ignition on)")
            connect(ScannedScooter(peripheral: p, name: p.name ?? "Scooter", rssi: 0, isHonda: true), automatic: true)
        } else {
            autoPickFirstHonda = false
            startScan()
        }
    }

    func reconnectLast() {
        userDisconnected = false
        retryBlockedByPairing = false
        discoveryFailures = 0
        reconnectAttempt = 0
        reconnectTask?.cancel()
        if let current = peripheral, current.state == .connected, isVerifiedTarget(current) {
            central.cancelPeripheralConnection(current)
            return
        }
        guard let string = UserDefaults.standard.string(forKey: Self.lastDeviceKey),
              let uuid = UUID(uuidString: string),
              let p = central.retrievePeripherals(withIdentifiers: [uuid]).first
        else { note("No remembered scooter yet. Scan first.", error: true); return }
        connect(ScannedScooter(peripheral: p, name: p.name ?? "Scooter", rssi: 0, isHonda: true))
    }

    func disconnect() {
        reconnectTask?.cancel()
        connectionGeneration += 1
        failAllWaiters(CancellationError())
        trackGesture.cancel()
        buttonRepeatGate = ButtonRepeatGate()
        userDisconnected = true
        connectionTimer?.invalidate()
        flow?.cancel()
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
    }

    func forgetKey() {
        guard let peripheral else { note("Connect once first so the app knows which scooter.", error: true); return }
        KeyStore.delete(for: peripheral.identifier)
        note("Forgot the saved key for this scooter.")
    }

    func requestPhoneScreen() {
        guard let c = characteristics[SAB.DataCommunication.controlPoint] else { note("Not connected", error: true); return }
        requestId &+= 1
        let command = Data([SAB.DataCommunication.requestSABMode, requestId])
        Task { @MainActor in
            do {
                try await write(command, to: c)
                note("Sent REQUEST_SAB_MODE \(command.hex)")
            } catch { note("REQUEST_SAB_MODE failed: \(error)", error: true) }
        }
    }

    /// Asks the dash for the phone screen and retries until it reports the switch.
    /// Asks the dash for the phone screen. Retries are driven by Bluetooth events (the dash
    /// pings every 10 s), because timers don't run while the phone is locked.
    func ensurePhoneScreen() {
        guard phase == .ready, dashMode != .phone else { return }
        // Don't stack requests: at most one every 4 s.
        if let last = lastPhoneScreenRequest, Date().timeIntervalSince(last) < 4 { return }
        lastPhoneScreenRequest = Date()
        phoneScreenAttempts += 1
        requestPhoneScreen()
    }

    /// Called on every dash ping: keep asking during the first minute after connecting,
    /// then leave the screen to the rider (they may have switched to the scooter screen on purpose).
    private func retryPhoneScreenIfNeeded() {
        guard phase == .ready, dashMode != .phone, let readyAt, Date().timeIntervalSince(readyAt) < 60,
              phoneScreenAttempts < 6 else { return }
        note("Dash still on its own screen, asking again")
        ensurePhoneScreen()
    }

    func clearLog() {
        log = []
        presses = []
    }

    var logText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return AppVersion.label + "\n" + log.map { "\(formatter.string(from: $0.time)) \($0.isError ? "!! " : "")\($0.text)" }.joined(separator: "\n")
    }

    // MARK: Connection flow

    private func startSetup(_ p: CBPeripheral) {
        guard central.state == .poweredOn, self.peripheral === p else { return }
        connectionGeneration += 1
        flow?.cancel()
        failAllWaiters(CancellationError())
        p.delegate = self
        flow = Task { @MainActor in await self.runFlow(p) }
    }

    @MainActor
    private func runFlow(_ p: CBPeripheral) async {
        guard !Task.isCancelled, self.peripheral === p else { return }
        let generation = connectionGeneration
        beginSetupTime()
        phase = .discovering
        if let connectedAt {
            let wait = Self.settleSeconds - Date().timeIntervalSince(connectedAt)
            if wait > 0 {
                note("Waiting \(String(format: "%.1f", wait))s for the dashboard to finish starting")
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled, generation == connectionGeneration, self.peripheral === p else { return }
            }
        }
        note("\(AppVersion.label): discovering actual RoadSync services")
        let setupFirst = setupBeforeSecurity
        displayCapability = nil
        vehicleSummary = "Reading vehicle capabilities"
        notificationBuffer = [:]
        do {
            try await discoverEverything(p)
            discoveryFailures = 0
            await readVehicleInfo(p)
            try Task.checkCancellation()
            if setupFirst {
                note("Experimental setup-first order; authentication still required. Not validated on ADV160.")
                phase = .assigning
                try await subscribeData(p)
                try await assignButtons(p)
            }
            phase = .securing
            try await secure(p)
            if !setupFirst {
                phase = .assigning
                try await subscribeData(p)
                try await assignButtons(p)
            }
            try Task.checkCancellation()
            guard generation == connectionGeneration, self.peripheral === p else { return }
            phase = .ready
            reconnectAttempt = 0
            retryBlockedByPairing = false
            UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.lastDeviceKey)
            readyAt = Date()
            phoneScreenAttempts = 0
            lastPhoneScreenRequest = nil
            note("✅ Ready. Press every handlebar button once and watch the list.")
            ensurePhoneScreen()
            endSetupTime()
        } catch is CancellationError {
            if generation == connectionGeneration { endSetupTime() }
        } catch {
            guard generation == connectionGeneration, !Task.isCancelled else { return }
            if phase == .discovering {
                discoveryFailures += 1
                note("Service discovery failed (\(discoveryFailures) in a row). The link is up but the dashboard did not list its services.", error: true)
                if discoveryFailures >= 3 {
                    note("Still retrying. If this keeps failing: ignition off, wait 10 s, ignition on. Forget Honda in iPhone Bluetooth settings only as the last resort.", error: true)
                }
            }
            phase = .failed
            note("Stopped: \(error)", error: true)
            checkPairingFailure(error)
            endSetupTime()
            // A service-discovery timeout can leave the transport connected but unusable.
            // Tear down the link, then retry from didDisconnect; never delete bond/key.
            central.cancelPeripheralConnection(p)
        }
    }

    /// Extra background time so the ~10 s setup finishes with the phone locked.
    private func beginSetupTime() {
        endSetupTime()
        setupTask = UIApplication.shared.beginBackgroundTask(withName: "ScooterLink setup") { [weak self] in
            self?.endSetupTime()
        }
    }

    private func endSetupTime() {
        guard setupTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(setupTask)
        setupTask = .invalid
    }

    @MainActor
    private func discoverEverything(_ p: CBPeripheral) async throws {
        let wanted = SAB.customServices + [CBUUID(string: "180A"), CBUUID(string: "180F")]
        // Attempt 1 asks for the RoadSync services by UUID. If the unit stays silent, ask again
        // on the same link for all services (nil): some units only answer the full listing, and
        // a fresh request also covers a request lost while the unit was still booting.
        // Never enumerate OS-owned HID or firmware-update characteristics; only wanted ones.
        let attempts: [(services: [CBUUID]?, timeout: Double, label: String)] = [
            (wanted, 8, "RoadSync services"),
            (nil, 12, "all services (fallback)"),
        ]
        var lastError: Error?
        for (index, attempt) in attempts.enumerated() {
            characteristics = [:]
            pendingServices = []
            let started = Date()
            do {
                try await withTimeout(attempt.timeout, "service discovery (\(attempt.label))") {
                    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                        self.discoveryWaiter = c
                        p.discoverServices(attempt.services)
                    }
                }
                note("Services answered in \(String(format: "%.1f", Date().timeIntervalSince(started)))s (\(attempt.label))")
                lastError = nil
                break
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                guard p.state == .connected, self.peripheral === p, index + 1 < attempts.count else { break }
                note("No answer to \(attempt.label) after \(Int(attempt.timeout))s; asking again on the same link", error: true)
            }
        }
        if let lastError { throw lastError }
        for service in p.services ?? [] {
            note("Service \(SAB.name(of: service.uuid))")
            for ch in service.characteristics ?? [] {
                characteristics[ch.uuid] = ch
                note("   • \(SAB.name(of: ch.uuid)) [\(ch.properties.short)]")
            }
        }
        let missing = [SAB.Security.controlPoint, SAB.Security.status, SAB.Security.dataSource,
                       SAB.Assignment.control, SAB.DataCommunication.functionSource, SAB.DataCommunication.controlPoint]
            .filter { characteristics[$0] == nil }
        if !missing.isEmpty {
            throw GATTError(description: "this device is missing RoadSync characteristics: \(missing.map(SAB.name(of:)).joined(separator: ", "))")
        }
    }

    @MainActor
    private func readVehicleInfo(_ p: CBPeripheral) async {
        var fields: [String] = []
        for (uuid, name) in SAB.VehicleInformation.characteristics {
            guard let c = characteristics[uuid], c.properties.contains(.read) else { continue }
            if let value = try? await read(c) {
                let text = String(data: value, encoding: .utf8).map { " \"\($0)\"" } ?? ""
                note("Vehicle \(name): \(value.hex)\(text)")
                fields.append("\(name)=\(value.hex)")
                if name == "DisplayCapability" { displayCapability = value.first }
            }
        }
        vehicleSummary = fields.isEmpty ? "Unknown vehicle; no PCX defaults assumed" : fields.joined(separator: " · ")
        for uuid in ["2A24", "2A26", "2A27", "2A28", "2A29"] {
            if let c = characteristics[CBUUID(string: uuid)], c.properties.contains(.read),
               let value = try? await read(c) {
                note("Device info \(uuid): \(String(data: value, encoding: .utf8) ?? value.hex)")
            }
        }
    }

    @MainActor
    private func secure(_ p: CBPeripheral) async throws {
        guard let status = characteristics[SAB.Security.status],
              let control = characteristics[SAB.Security.controlPoint],
              let source = characteristics[SAB.Security.dataSource]
        else { throw GATTError(description: "security service incomplete") }

        let statusValue = try await read(status)
        guard statusValue == Data([0]) || statusValue == Data([1]) else {
            throw GATTError(description: "Unknown security status; refusing to overwrite key: \(statusValue.hex)")
        }
        let alreadyKeyed = statusValue == Data([1])
        note("Security status: \(statusValue.hex)\(alreadyKeyed ? " (scooter already holds a key)" : " (no key yet)")")

        var key = KeyStore.load(for: p.identifier)
        if alreadyKeyed && key == nil {
            throw GATTError(description: """
                The scooter is already paired with another phone/app (RoadSync). \
                Delete the phone pairing in the scooter dashboard's Bluetooth/RoadSync menu, \
                turn the ignition off and on, then connect again.
                """)
        }
        if !alreadyKeyed {
            note("Key exchange: generating RSA-1024 key…")
            let rsa = try SABCrypto.makeRSAKey()
            let command = try SABCrypto.secureExchangeCommand(privateKey: rsa)
            try await write(command, to: control)
            let response = try await read(source)
            note("Exchange answer: \(response.count) bytes")
            let newKey = try SABCrypto.aesKey(fromExchangeResponse: response, privateKey: rsa)
            try KeyStore.save(newKey, for: p.identifier)
            key = newKey
            note("🔑 Got and saved the scooter key")
        }
        guard let key else { throw GATTError(description: "no key") }

        try await write(try SABCrypto.validationCommand(key: key), to: control)
        let answer = try await read(source)
        do {
            let increment = try SABCrypto.checkValidationResponse(answer, key: key)
            note("🔓 Key validated (increment \(increment))")
        } catch {
            note("Validation answer: \(answer.hex)", error: true)
            throw error
        }
    }

    @MainActor
    private func assignButtons(_ p: CBPeripheral) async throws {
        guard let control = characteristics[SAB.Assignment.control] else { return }
        try await setNotify(control)
        let assignments = Assignments.all(includeColors: registerColors && (displayCapability.map { $0 & 0x04 != 0 } ?? false),
                                          theme: Features.customColours ? theme.palette : nil)
        var failures = 0
        for bytes in assignments {
            notificationBuffer[control.uuid] = []
            try await write(Data(bytes), to: control)
            let result = try await nextNotification(on: control, timeout: 3)
            if Assignments.isFailure(result) { failures += 1 }
            note("Assign \(Data(bytes).hex) → \(Assignments.describeResult(result))", error: Assignments.isFailure(result))
        }
        notificationBuffer[control.uuid] = []
        try await write(Data(SAB.Assignment.end), to: control)
        if let end = try? await nextNotification(on: control, timeout: 3) {
            note("Assignments end: \(end.hex)")
        } else {
            note("No end notification (continuing)")
        }
        if failures > 0 { throw GATTError(description: "\(failures) assignment(s) rejected; setup is incomplete") }
    }

    func applyTheme(_ newTheme: Theme) {
        theme = newTheme
        newTheme.save()
        note("🎨 Colour saved. The dash picks it up next time the ignition is turned on.")
    }

    // MARK: Dash screen

    @MainActor
    private func startScreenLoop() {
        pushScreen(force: true)
    }

    private func stopScreenLoop() {
        awaitingReceipt = nil
        ride.track = nil
        titleRequestGeneration += 1
        lastTitleRequest = .distantPast
        lastSentScreen = nil
        screenRefreshTask?.cancel()
        screenRetryTask?.cancel()
        screenWriteTask?.cancel()
        screenWriteTask = nil
    }

    /// Bounded best-effort lookup; a denied or missing callback never blocks the buttons.
    @MainActor
    private func refreshTrackTitle() {
        guard phase == .ready, showTrackInfo, Date().timeIntervalSince(lastTitleRequest) >= 2 else { return }
        lastTitleRequest = Date()
        titleRequestGeneration += 1
        let request = titleRequestGeneration
        let connection = connectionGeneration
        MediaControl.fetchTrack { [weak self] track in
            Task { @MainActor [weak self] in
                guard let self, self.phase == .ready,
                      self.connectionGeneration == connection,
                      self.titleRequestGeneration == request else { return }
                self.titleRequestGeneration += 1
                if self.ride.track != track {
                    self.ride.track = track
                    if !self.loggedTrackSource {
                        self.loggedTrackSource = true
                        self.note(track == nil ? "Song info: iOS returned nothing (no song playing, or not allowed for this app)"
                                               : "Song info received: \(track?.title ?? "-") / \(track?.artist ?? "-")")
                    }
                    self.pushScreen()
                }
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.connectionGeneration == connection,
                  self.titleRequestGeneration == request else { return }
            self.titleRequestGeneration += 1
            if self.ride.track != nil {
                self.ride.track = nil
                self.pushScreen()
            }
        }
    }

    /// Sends the Ride screen when it changed (or every 10 s), one command in flight at a time.
    @MainActor
    func pushScreen(force: Bool = false) {
        ride.refresh()
        refreshTrackTitle()
        let screen: LiveScreen
        if menuOpen {
            screen = LiveScreen.menu(musicSelected: menuSelection == .music, colors: screenColors)
        } else {
            screen = ride.rideScreen(colors: screenColors, page: dashPage)
        }
        dashScreen = screen
        guard let c = characteristics[SAB.DataCommunication.controlPoint], phase == .ready,
              dashMode == .phone, Features.drawOnDash, displayEnabled else { return }
        guard let capability = displayCapability, capability & 0x04 != 0 else {
            note("Dashboard does not advertise text/icon screen support", error: true)
            displayEnabled = false
            return
        }
        if screenWriteTask != nil { return } // Do not overlap writes/continuations.
        if let waiting = awaitingReceipt, Date().timeIntervalSince(waiting.since) < 2 {
            screenRetryTask?.cancel()
            screenRetryTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                self?.pushScreen()
            }
            return
        }
        guard force || screen != lastSentScreen || Date().timeIntervalSince(lastSentAt) > 10 else { return }
        requestId &+= 1
        let id = requestId
        let bytes = screen.encode(requestId: id)
        awaitingReceipt = (id, Date())
        lastSentScreen = screen
        lastSentAt = Date()
        if receiptsLogged < 3 { note("⇢ Screen \(bytes.hex)") }
        let generation = connectionGeneration
        screenWriteTask = Task { @MainActor in
            defer {
                if generation == connectionGeneration, !Task.isCancelled {
                    screenWriteTask = nil
                    // Coalesce changes that arrived while the transport was busy.
                    screenRetryTask?.cancel()
                    screenRetryTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        guard !Task.isCancelled else { return }
                        self?.pushScreen()
                    }
                }
            }
            do { try await write(bytes, to: c) } catch {
                guard generation == connectionGeneration, !Task.isCancelled else { return }
                if awaitingReceipt?.id == id { awaitingReceipt = nil }
                lastSentScreen = nil
                displayEnabled = false
                note("Screen send failed; display paused: \(error)", error: true)
            }
        }
    }

    private func handleReceipt(_ value: Data) {
        guard let receipt = Receipt(value) else { note("⇠ Data.ControlPoint: \(value.hex)"); return }
        if awaitingReceipt?.id == receipt.requestId { awaitingReceipt = nil }
        if !receipt.isOK {
            lastSentScreen = nil
            if receipt.command == 0x01 { displayEnabled = false }
            note("Dash refused command \(receipt.command) (status \(receipt.status), error at byte \(receipt.errorPosition.map(String.init) ?? "?"))", error: true)
        } else if receiptsLogged < 3 {
            receiptsLogged += 1
            note("Dash accepted command \(receipt.command) ✓")
        }
    }

    @MainActor
    private func subscribeData(_ p: CBPeripheral) async throws {
        // Only RoadSync data and the optional battery tick; never generic HID subscriptions.
        for uuid in [SAB.DataCommunication.functionSource, SAB.DataCommunication.controlPoint] {
            guard let c = characteristics[uuid] else {
                throw GATTError(description: "Missing required subscription: \(SAB.name(of: uuid))")
            }
            try await setNotify(c)
            note("Listening to \(SAB.name(of: uuid))")
        }
        if let c = characteristics[CBUUID(string: "2A19")], c.properties.contains(.notify) {
            do { try await setNotify(c) }
            catch { note("Optional battery tick unavailable: \(error)") }
        }
    }

    // MARK: Async GATT helpers

    @MainActor
    private func read(_ c: CBCharacteristic) async throws -> Data {
        try await withTimeout(20, "read \(SAB.name(of: c.uuid))") {
            try await withCheckedThrowingContinuation { cont in
                self.readWaiters[c.uuid] = cont
                c.service?.peripheral?.readValue(for: c)
            }
        }
    }

    @MainActor
    private func write(_ data: Data, to c: CBCharacteristic) async throws {
        guard let p = c.service?.peripheral, p === peripheral, p.state == .connected,
              characteristics[c.uuid] === c else {
            throw GATTError(description: "stale or disconnected characteristic")
        }
        try Task.checkCancellation()
        if c.properties.contains(.write) {
            guard writeWaiters[c.uuid] == nil else {
                throw GATTError(description: "A write to this characteristic is already pending")
            }
            guard data.count <= p.maximumWriteValueLength(for: .withResponse) else {
                throw GATTError(description: "Packet exceeds negotiated response-write length")
            }
            try await withTimeout(20, "write \(SAB.name(of: c.uuid))") {
                try await withCheckedThrowingContinuation { cont in
                    self.writeWaiters[c.uuid] = cont
                    p.writeValue(data, for: c, type: .withResponse)
                }
            }
        } else if c.properties.contains(.writeWithoutResponse) {
            guard data.count <= p.maximumWriteValueLength(for: .withoutResponse) else {
                throw GATTError(description: "Packet exceeds negotiated write length")
            }
            if !p.canSendWriteWithoutResponse {
                guard writeReadyWaiter == nil else {
                    throw GATTError(description: "A write is already waiting for Bluetooth backpressure")
                }
                try await withTimeout(10, "write backpressure") {
                    try await withCheckedThrowingContinuation { self.writeReadyWaiter = $0 }
                }
            }
            try Task.checkCancellation()
            p.writeValue(data, for: c, type: .withoutResponse)
        } else {
            throw GATTError(description: "Characteristic is not writable: \(SAB.name(of: c.uuid))")
        }
    }

    @MainActor
    private func setNotify(_ c: CBCharacteristic) async throws {
        guard c.properties.contains(.notify) || c.properties.contains(.indicate) else {
            throw GATTError(description: "Characteristic cannot notify: \(SAB.name(of: c.uuid))")
        }
        try await withTimeout(20, "subscribe \(SAB.name(of: c.uuid))") {
            try await withCheckedThrowingContinuation { cont in
                self.notifyStateWaiters[c.uuid] = cont
                c.service?.peripheral?.setNotifyValue(true, for: c)
            }
        }
    }

    @MainActor
    private func nextNotification(on c: CBCharacteristic, timeout: Double) async throws -> Data {
        if var buffered = notificationBuffer[c.uuid], !buffered.isEmpty {
            let first = buffered.removeFirst()
            notificationBuffer[c.uuid] = buffered
            return first
        }
        return try await withTimeout(timeout, "notification on \(SAB.name(of: c.uuid))") {
            try await withCheckedThrowingContinuation { cont in
                self.notificationWaiters[c.uuid] = cont
            }
        }
    }

    /// Races `operation` against a timer; on timeout, fails every waiter so nothing leaks.
    @MainActor
    private func withTimeout<T>(_ seconds: Double, _ what: String, _ operation: @escaping () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let generation = connectionGeneration
        let timer = Task { @MainActor in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard generation == self.connectionGeneration else { return }
            self.failAllWaiters(GATTError(description: "timed out: \(what)"))
        }
        defer { timer.cancel() }
        return try await operation()
    }

    private func failAllWaiters(_ error: Error) {
        writeReadyWaiter?.resume(throwing: error)
        writeReadyWaiter = nil
        readWaiters.values.forEach { $0.resume(throwing: error) }
        writeWaiters.values.forEach { $0.resume(throwing: error) }
        notifyStateWaiters.values.forEach { $0.resume(throwing: error) }
        notificationWaiters.values.forEach { $0.resume(throwing: error) }
        discoveryWaiter?.resume(throwing: error)
        readWaiters = [:]; writeWaiters = [:]; notifyStateWaiters = [:]; notificationWaiters = [:]; discoveryWaiter = nil
        pendingServices = []
    }

    private func isVerifiedTarget(_ p: CBPeripheral) -> Bool {
        UserDefaults.standard.string(forKey: Self.lastDeviceKey) == p.identifier.uuidString
    }

    private func checkPairingFailure(_ error: Error?) {
        guard let error = error as NSError?, error.domain == CBErrorDomain, error.code == 14 else { return }
        retryBlockedByPairing = true
        note("Scooter removed pairing information (iOS code 14). Forget Honda in iPhone Bluetooth settings and pair again. App keys were not deleted.", error: true)
    }

    private func scheduleReconnect(_ p: CBPeripheral, wasReady: Bool = false) {
        reconnectTask?.cancel()
        guard let delay = ReconnectPolicy.delay(verified: isVerifiedTarget(p), userStopped: userDisconnected,
                pairingLost: retryBlockedByPairing, attempts: reconnectAttempt, wasReady: wasReady) else {
            if !userDisconnected {
                note(retryBlockedByPairing ? "Reconnect paused: pairing must be restored." :
                    "Reconnect paused: select your scooter once in Find my ADV160.", error: true)
            }
            return
        }
        guard central.state == .poweredOn else { return } // poweredOn callback resumes.
        reconnectAttempt += 1
        note("Reconnect attempt \(reconnectAttempt) in \(Int(delay))s; pairing preserved")
        let generation = connectionGeneration
        let attempt = { [weak self] in
            guard let self, generation == self.connectionGeneration,
                  !self.userDisconnected, !self.retryBlockedByPairing,
                  self.central.state == .poweredOn else { return }
            self.connect(ScannedScooter(peripheral: p, name: p.name ?? "Scooter", rssi: 0, isHonda: true), automatic: true)
        }
        if delay == 0 { attempt(); return }
        reconnectTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            attempt()
        }
    }

    private static func bluetoothError(_ error: Error?) -> String {
        guard let error else { return "no error supplied by iOS" }
        let e = error as NSError
        return "\(e.domain) code=\(e.code): \(e.localizedDescription)"
    }

    private func note(_ text: String, error: Bool = false) {
        log.append(LogLine(text: text, isError: error))
        if log.count > 2000 { log.removeFirst(log.count - 2000) }
    }
}

// MARK: - CBCentralManagerDelegate

extension SABClient: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .poweredOn {
            trackGesture.cancel(); buttonRepeatGate = ButtonRepeatGate()
            reconnectTask?.cancel()
            connectionTimer?.invalidate()
            flow?.cancel()
            connectionGeneration += 1
            failAllWaiters(CancellationError())
            stopScreenLoop()
            characteristics = [:]
            dashMode = .unknown
        }
        switch central.state {
        case .poweredOn:
            note("Bluetooth on")
            if restoredConnectionPending, let p = peripheral, p.state == .connected {
                restoredConnectionPending = false
                startSetup(p)
            } else {
                restoredConnectionPending = false
                autoConnect()
            }
        case .unauthorized: note("Bluetooth permission denied. Allow it in Settings → ScooterLink.", error: true)
        case .poweredOff: note("Bluetooth is off", error: true)
        default: note("Bluetooth state \(central.state.rawValue)")
        }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first else { return }
        peripheral = restored
        restored.delegate = self
        connectedName = restored.name
        note("Relaunched by iOS for the scooter (\(restored.state == .connected ? "connected" : "pending"))")
        restoredConnectionPending = true
        if central.state == .poweredOn, restored.state == .connected {
            restoredConnectionPending = false
            startSetup(restored)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        let rawName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let name = rawName.map { String($0.prefix { !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }) }
        let connectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        if connectable == false { return }
        let isHonda = services.contains { SAB.customServices.contains($0) || $0 == SAB.dfuService }
            || (name ?? "").localizedCaseInsensitiveContains("honda")
        // Keep unnamed advertisements too: the diagnostics "show all" switch
        // must not silently hide devices lacking a local name or known service.
        if let i = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
            devices[i].rssi = RSSI.intValue
            devices[i].isHonda = devices[i].isHonda || isHonda
        } else {
            devices.append(ScannedScooter(peripheral: peripheral, name: name ?? "Unnamed", rssi: RSSI.intValue, isHonda: isHonda))
            note("Discovered \(name ?? "Unnamed") id=\(peripheral.identifier.uuidString) RSSI=\(RSSI.intValue) services=\(services.map { $0.uuidString }.joined(separator: ",")) Honda=\(isHonda)")
            if isHonda {
                note("Found \(name ?? "device") advertising \(services.map(SAB.name(of:)).joined(separator: ", "))")
                if autoPickFirstHonda, let found = devices.last { connect(found) }
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral?.identifier == peripheral.identifier else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        connectionTimer?.invalidate()
        connectedAt = Date()
        note("Connected (MTU for writes: \(peripheral.maximumWriteValueLength(for: .withResponse)) bytes)")
        startSetup(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        connectionTimer?.invalidate()
        phase = .failed
        note("Connection failed: \(Self.bluetoothError(error))", error: true)
        checkPairingFailure(error)
        scheduleReconnect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        let wasReady = phase == .ready
        connectionGeneration += 1
        trackGesture.cancel()
        buttonRepeatGate = ButtonRepeatGate()
        connectionTimer?.invalidate()
        flow?.cancel()
        endSetupTime()
        stopScreenLoop()
        characteristics = [:]
        failAllWaiters(GATTError(description: "disconnected"))
        if phase != .failed { phase = .idle }
        dashMode = .unknown
        readyAt = nil
        connectedAt = nil
        note("Disconnected during setup/ride: \(Self.bluetoothError(error))", error: error != nil)
        checkPairingFailure(error)
        scheduleReconnect(peripheral, wasReady: wasReady)
    }
}

// MARK: - CBPeripheralDelegate

extension SABClient: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard self.peripheral === peripheral,
              invalidatedServices.contains(where: { SAB.customServices.contains($0.uuid) }) else { return }
        note("Scooter invalidated RoadSync services; reconnecting to discover fresh services")
        central.cancelPeripheralConnection(peripheral)
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        writeReadyWaiter?.resume()
        writeReadyWaiter = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral, discoveryWaiter != nil else { return }
        if let error { discoveryWaiter?.resume(throwing: error); discoveryWaiter = nil; return }
        let allowed = SAB.customServices + [CBUUID(string: "180A"), CBUUID(string: "180F")]
        let services = (peripheral.services ?? []).filter { allowed.contains($0.uuid) }
        pendingServices = Set(services.map { $0.uuid })
        note("Discovered \(services.count) relevant services; discovering characteristics")
        if services.isEmpty { discoveryWaiter?.resume(); discoveryWaiter = nil }
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral === peripheral else { return }
        guard discoveryWaiter != nil, pendingServices.remove(service.uuid) != nil else { return }
        if let error {
            note("Characteristics of \(SAB.name(of: service.uuid)) failed: \(error.localizedDescription)", error: true)
            discoveryWaiter?.resume(throwing: error)
            discoveryWaiter = nil
            pendingServices = []
            return
        }
        note("Characteristics ready: \(SAB.name(of: service.uuid)); remaining=\(pendingServices.count)")
        if pendingServices.isEmpty { discoveryWaiter?.resume(); discoveryWaiter = nil }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristics[c.uuid] === c else { return }
        if let waiter = readWaiters.removeValue(forKey: c.uuid) {
            if let error { waiter.resume(throwing: error) } else { waiter.resume(returning: c.value ?? Data()) }
            return
        }
        guard error == nil, let value = c.value else { return }
        if c.uuid == SAB.DataCommunication.functionSource, let byte = value.first {
            guard phase == .ready else {
                note("Button event during setup (not executed): \(value.hex)")
                return
            }
            let press = ButtonPress(raw: byte)
            presses.insert(press, at: 0)
            note("🔘 BUTTON \(press.function?.label ?? "unknown") (\(value.hex))")
            switch press.function {
            case .modeSAB:
                dashMode = .phone
                Task { @MainActor in self.startScreenLoop() }
            case .modeHU:
                dashMode = .scooter
                readyAt = nil // Explicit rider choice: do not auto-switch back.
                stopScreenLoop()
            case .volumeMute where dashMode != .phone:
                // The dash still sends Mute on its own screen: use it to bring ours back.
                ensurePhoneScreen()
            default:
                break
            }
            if let function = press.function {
                if function != .next && function != .previous { trackGesture.cancel() }
                // Volume repeats are rate-limited without starving a long burst.
                guard buttonRepeatGate.accept(function, volumePage: dashPage == .volume,
                                              menuOpen: menuOpen,
                                              now: ProcessInfo.processInfo.systemUptime) else {
                    note("Button repeat suppressed: \(function.label)")
                    return
                }
                Task { @MainActor [weak self] in self?.handleDashButton(function) }
            }
            return
        }
        if c.uuid == SAB.DataCommunication.controlPoint {
            handleReceipt(value)
            return
        }
        if c.uuid == CBUUID(string: "2A19") {
            // The dash pings every 10 s: a free moment to catch play-state changes.
            retryPhoneScreenIfNeeded()
            if Features.drawOnDash { Task { @MainActor in self.pushScreen() } }
            return
        }
        if let waiter = notificationWaiters.removeValue(forKey: c.uuid) {
            waiter.resume(returning: value)
        } else if c.uuid == SAB.Assignment.control {
            notificationBuffer[c.uuid, default: []].append(value)
        } else {
            note("⇠ \(SAB.name(of: c.uuid)): \(value.hex)")
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristics[c.uuid] === c else { return }
        guard let waiter = writeWaiters.removeValue(forKey: c.uuid) else { return }
        if let error { waiter.resume(throwing: error) } else { waiter.resume() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristics[c.uuid] === c else { return }
        guard let waiter = notifyStateWaiters.removeValue(forKey: c.uuid) else { return }
        if let error { waiter.resume(throwing: error) }
        else if !c.isNotifying { waiter.resume(throwing: GATTError(description: "Subscription not active")) }
        else { waiter.resume() }
    }
}

extension CBCharacteristicProperties {
    var short: String {
        var parts: [String] = []
        if contains(.read) { parts.append("read") }
        if contains(.write) { parts.append("write") }
        if contains(.writeWithoutResponse) { parts.append("write-nr") }
        if contains(.notify) { parts.append("notify") }
        if contains(.indicate) { parts.append("indicate") }
        return parts.joined(separator: ",")
    }
}

/// The scooter's AES key, kept in the Keychain per scooter.
enum KeyStore {
    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "scooterlink") + ".key",
         kSecAttrAccount as String: id.uuidString]
    }

    static func load(for id: UUID) -> Data? {
        var q = query(id)
        q[kSecReturnData as String] = true
        var result: AnyObject?
        return SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    static func save(_ key: Data, for id: UUID) throws {
        // Update in place: a failed add must never destroy the previous key.
        let attributes: [String: Any] = [
            kSecValueData as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query(id) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(id)
            attributes.forEach { q[$0.key] = $0.value }
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw SABClient.GATTError(description: "Could not persist scooter key (Keychain status \(status)); pairing is not safely saved")
        }
        guard load(for: id) == key else {
            throw SABClient.GATTError(description: "Scooter key read-back failed; pairing is not safely saved")
        }
    }

    static func delete(for id: UUID) {
        SecItemDelete(query(id) as CFDictionary)
    }
}
