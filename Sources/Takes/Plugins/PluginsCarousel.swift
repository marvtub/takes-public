import AppKit
import SwiftUI

/// The fanned row of plugin cards on top of the Plugins board (2026-11-14, design: the "App ·
/// Plugins board with the carousel" board on canvas https://claude.ai/artifact/2ZuHCd4DmWTgMat2EHTsEi).
/// The front card is the picked plugin: a tap on a card, an arrow or a row in the list below moves
/// it. It moves on by itself only until the user picks something, never while the pointer is over
/// the board, and never with Reduce Motion. A flat fan (turn and scale, no 3D tilt): the cards stay sharp and
/// cheap to draw. Every move springs, from any source (the picked id lives in @AppStorage, which drops
/// the caller's withAnimation, so the fan animates on `front` itself). Only the front card's picture
/// moves, in Core Animation layers (CardMotion), never an endless SwiftUI animation (Motion.swift).
struct PluginsCarousel: View {
    let list: [TakesPlugin]
    let picked: TakesPlugin?
    let isOn: (TakesPlugin) -> Bool
    let pick: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var held = false

    static let cardWidth: CGFloat = 168
    static let spread: CGFloat = 150

    var body: some View {
        let front = list.firstIndex { $0.id == picked?.id } ?? 0
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add to Takes").font(Theme.sans(11.5, .semibold)).foregroundStyle(Theme.accentInk)
                    Text("Plugins").font(Theme.display(25)).foregroundStyle(Theme.ink)
                }
                Spacer(minLength: 12)
                Text("\(list.filter(isOn).count) on · \(list.count) in all").font(Theme.sans(12)).foregroundStyle(Theme.muted)
                    .padding(.bottom, 7)
                HStack(spacing: 6) {
                    arrow("chevron.left", "Previous plugin") { step(-1, from: front) }
                    arrow("chevron.right", "Next plugin") { step(1, from: front) }
                }
                .padding(.bottom, 2)
            }
            ZStack(alignment: .top) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, p in
                    let o = Self.offset(i, front: front, count: list.count)
                    let a = CGFloat(abs(o))
                    PluginCard(plugin: p, on: isOn(p), front: o == 0, moving: o == 0 && !reduceMotion)
                        .rotationEffect(.degrees(Double(o) * 2))
                        .scaleEffect(1 - a * 0.07)
                        .offset(x: CGFloat(o) * Self.spread, y: a * a * 5 + 16)
                        .opacity(a <= 3 ? 1 - a * 0.12 : 0)
                        .zIndex(Double(20 - abs(o)))
                        .allowsHitTesting(a <= 3)
                        .onTapGesture { held = true; withAnimation(Theme.spring) { pick(p.id) } }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("\(p.title), \(isOn(p) ? "on" : "off")")
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.15) : Theme.spring, value: front)
            .frame(maxWidth: .infinity, minHeight: 214, maxHeight: 214, alignment: .top)
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                         .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
        }
        .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 8)
        .background(Theme.canvas)
        .overlay(alignment: .bottom) { Rule() }
        .fixedSize(horizontal: false, vertical: true)
        .onHover { hovering = $0 }
        .task(id: hovering || held || reduceMotion) {
            guard !hovering, !held, !reduceMotion, list.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3.5))
                if Task.isCancelled { break }
                let now = list.firstIndex { $0.id == picked?.id } ?? 0
                withAnimation(Theme.spring) { pick(list[(now + 1) % list.count].id) }
            }
        }
    }

    private func step(_ d: Int, from front: Int) {
        guard !list.isEmpty else { return }
        held = true
        withAnimation(Theme.spring) { pick(list[(front + d + list.count) % list.count].id) }
    }

    private func arrow(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Theme.paper))
                .overlay(Circle().strokeBorder(Theme.border))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    /// A card's place from the front one, on a loop: with 7 cards, the last sits left of the first.
    nonisolated static func offset(_ i: Int, front: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        var o = i - front
        if Double(o) > Double(count) / 2 { o -= count }
        if Double(o) < -Double(count) / 2 { o += count }
        return o
    }

    /// The short line under a card's name.
    nonisolated static func kind(_ id: String, hasBoard: Bool) -> String {
        switch id {
        case "skills": "Skills"
        case "higgsfield", "replicate": "AI video"
        case "muse": "Images and video"
        case "cutout": "Cut-outs"
        case "voices": "Voice-overs"
        case "sfx": "Sound"
        default: hasBoard ? "Board" : "Add-on"
        }
    }
}

