/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 * All rights reserved.
 *
 * This source code is licensed under the license found in the
 * LICENSE file in the root directory of this source tree.
 */

import AVFoundation
import MWDATCamera
import MWDATCore
import Observation
import SwiftUI
import Vision

enum StreamingStatus {
  case streaming
  case waiting
  case stopped
}

struct DetectedTextItem: Identifiable, Equatable {
  let id: UUID
  let text: String
  let confidence: Float
  let boundingBox: CGRect
  let timestamp: Date

  init(id: UUID = UUID(), text: String, confidence: Float, boundingBox: CGRect, timestamp: Date) {
    self.id = id
    self.text = text
    self.confidence = confidence
    self.boundingBox = boundingBox
    self.timestamp = timestamp
  }
}

struct SceneTextDetectionResult: Equatable {
  let items: [DetectedTextItem]
  let sourceImageSize: CGSize
  let createdAt: Date

  func filteredForRecognitionQuality(
    minimumConfidence: Float = SceneTextRecognitionTuning.minimumCandidateConfidence,
    maximumItemCount: Int = SceneTextRecognitionTuning.maximumRecognizedItems
  ) -> SceneTextDetectionResult {
    let filteredItems = items
      .filter { item in
        item.confidence >= minimumConfidence && item.text.isLikelyReadableSceneText
      }
      .sorted { lhs, rhs in
        if lhs.confidence != rhs.confidence {
          return lhs.confidence > rhs.confidence
        }
        return lhs.boundingBox.area > rhs.boundingBox.area
      }
      .prefix(maximumItemCount)

    return SceneTextDetectionResult(
      items: Array(filteredItems),
      sourceImageSize: sourceImageSize,
      createdAt: createdAt
    )
  }
}

protocol SceneTextRecognizing: Sendable {
  func recognizeText(
    in cgImage: CGImage,
    orientation: CGImagePropertyOrientation,
    sourceImageSize: CGSize
  ) async throws -> SceneTextDetectionResult
}

protocol SceneTextResultSink: Sendable {
  func publish(_ result: SceneTextDetectionResult) async
}

@MainActor
protocol SceneTextSpeaking: AnyObject {
  var isSpeaking: Bool { get }
  var onSpeakingStateChanged: ((Bool) -> Void)? { get set }

  func speak(_ text: String)
  func stop()
}

@MainActor
final class AVFoundationSceneTextSpeaker: NSObject, SceneTextSpeaking, AVSpeechSynthesizerDelegate {
  private let synthesizer = AVSpeechSynthesizer()

  var onSpeakingStateChanged: ((Bool) -> Void)?

  var isSpeaking: Bool {
    synthesizer.isSpeaking
  }

  override init() {
    super.init()
    synthesizer.delegate = self
  }

  func speak(_ text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }

    stop()

    let utterance = AVSpeechUtterance(string: trimmed)
    utterance.voice = AVSpeechSynthesisVoice(language: Locale.current.identifier)
      ?? AVSpeechSynthesisVoice(language: "en-US")
    utterance.rate = AVSpeechUtteranceDefaultSpeechRate
    synthesizer.speak(utterance)
    onSpeakingStateChanged?(true)
  }

  func stop() {
    if synthesizer.isSpeaking || synthesizer.isPaused {
      synthesizer.stopSpeaking(at: .immediate)
    }
    onSpeakingStateChanged?(false)
  }

  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer,
    didFinish utterance: AVSpeechUtterance
  ) {
    Task { @MainActor [weak self] in
      self?.onSpeakingStateChanged?(false)
    }
  }

  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer,
    didCancel utterance: AVSpeechUtterance
  ) {
    Task { @MainActor [weak self] in
      self?.onSpeakingStateChanged?(false)
    }
  }
}

actor VisionSceneTextRecognizer: SceneTextRecognizing {
  func recognizeText(
    in cgImage: CGImage,
    orientation: CGImagePropertyOrientation,
    sourceImageSize: CGSize
  ) async throws -> SceneTextDetectionResult {
    try Task.checkCancellation()

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    request.minimumTextHeight = SceneTextRecognitionTuning.minimumTextHeight

    let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation)
    try handler.perform([request])
    try Task.checkCancellation()

    let now = Date()
    let items = (request.results ?? []).compactMap { observation -> DetectedTextItem? in
      guard let candidate = observation.topCandidates(1).first else { return nil }
      let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { return nil }

      return DetectedTextItem(
        text: text,
        confidence: candidate.confidence,
        boundingBox: observation.boundingBox,
        timestamp: now
      )
    }

    return SceneTextDetectionResult(
      items: items,
      sourceImageSize: sourceImageSize,
      createdAt: now
    ).filteredForRecognitionQuality()
  }
}

