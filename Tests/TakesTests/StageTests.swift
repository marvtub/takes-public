import AppKit
import SwiftUI
import Testing
@testable import Takes

@MainActor @Suite(.serialized) struct StageTests {
    @Test func idleClockWithoutMeterStaysLevelWithRecordingTime() {
        let meter = MicMeter()
        func size(_ phase: Phase, showsMeter: Bool = false) -> CGSize {
            NSHostingView(rootView: RecordPillClock(phase: phase, meter: meter, elapsed: 0,
                                                   showsMeter: showsMeter)).fittingSize
        }
        let idle = size(.idle)
        #expect(idle == size(.recording(.distantPast)))
        #expect(size(.idle, showsMeter: true).height > idle.height)
    }

    @Test func nativeStageKeepsTheCameraAndCaptureLaneInEveryPhase() async throws {
        let meter = MicMeter()
        meter.level = 0.55
        for (orientation, width) in [(Orientation.horizontal, CGFloat(680)), (.vertical, 380)] {
            for dark in [false, true] {
                func draw(_ picture: StagePicture) async throws -> BoardShooter.Picture {
                    let drawn = try #require(await BoardShooter.shoot(picture, width: width, height: .fixed(440), dark: dark, limit: 30))
                    #expect(drawn.settled)
                    return drawn
                }
                func frame(_ id: String, _ shot: BoardShooter.Picture) throws -> CGRect {
                    try #require(shot.frames.first { $0.id == id && !$0.rect.isEmpty }?.rect)
                }

                let idle = try await draw(StagePicture(orientation: orientation, notice: "Take.mov", meter: meter))
                let countdown = try await draw(StagePicture(phase: .countdown(3), orientation: orientation,
                                                            lightsDown: true, meter: meter))
                let rolling = try await draw(StagePicture(phase: .recording(.distantPast), orientation: orientation,
                                                          lightsDown: true, meter: meter))
                let preview = try await draw(StagePicture(orientation: orientation, previewing: true, meter: meter))
                let camera = try frame("stage.camera", idle)
                let button = try frame("stage.record", idle)
                let pill = try frame("stage.pill", idle)
                #expect(button.size == CGSize(width: 44, height: 44))
                #expect(pill.maxY == idle.size.height - StageLane.bottom.insets.bottom)
                #expect(try frame("stage.notice", idle).minY == StageLane.top.insets.top)
                #expect(try frame("stage.camera", preview) == camera)
                #expect(preview.frames.contains { $0.id == "stage.preview" })
                #expect(!preview.frames.contains { $0.id == "stage.record" })
                #expect(try frame("stage.overlay", countdown).midY == idle.size.height / 2)
                for shot in [countdown, rolling] {
                    #expect(try frame("stage.camera", shot) == camera)
                    #expect(try frame("stage.record", shot).midY == button.midY)
                    #expect(BoardFill.check(board: "stage", frames: shot.frames, scene: shot.size)?.filled == true)
                }
            }
        }
    }
}
