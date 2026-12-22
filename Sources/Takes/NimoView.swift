// The Home mascot. The same body as LiveMascot, with the props on separate layers so
// the compositor can move them without waking SwiftUI or repainting the conversation.
import SwiftUI

struct NimoActor: NSViewRepresentable {
    let pose: NimoPose
    let still: Bool
    func makeNSView(context: Context) -> NimoView { NimoView() }
    func updateNSView(_ v: NimoView, context: Context) { v.show(pose, still: still) }
}

final class NimoView: NSView {
    // assets/brand/nimo.svg: six tiles per row. All artwork shares a 160-unit stage,
    // with 16 extra units on each side so the crown and pencil can extend past the halo.
    enum Part: Int, CaseIterable {
        case ground, chin, searcher, specs, bulb, bubble0, bubble1, bubble2, band0, band1
        case book, page, desk, lid, farhand, nearhand, slate, clap, cut, board, draft, post
        case style, left, right, center, note, ink, pencil, wand, aura, starA, starB, starC, cheeks, eye
    }
    static var sheet = Bundle.main.resourceURL.flatMap { NSImage(contentsOf: $0.appending(path: "Brand/nimo.png")) }?
        .cgImage(forProposedRect: nil, context: nil, hints: nil)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private(set) var pose = NimoPose.idle
    private var still = true
    private let stage = CALayer()
    private var moving: Bool { !still && window != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        stage.bounds = CGRect(x: 0, y: 0, width: 160, height: 160)
        layer?.addSublayer(stage)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let scale = min(bounds.width, bounds.height) / 160
        stage.position = CGPoint(x: bounds.midX, y: bounds.midY)
        stage.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() { drawPose(from: nil) }

    func show(_ next: NimoPose, still: Bool) {
        guard pose != next || self.still != still || stage.sublayers == nil else { return }
        let previous = pose
        pose = next
        self.still = still
        drawPose(from: previous)
    }

    // A prop's anchor is in stage coordinates, not in fractions of the padded tile.
    @discardableResult private func add(_ part: Part?, to parent: CALayer, at x: CGFloat = 80, _ y: CGFloat = 80) -> CALayer {
        let l = CALayer()
        let pad: CGFloat = part == nil ? 0 : 16
        let side = 160 + pad * 2
        l.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        l.anchorPoint = CGPoint(x: (x + pad) / side, y: (y + pad) / side)
        l.position = CGPoint(x: x, y: y)
        if let part {
            l.name = String(describing: part)
            l.contents = Self.sheet
            l.contentsRect = CGRect(x: CGFloat(part.rawValue % 6) / 6, y: CGFloat(part.rawValue / 6) / 6, width: 1.0/6, height: 1.0/6)
        }
        parent.addSublayer(l)
        return l
    }

    private func animate(_ l: CALayer, _ key: String, _ values: [Double], _ duration: Double,
                         delay: Double = 0, loop: Bool = false, times: [NSNumber]? = nil) {
        guard moving else { return }
        let a = CAKeyframeAnimation(keyPath: key)
        a.values = values
        a.keyTimes = times
        a.calculationMode = times == nil ? .cubic : .linear
        a.duration = duration
        a.beginTime = CACurrentMediaTime() + delay
        a.fillMode = .backwards
        if loop { a.repeatCount = .infinity }
        l.add(a, forKey: key)
    }
    private func rise(_ l: CALayer, _ dy: Double = 22, delay: Double = 0) {
        animate(l, "opacity", [0, 1], 0.16, delay: delay)
        animate(l, "transform.translation.y", [dy, -dy * 0.15, 0], 0.36, delay: delay)
    }

    private func drawPose(from previous: NimoPose?) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let old = stage.sublayers?.first
        stage.sublayers = nil
        let art = add(nil, to: stage)
        if moving, let previous, let old, previous != pose { leave(previous, art: old) }
        add(.ground, to: art)
        if pose == .style {
            let arch = add(.aura, to: art)
            reveal(arch, start: 0, end: 192, duration: 0.74, delay: 0.2)
        }
        let turn = add(nil, to: art, at: 80, 137)
        let body = add(nil, to: turn, at: 80, 137)
        let desk = pose == .writing || pose == .watching
        let seated = previous == .writing || previous == .watching
        if desk { add(.band0, to: body) }
        let image = CALayer()
        image.frame = CGRect(x: 5, y: -6, width: 150, height: 150)
        image.contents = MascotView.bodyImage
        body.addSublayer(image)
        let face = add(nil, to: body, at: 80, 91)
        let eyes = add(nil, to: face, at: 80, 89)
        add(.cheeks, to: face)
        for x: CGFloat in [53, 107] {
            let eye = add(.eye, to: eyes)
            eye.position = CGPoint(x: x, y: 89)
            if pose == .finding && x == 53 { eye.setAffineTransform(.init(scaleX: 1.65, y: 1.65)) }
            if pose == .post && x == 53 { animate(eye, "transform.scale.y", [1, 0.06, 0.06, 1], 0.36, delay: 0.54) }
        }
        if !pose.isWin {
            animate(eyes, "transform.scale.y", [1,1,0.08,1,1], 4.1, loop: true, times: [0,0.9,0.93,0.96,1])
        }
        let smile = CAShapeLayer(), path = CGMutablePath()
        path.move(to: CGPoint(x: 70, y: 99))
        path.addQuadCurve(to: CGPoint(x: 90, y: 99), control: CGPoint(x: 80, y: 109))
        smile.path = path; smile.strokeColor = MascotView.ink; smile.fillColor = nil
        smile.lineWidth = 5; smile.lineCap = .round
        smile.bounds = CGRect(x: 66, y: 90, width: 28, height: 20)
        smile.position = CGPoint(x: 80, y: 100)
        face.addSublayer(smile)
        func lean(_ x: CGFloat, _ y: CGFloat, _ sx: CGFloat, _ sy: CGFloat, _ angle: CGFloat = 0) {
            turn.setAffineTransform(CGAffineTransform(translationX: x, y: y).scaledBy(x: sx, y: sy).rotated(by: angle))
        }
        func look(_ x: CGFloat, _ y: CGFloat, _ scale: CGFloat = 1) {
            face.setAffineTransform(CGAffineTransform(translationX: x, y: y).scaledBy(x: scale, y: scale))
        }
        if !pose.isWin { animate(body, "transform.scale.y", [1, 0.973, 1], 3.2, loop: true) }
        switch pose {
        case .idle:
            lean(0, 3, 1.055, 1.055)
            if previous == .writing { animate(body, "transform.translation.y", [0,-9,0], 0.38) }
        case .thinking:
            lean(0, 2, 0.93, 0.93)
            thinking(body, face, smile, art)
        case .finding:
            lean(2, 4, 0.95, 0.95)
            let glass = add(.searcher, to: body, at: 53, 87)
            rise(glass, 36)
            animate(glass, "transform.rotation.z", [-0.4, 0.12, 0], 0.46)
            animate(body, "transform.rotation.z", [0,-0.1,0.1,0], 3.5, loop: true)
        case .reading:
            lean(0, -8, 0.95, 0.95); look(0, -7, 0.88)
            let book = add(nil, to: art, at: 80, 146)
            rise(book, 38)
            animate(book, "transform.scale.x", [0.2, 1.06, 1], 0.44)
            add(.book, to: book)
            let page = add(.page, to: book, at: 80, 119)
            animate(page, "transform.scale.x", [1,1,1,1,0.6,-0.6,-1], 2.5, loop: true)
            animate(face, "transform.translation.x", [-6,0,6,-6], 2.5, loop: true)
        case .watching, .writing:
            lean(-15, -5, 0.83, 0.94, pose == .watching ? 0.07 : 0.02); look(15,-5,0.79)
            let band = add(.band1, to: body)
            let laptop = add(nil, to: art)
            add(.desk, to: laptop)
            for (i, part) in [Part.nearhand, .farhand].enumerated() {
                let hand = add(part, to: laptop)
                if pose == .writing { animate(hand, "transform.translation.y", [0,-7,0], 0.36, delay: Double(i) * 0.18, loop: true) }
            }
            let lid = add(.lid, to: laptop, at: 108, 144)
            if !seated {
                rise(band, -38); rise(laptop, 30, delay: 0.1)
                animate(lid, "transform.scale.y", [0.05, 1.04, 1], 0.44, delay: 0.17)
            }
            animate(body, "transform.rotation.z", [0, pose == .watching ? 0.06 : -0.035, 0], pose == .watching ? 2.4 : 0.8, loop: true)
            animate(eyes, "transform.translation.x", [1,6,2,1], 2.7, loop: true)
        case .editing:
            lean(-19,-13,0.84,0.9,-0.05); look(1,-9,0.87)
            rise(add(.specs, to: face), -25)
            slate(art, snap: false)
        case .cut, .draft, .board, .style, .post:
            switch pose {
            case .board: lean(0,-13,0.88,0.9); look(0,-5)
            case .style: lean(-4,1,0.88,0.88,-0.09)
            case .post: lean(-3,1,0.86,0.86,-0.07)
            default: lean(-19,-13,0.83,0.88,-0.05); look(-5,-10,0.95)
            }
            celebrate(body, face, art)
        }
    }