/// ViewModel for video streaming UI. Delegates device management to DeviceSessionManager.
@Observable
@MainActor
final class StreamSessionViewModel {
  // MARK: - State

  var currentVideoFrame: UIImage?
  var hasReceivedFirstFrame: Bool = false
  var streamingStatus: StreamingStatus = .stopped
  var showError: Bool = false
  var errorMessage: String = ""
  var requiresDATAppUpdate: Bool = false

  var detectedTextItems: [DetectedTextItem] = []
  var isTextDetectionEnabled: Bool = true
  var isDetectingText: Bool = false
  var ocrErrorMessage: String?
  var isSpeakingDetectedText: Bool = false

  var latestDetectedText: String {
    detectedTextItems.map(\.text).joined(separator: "\n")
  }

  var latestSpeakableDetectedText: String {
    detectedTextItems.map(\.text).joined(separator: ". ")
  }

  var canSpeakDetectedText: Bool {
    !latestSpeakableDetectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var hasActiveDevice: Bool { sessionManager.hasActiveDevice }
  var isDeviceSessionReady: Bool { sessionManager.isReady }

  var isStreaming: Bool { streamingStatus != .stopped }

  // MARK: - Private

  private let sessionManager: DeviceSessionManager
  private let wearables: WearablesInterface
  private let textRecognizer: any SceneTextRecognizing
  private let resultSink: (any SceneTextResultSink)?
  private let textSpeaker: any SceneTextSpeaking
  private var stream: MWDATCamera.Stream?

  private var stateListenerToken: AnyListenerToken?
  private var videoFrameListenerToken: AnyListenerToken?
  private var errorListenerToken: AnyListenerToken?
  @ObservationIgnored private var textDetectionTask: Task<Void, Never>?
  private var lastTextDetectionAt: Date = .distantPast
  private let textDetectionInterval: TimeInterval = 0.65

  // MARK: - Init

  init(
    wearables: WearablesInterface,
    textRecognizer: any SceneTextRecognizing = VisionSceneTextRecognizer(),
    resultSink: (any SceneTextResultSink)? = nil,
    textSpeaker: (any SceneTextSpeaking)? = nil
  ) {
    self.wearables = wearables
    self.sessionManager = DeviceSessionManager(wearables: wearables)
    self.textRecognizer = textRecognizer
    self.resultSink = resultSink
    self.textSpeaker = textSpeaker ?? AVFoundationSceneTextSpeaker()
    self.textSpeaker.onSpeakingStateChanged = { [weak self] isSpeaking in
      self?.isSpeakingDetectedText = isSpeaking
    }
  }

  // MARK: - Public API

  func handleStartStreaming() async {
    let permission = Permission.camera
    do {
      var status = try await wearables.checkPermissionStatus(permission)
      if status != .granted {
        status = try await wearables.requestPermission(permission)
      }
      guard status == .granted else {
        showError("Permission denied")
        return
      }
      await startSession()
    } catch {
      showError("Permission error: \(error.description)")
    }
  }

  func stopSession() async {
    guard let activeStream = stream else { return }
    stream = nil
    clearListeners()
    streamingStatus = .stopped
    currentVideoFrame = nil
    hasReceivedFirstFrame = false
    clearTextDetection()
    await activeStream.stop()
  }

  /// Stops both the stream and the underlying device session. Call in test tearDown.
  func endSession() {
    stream = nil
    clearListeners()
    streamingStatus = .stopped
    currentVideoFrame = nil
    hasReceivedFirstFrame = false
    clearTextDetection()
    sessionManager.cleanup()
  }

  func dismissError() {
    showError = false
    errorMessage = ""
  }

  func setTextDetectionEnabled(_ enabled: Bool) {
    isTextDetectionEnabled = enabled
    if !enabled {
      clearTextDetection()
    }
  }

  func speakLatestDetectedText() {
    guard canSpeakDetectedText else { return }
    textSpeaker.speak(latestSpeakableDetectedText)
    isSpeakingDetectedText = textSpeaker.isSpeaking
  }

  func stopSpeakingDetectedText() {
    textSpeaker.stop()
    isSpeakingDetectedText = false
  }

  func toggleSpeakingDetectedText() {
    if isSpeakingDetectedText {
      stopSpeakingDetectedText()
    } else {
      speakLatestDetectedText()
    }
  }

  // MARK: - Private

  private func startSession() async {
    let deviceSession: DeviceSession
    do {
      deviceSession = try await sessionManager.getSession()
      requiresDATAppUpdate = false
    } catch DeviceSessionError.datAppOnTheGlassesUpdateRequired {
      requiresDATAppUpdate = true
      showError(DeviceSessionError.datAppOnTheGlassesUpdateRequired.localizedDescription)
      return
    } catch {
      showError("Failed to start session: \(error.localizedDescription)")
      return
    }

    guard deviceSession.state == .started else {
      showError("Device session is not ready. Please try again.")
      return
    }

    let config = StreamConfiguration(
      videoCodec: VideoCodec.raw,
      resolution: StreamingResolution.low,
      frameRate: 24
    )

    guard let newStream = try? deviceSession.addStream(config: config) else { return }
    stream = newStream
    streamingStatus = .waiting
    setupListeners(for: newStream)
    await newStream.start()
  }

  private func setupListeners(for stream: MWDATCamera.Stream) {
    stateListenerToken = stream.statePublisher.listen { [weak self] state in
      Task { @MainActor in self?.handleStateChange(state) }
    }

    videoFrameListenerToken = stream.videoFramePublisher.listen { [weak self] frame in
      Task { @MainActor in self?.handleVideoFrame(frame) }
    }

    errorListenerToken = stream.errorPublisher.listen { [weak self] error in
      Task { @MainActor in self?.handleError(error) }
    }
  }

  private func clearListeners() {
    stateListenerToken = nil
    videoFrameListenerToken = nil
    errorListenerToken = nil
  }

  private func handleStateChange(_ state: StreamState) {
    switch state {
    case .stopped:
      currentVideoFrame = nil
      streamingStatus = .stopped
      clearTextDetection()
    case .waitingForDevice, .starting, .stopping, .paused:
      streamingStatus = .waiting
    case .streaming:
      streamingStatus = .streaming
    }
  }

  private func handleVideoFrame(_ frame: VideoFrame) {
    if let image = frame.makeUIImage() {
      currentVideoFrame = image
      if !hasReceivedFirstFrame {
        hasReceivedFirstFrame = true
      }
      scheduleTextDetection(for: image)
    }
  }

  private func handleError(_ error: StreamError) {
    let message = error.localizedDescription
    if message != errorMessage {
      showError(message)
    }
  }

  private func showError(_ message: String) {
    errorMessage = message
    showError = true
  }

  private func scheduleTextDetection(for image: UIImage) {
    guard isTextDetectionEnabled else { return }
    guard !isDetectingText else { return }
    guard let cgImage = image.cgImage else { return }

    let now = Date()
    guard now.timeIntervalSince(lastTextDetectionAt) >= textDetectionInterval else { return }
    lastTextDetectionAt = now
    isDetectingText = true

    let orientation = CGImagePropertyOrientation(image.imageOrientation)
    let sourceSize = image.size
    let recognizer = textRecognizer
    let sink = resultSink

    textDetectionTask = Task { [weak self] in
      do {
        let result = try await recognizer.recognizeText(
          in: cgImage,
          orientation: orientation,
          sourceImageSize: sourceSize
        ).filteredForRecognitionQuality()
        await sink?.publish(result)
        guard !Task.isCancelled else { return }
        await MainActor.run {
          self?.detectedTextItems = result.items
          self?.ocrErrorMessage = nil
          self?.isDetectingText = false
        }
      } catch is CancellationError {
        await MainActor.run {
          self?.isDetectingText = false
        }
      } catch {
        await MainActor.run {
          self?.ocrErrorMessage = error.localizedDescription
          self?.isDetectingText = false
        }
      }
    }
  }

  private func clearTextDetection() {
    textDetectionTask?.cancel()
    textDetectionTask = nil
    isDetectingText = false
    detectedTextItems = []
    ocrErrorMessage = nil
    stopSpeakingDetectedText()
  }

}

private extension CGImagePropertyOrientation {
  init(_ orientation: UIImage.Orientation) {
    switch orientation {
    case .up:
      self = .up
    case .down:
      self = .down
    case .left:
      self = .left
    case .right:
      self = .right
    case .upMirrored:
      self = .upMirrored
    case .downMirrored:
      self = .downMirrored
    case .leftMirrored:
      self = .leftMirrored
    case .rightMirrored:
      self = .rightMirrored
    @unknown default:
      self = .up
    }
  }
}

enum SceneTextRecognitionTuning {
  static let minimumCandidateConfidence: Float = 0.48
  static let minimumTextHeight: Float = 0.035
  static let maximumRecognizedItems = 8
}

private extension CGRect {
  var area: CGFloat {
    width * height
  }
}

private extension String {
  var isLikelyReadableSceneText: Bool {
    let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }

    let hasLetterOrNumber = trimmed.rangeOfCharacter(from: .alphanumerics) != nil
    guard hasLetterOrNumber else { return false }

    if trimmed.count == 1 {
      return trimmed.rangeOfCharacter(from: .letters) == nil
    }

    return true
  }
}