/// One card: a small still picture of what the plugin does, its name, its kind and an on dot.
private struct PluginCard: View {
    let plugin: TakesPlugin
    let on: Bool
    let front: Bool
    let moving: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PluginPreview(plugin: plugin, moving: moving)
                .overlay { if moving { CardMotion(kind: plugin.id).transition(.opacity) } }
                .frame(height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack(spacing: 6) {
                Text(plugin.title).font(Theme.sans(12.5, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 4)
                Circle().fill(on ? Theme.live : Theme.border).frame(width: 7, height: 7)
            }
            .padding(.horizontal, 3).padding(.top, 9)
            Text(PluginsCarousel.kind(plugin.id, hasBoard: plugin.board != nil))
                .font(Theme.sans(11.5)).foregroundStyle(Theme.muted).padding(.horizontal, 3).padding(.top, 1)
        }
        .padding(7)
        .frame(width: PluginsCarousel.cardWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.paper))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(front ? Theme.accent : Theme.border, lineWidth: front ? 2 : 1))
        .shadow(color: Theme.shadow.opacity(front ? 1 : 0.5), radius: front ? 16 : 8, y: front ? 10 : 5)
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// The picture on a card, drawn in shapes (no files): a terminal for Skills, shots for the AI
/// video plugins, a wave for Voices, a list of sounds for Sound FX, a cut-out person for SAM 3.
private struct PluginPreview: View {
    let plugin: TakesPlugin
    /// On the front card the voice bars are drawn by CardMotion instead.
    var moving = false
    static let shot = Color(red: 0.24, green: 0.35, blue: 0.56)
    static let bright = Color(red: 0.36, green: 0.61, blue: 1)
    private static let night = Color(red: 0.04, green: 0.07, blue: 0.13)

    var body: some View {
        switch plugin.id {
        case "skills":
            VStack(alignment: .leading, spacing: 5) {
                (Text("$ ").foregroundStyle(Color.white.opacity(0.55)) + Text("takes skills add").foregroundStyle(.white))
                Text("✓ takes-video-edit").foregroundStyle(Self.bright)
                Text("✓ takes-storyboard").foregroundStyle(Self.bright)
            }
            .font(Theme.mono(10)).lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Self.night)
        case "higgsfield", "replicate", "muse":
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 5).fill(Self.shot)
                RoundedRectangle(cornerRadius: 5).fill(Self.bright)
                    .overlay(alignment: .topTrailing) { Text("✦").font(.system(size: 12)).foregroundStyle(.white).padding(4) }
                RoundedRectangle(cornerRadius: 5).fill(Self.shot)
            }
            .frame(height: 70).padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(plugin.id == "replicate" ? Color(red: 0.06, green: 0.12, blue: 0.24) : Self.night)
        case "voices":
            HStack(spacing: 3) {
                ForEach(0..<20, id: \.self) { n in
                    Capsule().fill(Self.bright).frame(width: 4, height: Self.bar(n))
                }
            }
            .opacity(moving ? 0 : 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Self.night)
        case "sfx":
            VStack(alignment: .leading, spacing: 7) {
                soundRow("Whoosh, soft", first: true)
                soundRow("Pop, paper", first: false)
                soundRow("Click, keyboard", first: false)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.hover)
        case "cutout":
            ZStack(alignment: .bottom) {
                Theme.accentSoft
                CutoutPerson().fill(Theme.ink)
                    .overlay(CutoutPerson().stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineJoin: .round)))
                    .frame(width: 70, height: 84)
            }
        default:
            ZStack {
                Theme.accentSoft
                Image(systemName: plugin.icon).font(.system(size: 30, weight: .medium)).foregroundStyle(Theme.accentInk)
            }
        }
    }

    /// The height of voice bar `n` (0..<20), the same in the still and the moving picture.
    nonisolated static func bar(_ n: Int) -> CGFloat { 104 * (0.2 + CGFloat((n * 41) % 65) / 100) * 0.7 }

    private func soundRow(_ name: String, first: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "play.fill").font(.system(size: 8)).foregroundStyle(first ? Theme.accent : Theme.faint)
            Text(name).font(Theme.sans(10, .semibold)).foregroundStyle(first ? Theme.ink : Theme.muted)
        }
    }
}

