import SwiftUI

struct StagePillInput: Equatable, Codable, Sendable {
    let session: String?
    let orientation: String
    let mode: String
    let lightsDown: Bool
    var previewing: Bool
    var notice: StageNoticeSample?

    init(session: URL?, orientation: Orientation, mode: Mode, lightsDown: Bool, previewing: Bool = false,
         notice: StageNoticeSample? = nil) {
        self.session = session?.standardizedFileURL.path
        self.orientation = orientation == .vertical ? "vertical" : "horizontal"
        self.mode = mode == .cameraScreen ? "both" : mode == .camera ? "camera" : "screen"
        self.lightsDown = lightsDown
        self.previewing = previewing
        self.notice = notice
    }

    var snapshot: [String: Any] {
        ["id": "stage.pill", "session": session as Any? ?? NSNull(), "phase": "idle",
         "orientation": orientation, "mode": mode, "lights_down": lightsDown, "previewing": previewing,
         "can_toggle": true, "record_key": "⌘R"]
    }

    func sample(_ target: String) -> [String: Any]? {
        if target == "stage.pill" { return previewing ? nil : snapshot }
        if target == "stage.notice", !previewing, let notice {
            return ["id": target, "notice_id": notice.id, "text": notice.text, "kind": "file",
                    "phase": "idle", "session": NSNull(), "lights_down": lightsDown, "previewing": false]
        }
        return nil
    }
}

struct StageNoticeSample: Codable, Equatable, Sendable {
    let id: String
    let text: String
}

struct StageNoticeDecoration {
    let name: String
    let lane: StageLane
    let view: AnyView
}

/// The notice keeps its native actions at the top. Passive decoration can use the
/// strip between the notice and camera, or the left edge beside the camera.
struct StageNoticeLane: ViewModifier {
    let decoration: StageNoticeDecoration?

    func body(content: Content) -> some View {
        content.overlay(alignment: decoration?.lane == .center ? .leading : .top) {
            if let decoration {
                GeometryReader { stage in
                    let atTop = decoration.lane == .top
                    // The caption and camera's existing insets define the free bands.
                    let width = atTop ? stage.size.width : StageCameraFaceMetrics.sideInset
                    let height = atTop ? DS.Space.s12 : stage.size.height
                    ViewThatFits(in: [.horizontal, .vertical]) {
                        decoration.view.fixedSize()
                            .stageMark("mod", decoration.name, in: decoration.lane.rawValue,
                                       owner: "stage.notice", placement: "replace")
                        Color.clear
                    }
                    .frame(width: width, height: height)
                    .clipped()
                    .offset(y: atTop ? StageCameraFaceMetrics.topInset - height : 0)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transaction { $0.animation = nil }
            }
        }
    }
}

struct StagePillContext {
    var owner: UUID
    var input: () -> StagePillInput
    var part: (String) -> AnyView?
}

struct StagePillMod {
    var decoration: StagePillDecoration? = nil
}

struct StagePillDecoration {
    let id: UUID
    let name: String
    let view: AnyView
    var didFit: (Bool) -> Void = { _ in }
}

/// Only the right-hand accessory lane can host JS output. The transparent measurement
/// never changes the native pill's proposal, including while a replacement is changing.
struct StagePillLane<Native: View>: View {
    let decoration: StagePillDecoration?
    let native: Native
    @Binding var fitted: UUID?
    @Environment(\.boardShot) private var shot

    var body: some View {
        let active = decoration?.id != nil && decoration?.id == fitted
        native
            .environment(\.boardShot, active ? nil : shot)
            .opacity(active ? 0 : 1)
            .accessibilityHidden(active)
            .allowsHitTesting(!active)
            .overlay {
                if let decoration {
                    GeometryReader { lane in
                        decoration.view
                            .fixedSize()
                            .onGeometryChange(for: Bool.self) { measured in
                                let size = measured.size
                                return size.width > 0 && size.height > 0
                                    && size.width <= lane.size.width + 0.01
                                    && size.height <= lane.size.height + 0.01
                            } action: { fits in
                                fitted = fits ? decoration.id : nil
                                decoration.didFit(fits)
                            }
                            .stageModMark(active ? decoration.name : nil)
                            .opacity(active ? 1 : 0)
                            .frame(width: lane.size.width, height: lane.size.height)
                            .clipped()
                            .contentShape(Rectangle())
                            .allowsHitTesting(active)
                            .accessibilityHidden(!active)
                    }
                    .id(decoration.id)
                }
            }
            .transaction { $0.animation = nil }
    }
}

private extension View {
    @ViewBuilder func stageModMark(_ name: String?) -> some View {
        if let name { stageMark("mod", name, in: "bottom", owner: "stage.pill", placement: "replace") }
        else { environment(\.boardShot, nil) }
    }
}
