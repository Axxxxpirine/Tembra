# Tembra

**Be present. Keep the thread.**

Tembra records your meetings and appointments on iPhone and Mac, then transcribes them and tells the voices apart, right on the device. Your sessions stay on your devices and in your own iCloud: there is no account and no server of ours.

<p>
  <img src="screenshots/01-recording.png" width="250" alt="Recording a session">
  <img src="screenshots/02-transcript.png" width="250" alt="Transcript with speakers">
  <img src="screenshots/04-library.png" width="250" alt="Session library">
</p>

- **iPhone**: [App Store](https://apps.apple.com/app/id6839735492), free with a banner ad and a one-time “Remove ads” purchase.
- **Mac**: [download from xprn.dev](https://xprn.dev/en/tembra/mac), notarized, outside the Mac App Store.
- [Privacy policy](https://xprn.dev/en/tembra/privacy) · [Support](https://xprn.dev/en/tembra/support) · [Version française](README.fr.md)

## Features

- **Instant capture**: start and stop from the app, the Action button or Control Center. Pause and resume, interruptions handled, and an unfinished recording is recovered at the next launch.
- **On-device transcription** with Apple’s speech recognition (SpeechAnalyzer), launched only when you ask. Corrections are kept as versions and can be exported as UTF-8 text.
- **Speaker separation** for two to four voices with [FluidAudio](https://github.com/FluidInference/FluidAudio) and the Community-1 model, also on the device. Speakers can be renamed, reassigned and merged.
- **Library**: chronological list, accent- and case-insensitive search, renaming, playback, audio export.
- **iCloud backup and sync** between iPhone and Mac, through the app’s iCloud Drive container: audio deduplicated by SHA-256, versioned metadata, restore without overwriting or duplicates.
- **Face ID / Touch ID lock**, optional, with the preview hidden in the app switcher.
- **Mac companion**: shares the core of the iPhone app, records from the menu bar, and can write a summary with ChatGPT using your own subscription, through the Codex engine bundled with the ChatGPT app for Mac. Tembra checks that this engine is signed by OpenAI, runs it in a separate space with no tools, and asks before each request. The audio is never sent.
- **Languages**: English, French, German, Italian, Spanish, Brazilian and European Portuguese.

## Requirements

- iOS 26 or later on iPhone, macOS 26 or later on Mac.
- To build: Xcode 27. [XcodeGen](https://github.com/yonaskolb/XcodeGen) is only needed after changing `project.yml`; the generated project is included.

## Build

```sh
# iPhone app, simulator, without signing
xcodebuild -project Tembra.xcodeproj -scheme Tembra -sdk iphonesimulator -configuration Debug \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build

# Mac app and its tests (no window opens)
xcodebuild -project Tembra.xcodeproj -scheme TembraMac -destination 'platform=macOS' \
  -derivedDataPath build-mac CODE_SIGNING_ALLOWED=NO test

# Core tests
swift test
```

The bundle identifiers (`ch.joey.tembra…`), the iCloud container and the development team in `project.yml` are those of the published app. To run Tembra on your own devices, replace them with yours, then run `xcodegen generate`.

The Mac tests that use the real engines speak a short French sentence with the system speech synthesizer, transcribe it and separate the voices. The first run downloads Apple’s French model and the Community-1 models (about 25 MB).

## Project layout

| Folder | Contents |
| --- | --- |
| `Tembra/Core` | Sessions, storage, transcripts, speaker separation, iCloud merge, text export |
| `Tembra/Services` | Capture, playback, transcription and diarization engines, iCloud backup, lock |
| `Tembra/UI` | SwiftUI screens shared by iPhone and Mac |
| `Tembra/Monetization` | AdMob banner and “Remove ads” purchase (iPhone only) |
| `TembraMac` | Mac app, menu bar capture, ChatGPT summary through the Codex engine |
| `TembraWidgets`, `Shared` | Control Center / Action button control and capture Live Activity |
| `Packages/TembraFluidAudio` | Thin wrapper around FluidAudio |
| `Tests`, `TembraMacTests`, `IntegrationTests`, `UITests`, `TestSupport` | Unit, Mac, on-device and UI tests |
| `scripts` | App icon, App Store screenshots and export options |

## Licence

Tembra is released under the [MIT licence](LICENSE). Third-party components keep their own licences, listed in [`Tembra/Resources/Licenses/ThirdPartyNotices.txt`](Tembra/Resources/Licenses/ThirdPartyNotices.txt) and shown in the app (Settings → Help → Component Licenses): FluidAudio (Apache 2.0), the Community-1 model (CC BY 4.0) and the Google Mobile Ads and UMP SDKs on iPhone, among others.

ChatGPT is a trademark of OpenAI. Tembra is not affiliated with or endorsed by OpenAI or Apple.
