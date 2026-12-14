import SwiftUI

struct StageCountdownStyle: Codable, Equatable, Sendable {
    enum Look: String, Codable, Sendable { case number, pill }
    enum Accent: String, Codable, Sendable { case white, blue }
    enum Anchor: String, Codable, Sendable { case center, bottom }

    var look: Look = .number
    var accent: Accent = .white
    var anchor: Anchor = .center
    var mod: String? = nil
}

struct StageCountdown: View {
    let number: Int
    let style: StageCountdownStyle

    var body: some View {
        GeometryReader { geometry in
            ViewThatFits(in: [.horizontal, .vertical]) {
                styled
                    .fixedSize()
                    .stageMark("mod", style.mod ?? "stage.overlay", in: "center", owner: "stage.overlay", placement: "replace")
                    .padding(.bottom, style.anchor == .bottom ? StageLane.bottom.insets.bottom + RecordPillFaceMetrics.height + DS.Space.s8 : 0)
                Self.number(number).stageMark("section", "stage.overlay", in: "center")
                    .frame(height: geometry.size.height)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: style.anchor == .bottom ? .bottom : .center)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private var styled: some View {
        let blue = Color(nsColor: .systemBlue)
        if style.look == .pill {
            Text("\(number)")
                .font(Theme.sans(DS.FontSize.displayLg, .bold)).foregroundStyle(.white)
                .padding(.horizontal, DS.Space.s20).padding(.vertical, DS.Space.s8)
                .background {
                    Capsule().fill(style.accent == .blue ? blue : .black)
                        .overlay { Capsule().fill(.black.opacity(0.35)) }
                }
        } else {
            Self.number(number).shadow(color: style.accent == .blue ? blue : .clear, radius: DS.Space.s10)
        }
    }

    static func number(_ number: Int) -> some View {
        Text("\(number)").font(Theme.sans(140, .bold)).foregroundStyle(.white).shadow(radius: DS.Space.s12)
    }
}

enum RecordPillFaceMetrics {
    static let height: CGFloat = 44 + 2 * DS.Space.s8
}
