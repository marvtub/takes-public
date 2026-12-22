import AVFoundation

/// Read the device properties once on the discovery queue. Only the name changes for display.
struct CaptureSource {
    let uniqueID: String
    var name: String
    var model = ""
    var desk = false
    var deskID: String?
    var linkedCameraID: String?

    static func video(_ device: AVCaptureDevice) -> Self {
        Self(uniqueID: device.uniqueID, name: device.localizedName, model: device.modelID,
             desk: device.deviceType == .deskViewCamera, deskID: device.companionDeskViewCamera?.uniqueID)
    }

    static func audio(_ device: AVCaptureDevice) -> Self {
        Self(uniqueID: device.uniqueID, name: device.localizedName, model: device.modelID,
             linkedCameraID: device.linkedDevices.first { $0.isContinuityCamera }?.uniqueID)
    }

    // Continuity mics can have no linkedDevices (2026-12-17). macOS gives the camera and mic
    // the same UUID ending in 1 and 3. Only use this as a label hint, never to select a device.
    var phoneCameraID: String? {
        if let linkedCameraID { return linkedCameraID }
        guard model == "iPhone Mic", uniqueID.last == "3", UUID(uuidString: uniqueID) != nil else { return nil }
        return String(uniqueID.dropLast()) + "1"
    }

    // Hardware identifiers from Apple's simulator profiles. Unknown phones keep their system name.
    static let models = [
        "iPhone11,2": "XS", "iPhone11,4": "XS Max", "iPhone11,6": "XS Max", "iPhone11,8": "XR",
        "iPhone12,1": "11", "iPhone12,3": "11 Pro", "iPhone12,5": "11 Pro Max", "iPhone12,8": "SE (2nd gen)",
        "iPhone13,1": "12 mini", "iPhone13,2": "12", "iPhone13,3": "12 Pro", "iPhone13,4": "12 Pro Max",
        "iPhone14,2": "13 Pro", "iPhone14,3": "13 Pro Max", "iPhone14,4": "13 mini", "iPhone14,5": "13",
        "iPhone14,6": "SE (3rd gen)", "iPhone14,7": "14", "iPhone14,8": "14 Plus",
        "iPhone15,2": "14 Pro", "iPhone15,3": "14 Pro Max", "iPhone15,4": "15", "iPhone15,5": "15 Plus",
        "iPhone16,1": "15 Pro", "iPhone16,2": "15 Pro Max",
        "iPhone17,1": "16 Pro", "iPhone17,2": "16 Pro Max", "iPhone17,3": "16", "iPhone17,4": "16 Plus", "iPhone17,5": "16e",
        "iPhone18,1": "17 Pro", "iPhone18,2": "17 Pro Max", "iPhone18,3": "17", "iPhone18,4": "Air", "iPhone18,5": "17e",
        "iPhone19,2": "18 Pro", "iPhone19,3": "18 Pro Max", "iPhone19,4": "Duo"
    ]
}

extension CameraRecorder.Devices {
    mutating func nameSources() {
        var names: [String: String] = [:]
        for camera in video where !camera.desk {
            var name = camera.name
            if let model = CaptureSource.models[camera.model] {
                name = "iPhone \(model)"
                let same = video.filter { !$0.desk && $0.model == camera.model }
                if same.count > 1 {
                    let rank = same.filter { $0.uniqueID < camera.uniqueID }.count + 1
                    name += " (\(rank))"
                }
                names[camera.uniqueID] = name
            }
            if let deskID = camera.deskID { names[deskID] = name }
        }
        for i in video.indices {
            if let name = names[video[i].uniqueID] { video[i].name = name }
        }
        for i in audio.indices {
            if let id = audio[i].phoneCameraID, let name = names[id] { audio[i].name = name }
        }
    }
}
