import SwiftUI

/// The sheet must open with the address from this click, not a second @State value
/// that SwiftUI can still see as nil on first presentation (2026-12-17).
struct WiFiSetupRequest: Identifiable {
    let id = UUID()
    let endpoint: WiFiEndpoint?
    let lastServer: String
    var canReconnect: Bool { endpoint?.server == lastServer }
}

/// The same setup from Record and the floating screen recorder. Only the presentation differs.
@MainActor struct WiFiControls: DynamicProperty {
    @Environment(AppModel.self) private var app
    @State var request: WiFiSetupRequest?

    var reconnect: (() -> Void)? {
        app.lastWiFiServer.isEmpty ? nil : { open(reconnect: true) }
    }

    func setup() { open(reconnect: false) }

    private func open(reconnect: Bool) {
        guard !app.captureFenced, app.mode.hasCamera else { return }
        let active = app.wifiCamera.flatMap { $0.problem == nil ? $0.endpoint : nil }
        let next = WiFiSetupRequest(endpoint: active ?? WiFiEndpoint.local(), lastServer: app.lastWiFiServer)
        if reconnect, active == nil, next.canReconnect, let endpoint = next.endpoint { listen(endpoint) }
        else { request = next }
    }

    private func listen(_ endpoint: WiFiEndpoint) {
        guard !app.captureFenced, app.mode.hasCamera else { return }
        do { app.selectWiFiCamera(try WiFiCamera(endpoint: endpoint)) }
        catch { app.error = error.localizedDescription }
        request = nil
    }

    func panel(_ item: WiFiSetupRequest) -> some View {
        let source = app.wifiCamera
        return WiFiCameraSetup(endpoint: item.endpoint, listening: source != nil && source?.problem == nil,
                               connected: source?.ready == true, problem: source?.problem,
                               addressChanged: !item.lastServer.isEmpty && !item.canReconnect, retryAddress: setup,
                               listen: { if let endpoint = item.endpoint { listen(endpoint) } },
                               disconnect: { app.selectWiFiCamera(nil); request = nil }, dismiss: { request = nil })
    }
}

extension WiFiCamera {
    var previewImage: Image? {
        guard let frame else { return nil }
        let turn: Image.Orientation = switch rotation {
        case .horizontal: .up
        case .left: .left
        case .right: .right
        }
        return Image(decorative: frame, scale: 1, orientation: turn).resizable()
    }

    @MenuBuilder func rotationRows(_ app: AppModel) -> [MenuItem] {
        MenuButton("Auto", icon: "viewfinder", detail: automatic ? rotation.label : nil, checked: automatic) {
            app.setWiFiRotation(nil)
        }
        for turn in WiFiRotation.allCases {
            MenuButton(turn.label, icon: turn == .horizontal ? "rectangle" : turn == .left ? "rotate.left" : "rotate.right",
                       checked: !automatic && turn == rotation) { app.setWiFiRotation(turn) }
        }
    }
}

struct WiFiViewfinder: View {
    let source: WiFiCamera

    var body: some View {
        Theme.stage.overlay {
            if let picture = source.previewImage {
                picture.scaledToFit()
            } else {
                VStack(spacing: DS.Space.s8) {
                    Label(source.problem == nil ? "Waiting for camera" : "Camera offline", systemImage: "wifi")
                        .font(Theme.sans(DS.FontSize.lg, .semibold))
                    Text(source.problem == nil
                         ? "Tap Start output in Creators’ App or press the center button on the Sony.\nThe picture can take a few seconds."
                         : "Open Wi-Fi Camera below to reconnect.")
                        .font(Theme.sans(DS.FontSize.sm)).multilineTextAlignment(.center).padding(.horizontal, DS.Space.s16)
                }.foregroundStyle(.white)
            }
        }
    }
}

struct WiFiCameraSetup: View {
    let endpoint: WiFiEndpoint?
    var listening = false
    var connected = false
    var problem: String?
    var addressChanged = false
    var retryAddress: () -> Void = {}
    var listen: () -> Void = {}
    var disconnect: () -> Void = {}
    var dismiss: () -> Void = {}
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s16) {
            Label("Wi-Fi Camera", systemImage: "wifi").font(Theme.display(DS.FontSize.displayLg))
            if connected {
                Text("Click Done, then Record. Takes saves the camera’s sound and full-size video, even though the preview is smaller.")
            } else if let endpoint {
                if listening {
                    Text("Tap Start output in Creators’ App or press the center button on the Sony. Give the picture a few seconds to appear.")
                } else if addressChanged {
                    Text("Your Mac’s address changed. Update the Server URL in Creators’ App before you reconnect. Keep the same stream key.")
                } else {
                    Text("1. Connect the Sony and Mac to the same trusted Wi-Fi.")
                    Text("2. On your phone, open Sony’s Creators’ App → Network streaming → RTMP/RTMPS. Enter these two values.")
                }
                VStack(spacing: DS.Space.s8) {
                    field("Server URL", endpoint.server)
                    field("Stream key", WiFiEndpoint.key)
                }.padding(DS.Space.s12).background(Theme.canvas, in: .rect(cornerRadius: DS.Radius.r8))
                if !listening {
                    Text(addressChanged ? "Click Connect Sony, then tap Start output on your phone." : "3. Turn streaming on in the app. Click Connect Sony here, then tap Start output on your phone.")
                }
                Text("If your Mac asks to let ffmpeg accept connections, click Allow. If output stopped, start it again.")
                Text("Use trusted Wi-Fi only. The stream isn’t encrypted. Anyone on this network can send video while Takes waits.")
                    .font(Theme.sans(DS.FontSize.sm)).foregroundStyle(Theme.muted)
            } else {
                Text("Takes couldn’t find this Mac’s Wi-Fi address. Connect to the same private Wi-Fi as your camera, then try again.")
            }
            if let problem { Text(problem).foregroundStyle(Theme.muted) }
            HStack(spacing: DS.Space.s8) {
                if listening {
                    Circle().fill(connected ? Theme.live : Theme.warn).frame(width: DS.Space.s8, height: DS.Space.s8)
                    Text(connected ? "Connected" : "Waiting for camera").font(Theme.sans(DS.FontSize.sm, .medium))
                }
                Spacer()
                if listening || problem != nil {
                    Button("Disconnect", action: disconnect).buttonStyle(AccentButtonStyle(kind: .quiet))
                }
                Button(listening ? "Done" : "Cancel", action: dismiss)
                    .buttonStyle(AccentButtonStyle(kind: listening ? .solid : .quiet))
                if endpoint == nil {
                    Button("Check again", action: retryAddress).buttonStyle(AccentButtonStyle(kind: .solid))
                } else if !listening {
                    Button("Connect Sony", action: listen).buttonStyle(AccentButtonStyle(kind: .solid))
                }
            }
        }
        .font(Theme.sans(DS.FontSize.body)).foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true)
        .padding(DS.Space.s24).frame(width: 480).background(Theme.paper)
    }

    private func field(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.muted)
            Spacer()
            Text(verbatim: value).font(Theme.mono(DS.FontSize.body)).textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                if NSPasteboard.general.setString(value, forType: .string) { copied = value }
            } label: {
                Image(systemName: copied == value ? "checkmark" : "doc.on.doc").frame(width: 20, height: 20)
            }.buttonStyle(.plain).help("Copy \(label)").accessibilityLabel("Copy \(label)")
        }
    }
}