/// Head and shoulders, for the SAM 3 card.
private struct CutoutPerson: Shape {
    func path(in r: CGRect) -> Path {
        let sx = r.width / 70, sy = r.height / 84
        var p = Path()
        p.addEllipse(in: CGRect(x: 21 * sx, y: 8 * sy, width: 28 * sx, height: 28 * sy))
        p.move(to: CGPoint(x: 8 * sx, y: 84 * sy))
        p.addCurve(to: CGPoint(x: 35 * sx, y: 48 * sy), control1: CGPoint(x: 10 * sx, y: 62 * sy), control2: CGPoint(x: 21 * sx, y: 48 * sy))
        p.addCurve(to: CGPoint(x: 62 * sx, y: 84 * sy), control1: CGPoint(x: 49 * sx, y: 48 * sy), control2: CGPoint(x: 60 * sx, y: 62 * sy))
        p.closeSubpath()
        return p.offsetBy(dx: r.minX, dy: r.minY)
    }
}

/// The motion on the front card's picture (2026-11-14): Core Animation layers, so it costs the main
/// thread nothing and SwiftUI never draws again while it plays. Each kind gets one small loop that
/// says what the plugin does: the voice wave talks, Sound FX plays its first sound, the AI shot
/// renders, the Skills cursor blinks, SAM 3 scans the person, the rest pulse a ring round the icon.
private struct CardMotion: NSViewRepresentable {
    let kind: String
    func makeNSView(context: Context) -> CardMotionView { CardMotionView(kind: kind) }
    func updateNSView(_ v: CardMotionView, context: Context) {
        if v.kind != kind { v.kind = kind; v.needsLayout = true }
    }
}

final class CardMotionView: NSView {
    var kind: String
    private var built: (String, CGSize)?

