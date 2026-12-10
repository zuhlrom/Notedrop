# Notedrop — iOS app

Native SwiftUI app that records meetings, transcribes them on-device with [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) or Apple's SpeechAnalyzer, writes a brief with Apple Intelligence, and saves audio + transcript + brief to your iCloud Drive (or just to the device).

## Features

- Microphone capture with background recording (screen lock OK); phone calls pause and auto-resume the recording
- Crash-safe recording: audio is written as CAF while recording, so a meeting survives the app being killed and is recovered on next launch; converted to M4A on stop
- On-device transcription, two engines (Settings → Transcription):
  - **Whisper Large v3 Turbo** via WhisperKit 1.1 (default) — best for Swiss German and mixed-language meetings, automatic language detection, works offline after a one-time download
  - **Apple Speech** (iOS 26+) — Apple's system speech model: no app download, very fast, runs outside the app's memory; needs a fixed language
- The Whisper model downloads in the background **while you record**, with progress, and is cached for offline use
- Long meetings: audio is streamed from disk (bounded memory) and split at silences so windows are decoded in parallel
- Whisper artefacts removed (repeated lines, `[Music]` tags, "Untertitel der Amara.org-Community"-style hallucinations)
- **Apple Intelligence brief** (iOS 26+, Apple Intelligence devices): map-reduce over the transcript with structured output — content, decisions, action items with owners and due dates, next steps, open questions — in the meeting's language, with a specific title. Other devices get a quick extractive brief.
- Quick language picker under the record button (Auto, English, German, Swiss German, Austrian German, Dutch, French, Italian, Spanish)
- "Transcribe Again" / "Regenerate Brief" on any meeting (e.g. after switching model or engine)
- Rendered brief (headings, lists, action-item table)
- iCloud Drive integration — meetings show up in **Files → iCloud Drive → Notedrop**; local-only fallback otherwise
- Share sheet: send transcript / summary / audio anywhere

### What changed in 0.2

| Area | 0.1 | 0.2 |
|---|---|---|
| Whisper model | `base` (≈5 % WER on LibriSpeech) | `large-v3-v20240930_626MB` (≈1.9 %) on supported devices |
| Language auto-detect | Broken — WhisperKit silently decoded every meeting as **English** | Detected from three windows across the recording, then locked |
| Engines | Whisper only | Whisper or Apple SpeechAnalyzer |
| Model download | After you pressed Stop, no progress shown | During the recording, with progress, cached offline |
| Brief | Placeholder heuristic | Apple Intelligence map-reduce (fallback: improved heuristic) |
| Crash during recording | Recording lost (unfinalized M4A) | Recovered on next launch |

Meetings recorded with 0.1 in a non-English language were affected by the auto-detect bug — open them and use **↻ → Transcribe Again**.

## Requirements

- macOS 14+ with **Xcode 16+**
- An iPhone running **iOS 17 or later** (iOS 18+ recommended). The Apple Neural Engine is used for Whisper inference, so any iPhone with an A14 chip (iPhone 12) or newer works well.
- An Apple Developer account — the **free** one is fine for installing on your own device for 7 days at a time. A paid account ($99/yr) gives unlimited install + TestFlight.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) for generating the Xcode project from the YAML config.

## Setup

```bash
# 1. Install XcodeGen (once)
brew install xcodegen

# 2. Edit the CHANGE-ME lines in ios/project.yml:
#    - bundleIdPrefix:    your reverse-DNS (e.g. com.yourname)
#    - DEVELOPMENT_TEAM:  your 10-char Apple Developer team ID
#                         (Xcode → Settings → Accounts → Manage Certificates,
#                          or copy from any existing project)
#    - PRODUCT_BUNDLE_IDENTIFIER: com.yourname.Notedrop

# 3. Generate the Xcode project
cd ios
xcodegen

# 4. Open it
open Notedrop.xcodeproj

# 5. Plug in your iPhone, select it as the run target, press ⌘R
```

The first build pulls WhisperKit via SwiftPM. When you start your first recording, the app downloads the selected Whisper model in the background (~626 MB for the default Large v3 Turbo). Progress shows under the record button and in Settings, where you can also download it ahead of time.

## Choosing a transcription engine and model

Everything is in the in-app **Settings** (gear icon). The default model is the largest one WhisperKit supports on the device.

