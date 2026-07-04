/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 * All rights reserved.
 *
 * This source code is licensed under the license found in the
 * LICENSE file in the root directory of this source tree.
 */

@testable import SceneTextDetection
import Foundation
import MWDATCore
import MWDATMockDevice
import Observation
import SwiftUI
import XCTest

@MainActor
final class ViewModelIntegrationTests: XCTestCase {

  private var mockDevice: MockRaybanMeta?
  private var cameraKit: MockCameraKit?
  private var viewModel: StreamSessionViewModel?

  override func setUp() async throws {
    try await super.setUp()
    try? Wearables.configure()

    MockDeviceKit.shared.enable()

    // Pair mock device and set up camera kit
    let pairedMockDevice = MockDeviceKit.shared.pairRaybanMeta()
    mockDevice = pairedMockDevice
    cameraKit = pairedMockDevice.services.camera

    // Power on, unfold, and don the device to make it available for streaming
    pairedMockDevice.powerOn()
    pairedMockDevice.unfold()
    pairedMockDevice.don()

    // Wait for device to be available in Wearables
    try await Task.sleep(nanoseconds: 1_000_000_000)
  }

  override func tearDown() async throws {
    viewModel?.endSession()
    viewModel = nil
    MockDeviceKit.shared.disable()
    mockDevice = nil
    cameraKit = nil
    try await super.tearDown()
  }

  // MARK: - Video Streaming Flow Tests

  func testVideoStreamingFlow() async throws {
    guard let camera = cameraKit else {
      XCTFail("Mock device and camera should be available")
      return
    }

    guard let videoURL = Bundle.main.url(forResource: "plant", withExtension: "mp4")
    else {
      XCTFail("Test resources not found")
      return
    }

    // Setup camera feed
    camera.setCameraFeed(fileURL: videoURL)

    let viewModel = StreamSessionViewModel(wearables: Wearables.shared)
    self.viewModel = viewModel

    // Wait for the mock device to be detected
    await observeUntil(timeout: 5) { viewModel.hasActiveDevice }

    // Initially not streaming
    XCTAssertEqual(viewModel.streamingStatus, .stopped)
    XCTAssertFalse(viewModel.isStreaming)
    XCTAssertFalse(viewModel.hasReceivedFirstFrame)
    XCTAssertNil(viewModel.currentVideoFrame)

    // Start detection session
    await viewModel.handleStartStreaming()

    // Wait for streaming to establish
    await observeUntil(timeout: 10) {
      viewModel.isStreaming && viewModel.hasReceivedFirstFrame && viewModel.currentVideoFrame != nil
    }

    // Verify streaming is active and receiving frames
    XCTAssertTrue(viewModel.isStreaming)
    XCTAssertTrue(viewModel.hasReceivedFirstFrame)
    XCTAssertNotNil(viewModel.currentVideoFrame)
    XCTAssertTrue([.streaming, .waiting].contains(viewModel.streamingStatus))

    // Stop detection
    await viewModel.stopSession()

    // Wait for session to stop
    await observeUntil(timeout: 5) { !viewModel.isStreaming }

    // Verify streaming stopped (allow for final states to be stopped or waiting)
    XCTAssertFalse(viewModel.isStreaming)
    XCTAssertTrue([.stopped, .waiting].contains(viewModel.streamingStatus))
  }

  // MARK: - Text Detection Flow Tests

  func testStreamingAndTextDetectionFlow() async throws {
    guard let camera = cameraKit else {
      XCTFail("Mock device and camera should be available")
      return
    }

    guard let videoURL = Bundle.main.url(forResource: "plant", withExtension: "mp4") else {
      XCTFail("Test resources not found")
      return
    }

    // Setup camera feed
    camera.setCameraFeed(fileURL: videoURL)

    let expectedItem = DetectedTextItem(
      text: "OPEN",
      confidence: 0.92,
      boundingBox: CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.1),
      timestamp: Date()
    )
    let recognizer = FakeSceneTextRecognizer(
      result: SceneTextDetectionResult(
        items: [expectedItem],
        sourceImageSize: CGSize(width: 360, height: 640),
        createdAt: Date()
      )
    )

    let viewModel = StreamSessionViewModel(wearables: Wearables.shared, textRecognizer: recognizer)
    self.viewModel = viewModel

    // Wait for the mock device to be detected
    await observeUntil(timeout: 5) { viewModel.hasActiveDevice }

    // Initially not streaming
    XCTAssertEqual(viewModel.streamingStatus, .stopped)
    XCTAssertFalse(viewModel.isStreaming)
    XCTAssertFalse(viewModel.hasReceivedFirstFrame)
    XCTAssertNil(viewModel.currentVideoFrame)

