<p align="center">
  <img src="Kotonou/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="Kotonou App Icon" width="128" height="128" />
</p>

<h1 align="center">Kotonou (言能) — v1.2</h1>

<p align="center">
  Native <strong>iOS 26+ / iOS 27</strong> offline-first Japanese–Vietnamese dictionary & study studio with <strong>Liquid Glass</strong>, built with <strong>SwiftUI</strong>, <strong>GRDB.swift (SQLite + FTS5)</strong>, <strong>SwiftData</strong>, <strong>Core Text</strong>, <strong>Vision</strong>, <strong>PencilKit</strong>, <strong>Speech</strong>, <strong>ActivityKit</strong>, and <strong>WidgetKit</strong>.
</p>

<p align="center">
  <sub><em>macOS target retired after v1.1 in favor of the upcoming <strong>v1.3 offline PC web app</strong> and <strong>native English iOS support</strong>.</em></sub>
</p>

---

## Screenshots (v1.2 · iPhone 18 Pro · iOS 27.2)

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/screenshots/v1.2/01-home-search.png" width="260" alt="Home Dashboard & Liquid Glass Tab Bar" /><br />
      <sub><strong>Home Dashboard</strong> — Daily Kanji quiz, study streak & Liquid Glass 4-tab chrome</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/v1.2/02-vocab-furigana.png" width="260" alt="Vocab Detail with Unbroken Core Text Furigana" /><br />
      <sub><strong>Vocab &amp; Furigana</strong> — Unbroken single-run <code>売春宿</code> (ばいしゅんやど) &amp; multi-register examples</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/v1.2/03-verb-conjugation-studio.png" width="260" alt="Anchored-Stem Verb Conjugation Studio" /><br />
      <sub><strong>Verb Conjugation Studio</strong> — Anchored stem (<code>書</code>), morphing ending (<code>かない</code>) &amp; Godan shift (<code>く → か</code>)</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/screenshots/v1.2/04-grammar-detail.png" width="260" alt="Enriched Vietnamese Grammar Detail" /><br />
      <sub><strong>Grammar v4 Detail</strong> — <code>〜じゃん</code> with nuance notes, related pattern pills &amp; furigana examples</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/v1.2/05-handwriting-canvas.png" width="260" alt="Dual Handwriting Canvas with Live Candidates" /><br />
      <sub><strong>Handwriting Canvas</strong> — Spacious <code>田</code>-grid sheet with dual Custom + PencilKit candidate blending</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/v1.2/06-translate-or-island.png" width="260" alt="Multi-Engine AI Translation Picker" /><br />
      <sub><strong>Multi-Engine AI Translate</strong> — Apple Intelligence, Google, Apple Offline &amp; discovered Gemini models</sub>
    </td>
  </tr>
</table>

---

## What's New in v1.2

- **Dictionary v4 (`schema_version = 4`, Git LFS tracked):**
  - **219,491** vocabulary entries (**90,647** Vietnamese-glossed)
  - **13,108** Kanji entries (**6,417** with KanjiVG vector stroke paths)
  - **558** grammar patterns (**257** rich Vietnamese entries with `nuance_vi`, `related_patterns`, and `register_tag`)
  - **85,518** example sentences (**100%** with precomputed `jp_furigana_json` ruby segments)
- **Anchored-Stem Verb Conjugation Studio (`VerbConjugationStudioView`):** Interactive quick-switcher pills across 13 forms keeping `stem` steady while morphing `ending`, synchronized reading endings, and Godan shift indicators (`く → か`, `く → っ`, etc.).
- **11.5× Faster Dual Handwriting Recognition:** Serialized `HandwritingRecognitionEngine` blending on-device **PencilKit** recognition with Kotonou's geometric matcher inside a spacious `.large` `田`-grid canvas, plus a **Bộ thủ** radical quick-picker.
- **Self-Healing Multi-Engine AI Translation:** Live Google AI Studio model discovery (`GeminiModelCatalogService`), `x-goog-api-key` header transport, capability-profile downgrades, concise offline vocab gloss prompts (`AppleFoundationTranslationClient`), and strict opt-in auto-translation (`autoTranslateEnglishEntries = false`, `allowGemini = false` on automatic calls).
- **Unbroken Core Text Furigana:** Native `CTRubyAnnotation` single-run rendering with exact wrapped-line hit-testing and clean multi-register examples.
- **Live Lens Camera OCR & Bilingual Voice Search:** Throttled off-main-actor Vision `.fast` live preview with `.accurate` frozen crop OCR, `ImageIO` downsampling (`≤ 2048px`) to prevent 48MP RAM spikes, and streaming `ja-JP` ↔ `vi-VN` voice recognition.
- **Dynamic Island Study Pin & Calm Study Notifications:** Single active `KotonouStudyPinLiveActivity` deep-linking via `kotonou://study/vocab|kanji|grammar/<id>` alongside opt-in daytime study reminders (`1–3/day`, 60-ID dedupe).
- **Paper & Ink Unveil + 60Hz Motion Tuning:** Adaptive `MotionTokens` spring calibration across 120Hz ProMotion and 60Hz / Low Power Mode displays.
- **Pre-Release Hardening (Milestone 5):** 100% outbound networking via `SecureNetworkSession`, `PrivacyInfo.xcprivacy` manifests for app & widget targets, bounded LRU/byte translation & TTS caches, read-only SQLite memory tuning, strict deep-link & FTS5 input validation, and **0 warnings** in `Release`.

---

## Build & Test

Requires **Xcode 16+** (verified on **Xcode / iOS 27.2 Simulator**), **XcodeGen**, and **Git LFS**. See [BUILD_GUIDE.md](BUILD_GUIDE.md) for signing and dataset rebuild details.

```bash
git lfs pull
xcodegen generate
xcodebuild -project Kotonou.xcodeproj -scheme Kotonou_iOS -destination "platform=iOS Simulator,name=iPhone 18 Pro" CODE_SIGNING_ALLOWED=NO test
```

Verified on **Kotonou v1.2**: **122/122 unit tests** passing across **23 suites** (`Kotonou_iOS`, iPhone 18 Pro · iOS 27.2) and clean `Release` build (**0 errors, 0 warnings**).

---

## License & Dataset Attribution

Kotonou's dictionary database combines open-source linguistic datasets including **JMdict_e** & **KANJIDIC2** (EDRDG, CC BY-SA 4.0), **KanjiVG** (CC BY-SA 3.0), **Tatoeba** (CC BY 2.0 FR), **Unihan** (Unicode License v3), **KanjiDictVN**, **vimitan/tu-dien-nhat-viet-yomitan**, **meiiie/hoc-tieng-nhat**, and **OpenJLPT**, powered by **GRDB.swift** (MIT). See [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) for full credits and share-alike notices.
