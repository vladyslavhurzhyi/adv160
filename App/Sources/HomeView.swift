import SwiftUI

/// Main screen: the bike, the connection state, the last button press and the button map.
struct HomeView: View {
    @EnvironmentObject private var client: SABClient

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HeroCard()
                NavigationLink {
                    DiagnosticsView()
                } label: {
                    Label("Find my ADV160", systemImage: "dot.radiowaves.left.and.right")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                DashControlsCard()
                RiderSettingsCard()
                LastPressCard()
                ButtonMapCard()
                Text(AppVersion.label)
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text("First connection: open Find my ADV160 and select your scooter. Automatic reconnect is enabled only after successful setup.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.top, 4)
            }
            .padding(16)
        }
        .background(Backdrop(status: client.status))
    }
}

// MARK: - Status model

/// What the rider needs to know, in plain words.
struct ConnectionStatus: Equatable {
    enum Tone { case waiting, working, good, warning, bad }
    let title: String
    let detail: String
    let symbol: String
    let tone: Tone

    var color: Color {
        switch tone {
        case .waiting: return Color(white: 0.6)
        case .working: return .orange
        case .good: return .green
        case .warning: return .yellow
        case .bad: return .red
        }
    }
}

extension SABClient {
    var status: ConnectionStatus {
        switch phase {
        case .idle:
            return .init(title: "Waiting for your scooter", detail: "Turn the ignition on", symbol: "key.horizontal.fill", tone: .waiting)
        case .scanning:
            return .init(title: "Looking for your scooter", detail: "Keep the phone close to the bike", symbol: "dot.radiowaves.left.and.right", tone: .working)
        case .discovering:
            return .init(title: "Setting up connection…", detail: "Discovering dashboard services", symbol: "link", tone: .working)
        case .connecting:
            return .init(title: "Connecting…", detail: connectedName ?? "Honda BTU", symbol: "link", tone: .working)
        case .securing, .assigning:
            return .init(title: "Pairing…", detail: "Setting up the handlebar buttons", symbol: "lock.shield.fill", tone: .working)
        case .ready where dashMode == .phone:
            return .init(title: "Ready to ride", detail: "Buttons control your music", symbol: "checkmark.circle.fill", tone: .good)
        case .ready:
            return .init(title: "Connected", detail: "Dash is on its own screen. Press Mute to switch", symbol: "rectangle.on.rectangle", tone: .warning)
        case .failed:
            return .init(title: "Something went wrong", detail: "Open Diagnostics for details", symbol: "exclamationmark.triangle.fill", tone: .bad)
        }
    }
}

// MARK: - Cards

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }
}

private struct HeroCard: View {
    @EnvironmentObject private var client: SABClient