    // Move just the outgoing props, never a second face. A quick switch discards the
    // previous exit. The two laptop poses share the desk instead of closing it twice.
    private func leave(_ previous: NimoPose, art: CALayer) {
        let departing: [Part]
        switch previous {
        case .idle: return
        case .thinking: departing = [.bulb, .bubble0, .bubble1, .bubble2, .chin]
        case .finding: departing = [.searcher]
        case .reading: departing = [.book, .page]
        case .watching, .writing:
            guard pose != .watching && pose != .writing else { return }
            departing = [.band1, .lid, .desk, .nearhand, .farhand]
        case .editing: departing = pose == .cut ? [.specs] : [.specs, .slate, .clap]
        default: departing = [.cut, .board, .draft, .post, .style, .left, .center, .right, .slate, .clap, .note, .ink, .pencil, .wand, .aura]
        }
        let names = Set(departing.map { String(describing: $0) })
        func keepProps(_ root: CALayer) -> Bool {
            if let name = root.name, names.contains(name) {
                let up = ["bulb", "specs", "band1", "cut", "board", "draft", "post", "style"].contains(name)
                animate(root, "transform.translation.y", [0, up ? -26 : 20], 0.2)
                if name == "lid" { animate(root, "transform.scale.y", [1,0.05], 0.17) }
                if name == "book" { animate(root, "transform.scale.x", [1,0.2], 0.18) }
                if name == "searcher" { animate(root, "transform.rotation.z", [0,1.4], 0.19) }
                return true
            }
            for child in root.sublayers ?? [] where !keepProps(child) { child.removeFromSuperlayer() }
            root.removeAllAnimations()
            return !(root.sublayers ?? []).isEmpty
        }
        guard keepProps(art) else { return }
        stage.addSublayer(art)
        art.opacity = 0
        animate(art, "opacity", [1,0], 0.2)
    }

