import SwiftUI

/// The two accounts stay separate. Only Muse Code can spend a subscription allowance.
struct MusePage: View {
    static let plugin = TakesPlugin(
        id: "muse", title: "Muse", icon: "photo.on.rectangle.angled", key: " ",
        help: "Make images and video with sound using Meta’s Muse Image 2 and Muse Video 2.",
        badge: { _ in AnyView(EmptyView()) }, board: nil,
        settings: { _ in AnyView(MusePage()) })

    @State private var key = ""
    @State private var saved = false
    @State private var plan = "Checking Muse Code…"
    @State private var problem: String?
    @State private var busy = false

    var body: some View { content.task { await load(nil) } }

    var content: some View {
        VStack(alignment: .leading, spacing: DS.Space.s20) {
            section("Meta API key", icon: "key") {
                Text("Meta charges $0.01 per image or $0.08 per second of video. Takes keeps your key in Keychain.")
                if saved {
                    HStack(spacing: DS.Space.s12) {
                        Label("Key saved", systemImage: "checkmark.circle")
                        Button("Remove Key") { update("") }.buttonStyle(.link)
                    }
                } else {
                    HStack(spacing: DS.Space.s12) {
                        SecureField("LLM_…", text: $key).textFieldStyle(.plain)
                            .padding(DS.Space.s8).background(Theme.surface, in: RoundedRectangle(cornerRadius: DS.Radius.r8))
                            .onSubmit { save() }
                        Button("Save Key") { save() }.buttonStyle(.link).disabled(key.isEmpty)
                        Link("Get a Key", destination: URL(string: "https://dev.meta.ai/")!)
                    }
                }
                if let problem { Text(problem).foregroundStyle(Theme.ink) }
            }
            section("Muse Code subscription", icon: "terminal") {
                Text("Sign in with your plan in Muse Code 1.5 or later. Takes runs Muse Code on this Mac and uses your allowance, not your API key.")
                Text(plan).foregroundStyle(Theme.ink)
                HStack(spacing: DS.Space.s12) {
                    Link("Set Up Muse Code", destination: URL(string: "https://dev.meta.ai/docs/muse-code")!)
                    Button("Check Again") { update() }.buttonStyle(.link)
                }
            }
            section("Ask in the session chat", icon: "bubble.left") {
                Text("“Use my Muse plan to draw a lighthouse in watercolor.”")
                Text("“Use my Muse API key to animate that image for 5 seconds.”")
                Text("Look in Assets for the result. Clips run from 4 to 30 seconds.")
            }
        }
        .font(Theme.sans(DS.FontSize.sm)).foregroundStyle(Theme.muted)
        .disabled(busy)
    }

    private func section<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s10) {
            Label(title, systemImage: icon).font(Theme.sans(DS.FontSize.body, .semibold)).foregroundStyle(Theme.ink)
            content()
        }
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        .padding(DS.Space.s16).background(Theme.paper, in: RoundedRectangle(cornerRadius: DS.Radius.card))
    }

    private func save() {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        key = ""
        update(value)
    }

    private func update(_ input: String? = nil) { Task { await load(input) } }

    private func load(_ input: String?) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let result = await ElevenLabs.call(input == nil ? "status" : "save_key", input: input, flag: "--muse")
        problem = result["error"] as? String
        if let value = result["key"] as? Bool { saved = value }
        plan = result["plan"] as? String ?? "Check Muse Code again."
    }
}