    init(kind: String) {
        self.kind = kind
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { built = nil; needsLayout = true }
    override func viewDidMoveToWindow() { built = nil; needsLayout = true }

    override func layout() {
        super.layout()
        guard window != nil, bounds.width > 0, built.map({ $0.0 != kind || $0.1 != bounds.size }) ?? true else { return }
        built = (kind, bounds.size)
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch kind {
        case "voices": wave()
        case "sfx": playing()
        case "higgsfield", "replicate", "muse": rendering()
        case "skills": cursor()
        case "cutout": scan()
        default: ring()
        }
        CATransaction.commit()
    }

    private var bright: CGColor { NSColor(PluginPreview.bright).cgColor }
    private var accent: CGColor { Motion.cg(NSColor(Theme.accent), 1, in: self) }

    private func loop(_ key: String, _ from: Any, _ to: Any, _ d: Double, delay: Double = 0, reverse: Bool = true) -> CABasicAnimation {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from; a.toValue = to; a.duration = d
        a.autoreverses = reverse; a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.beginTime = CACurrentMediaTime() + delay
        a.fillMode = .backwards
        a.isRemovedOnCompletion = false
        return a
    }

    /// 20 bars like the still, each rising and falling at its own pace.
    private func wave() {
        let w: CGFloat = 4, gap: CGFloat = 3, total = 20 * w + 19 * gap
        var x = (bounds.width - total) / 2
        for n in 0..<20 {
            let h = PluginPreview.bar(n)
            let bar = CALayer()
            bar.backgroundColor = bright
            bar.cornerRadius = w / 2
            bar.frame = CGRect(x: x, y: (bounds.height - h) / 2, width: w, height: h)
            bar.add(loop("transform.scale.y", 0.3, 1.0, 0.32 + Double((n * 7) % 5) * 0.07, delay: Double((n * 3) % 7) * 0.05), forKey: "talk")
            layer?.addSublayer(bar)
            x += w + gap
        }
    }

    /// The first sound plays: a small level meter at the end of its row and a line that runs under it.
    private func playing() {
        let meterX = bounds.width - 30
        for n in 0..<3 {
            let bar = CALayer()
            bar.backgroundColor = accent
            bar.cornerRadius = 1
            bar.frame = CGRect(x: meterX + CGFloat(n) * 5, y: 12, width: 3, height: 11)
            bar.anchorPoint = CGPoint(x: 0.5, y: 1)
            bar.position = CGPoint(x: meterX + CGFloat(n) * 5 + 1.5, y: 23)
            bar.add(loop("transform.scale.y", 0.25, 1.0, 0.28 + Double(n) * 0.09, delay: Double(n) * 0.07), forKey: "level")
            layer?.addSublayer(bar)
        }
        let track = CALayer()
        track.backgroundColor = Motion.cg(NSColor(Theme.border), 1, in: self)
        track.frame = CGRect(x: 12, y: 27, width: bounds.width - 24, height: 2)
        layer?.addSublayer(track)
        let line = CALayer()
        line.backgroundColor = accent
        line.anchorPoint = CGPoint(x: 0, y: 0.5)
        line.frame = track.frame
        line.add(loop("transform.scale.x", 0.0, 1.0, 1.6, reverse: false), forKey: "play")
        layer?.addSublayer(line)
    }

    /// A soft band of light runs over the middle shot, as if it is being made.
    private func rendering() {
        let shotW = (bounds.width - 24 - 12) / 3, shot = CGRect(x: 12 + shotW + 6, y: (bounds.height - 70) / 2, width: shotW, height: 70)
        let clip = CALayer()
        clip.frame = shot
        clip.cornerRadius = 5
        clip.masksToBounds = true
        let band = CAGradientLayer()
        band.colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 0.55), CGColor(gray: 1, alpha: 0)]
        band.startPoint = CGPoint(x: 0, y: 0.5); band.endPoint = CGPoint(x: 1, y: 0.5)
        band.frame = CGRect(x: 0, y: 0, width: shotW * 0.8, height: 70)
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = -shotW * 0.4; sweep.toValue = shotW * 1.4; sweep.duration = 1.1
        sweep.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        let group = CAAnimationGroup()
        group.animations = [sweep]; group.duration = 1.9; group.repeatCount = .infinity
        group.isRemovedOnCompletion = false
        band.position = CGPoint(x: -shotW, y: 35)
        band.add(group, forKey: "sweep")
        clip.addSublayer(band)
        layer?.addSublayer(clip)
        let spark = CATextLayer()
        spark.string = "✦"; spark.fontSize = 12; spark.foregroundColor = .white
        spark.alignmentMode = .center
        spark.contentsScale = window?.backingScaleFactor ?? 2
        spark.frame = CGRect(x: shot.maxX - 18, y: shot.minY + 3, width: 14, height: 16)
        spark.add(loop("transform.scale", 0.7, 1.25, 0.6), forKey: "twinkle")
        layer?.addSublayer(spark)
    }

    /// A block cursor blinks after the command.
    private func cursor() {
        let c = CALayer()
        c.backgroundColor = CGColor(gray: 1, alpha: 0.85)
        c.frame = CGRect(x: 12 + 18 * 6.05, y: 11, width: 6, height: 12)
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 1, 0, 0]; blink.keyTimes = [0, 0.5, 0.5, 1]; blink.duration = 1
        blink.repeatCount = .infinity; blink.isRemovedOnCompletion = false
        c.add(blink, forKey: "blink")
        layer?.addSublayer(c)
    }

    /// A line of light scans down over the person and back.
    private func scan() {
        let glow = CAGradientLayer()
        let a = Motion.cg(NSColor(Theme.accent), 0, in: self), b = Motion.cg(NSColor(Theme.accent), 0.35, in: self)
        glow.colors = [a, b]
        glow.frame = CGRect(x: 0, y: -18, width: bounds.width, height: 18)
        let line = CALayer()
        line.backgroundColor = accent
        line.frame = CGRect(x: 0, y: 16, width: bounds.width, height: 2)
        let head = CALayer()
        head.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 18)
        head.addSublayer(glow); head.addSublayer(line)
        glow.frame.origin.y = 0
        head.add(loop("position.y", 0.0, Double(bounds.height), 1.4), forKey: "scan")
        layer?.addSublayer(head)
    }

    /// A ring grows out of the icon and fades.
    private func ring() {
        let r: CGFloat = 24
        let c = CAShapeLayer()
        c.path = CGPath(ellipseIn: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r), transform: nil)
        c.fillColor = nil
        c.strokeColor = accent
        c.lineWidth = 1.5
        c.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let grow = CABasicAnimation(keyPath: "transform.scale"); grow.fromValue = 0.8; grow.toValue = 1.9
        let fade = CABasicAnimation(keyPath: "opacity"); fade.fromValue = 0.7; fade.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [grow, fade]; g.duration = 1.6; g.repeatCount = .infinity
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        g.isRemovedOnCompletion = false
        c.opacity = 0
        c.add(g, forKey: "ring")
        layer?.addSublayer(c)
    }
}