    private func thinking(_ body: CALayer, _ face: CALayer, _ smile: CALayer, _ art: CALayer) {
        // A single idea, not a repeating success cue. The model layers hold the last pose.
        let bulb = add(.bulb, to: art, at: 124, 32)
        guard moving else { return }
        let paw = add(.chin, to: body); paw.opacity = 0
        animate(paw, "opacity", [0,1,1,1,1,0], 1.44)
        animate(body, "transform.rotation.z", [-0.15,-0.15,-0.13,-0.08,-0.08,0], 2.15)
        animate(face, "transform.translation.x", [6,7,9,13,12,0], 2.18)
        animate(face, "transform.translation.y", [-4,-5,-6,-10,-9,0], 2.18)
        animate(smile, "transform.scale.x", [0.35,0.35,0.35,0.6,0.7,1.14,1], 2.43)
        for (i, part) in [Part.bubble0, .bubble1, .bubble2].enumerated() {
            let dot = add(part, to: art, at: [105,117,135][i], [55,42,21][i]); dot.opacity = 0
            let start = 0.13 * Double(i)
            animate(dot, "opacity", [0,1,1,1,1,1,0], 1.39-start, delay: start)
            animate(dot, "transform.translation.x", [0, [19,7,-11][i]], 0.34, delay: 1.05)
            animate(dot, "transform.translation.y", [0, [-23,-10,11][i]], 0.34, delay: 1.05)
        }
        animate(bulb, "opacity", [0,1], 0.15, delay: 1.32)
        animate(bulb, "transform.scale", [0.2,1.14,1], 0.44, delay: 1.32)
        animate(body, "transform.translation.y", [0,-6,0], 0.49, delay: 1.46)
    }