| Option | Size | Best for |
|---|---|---|
| Whisper **Large v3 Turbo** (`large-v3-v20240930_626MB`) | 626 MB | **Default.** Best multilingual accuracy, Swiss German, mixed-language meetings. Argmax's recommended iOS model. |
| Whisper Small | 480 MB | Older devices, clear speech |
| Whisper Base | 150 MB | Fastest, lowest accuracy |
| Apple Speech (iOS 26+) | system asset | Fast, no app download, strong on English and clean German. Needs a fixed language (no auto-detect). |

For reference, independent 2026 benchmarks (LibriSpeech test-clean WER): Whisper base 5.0 %, small 3.3 %, large-v3-turbo 1.9 %, Apple SpeechAnalyzer 1.8 %, Parakeet TDT v3 2.2 %. NVIDIA Parakeet (via FluidAudio) is the strongest on conversational English but has no Swiss German support, so it isn't bundled.

## File layout

```
ios/
├── README.md
├── project.yml              ← XcodeGen config (edit before first run)
├── AppStore/                ← Submission assets (icon, copy, privacy policy)
└── Notedrop/
    ├── Info.plist           ← generated by XcodeGen
    ├── Notedrop.entitlements
    ├── App/
    │   └── NotedropApp.swift
    ├── Views/
    │   ├── ContentView.swift
    │   ├── WelcomeView.swift
    │   ├── RecordingView.swift
    │   ├── MeetingListView.swift
    │   ├── MeetingDetailView.swift
    │   ├── SettingsView.swift
    │   └── MarkdownView.swift
    ├── Services/
    │   ├── AudioRecorder.swift          ← crash-safe CAF recording, interruptions
    │   ├── TranscriptionService.swift   ← WhisperKit engine + model cache
    │   ├── AppleSpeechEngine.swift      ← SpeechAnalyzer engine (iOS 26)
    │   ├── SummarizationService.swift   ← Apple Intelligence / extractive brief
    │   ├── MeetingProcessor.swift       ← transcribe → summarize pipeline
    │   ├── AppSettings.swift
    │   └── MeetingStore.swift           ← iCloud-aware persistence + recovery
    ├── Models/
    │   ├── Meeting.swift
    │   └── MeetingLanguage.swift        ← languages, headings, fillers
    └── Assets.xcassets/
```

## On-device privacy

All audio is captured, transcribed, summarized and stored on your iPhone. Nothing is sent to any external server. If you have iCloud Drive enabled and have signed into the same Apple ID on multiple devices, your meeting folders sync via Apple's end-to-end-encrypted CloudKit container — nobody else can read them.

## Publishing to the App Store

Everything you need to submit is in [`AppStore/`](AppStore/):

| File | Use |
|---|---|
| `AppName.md` | App name candidates with rationale; how to check availability |
| `StoreCopy.md` | Subtitle, promotional text, description, keywords, category, App Privacy answers, export-compliance flag |
| `PrivacyPolicy.md` | Ready-to-host privacy policy (fill in your name + email) |
| `Screenshots.md` | What screens to capture, sizes, framing tips, checklist |
| `icon-1024.png` | 1024×1024 master icon (also installed in `Assets.xcassets/AppIcon.appiconset/`) |

Submission flow:

1. Enroll in the **Apple Developer Program** ($99/yr).
2. Register your bundle ID and create an app record in **App Store Connect**.
3. Host `AppStore/PrivacyPolicy.md` somewhere public (GitHub Pages, Notion, or Carrd) and paste the URL into App Store Connect.
4. Take screenshots from a real iPhone or the iPhone 16 Pro Max simulator (see `AppStore/Screenshots.md`).
5. In Xcode: `Product → Archive`, then **Distribute App → App Store Connect → Upload**.
6. Add yourself as an internal **TestFlight** tester to smoke-test on your phone.
7. In App Store Connect → App Store: attach the build, fill in the copy from `AppStore/StoreCopy.md`, and **Submit for Review**. Review usually takes 24–48 hours.

## Known iOS limitations

- iOS sandboxes audio at the OS level — **the app cannot record other apps' audio** (e.g. the Teams call audio coming out of your phone speaker). It can only record what comes in through the microphone. For online-meeting capture, the Mac/web version of this project is still the way to go.
- Background recording continues for as long as the OS permits. iOS may suspend a background app under heavy memory pressure; if that happens the audio captured so far is recovered on next launch.
- Keep the app in the foreground while it transcribes and writes the brief (the screen is kept awake automatically): iOS restricts Neural Engine work and Apple Intelligence requests for background apps.
