import CoreImage.CIFilterBuiltins
import SwiftUI

/// Settings › iPhone (2026-12-22): turn phone access on, scan the code, see which phones may use
/// Takes and remove one. Before, nothing in the app said what address to type on the phone, and the
/// only way back out was "Forget Paired Phones" for all of them.
struct PhonePage: View {
    @Environment(AppModel.self) var app: AppModel?
    /// Fixed parts for pictures and tests: no Tailscale is asked then.
    var fixed: Tailscale.State?
    var fixedPhones: [PairedPhone]?
    @State private var on = false
    @State private var state: Tailscale.State?
    @State private var phones: [PairedPhone] = []
    @State private var code: String?
    /// Turning it off or removing a phone asks once more, in place.
    @State private var removing: String?

    nonisolated static let sectionIDs = ["settings.iphone.heading", "settings.iphone.connect", "settings.iphone.phones"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                BoardSections(board: "settings.iphone", available: Self.sectionIDs, snapshots: { snapshots }) { section($0) }
            }
            .padding(.horizontal, 32).padding(.vertical, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { on = fixed != nil || app?.phone?.access == true; reload() }
        .onReceive(NotificationCenter.default.publisher(for: .takesPhonesChanged)) { _ in reload(); newCode() }
        .task(id: on) { await look() }
        // The code lives five minutes: a page left open keeps showing one that works.
        .task(id: code) {
            guard fixed == nil, code != nil else { return }
            try? await Task.sleep(for: .seconds(270))
            if !Task.isCancelled { newCode() }
        }
    }

    private var snapshots: [String: [String: Any]] {
        ["settings.iphone.heading": ["title": "iPhone", "on": on],
         "settings.iphone.connect": ["on": on, "state": Self.word(state)],
         "settings.iphone.phones": ["count": phones.count, "phones": phones.map { ["name": $0.name] }]]
    }

    static func word(_ s: Tailscale.State?) -> String {
        switch s {
        case nil: "checking"
        case .missing: "missing"
        case .signedOut: "signed_out"
        case .noHTTPS: "no_https"
        case .ready: "ready"
        }
    }

    @ViewBuilder private func section(_ id: String) -> some View {
        switch id {
        case "settings.iphone.heading": heading
        case "settings.iphone.connect": if on { connect }
        case "settings.iphone.phones": if !phones.isEmpty { list }
        default: EmptyView()
        }
    }

    private var heading: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("iPhone").font(Theme.display(26)).foregroundStyle(Theme.ink)
                Text("Use Takes from your phone while this Mac is on. Your files stay here: the phone reaches them over Tailscale, only from your own devices.")
                    .font(Theme.sans(12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            TakesSwitch(selection: Binding(get: { on }, set: { v in
                on = v
                code = nil
                app?.phone?.setAccess(v)
            }), options: [(false, "Off"), (true, "On")])
        }
    }

    // MARK: Connect