    private func slate(_ art: CALayer, snap: Bool) {
        let board = add(nil, to: art)
        rise(board, 27, delay: snap ? 0 : 0.18)
        add(.slate, to: board)
        let flap = add(.clap, to: board, at: 70, 114)
        if snap { animate(flap, "transform.rotation.z", [-0.15,-0.35,0,-0.07,0], 0.35, delay: 0.07) }
        else {
            flap.setAffineTransform(.init(rotationAngle: -0.18))
            animate(flap, "transform.rotation.z", [-0.18,-0.18,-0.18,-0.27,0,0,-0.18,-0.18], 3.8, loop: true)
        }
    }

    private func reveal(_ layer: CALayer, start: Double, end: Double, duration: Double, delay: Double) {
        guard moving else { return }
        let mask = CALayer()
        mask.backgroundColor = NSColor.white.cgColor
        mask.frame = layer.bounds
        layer.mask = mask
        animate(mask, "transform.translation.x", [start-192,end-192], duration, delay: delay)
    }

    private func celebrate(_ body: CALayer, _ face: CALayer, _ art: CALayer) {
        let crown: Part
        switch pose {
        case .cut:
            crown = .cut; slate(art, snap: true)
            animate(body, "transform.scale.y", [1,1,0.91,1], 0.44)
        case .board:
            crown = .board
            for (i, part) in [Part.left, .right, .center].enumerated() {
                let card = add(part, to: art, at: 80, 145)
                let delay = [0.07,0.32,0.12][i]
                rise(card, i == 2 ? 30 : 10, delay: delay)
                animate(card, "transform.translation.x", [[40,-40,0][i],0], 0.42, delay: delay)
                animate(card, "transform.rotation.z", [[0.43,-0.43,0][i],0], 0.42, delay: delay)
            }
            animate(face, "transform.translation.x", [-9,0,9,0], 0.93)
        case .draft:
            crown = .draft
            let page = add(nil, to: art, at: 108, 112)
            page.setAffineTransform(.init(translationX: 1, y: 4).scaledBy(x: 0.94, y: 0.94))
            rise(add(.note, to: page), 36)
            reveal(add(.ink, to: page), start: 92, end: 151, duration: 0.61, delay: 0.195)
            let pencil = add(.pencil, to: page, at: 127, 131)
            animate(pencil, "transform.translation.x", [-41,-41,-29,-20,-12,0,2,0], 1.04)
            animate(pencil, "transform.translation.y", [13,9,3,12,4,10,-3,0], 1.04)
            animate(pencil, "opacity", [0,1], 0.2)
        case .post:
            crown = .post
            animate(body, "transform.translation.y", [0,4,-10,3,0], 1)
        case .style:
            crown = .style
            let wand = add(.wand, to: art, at: 106, 132)
            rise(wand)
            animate(wand, "transform.rotation.z", [0.57,0.24,-0.23,0.07,0], 1)
            animate(body, "transform.rotation.z", [0,0.12,-0.16,-0.07,0], 1.26)
            for (i, part) in [Part.starC, .starA, .starB].enumerated() {
                let star = add(part, to: art, at: [138,31,12][i], [25,40,80][i])
                animate(star, "transform.scale", [0,1.48,1], 0.53, delay: 0.37 + Double(i) * 0.18)
            }
        default: return
        }
        let jewel = add(crown, to: body, at: 74, 42)
        rise(jewel, -28)
        animate(jewel, "transform.rotation.z", [0.32,-0.07,0], pose == .cut ? 0.31 : 0.45)
    }
}
