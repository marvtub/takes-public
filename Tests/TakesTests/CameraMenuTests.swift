import AVFoundation
import SwiftUI
import Testing
@testable import Takes

@MainActor struct CameraMenuTests {
    private let a = "11111111-1111-1111-1111-11111111111"
    private let b = "22222222-2222-2222-2222-22222222222"

    private func sources(second: String = "iPhone14,2") -> CameraRecorder.Devices {
        var devices = CameraRecorder.Devices(video: [
            .init(uniqueID: "mac", name: "MacBook Pro Camera", deskID: "desk"),
            .init(uniqueID: a + "1", name: "My iPhone Camera", model: "iPhone18,1", deskID: a + "2"),
            .init(uniqueID: "desk", name: "MacBook Pro Desk View Camera", desk: true),
            .init(uniqueID: b + "2", name: "My iPhone Desk View Camera", desk: true),
            .init(uniqueID: a + "2", name: "My iPhone Desk View Camera", desk: true),
            .init(uniqueID: b + "1", name: "My iPhone Camera", model: second, deskID: b + "2")
        ], audio: [
            .init(uniqueID: b + "3", name: "My iPhone Microphone", model: "iPhone Mic"),
            .init(uniqueID: "mic", name: "MacBook Pro Microphone"),
            .init(uniqueID: a + "3", name: "My iPhone Microphone", model: "iPhone Mic")
        ])
        devices.nameSources()
        return devices
    }

    @Test func sameNamePhonesKeepTheirOwnMicsAndDeskViews() throws {
        let devices = sources()
        var picked = ""
        let rows = DevicePanel.inputs(devices.video, selected: b + "2", icon: "video") { picked = $0 }
        #expect(rows.map(\.title) == ["MacBook Pro Camera", "iPhone 17 Pro", "iPhone 13 Pro", "Desk View"])
        let group = try #require(rows.last)
        #expect(group.detail == "iPhone 13 Pro")
        #expect(group.children.map(\.title) == ["MacBook Pro Camera", "iPhone 13 Pro", "iPhone 17 Pro"])
        #expect(group.children.filter(\.checked).map(\.title) == ["iPhone 13 Pro"])
        group.children.last?.action?()
        #expect(picked == a + "2")
        let mics = DevicePanel.inputs(devices.audio, selected: "mic", icon: "mic") { picked = $0 }
        #expect(mics.map(\.title) == ["iPhone 13 Pro", "MacBook Pro Microphone", "iPhone 17 Pro"])
        mics.first?.action?()
        #expect(picked == b + "3")
    }

    @Test func onlyAHorizontalShotCutToPortraitGetsTheCropWarning() {
        let landscape = CMVideoDimensions(width: 1920, height: 1080)
        let portrait = CMVideoDimensions(width: 1080, height: 1920)
        let cropped = CameraRecorder.cropsLandscape(size: portrait, rotate: 0)
        #expect(cropped)
        #expect(!CameraRecorder.cropsLandscape(size: nil, rotate: 0))
        #expect(!CameraRecorder.cropsLandscape(size: landscape, rotate: 90))
        #expect(!CameraRecorder.cropsLandscape(size: landscape, rotate: 270))
    }

    @Test func menuAndFraming() throws {
        guard let dir = ProcessInfo.processInfo.environment["TAKES_SNAPSHOT"] else { return }
        let devices = sources()
        for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
            let state = MenuState()
            state.searchable = true
            let expanded = scheme == .dark
            if expanded { state.open.insert("g:Desk View") }
            @MenuBuilder func rows() -> [MenuItem] {
                MenuLabel("Camera")
                DevicePanel.inputs(devices.video, selected: expanded ? b + "2" : a + "1", icon: "video") { _ in }
                MenuLabel("Microphone")
                DevicePanel.inputs(devices.audio, selected: "mic", icon: "mic") { _ in }
            }
            let view = VStack(spacing: 20) {
                TakesMenuList(content: rows, state: state, width: 270)
                StagePillAccessories(orientation: .vertical, cropped: true) { StageDevicesButton() }
                    .padding(8).background(Theme.paper, in: Capsule())
            }.padding(24).background(Theme.canvas).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir).appending(path: "camera-menu-\(name).png"))
        }
    }

    @Test func anExplicitMicLinkWinsOverTheDeviceIDSuffix() {
        var devices = CameraRecorder.Devices(video: [.init(uniqueID: "camera", name: "Phone", model: "iPhone18,1")],
            audio: [.init(uniqueID: a + "3", name: "Phone mic", model: "iPhone Mic", linkedCameraID: "camera")])
        devices.nameSources()
        #expect(devices.audio[0].name == "iPhone 17 Pro")
    }

    @Test func matchingModelsStayDistinctAndUnmatchedMicsKeepTheirName() {
        let devices = sources(second: "iPhone18,1")
        #expect(devices.video[1].name != devices.video[5].name)
        #expect(devices.audio[0].name == devices.video[5].name)
        #expect(devices.video[4].name == devices.video[1].name)
        var unknown = CameraRecorder.Devices(video: [.init(uniqueID: "cam", name: "New phone", model: "iPhone99,1")],
            audio: [.init(uniqueID: "other", name: "Office mic", model: "iPhone Mic")])
        unknown.nameSources()
        #expect(unknown.video[0].name == "New phone")
        #expect(unknown.audio[0].name == "Office mic")
    }
}
