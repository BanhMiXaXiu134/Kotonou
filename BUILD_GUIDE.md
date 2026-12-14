# Kotonou (言能) — Build & Setup Guide

Offline-first Japanese–Vietnamese dictionary & study companion for **macOS 14+** and **iOS 17+** (SwiftUI, GRDB + FTS5, SwiftData, Vision OCR, AVFoundation TTS, and WidgetKit).

---

## 1. Build the Dictionary Database

The repository ships with a bundled database (`Kotonou/Resources/dictionary.sqlite` and `KotonouWidgets/Resources/widget_kanji.json`).

To rebuild the **full production dataset** from open-source archives (JMdict, KANJIDIC2, KanjiVG, Tatoeba, plus community Vietnamese / Hán-Việt overlays):

```bash
# 1. Fetch and cache raw datasets into Database/raw/
python3 Scripts/fetch_datasets.py

# Optional: include custom Vietnamese / Hán Việt overlays
# python3 Scripts/fetch_datasets.py \
#   --hanviet-url "<URL_TO_HANVIET_TSV>" \
#   --vi-vocab-url "<URL_TO_JMDICT_VI_JSON>"

# 2. Build production dictionary.sqlite + KotonouWidgets/Resources/widget_kanji.json
python3 Scripts/build_dictionary.py --mode full --benchmark
```

To regenerate the **sample database** or **app icon** at any time:

```bash
python3 Scripts/build_dictionary.py --mode sample --benchmark
python3 Scripts/generate_app_icon.py
```

---

## 2. Generate & Open the Xcode Project

Requires **Xcode 16+** and **XcodeGen**:

```bash
brew install xcodegen   # if not installed
xcodegen generate
open Kotonou.xcodeproj
```

### Personal Apple Team Signing Note
- Select the **Kotonou** project → **Kotonou** and **KotonouWidgets** targets → **Signing & Capabilities**, and choose your Apple Personal Team.
- On a **free Apple Personal Team** (which does not support App Groups or CloudKit provisioning):
  1. App Groups are omitted from the default target entitlements (`WidgetSummaryStore` automatically uses `UserDefaults(suiteName: "group.com.personal.kotonou") ?? .standard`).
  2. SwiftData defaults to local-only (`cloudKitDatabase: .none` in `UserDataStore.makeContainer`), so bookmarks, notebooks, search history, and translations work without CloudKit entitlements.

---

## 3. Run & Test in Xcode

- **macOS (`Kotonou_macOS`):** Press `Cmd+R`
  - `Cmd+K` focuses search; `Cmd+1..5` switches tabs; `Up`/`Down` moves selection; `Cmd+P` plays TTS; `Cmd+B` bookmarks.
  - `Cmd+Shift+J` toggles the global Menu Bar Quick Lookup popover.
  - `Cmd+,` opens Settings.
- **iOS (`Kotonou_iOS`):** Switch scheme destination to an iPhone simulator or device and press `Cmd+R`.
- **Unit & Integration Tests:** Press `Cmd+U` (or run `xcodebuild -project Kotonou.xcodeproj -scheme Kotonou_macOS -destination "platform=macOS" CODE_SIGNING_ALLOWED=NO test`).