    var body: some View {
        let status = client.status
        VStack(spacing: 18) {
            BikeImage()
                .frame(height: 150)
                .frame(maxWidth: .infinity)
                .clipped()
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("ADV160 Link").font(.system(.title, design: .rounded).weight(.bold))
                        Text(client.connectedName ?? "Honda RoadSync").font(.subheadline).opacity(0.85)
                    }
                    .foregroundStyle(.white)
                    .padding(16)
                }
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: status.color.opacity(0.18), radius: 12, y: 4)

            HStack(spacing: 14) {
                ZStack {
                    Circle().fill(status.color.opacity(0.18)).frame(width: 52, height: 52)
                    Image(systemName: status.symbol)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(status.color)
                        .symbolEffect(.variableColor.iterative, isActive: status.tone == .working)
                        .contentTransition(.symbolEffect(.replace))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(status.title).font(.headline)
                    Text(status.detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .animation(.smooth, value: status)

            if client.discoveryFailures >= 2 && client.phase != .ready {
                Text("The scooter answers but does not list its services. The app keeps retrying. Try: ignition off, wait 10 s, ignition on. Remove the Bluetooth pairing only if that does not help.")
                    .font(.footnote).foregroundStyle(.yellow)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if client.phase == .ready && client.dashMode != .phone {
                Button {
                    client.ensurePhoneScreen()
                } label: {
                    Label("Show phone screen on dash", systemImage: "iphone.gen3")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(14)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }
}

/// Your own bike photo if the asset catalog has a "Logo" image (not shipped in the repo),
/// otherwise a drawn placeholder.
private struct BikeImage: View {
    var body: some View {
        if let photo = UIImage(named: "Logo") {
            Image(uiImage: photo).resizable().aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                LinearGradient(colors: [Color(white: 0.78), Color(white: 0.42)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "moped.fill")
                    .font(.system(size: 80, weight: .light))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
                    .offset(y: -16)
            }
        }
    }
}

private struct LastPressCard: View {
    @EnvironmentObject private var client: SABClient

    var body: some View {
        Card {
            HStack(spacing: 18) {
                let press = client.presses.first
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(LinearGradient(colors: [.orange, .red.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 76, height: 76)
                        .opacity(press == nil ? 0.25 : 1)
                    Image(systemName: press?.function?.symbol ?? "hand.tap.fill")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(.white)
                        .symbolEffect(.bounce, value: press?.id)
                        .contentTransition(.symbolEffect(.replace))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("LAST BUTTON").font(.caption.weight(.semibold)).foregroundStyle(.secondary).tracking(1.2)
                    if let press, let function = press.function {
                        Text(function.label).font(.title3.weight(.semibold))
                        Text("\(function.action) · \(press.time, style: .relative) ago")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text("Press a handlebar button").font(.title3.weight(.semibold))
                        Text("It shows up here").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .animation(.snappy, value: client.presses.first?.id)
        }
    }
}

private struct ButtonMapCard: View {
    @EnvironmentObject private var client: SABClient
    private func buttonAction(_ function: ButtonFunction) -> String {
        if client.menuOpen {
            switch function {
            case .next, .previous: return "Choose menu item"
            case .select: return "Open selected item"
            default: return function.action
            }
        }
        let physical = ButtonDirection.physical(function, swapped: client.swapUpDown)
        if client.dashPage == .volume {
            switch physical {
            case .next: return "Down · Volume −5%"
            case .previous: return "Up · Volume +5%"
            default: return function.action
            }
        }
        switch physical {
        case .next: return "Down · Next track"
        case .previous: return "Up · Previous track"
        default: return function.action
        }
    }

    private let rows: [ButtonFunction] = [.select, .back, .next, .previous, .volumeMute]

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                Text("BUTTONS").font(.caption.weight(.semibold)).foregroundStyle(.secondary).tracking(1.2)
                ForEach(rows, id: \.rawValue) { function in
                    HStack(spacing: 12) {
                        Image(systemName: function.symbol)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.orange)
                            .frame(width: 36, height: 36)
                            .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        Text(function.label).font(.body.weight(.medium))
                        Spacer()
                        Text(buttonAction(function)).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct Backdrop: View {
    let status: ConnectionStatus
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.07, green: 0.08, blue: 0.11), .black], startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [status.color.opacity(0.22), .clear], center: .top, startRadius: 0, endRadius: 420)
                .animation(.smooth(duration: 0.8), value: status)
        }
        .ignoresSafeArea()
    }
}

extension ButtonFunction {
    /// What the button does in ScooterLink.
    var action: String {
        switch self {
        case .select: return "Play / pause · Menu: open"
        case .back: return "Open menu"
        case .next: return "Tap: next · Volume mode: −5%"
        case .previous: return "Tap: previous · Volume mode: +5%"
        case .volumeMute: return "Phone screen"
        case .menu: return "Open menu"
        case .volumeUp: return "Volume +5%"
        case .volumeDown: return "Volume −5%"
        case .modeSAB: return "Phone screen on"
        case .modeHU: return "Scooter screen on"
        }
    }
}


private struct DashControlsCard: View {
    @EnvironmentObject private var client: SABClient
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private func modeButton(_ title: String, symbol: String, selected: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 22)
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").font(.caption.bold()) }
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(selected ? Color.black : Color.orange)
            .background(selected ? Color.orange : Color.orange.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Dashboard").font(.title3.bold())
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                     count: dynamicTypeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
                modeButton("Music", symbol: "music.note", selected: !client.menuOpen && client.dashPage == .music) { client.selectDashPage(.music) }
                modeButton("Volume", symbol: "speaker.wave.2", selected: !client.menuOpen && client.dashPage == .volume) { client.selectDashPage(.volume) }
                modeButton("Menu", symbol: "line.3.horizontal", selected: client.menuOpen) { client.openDashMenu() }
            }
            Divider()
            Toggle("Send to dashboard", isOn: $client.displayEnabled)
                .onChange(of: client.displayEnabled) { _, enabled in
                    if enabled { client.enableDisplay() }
                }
            Text("Selected: \(client.menuOpen ? "Menu" : client.dashPage.rawValue)")
                .font(.subheadline).foregroundStyle(.secondary)
            if let screen = client.dashScreen {
                DashPreview(screen: screen)
                Text("Preview of what is sent to the dashboard").font(.caption2).foregroundStyle(.secondary)
            }
            if client.phase != .ready {
                Text("Handlebar controls need a completed connection. Phone controls work separately.")
                    .font(.caption).foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Media volume").font(.subheadline.bold())
                Text("Use the system volume slider at the bottom. Keep the app open when testing handlebar volume; locked-screen changes are not guaranteed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if client.dashPage == .volume && !client.menuOpen {
                HStack(spacing: 12) {
                    Button { client.performMediaAction(.volumeDown) } label: {
                        Label("−5%", systemImage: "speaker.minus.fill")
                    }.accessibilityLabel("Decrease volume")
                    Button { client.performMediaAction(.volumeUp) } label: {
                        Label("+5%", systemImage: "speaker.plus.fill")
                    }.accessibilityLabel("Increase volume")
                }.buttonStyle(.bordered)
                Text("Step buttons are experimental; verify the sound level. If they do not work, use the slider.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
            HStack(spacing: 12) {
                Button { client.performMediaAction(.previous) } label: { Image(systemName: "backward.end.fill").frame(maxWidth: .infinity, minHeight: 44) }
                    .accessibilityLabel("Previous track")
                Button { client.performMediaAction(.select) } label: { Image(systemName: "playpause.fill").frame(maxWidth: .infinity, minHeight: 44) }
                    .accessibilityLabel("Play or pause")
                Button { client.performMediaAction(.next) } label: { Image(systemName: "forward.end.fill").frame(maxWidth: .infinity, minHeight: 44) }
                    .accessibilityLabel("Next track")
            }.font(.title2).buttonStyle(.bordered)
            }
            DisclosureGroup("Handlebar controls help") {
                Text("Back / Menu: open menu. Up / Down: choose Music or Volume. Select: open. Music: Up / Down changes tracks. Volume: Up +5%, Down −5%, quick repeated presses add up. Select plays / pauses in either mode. Back / Menu returns to the menu. Wrong direction? Turn on \"Swap up and down\" below.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.top, 8)
            }
            .font(.subheadline)

        }.padding().background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 20))
    }
}


/// The dash panel as the rider sees it: black, white header and title, grey second line.
private struct DashPreview: View {
    let screen: LiveScreen

    private func color(_ slot: UInt8) -> Color {
        slot == DashColor.grey ? Color(white: 0.44) : .white
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(screen.header)
                .font(.system(.subheadline, design: .rounded).weight(.bold))
                .foregroundStyle(.white)
            Divider().overlay(Color.white.opacity(0.25))
            Text(screen.line1 ?? " ")
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(color(screen.line1Color))
                .lineLimit(1)
            Text(screen.line2 ?? " ")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(color(screen.line2Color))
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.15)))
    }
}

/// Switches the rider can flip on the spot, without a new build.
private struct RiderSettingsCard: View {
    @EnvironmentObject private var client: SABClient

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Text("SETTINGS").font(.caption.weight(.semibold)).foregroundStyle(.secondary).tracking(1.2)
                Toggle("Swap up and down", isOn: $client.swapUpDown)
                Text("Turn on if the up button makes the music quieter. Also swaps track and menu direction.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Toggle("Song and artist on dashboard", isOn: $client.showTrackInfo)
                Text("Experimental. Reads the song from iOS; Apple Music asks for permission. If iOS gives nothing, the dash shows Playing / Paused. Switches itself off if it ever crashes the app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
