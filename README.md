# Kotonou (言能)

**Kotonou** is an offline-first multiplatform Japanese–Vietnamese dictionary and study app for **macOS 14+** and **iOS 17+**, built with **SwiftUI**, **GRDB.swift (SQLite + FTS5)**, **SwiftData**, **Vision OCR**, and **WidgetKit**.

## Features
- **Instant Offline Search:** Unified search across Vocabulary, Kanji, Grammar (JLPT N5–N1), and Example Sentences with Romaji-to-Kana conversion, unaccented Vietnamese normalization, and Âm Hán Việt lookup.
- **Inline Kana & Kanji Handwriting:** On-device multi-character stroke recognition (`16`-point trajectory + directional feature engine + Vision fusion) and interactive Kanji stroke-order animation & tracing dojo.
- **Camera Live Text & Voice Search:** Native `AVCaptureSession` + Vision Japanese OCR with interactive word lookup and bilingual `ja-JP` / `vi-VN` speech search.
- **Japanese ↔ Vietnamese Translation & Study Tools:** Sentence translator with interactive word tokenization, Daily Kanji Quiz, Weekly Hanko Stamp Card, JLPT N5–N1 Explorer, Personal Notes, and optional Supabase community meanings sync + `.kotonou` AirDrop export/import.
- **Platform Integration:** macOS `NavigationSplitView` + `MenuBarExtra` (`Cmd+Shift+J`) and iOS Liquid Glass `TabView` + WidgetKit (`KanjiOfTheDayWidget`, `SRSStudyPulseWidget`).

## Build & Test
See [BUILD_GUIDE.md](BUILD_GUIDE.md) for full database and Xcode setup instructions.

```bash
xcodegen generate
xcodebuild -project Kotonou.xcodeproj -scheme Kotonou_macOS -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO test
xcodebuild -project Kotonou.xcodeproj -scheme Kotonou_iOS -destination "generic/platform=iOS Simulator" CODE_SIGNING_ALLOWED=NO build
```