    // Start detection session
    await viewModel.handleStartStreaming()

    // Wait for streaming to establish
    await observeUntil(timeout: 10) {
      viewModel.isStreaming && viewModel.hasReceivedFirstFrame && viewModel.currentVideoFrame != nil
    }

    // Verify streaming is active and receiving frames
    XCTAssertTrue(viewModel.isStreaming)
    XCTAssertTrue(viewModel.hasReceivedFirstFrame)
    XCTAssertNotNil(viewModel.currentVideoFrame)
    XCTAssertTrue([.streaming, .waiting].contains(viewModel.streamingStatus))

    await observeUntil(timeout: 10) { !viewModel.detectedTextItems.isEmpty }

    XCTAssertEqual(viewModel.detectedTextItems.map(\.text), ["OPEN"])
    XCTAssertEqual(viewModel.latestDetectedText, "OPEN")
    XCTAssertTrue(viewModel.isStreaming)

    await viewModel.stopSession()
    await observeUntil(timeout: 5) { !viewModel.isStreaming }

    XCTAssertFalse(viewModel.isStreaming)
    XCTAssertTrue([.stopped, .waiting].contains(viewModel.streamingStatus))
    XCTAssertTrue(viewModel.detectedTextItems.isEmpty)
  }

  func testTextDetectionCanBeDisabledBeforeStreaming() async throws {
    guard let camera = cameraKit else {
      XCTFail("Mock device and camera should be available")
      return
    }

    guard let videoURL = Bundle.main.url(forResource: "plant", withExtension: "mp4") else {
      XCTFail("Test resources not found")
      return
    }

    camera.setCameraFeed(fileURL: videoURL)

    let recognizer = FakeSceneTextRecognizer(
      result: SceneTextDetectionResult(
        items: [
          DetectedTextItem(
            text: "SHOULD NOT RUN",
            confidence: 0.99,
            boundingBox: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.2),
            timestamp: Date()
          )
        ],
        sourceImageSize: CGSize(width: 360, height: 640),
        createdAt: Date()
      )
    )
    let viewModel = StreamSessionViewModel(wearables: Wearables.shared, textRecognizer: recognizer)
    self.viewModel = viewModel
    viewModel.setTextDetectionEnabled(false)

    await observeUntil(timeout: 5) { viewModel.hasActiveDevice }
    await viewModel.handleStartStreaming()
    await observeUntil(timeout: 10) {
      viewModel.isStreaming && viewModel.hasReceivedFirstFrame && viewModel.currentVideoFrame != nil
    }

    try await Task.sleep(nanoseconds: 1_000_000_000)
    XCTAssertTrue(viewModel.detectedTextItems.isEmpty)
    let callCount = await recognizer.callCount()
    XCTAssertEqual(callCount, 0)
  }

  func testTextRecognitionQualityFilterDropsNoisyCandidates() {
    let now = Date()
    let result = SceneTextDetectionResult(
      items: [
        DetectedTextItem(
          text: "OPEN",
          confidence: 0.91,
          boundingBox: CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.1),
          timestamp: now
        ),
        DetectedTextItem(
          text: "7",
          confidence: 0.83,
          boundingBox: CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1),
          timestamp: now
        ),
        DetectedTextItem(
          text: "S4LE",
          confidence: 0.52,
          boundingBox: CGRect(x: 0.4, y: 0.2, width: 0.2, height: 0.08),
          timestamp: now
        ),
        DetectedTextItem(
          text: "EXIT",
          confidence: 0.41,
          boundingBox: CGRect(x: 0.1, y: 0.4, width: 0.4, height: 0.1),
          timestamp: now
        ),
        DetectedTextItem(
          text: "•",
          confidence: 0.95,
          boundingBox: CGRect(x: 0.3, y: 0.2, width: 0.05, height: 0.05),
          timestamp: now
        ),
        DetectedTextItem(
          text: "X",
          confidence: 0.99,
          boundingBox: CGRect(x: 0.6, y: 0.3, width: 0.05, height: 0.05),
          timestamp: now
        ),
      ],
      sourceImageSize: CGSize(width: 360, height: 640),
      createdAt: now
    )

    let filtered = result.filteredForRecognitionQuality()

    XCTAssertEqual(filtered.items.map(\.text), ["OPEN", "7", "S4LE"])
  }

  func testSpeakLatestDetectedTextUsesCurrentDetectedText() {
    let speaker = FakeSceneTextSpeaker()
    let viewModel = StreamSessionViewModel(wearables: Wearables.shared, textSpeaker: speaker)
    self.viewModel = viewModel
    let now = Date()

    viewModel.detectedTextItems = [
      DetectedTextItem(
        text: "OPEN",
        confidence: 0.91,
        boundingBox: CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.1),
        timestamp: now
      ),
      DetectedTextItem(
        text: "EXIT",
        confidence: 0.87,
        boundingBox: CGRect(x: 0.1, y: 0.4, width: 0.3, height: 0.1),
        timestamp: now
      ),
    ]

    viewModel.speakLatestDetectedText()

    XCTAssertEqual(speaker.spokenTexts, ["OPEN. EXIT"])
    XCTAssertTrue(viewModel.isSpeakingDetectedText)
  }

  func testToggleSpeakingDetectedTextStopsActiveSpeech() {
    let speaker = FakeSceneTextSpeaker()
    let viewModel = StreamSessionViewModel(wearables: Wearables.shared, textSpeaker: speaker)
    self.viewModel = viewModel
    viewModel.detectedTextItems = [
      DetectedTextItem(
        text: "OPEN",
        confidence: 0.91,
        boundingBox: CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.1),
        timestamp: Date()
      )
    ]

    viewModel.toggleSpeakingDetectedText()
    viewModel.toggleSpeakingDetectedText()

    XCTAssertEqual(speaker.spokenTexts, ["OPEN"])
    XCTAssertEqual(speaker.stopCount, 1)
    XCTAssertFalse(viewModel.isSpeakingDetectedText)
  }

  func testDisablingTextDetectionStopsSpeechAndClearsSpeakableText() {
    let speaker = FakeSceneTextSpeaker()
    let viewModel = StreamSessionViewModel(wearables: Wearables.shared, textSpeaker: speaker)
    self.viewModel = viewModel
    viewModel.detectedTextItems = [
      DetectedTextItem(
        text: "OPEN",
        confidence: 0.91,
        boundingBox: CGRect(x: 0.2, y: 0.3, width: 0.4, height: 0.1),
        timestamp: Date()
      )
    ]

    viewModel.speakLatestDetectedText()
    viewModel.setTextDetectionEnabled(false)

    XCTAssertEqual(speaker.stopCount, 1)
    XCTAssertFalse(viewModel.canSpeakDetectedText)
    XCTAssertFalse(viewModel.isSpeakingDetectedText)
  }
}

