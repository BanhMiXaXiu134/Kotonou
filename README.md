<p align="center">
  <img src="Kotonou/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Kotonou App Icon" width="128" height="128" />
</p>

<h1 align="center">Kotonou (言能) — v1.1</h1>

<p align="center">
  Offline-first multiplatform Japanese–Vietnamese dictionary & study studio for <strong>macOS 14+</strong> and <strong>iOS 17+</strong> (with native <strong>Liquid Glass</strong> on iOS 26 / macOS 26 Tahoe), built with <strong>SwiftUI</strong>, <strong>GRDB.swift (SQLite + FTS5)</strong>, <strong>SwiftData</strong>, <strong>Core Text</strong>, <strong>Vision</strong>, <strong>Speech</strong>, and <strong>WidgetKit</strong>.
</p>

---

## What's New in v1.1

- **Book-Grade Core Text Furigana (`CTRubyAnnotation`):** Rebuilt `FuriganaText` with native `CTRubyAnnotation` baseline alignment, UTF-16 wrapped-line hit-testing, consistent word highlighting across furigana toggles, offline `CFStringTokenizer` morphological reading fallback, and a single section-level `ふりがな` toggle on example cards.
- **Multi-Engine AI Translation Picker & Inline Example Translation:** Choose between free unlimited engines (**Apple Intelligence** on-device, **Google Translate**, **Apple Offline**) and Google AI Studio models (**Gemini 3.5 Flash-Lite**, **Gemini 3.8 Flash**, **Gemma 4**) with per-engine disk caching, inline `"Dịch sang tiếng Việt"` / `"Dịch tất cả"` for English examples, and instant `"Dịch lại"` grammar cache upgrades.
- **Pure Japanese ("Khám phá") Identity & Daily Kanji Streak:** Added a deterministic **Daily Kanji Card** (`DailyKanjiStore`) with midnight rollover and streak tracking, **Bộ thủ** radical filtering in Kanji explorer, and optional `N5–N1` JLPT badges (off by default).
- **Overhauled Kanji Writing Practice & Handwriting Engine:** Collision-resolved `StrokeNumberLayout`, **Guided** & **Free** (`Tự viết không mẫu`) writing modes with accuracy grading (`KanjiStrokeEvaluator`), serialized `HandwritingRecognitionEngine` actor with `16`-point trajectory + aspect-preserving normalization + Hungarian bipartite matching, and a **Bộ thủ** quick-picker in handwriting modal.
- **Zero-Lag Bilingual Voice Search (`SpeechRecognitionController`):** Persistent `AVAudioEngine` input tap enabling instant `ja-JP` ↔ `vi-VN` switching, Apple OS 26+ `SpeechAnalyzer` (`SpeechTranscriber` / `DictationTranscriber`) streaming with `SFSpeechRecognizer` fallback, and isolated `VoiceMeteringStore` waveform updates.
- **Safari-Style Liquid Glass Search & Calligraphic Launch Morph:** Unified `AdaptiveGlassContainer` search bar + `clock.arrow.circlepath` ↔ `xmark` orb morph, lazy `List` native swipe actions on full-screen Search History, adaptive `LaunchBackground` zero-flash launch screen, and single-copy `matchedGeometryEffect` emblem transition.

## Build & Test

See [BUILD_GUIDE.md](BUILD_GUIDE.md) for full database and Xcode setup instructions.

```bash
xcodegen generate
xcodebuild -project Kotonou.xcodeproj -scheme Kotonou_macOS -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO test
xcodebuild -project Kotonou.xcodeproj -scheme Kotonou_iOS -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build
```

Verified on **Kotonou v1.1**: **91/91 unit tests** passing across **17 suites** (`Kotonou_macOS`) and clean `Kotonou_iOS` Simulator build (`0` errors).
