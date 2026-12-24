import AVFoundation
import SwiftUI

/// The first screen (2026-12-22): scan the code that Takes shows on the Mac. Before, it asked for
/// an address that nothing on the Mac said. Typing it still works.
struct PairView: View {
    @EnvironmentObject var model: Model
    @State private var waiting = false
    @State private var scanning = false
    @State private var typing: Bool

    init(typing: Bool = false) { _typing = State(initialValue: typing) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Image("Mascot").resizable().scaledToFit().frame(width: 84, height: 84)
                    .shadow(color: Palette.shadow, radius: 10, y: 6)
                    .padding(.top, 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Connect to your Mac").font(.nunito(size: 32, heavy: true, relativeTo: .largeTitle))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Takes runs on your Mac. This iPhone is its remote: your videos stay there, and only your own devices reach them.")
                        .font(.inter(.callout)).foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let link = model.invited {
                    asked(link)
                } else {
                    steps
                    Button { model.error = nil; scanning = true } label: { Label("Scan the code", systemImage: "qrcode.viewfinder") }
                        .buttonStyle(.pill(typing ? .soft : .primary, wide: true)).disabled(waiting)
                    if typing { address } else {
                        Button("Type the address instead") { withAnimation(Brand.quick) { typing = true } }
                            .font(.inter(.callout, .medium)).foregroundStyle(Palette.accentInk)
                            .frame(maxWidth: .infinity, minHeight: 44).buttonStyle(.press)
                    }
                }
                if waiting {
                    HStack(spacing: 10) {
                        WorkingDots()
                        Text(model.invited == nil && typing ? "Click **Allow** in Takes on your Mac." : "Connecting…").font(.inter(.callout))
                    }
                    .transition(.opacity)
                }
                if let e = model.error {
                    Label { Text(e).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle") }
                        .labelStyle(.titleAndIcon)
                        .font(.inter(.footnote, .medium)).foregroundStyle(Palette.danger)
                }
                note
            }
            .padding(24)
            .animation(Brand.quick, value: waiting)
            .animation(Brand.quick, value: model.invited)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.canvas.ignoresSafeArea())
        .onAppear { if !model.server.isEmpty { typing = true } }
        .fullScreenCover(isPresented: $scanning) {
            CodeScanner { link in
                scanning = false
                if let link { connect(link) }
            }
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 12) {
            step(1, "On your Mac, open Takes and go to Settings, iPhone.")
            step(2, "Turn it on. It says what else it needs, and shows a code.")
            step(3, "Scan the code here.")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.border, lineWidth: 0.5))
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(n)").font(.inter(.callout, .bold)).foregroundStyle(Palette.accentInk).monospacedDigit()
            Text(text).font(.inter(.callout)).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    /// The iPhone's Camera app opened a code: say which Mac, and wait for a yes.
    private func asked(_ link: PairLink) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Connect this iPhone to **\(Self.name(link.server))**?").font(.inter(.body))
                .fixedSize(horizontal: false, vertical: true)
            Button("Connect") { connect(link) }.buttonStyle(.pill(wide: true)).disabled(waiting)
            Button("Not this Mac") { model.invited = nil }
                .font(.inter(.callout, .medium)).foregroundStyle(Palette.muted)
                .frame(maxWidth: .infinity, minHeight: 44).buttonStyle(.press).disabled(waiting)
        }
    }

    private static func name(_ server: String) -> String {
        URL(string: server)?.host?.split(separator: ".").first.map(String.init) ?? server
    }

    private var address: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Mac address").font(.inter(.footnote, .semibold)).foregroundStyle(Palette.muted)
            TextField("your-mac.tail1234.ts.net", text: $model.server)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).submitLabel(.go)
                .onSubmit { connect(nil) }
                .font(.inter(.callout))
                .padding(.horizontal, 16).frame(minHeight: 50)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.border))
            Button(waiting ? "Waiting for the Mac…" : "Connect") { connect(nil) }
                .buttonStyle(.pill(wide: true)).disabled(waiting)
                .padding(.top, 6)
        }
    }

    /// What connecting means, before it happens.
    private var note: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What you write and send here goes to your Mac, and from there to the AI agent you chose on it (for example Claude or Codex) and the company that runs it. That agent can change files on your Mac.")
                .fixedSize(horizontal: false, vertical: true)
            Text("After this, Face ID opens the app.")
            Link("Privacy", destination: URL(string: "https://gettakes.app/privacy")!).foregroundStyle(Palette.accentInk)
                .frame(minHeight: 32)
        }
        .font(.inter(.footnote)).foregroundStyle(Palette.muted)
    }

    private func connect(_ link: PairLink?) {
        guard !waiting else { return }
        waiting = true
        Task { await model.pair(link); waiting = false }
    }
}

// MARK: - The scanner

/// The camera over the whole screen, looking for the code of a Mac.
struct CodeScanner: View {
    /// Nil: closed without one.
    let done: (PairLink?) -> Void
    @State private var allowed: Bool?
    @State private var wrong = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if allowed == true {
                CodeCamera { text in
                    if let link = PairLink.read(text) { Brand.tap(.medium); done(link) } else if !wrong { wrong = true; Brand.tap() }
                }
                .ignoresSafeArea()
                RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.white.opacity(0.9), lineWidth: 3)
                    .frame(width: 250, height: 250)
                    .accessibilityHidden(true)
            } else if allowed == false {
                VStack(spacing: 14) {
                    Text("Takes needs the camera to see the code.").font(.inter(.body, .medium)).foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Button("Open iPhone Settings") {
                        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                    }
                    .buttonStyle(.pill())
                }
                .padding(32)
            }
            VStack {
                HStack {
                    Spacer()
                    Button { done(nil) } label: {
                        Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(.black.opacity(0.45), in: Circle())
                    }
                    .buttonStyle(.press).accessibilityLabel("Close")
                }
                Spacer()
                if allowed == true {
                    Text(wrong ? "That is not a Takes code. It is in Takes on your Mac: Settings, iPhone." : "Point at the code in Takes on your Mac")
                        .font(.inter(.callout, .medium)).foregroundStyle(.white).multilineTextAlignment(.center)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .padding(20)
        }
        .task { allowed = await AVCaptureDevice.requestAccess(for: .video) && AVCaptureDevice.default(for: .video) != nil }
    }
}

private struct CodeCamera: UIViewRepresentable {
    let found: (String) -> Void

    func makeUIView(context: Context) -> Box { Box(found) }
    func updateUIView(_ v: Box, context: Context) { v.found = found }
    static func dismantleUIView(_ v: Box, coordinator: ()) { v.stop() }

    final class Box: UIView, AVCaptureMetadataOutputObjectsDelegate {
        var found: (String) -> Void
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "takes.codes")
        private var last = ""

        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        init(_ found: @escaping (String) -> Void) {
            self.found = found
            super.init(frame: .zero)
            let layer = layer as! AVCaptureVideoPreviewLayer
            layer.session = session
            layer.videoGravity = .resizeAspectFill
            queue.async { [session, weak self] in
                guard let self, let camera = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return }
                session.addInput(input)
                let out = AVCaptureMetadataOutput()
                guard session.canAddOutput(out) else { return }
                session.addOutput(out)
                out.setMetadataObjectsDelegate(self, queue: .main)
                if out.availableMetadataObjectTypes.contains(.qr) { out.metadataObjectTypes = [.qr] }
                session.startRunning()
            }
        }
        required init?(coder: NSCoder) { nil }

        func stop() { queue.async { [session] in session.stopRunning() } }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, text != last else { return }
            last = text
            found(text)
        }
    }
}