// MARK: - Test Helpers

/// Thread-safe one-shot flag for protecting continuation resumption.
private final class ResumeOnce: @unchecked Sendable {
  private let lock = NSLock()
  private var resumed = false
  func tryResume() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !resumed else { return false }
    resumed = true
    return true
  }
}

/// Reactively waits for a condition on @Observable objects to become true.
/// Uses `withObservationTracking` to wake up immediately on property changes
/// instead of polling on a fixed interval.
@MainActor
private func observeUntil(
  timeout: TimeInterval,
  file: StaticString = #filePath,
  line: UInt = #line,
  condition: @escaping () -> Bool
) async {
  guard !condition() else { return }

  let deadline = ContinuousClock.now + .seconds(timeout)

  while !condition() {
    guard ContinuousClock.now < deadline else {
      XCTFail("Condition not met within \(timeout) seconds", file: file, line: line)
      return
    }

    await withUnsafeContinuation { cont in
      let once = ResumeOnce()

      withObservationTracking {
        _ = condition()
      } onChange: {
        if once.tryResume() { cont.resume() }
      }

      // Periodic fallback so we can re-evaluate the deadline
      Task {
        try? await Task.sleep(for: .milliseconds(100))
        if once.tryResume() { cont.resume() }
      }
    }
  }
}

private actor FakeSceneTextRecognizer: SceneTextRecognizing {
  private let result: SceneTextDetectionResult
  private var calls: Int = 0

  init(result: SceneTextDetectionResult) {
    self.result = result
  }

  func recognizeText(
    in cgImage: CGImage,
    orientation: CGImagePropertyOrientation,
    sourceImageSize: CGSize
  ) async throws -> SceneTextDetectionResult {
    calls += 1
    return result
  }

  func callCount() -> Int {
    calls
  }
}

@MainActor
private final class FakeSceneTextSpeaker: SceneTextSpeaking {
  private(set) var isSpeaking = false
  private(set) var spokenTexts: [String] = []
  private(set) var stopCount = 0
  var onSpeakingStateChanged: ((Bool) -> Void)?

  func speak(_ text: String) {
    spokenTexts.append(text)
    isSpeaking = true
    onSpeakingStateChanged?(true)
  }

  func stop() {
    guard isSpeaking else { return }
    stopCount += 1
    isSpeaking = false
    onSpeakingStateChanged?(false)
  }
}
