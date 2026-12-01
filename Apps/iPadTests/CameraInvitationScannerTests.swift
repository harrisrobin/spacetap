import AVFoundation
import Testing
import UIKit
@testable import SpaceTap

@MainActor
@Test("the camera preview follows panel bounds changes")
func cameraPreviewResizesWithPanel() {
    let layer = AVCaptureVideoPreviewLayer()
    let preview = CameraPreviewView(previewLayer: layer)
    preview.frame = CGRect(x: 0, y: 0, width: 320, height: 480)
    preview.layoutIfNeeded()
    #expect(layer.frame == preview.bounds)

    preview.frame = CGRect(x: 0, y: 0, width: 680, height: 320)
    preview.layoutIfNeeded()
    #expect(layer.frame == preview.bounds)
}

@Test("stopping during a blocking camera start stops the session when startup returns", .timeLimit(.minutes(1)))
func backgroundingStopsInflightCameraStart() async {
    let events = CameraRunnerEvents()
    let runner = CameraSessionRunner(
        startRunning: { events.startAndBlock() },
        stopRunning: { events.recordStop() }
    )
    runner.start()
    await events.waitForStart()
    runner.stop()
    events.releaseStart()
    await events.waitForStop()
    #expect(events.stopCount == 1)
}

private nonisolated final class CameraRunnerEvents: @unchecked Sendable {
    private let condition = NSCondition()
    private var started = false
    private var released = false
    private var stops = 0

    var stopCount: Int { condition.withLock { stops } }

    func startAndBlock() {
        condition.lock()
        started = true
        condition.broadcast()
        while !released { condition.wait() }
        condition.unlock()
    }

    func recordStop() {
        condition.withLock { stops += 1 }
    }

    func releaseStart() {
        condition.withLock {
            released = true
            condition.broadcast()
        }
    }

    func waitForStart() async {
        while !condition.withLock({ started }) { await Task.yield() }
    }

    func waitForStop() async {
        while !condition.withLock({ stops > 0 }) { await Task.yield() }
    }
}