    private var connect: some View {
        Group {
            switch state {
            case nil:
                Text("Looking at Tailscale…").font(Theme.sans(12.5)).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 150)
            case .missing:
                step("Install Tailscale on this Mac", "It is free, and it is the private line between your phone and this Mac. Sign in, then come back here.",
                     "Get Tailscale", "https://tailscale.com/download/mac")
            case .signedOut:
                step("Sign in to Tailscale", "It is on this Mac but not connected. Open it, sign in, then check again.", nil, nil)
            case .noHTTPS:
                step("Turn on HTTPS in Tailscale", "The phone only talks to this Mac over HTTPS. Turn on HTTPS Certificates on Tailscale's DNS page, then check again.",
                     "Open the DNS page", "https://login.tailscale.com/admin/dns")
            case .ready(let address, let login): ready(address, login)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.border, lineWidth: 1))
    }

    private func step(_ title: String, _ line: String, _ button: String?, _ url: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.sans(14, .semibold)).foregroundStyle(Theme.ink)
            Text(line).font(Theme.sans(12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if let button, let url, let link = URL(string: url) { Link(button, destination: link).buttonStyle(BracketButtonStyle()) }
                Button("Check again") { Task { await look() } }.buttonStyle(BracketButtonStyle())
            }
            .padding(.top, 4)
        }
    }

    private func ready(_ address: String, _ login: String?) -> some View {
        HStack(alignment: .top, spacing: 22) {
            Group {
                if let code, let picture = Self.qr(PhoneServer.link(address: address, key: code)) {
                    Image(nsImage: picture).interpolation(.none).resizable()
                        .accessibilityLabel("The code to scan with Takes on your iPhone")
                } else { Color.white }
            }
            .frame(width: 148, height: 148).padding(10)
            // Black on white in every look: a code on a dark tile does not scan.
            .background(.white, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
            VStack(alignment: .leading, spacing: 12) {
                line(1, "Install Tailscale on your iPhone" + (login.map { " and sign in as \($0)." } ?? " and sign in as on this Mac."))
                line(2, "Open Takes on the iPhone and tap Scan the code.")
                line(3, "Point it here. The code works once, for five minutes.")
                VStack(alignment: .leading, spacing: 3) {
                    Text("No camera? Type this address").font(Theme.sans(11.5)).foregroundStyle(Theme.muted)
                    Text(address.replacingOccurrences(of: "https://", with: "")).font(Theme.mono(11.5)).foregroundStyle(Theme.ink)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
    }

    private func line(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text("\(n)").font(Theme.sans(12, .semibold)).foregroundStyle(Theme.accentInk).monospacedDigit().frame(width: 10)
            Text(text).font(Theme.sans(12.5)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Phones

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Phones that can use Takes").font(Theme.sans(13, .semibold)).foregroundStyle(Theme.ink)
            VStack(spacing: 0) {
                ForEach(Array(phones.enumerated()), id: \.element.hash) { i, p in
                    if i > 0 { Rule().opacity(0.6) }
                    row(p)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.border, lineWidth: 1))
            Text("A phone here sees your videos and chats. Its messages reach your agent, which can change files and run commands on this Mac.")
                .font(Theme.sans(11.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ p: PairedPhone) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone").font(.system(size: 14)).foregroundStyle(Theme.muted).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.name).font(Theme.sans(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(Self.seen(p)).font(Theme.sans(11.5)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 8)
            if removing == p.hash {
                Button("Keep") { withAnimation(Theme.motion) { removing = nil } }.buttonStyle(BracketButtonStyle())
                Button("Remove now") { app?.phone?.remove(p.hash); removing = nil; withAnimation(Theme.motion) { reload() } }
                    .buttonStyle(BracketButtonStyle()).foregroundStyle(Theme.danger)
            } else {
                Button("Remove") { withAnimation(Theme.motion) { removing = p.hash } }.buttonStyle(BracketButtonStyle())
                    .help("It must be connected again to use Takes")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    static func seen(_ p: PairedPhone, now: Date = Date()) -> String {
        guard let seen = p.seen else { return "Connected \(p.paired.formatted(.dateTime.day().month(.abbreviated).year()))" }
        if now.timeIntervalSince(seen) < 180 { return "Here now" }
        return "Last here \(seen.formatted(.relative(presentation: .named)))"
    }

    // MARK: State

    private func reload() { phones = fixedPhones ?? app?.phone?.paired ?? [] }

    private func newCode() {
        guard on, case .ready = state else { return }
        code = fixed != nil ? "picture" : app?.phone?.newInvite()
    }

    private func look() async {
        guard on else { return }
        if let fixed { state = fixed } else {
            let found = await Task.detached(priority: .userInitiated) { Tailscale.state(https: PhoneServer.httpsPort) }.value
            guard !Task.isCancelled else { return }
            state = found
        }
        newCode()
    }

    static func qr(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: cg, size: out.extent.size)
    }
}

/// Takes › Connect iPhone…: Settings, on its page.
struct PhoneMenuItem: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Connect iPhone…") {
            UserDefaults.standard.set(SettingsView.SettingsPage.iphone.rawValue, forKey: "settingsPage")
            openSettings()
        }
    }
}
