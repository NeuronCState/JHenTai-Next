import Foundation
import XCTest
@testable import JHenTaiNativeUI

final class NativePerfMonitorTests: XCTestCase {
    func testEvaluateFrame60HzMainThreadHitch() {
        let eval = NativePerfMonitor.evaluateFrame(
            frameMs: 40.0,
            expectedMs: 1000.0 / 60.0,
            mainBusyMs: 32.0
        )
        XCTAssertTrue(eval.isHitch)
        XCTAssertTrue(eval.isSevere)
        XCTAssertEqual(eval.droppedFrames, 1)
        XCTAssertEqual(eval.cause, .mainThread)
    }

    func testEvaluateFrame60HzRenderOrGpuHitch() {
        let eval = NativePerfMonitor.evaluateFrame(
            frameMs: 50.0,
            expectedMs: 1000.0 / 60.0,
            mainBusyMs: 3.0
        )
        XCTAssertTrue(eval.isHitch)
        XCTAssertTrue(eval.isSevere)
        XCTAssertEqual(eval.droppedFrames, 2)
        XCTAssertEqual(eval.cause, .renderOrGPU)
    }

    func testEvaluateFrame120HzMixedCause() {
        let eval = NativePerfMonitor.evaluateFrame(
            frameMs: 16.7,
            expectedMs: 1000.0 / 120.0,
            mainBusyMs: 5.0
        )
        XCTAssertTrue(eval.isHitch)
        XCTAssertFalse(eval.isSevere)
        XCTAssertEqual(eval.droppedFrames, 1)
        XCTAssertEqual(eval.cause, .mixed)
    }

    func testEvaluateFrameSmooth120Hz() {
        let eval = NativePerfMonitor.evaluateFrame(
            frameMs: 8.2,
            expectedMs: 1000.0 / 120.0,
            mainBusyMs: 2.0
        )
        XCTAssertFalse(eval.isHitch)
        XCTAssertFalse(eval.isSevere)
        XCTAssertEqual(eval.droppedFrames, 0)
    }

    func testBufferedEventsFlushAndRecreateAfterDelete() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jh-native-perf-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let monitor = NativePerfMonitor(filePrefix: "swiftui_perf_test")
        monitor.updateContext("reader:gid=12345")
        monitor.logCustomEvent("TEST_EARLY", details: "hello=world")

        monitor.configure(logDirectoryPath: tempDir.path)
        monitor.flushForTesting()

        let files = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let logFile = files[0]
        XCTAssertTrue(logFile.lastPathComponent.hasSuffix("_swiftui_perf_test.log"))

        let content = try String(contentsOf: logFile, encoding: .utf8)
        XCTAssertTrue(content.contains("pid:"))
        XCTAssertTrue(content.contains("tid:"))
        XCTAssertTrue(content.contains("mem:"))
        XCTAssertTrue(content.contains("ctx:reader:gid=12345"))
        XCTAssertTrue(content.contains("TEST_EARLY hello=world"))

        // Simulate logs.clearAll deleting the directory.
        try FileManager.default.removeItem(at: tempDir)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.path))

        monitor.logCustomEvent("TEST_AFTER_CLEAR", details: "recreated=true")
        monitor.flushForTesting()

        let recreatedFiles = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(recreatedFiles.count, 1)
        let recreatedContent = try String(contentsOf: recreatedFiles[0], encoding: .utf8)
        XCTAssertTrue(recreatedContent.contains("TEST_AFTER_CLEAR recreated=true"))
    }

    func testSlowRpcAndEventBurstLogging() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jh-native-perf-rpc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let monitor = NativePerfMonitor(filePrefix: "swiftui_perf_rpc")
        monitor.configure(logDirectoryPath: tempDir.path)

        let token = monitor.beginBridgeRPC(method: "gallery.list")
        monitor.endBridgeRPC(token, method: "gallery.list", error: "TIMEOUT")

        for _ in 0..<65 {
            monitor.recordBridgeEvent(type: "download.progress")
        }
        monitor.flushForTesting()

        let files = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let content = try String(contentsOf: files[0], encoding: .utf8)
        XCTAssertTrue(content.contains("BRIDGE_SLOW_RPC"))
        XCTAssertTrue(content.contains("method=gallery.list"))
        XCTAssertTrue(content.contains("error=TIMEOUT"))
        XCTAssertTrue(content.contains("BRIDGE_EVENT_BURST"))
        XCTAssertTrue(content.contains("download.progress"))
    }
}
