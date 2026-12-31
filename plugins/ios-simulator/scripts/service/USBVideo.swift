import Foundation
import AVFoundation
import CoreMediaIO

// Capture only the iOS screen's muxed source. No camera or audio outputs.
// Opening, closing and sampling run on the session's image queue.
final class USBVideo: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private static let enabled: Bool = {
        var address = CMIOObjectPropertyAddress(mSelector: UInt32(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: UInt32(kCMIOObjectPropertyScopeGlobal), mElement: UInt32(kCMIOObjectPropertyElementMain))
        var yes: UInt32 = 1
        return CMIOObjectSetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, 4, &yes) == noErr
    }()

    private let screen: AVCaptureDevice
    private let capture = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let delivery = DispatchQueue(label: "panel.video", qos: .userInteractive)
    private let condition = NSCondition()
    private var buffer: CVPixelBuffer?
    private var serial = 0

    // Some macOS versions replace the USB serial with an opaque AVFoundation
    // UUID. Reject ambiguous mappings, including phones sharing the same name.
    static func match(uid: String, devices: [Object], sources: [(id: String, name: String)]) -> Int? {
        func normalize(_ id: String) -> String { id.lowercased().replacingOccurrences(of: "-", with: "") }
        if let i = sources.firstIndex(where: { normalize($0.id) == normalize(uid) }) { return i }
        let wired = devices.filter { $0["transport"] as? String == "wired" }
        guard let device = wired.first(where: { $0["udid"] as? String == uid }),
              let name = device["name"] as? String,
              wired.filter({ $0["name"] as? String == name }).count == 1,
              sources.filter({ $0.name == name }).count == 1 else { return nil }
        return sources.firstIndex(where: { $0.name == name && UUID(uuidString: $0.id) != nil })
    }

    static func start(_ uid: String) -> USBVideo? {
        guard enabled, let devices = try? Physical.list() else { return nil }
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified)
        let deadline = uptime + 2
        repeat {
            let choices = discovery.devices.filter { $0.isConnected && $0.hasMediaType(.muxed) && $0.modelID == "iOS Device" }
            if let i = match(uid: uid, devices: devices, sources: choices.map { ($0.uniqueID, $0.localizedName) }) {
                return USBVideo(choices[i])
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while uptime < deadline
        return nil
    }

    private init?(_ device: AVCaptureDevice) {
        screen = device
        super.init()
        guard let input = try? AVCaptureDeviceInput(device: device), capture.canAddInput(input) else { return nil }
        capture.addInput(input)
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: delivery)
        guard capture.canAddOutput(output) else { return nil }
        capture.addOutput(output)
        capture.startRunning()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = sample.imageBuffer else { return }
        // Never queue stale video behind a slow encoder or host.
        condition.lock()
        buffer = pixels
        serial &+= 1
        condition.signal()
        condition.unlock()
    }

    func latest(after previous: Int?) -> (CVPixelBuffer, Int)? {
        guard screen.isConnected, capture.isRunning else { return nil }
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date(timeIntervalSinceNow: buffer == nil ? 3 : 0.045)
        while buffer == nil || serial == previous {
            if !condition.wait(until: deadline) { break }
        }
        guard let buffer else { return nil }
        return (buffer, serial)
    }

    func stop() {
        output.setSampleBufferDelegate(nil, queue: nil)
        capture.stopRunning()
    }
}
