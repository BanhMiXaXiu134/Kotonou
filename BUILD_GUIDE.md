# KotoVN — Build & Setup Guide

Offline-first Japanese–Vietnamese dictionary for **macOS 14+** and **iOS 17+** (SwiftUI, GRDB + FTS5, SwiftData, Vision OCR, AVFoundation TTS, and WidgetKit).

---

## 1. Build the Dictionary Database

The repository already ships with a ready-to-test sample database (`KotoVN/Resources/dictionary.sqlite` and `KotoVNWidgets/Resources/widget_kanji.json`).

To build the **full production dataset** from open-source archives (JMdict, KANJIDIC2, KanjiVG, Tatoeba, plus optional community Vietnamese / Hán Việt overlays):

```bash
cd /Users/BanhMiXaXiu/.gemini/antigravity/scratch/KotoVN

# 1. Fetch and cache raw datasets into Database/raw/
python3 Scripts/fetch_datasets.py

# Optional: include community Vietnamese / Hán Việt overlays
# python3 Scripts/fetch_datasets.py \
#   --hanviet-url "<URL_TO_HANVIET_TSV>" \
#   --vi-vocab-url "<URL_TO_JMDICT_VI_JSON>"

# 2. Build production dictionary.sqlite + KotoVNWidgets/Resources/widget_kanji.json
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
cd /Users/BanhMiXaXiu/.gemini/antigravity/scratch/KotoVN
brew install xcodegen   # if not installed
xcodegen generate
open KotoVN.xcodeproj
```

### Personal Apple Team Signing Note
- Select the **KotoVN** project → **KotoVN** and **KotoVNWidgets** targets → **Signing & Capabilities**, and choose your Apple Personal Team.
- On a **free Apple Personal Team** (which does not support App Groups or CloudKit provisioning):
  1. Remove the **App Groups** capability (`group.com.personal.kotovn`) from both `KotoVN` and `KotoVNWidgets` (or remove `com.apple.security.application-groups` in `project.yml` before running `xcodegen generate`). `WidgetSummaryStore` automatically falls back to `UserDefaults.standard`.
  2. SwiftData defaults to local-only (`cloudKitDatabase: .none` in `UserDataStore.makeContainer`), so bookmarks, notebooks, search history, and SRS flashcards work without CloudKit entitlements.

---

## 3. Run & Test in Xcode

- **macOS (`My Mac`):** Press `Cmd+R`
  - `Cmd+K` focuses search; `Cmd+1..4` switches tabs; `Up`/`Down` moves selection; `Cmd+P` plays TTS; `Cmd+B` bookmarks.
  - `Cmd+Shift+J` toggles the global Menu Bar Quick Lookup popover.
  - `Cmd+,` opens Settings.
- **iOS (`iPhone 16` / iOS 17+ Simulator or Device):** Switch scheme destination and press `Cmd+R`.
- **Unit & Integration Tests:** Press `Cmd+U` to run all 4 suites (`DictionaryDatabaseTests`, `SRSAlgorithmTests`, `UserDataTests`, `KanjiHandwritingRecognizerTests`).
