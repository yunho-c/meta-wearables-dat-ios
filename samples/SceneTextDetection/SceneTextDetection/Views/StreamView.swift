/*
 * Copyright (c) Meta Platforms, Inc. and affiliates.
 * All rights reserved.
 *
 * This source code is licensed under the license found in the
 * LICENSE file in the root directory of this source tree.
 */

//
// StreamView.swift
//
// Main UI for video streaming from Meta wearable devices using the DAT SDK.
// This view demonstrates streaming camera frames with live on-device scene text detection.
//

import MWDATCore
import SwiftUI

struct StreamView: View {
  @Bindable var viewModel: StreamSessionViewModel
  var wearablesVM: WearablesViewModel

  var body: some View {
    ZStack {
      // Black background for letterboxing/pillarboxing
      Color.black
        .edgesIgnoringSafeArea(.all)

      // Video backdrop
      if let videoFrame = viewModel.currentVideoFrame, viewModel.hasReceivedFirstFrame {
        GeometryReader { geometry in
          ZStack {
            Image(uiImage: videoFrame)
              .resizable()
              .aspectRatio(contentMode: .fill)
              .frame(width: geometry.size.width, height: geometry.size.height)
              .clipped()

            TextDetectionOverlay(
              items: viewModel.detectedTextItems,
              imageSize: videoFrame.size,
              containerSize: geometry.size
            )
          }
        }
        .edgesIgnoringSafeArea(.all)
      } else {
        ProgressView()
          .scaleEffect(1.5)
          .foregroundStyle(.white)
      }

      // Bottom controls layer

      VStack {
        HStack {
          Spacer()
          DetectionStatusView(viewModel: viewModel)
        }
        .padding(.top, 24)

        Spacer()

        DetectionResultsPanel(items: viewModel.detectedTextItems)
          .padding(.bottom, 12)

        ControlsView(viewModel: viewModel)
      }
      .padding(.all, 24)
    }
    .onDisappear {
      Task {
        if viewModel.streamingStatus != .stopped {
          await viewModel.stopSession()
        }
      }
    }
  }
}

private struct TextDetectionOverlay: View {
  let items: [DetectedTextItem]
  let imageSize: CGSize
  let containerSize: CGSize

  var body: some View {
    ZStack(alignment: .topLeading) {
      ForEach(items) { item in
        let rect = displayRect(for: item.boundingBox)
        RoundedRectangle(cornerRadius: 4)
          .stroke(.yellow, lineWidth: 2)
          .background(.yellow.opacity(0.12))
          .frame(width: rect.width, height: rect.height)
          .position(x: rect.midX, y: rect.midY)

        Text(item.text)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.black)
          .lineLimit(1)
          .padding(.horizontal, 6)
          .padding(.vertical, 3)
          .background(.yellow)
          .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
          .position(x: rect.midX, y: max(rect.minY - 12, 12))
      }
    }
    .frame(width: containerSize.width, height: containerSize.height)
    .clipped()
    .allowsHitTesting(false)
  }

  private func displayRect(for normalizedRect: CGRect) -> CGRect {
    guard imageSize.width > 0, imageSize.height > 0 else { return .zero }

    let scale = max(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
    let displayedSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    let origin = CGPoint(
      x: (containerSize.width - displayedSize.width) / 2,
      y: (containerSize.height - displayedSize.height) / 2
    )

    return CGRect(
      x: origin.x + normalizedRect.minX * displayedSize.width,
      y: origin.y + (1 - normalizedRect.maxY) * displayedSize.height,
      width: normalizedRect.width * displayedSize.width,
      height: normalizedRect.height * displayedSize.height
    )
  }
}

private struct DetectionStatusView: View {
  var viewModel: StreamSessionViewModel

  var body: some View {
    HStack(spacing: 8) {
      Circle()
        .fill(statusColor)
        .frame(width: 8, height: 8)

      Text(statusText)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.white)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(.black.opacity(0.55))
    .clipShape(Capsule())
  }

  private var statusText: String {
    if !viewModel.isTextDetectionEnabled {
      return "OCR off"
    }
    if viewModel.isDetectingText {
      return "Scanning"
    }
    if viewModel.ocrErrorMessage != nil {
      return "OCR error"
    }
    return "OCR live"
  }

  private var statusColor: Color {
    if !viewModel.isTextDetectionEnabled {
      return .gray
    }
    if viewModel.ocrErrorMessage != nil {
      return .red
    }
    return .green
  }
}

private struct DetectionResultsPanel: View {
  let items: [DetectedTextItem]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Detected text")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(.white.opacity(0.7))

      if items.isEmpty {
        Text("No text detected")
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(.white)
      } else {
        ForEach(items.prefix(3)) { item in
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(item.text)
              .font(.system(size: 18, weight: .semibold))
              .foregroundStyle(.white)
              .lineLimit(1)

            Spacer(minLength: 8)

            Text("\(Int(item.confidence * 100))%")
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(.white.opacity(0.7))
          }
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.black.opacity(0.6))
    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
  }
}

// Extracted controls for clarity
struct ControlsView: View {
  var viewModel: StreamSessionViewModel

  var body: some View {
    // Controls row
    HStack(spacing: 8) {
      CustomButton(
        title: "Stop detection",
        style: .destructive,
        isDisabled: false
      ) {
        Task {
          await viewModel.stopSession()
        }
      }

      CircleButton(
        icon: viewModel.isTextDetectionEnabled ? "text.viewfinder" : "text.badge.xmark",
        text: viewModel.isTextDetectionEnabled ? "OCR" : "Off"
      ) {
        viewModel.setTextDetectionEnabled(!viewModel.isTextDetectionEnabled)
      }
      .accessibilityIdentifier("toggle_text_detection_button")

      CircleButton(
        icon: viewModel.isSpeakingDetectedText ? "speaker.slash.fill" : "speaker.wave.2.fill",
        text: viewModel.isSpeakingDetectedText ? "Stop" : "Read",
        isDisabled: !viewModel.canSpeakDetectedText && !viewModel.isSpeakingDetectedText
      ) {
        viewModel.toggleSpeakingDetectedText()
      }
      .accessibilityIdentifier("read_detected_text_button")
    }
  }
}
