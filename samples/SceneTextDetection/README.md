# Scene Text Detection App

A sample iOS application demonstrating scene text detection with the Meta Wearables Device Access Toolkit. The app streams camera frames from Meta AI glasses, runs on-device OCR with Apple's Vision framework, and overlays detected text on the live phone preview.

## Features

- Connect to Meta AI glasses
- Stream camera feed from the device
- Detect text in the camera scene with `VNRecognizeTextRequest`
- Highlight recognized text with live bounding boxes
- Show a transient list of recognized strings and confidence values
- Toggle OCR while keeping the camera stream active
- Read the current OCR result aloud with on-device text-to-speech
- Open firmware and glasses app update flows when required

## Prerequisites

- iOS 17.0+
- Xcode 14.0+
- Swift 5.0+
- Meta Wearables Device Access Toolkit (included as a dependency)
- A Meta AI glasses device for testing (optional for development)

## Building the app

### Using Xcode

1. Clone this repository
1. Open the project in Xcode
1. Select your target device
1. Click the "Build" button or press `Cmd+B` to build the project
1. To run the app, click the "Run" button (▶️) or press `Cmd+R`

## Running the app

1. Turn 'Developer Mode' on in the Meta AI app.
1. Launch the app.
1. Press the "Connect" button to complete app registration.
1. Once connected, tap "Start detection" to start the glasses camera stream.
1. Use the on-screen controls to:
   - Stop detection
   - Toggle OCR on and off
   - Read the current detected text aloud
   - Review detected text in the results panel
   - Disconnect from the device
1. If a firmware update is required, tap "Update firmware" from the connection screen.
1. If session start reports that the app on the glasses is outdated, tap "Update app on glasses" from the connection screen.

## Architecture

- `DeviceSessionManager` owns DAT device session lifecycle and availability monitoring.
- `StreamSessionViewModel` owns camera streaming state and sends eligible frames to the OCR pipeline.
- `VisionSceneTextRecognizer` runs Vision text recognition off the UI update path.
- `AVFoundationSceneTextSpeaker` wraps `AVSpeechSynthesizer` so the sample can speak recognized text without sending OCR results off device.
- `DetectedTextItem` and `SceneTextDetectionResult` model OCR output for the iPhone UI and future Display output hooks.
- `StreamView` renders the live frame, maps normalized Vision bounding boxes onto the aspect-fill preview, and shows transient OCR results.

## Troubleshooting

For issues related to the Meta Wearables Device Access Toolkit, please refer to the [developer documentation](https://wearables.developer.meta.com/docs/develop/) or visit our [discussions forum](https://github.com/facebook/meta-wearables-dat-ios/discussions)

## License

This source code is licensed under the license found in the LICENSE file in the root directory of this source tree.
