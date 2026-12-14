import SwiftUI

/// The stage's picture has no capture session, player, notch or model.
struct StagePicture: View {
    var phase: Phase = .idle
    var orientation: Orientation = .horizontal
    var previewing = false
    var paused = false
    var notice: String? = nil
    var next = 1
    var mode: Mode = .camera
    var permission: String? = nil
    var error: String? = nil
    var warmedUp = false
    var lightsDown = false
    var countdown: StageCountdownStyle? = nil
    var noticeDecoration: StageNoticeDecoration? = nil
    var pill: ((StagePillContext) -> StagePillMod?)? = nil
    let meter: MicMeter

    var body: some View {
        ZStack {
            lightsDown ? Theme.stage : Theme.canvas
            StageCameraFace(orientation: orientation, next: next, rolling: phase.isRolling,
                            lightsDown: lightsDown, mode: mode, paused: paused, quiet: true) {
                Theme.stage.overlay {
                    Image(systemName: "viewfinder").font(Theme.sans(DS.FontSize.xl, .semibold))
                        .foregroundStyle(.white)
                }
            }
            if previewing {
                Theme.stage.overlay {
                    Image(systemName: "play.rectangle").font(Theme.sans(DS.FontSize.xl, .semibold))
                        .foregroundStyle(.white)
                }
                .boardChild("stage.preview", board: "stage")
            }
            if !previewing || phase != .idle {
                StageOverlayHost(lane: .center) {
                    StageStatus(phase: phase, warmedUp: warmedUp, permission: permission, error: error, countdown: countdown)
                }
            }
        }
        .boardChild("stage.underlay", board: "stage")
        .overlay {
            StageOverlayHost(lane: .top) {
                if let notice, phase == .idle {
                    NoticePillFace(text: notice).stageMark("section", "stage.notice", in: "top")
                }
            }
        }
        .modifier(StageNoticeLane(decoration: noticeDecoration))
        .overlay {
            StageOverlayHost(lane: .bottom) {
                if !previewing || phase != .idle {
                    StagePicturePill(phase: phase, orientation: orientation, mode: mode,
                                     meter: meter, modifier: pill)
                        .stageMark("section", "stage.pill", in: "bottom")
                }
            }
        }
    }
}


private struct StagePicturePill: View {
    let phase: Phase
    let orientation: Orientation
    let mode: Mode
    let meter: MicMeter
    let modifier: ((StagePillContext) -> StagePillMod?)?
    @State private var fitted: UUID?
    @State private var owner = UUID()

    var body: some View {
        let native = StagePillAccessories(orientation: orientation) { StageDevicesButton() }
        let clock = RecordPillClock(phase: phase, meter: meter, elapsed: 12)
        let decoration = phase == .idle ? modifier?(StagePillContext(owner: owner, input: {
            StagePillInput(session: nil, orientation: orientation, mode: mode, lightsDown: false)
        }, part: { id in
            switch id {
            case "stage.meter": AnyView(clock.meterView)
            case "stage.orientation": AnyView(native.orientationButton)
            case "stage.screen": AnyView(native.screenButton)
            case "stage.devices": AnyView(StageDevicesButton())
            default: nil
            }
        }))?.decoration : nil
        RecordPillFace(phase: phase) {
            RecordPillClock(phase: phase, meter: meter, elapsed: 12,
                            showsMeter: decoration == nil || fitted != decoration?.id)
        } accessories: {
            StagePillLane(decoration: decoration, native: native, fitted: $fitted)
        }
    }
}
