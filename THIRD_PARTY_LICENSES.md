# Third-Party Datasets & Library Licenses

Kotonou (言能) bundles a compiled offline SQLite dictionary (`Kotonou/Resources/dictionary.sqlite`) built from open-source Japanese and Vietnamese linguistic datasets, plus Swift libraries. All upstream copyrights and license terms remain with their respective authors and organizations.

---

## Dictionary & Linguistic Datasets

| Dataset | Source / Maintainer | License | Usage in Kotonou |
|---|---|---|---|
| **JMdict (`JMdict_e`)** | [Electronic Dictionary Research and Development Group (EDRDG)](https://www.edrdg.org/jmdict/j_jmdict.html) | [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) | Japanese vocabulary headwords, kana readings, POS tags, frequency metadata, and fallback English glosses. |
| **KANJIDIC2** | [EDRDG](https://www.edrdg.org/wiki/index.php/KANJIDIC_Project) | [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) | Kanji entries, stroke counts, radicals, JLPT/grade levels, frequency ranks, Onyomi and Kunyomi readings. |
| **KanjiVG** | [Ulrich Apel / KanjiVG](https://github.com/KanjiVG/kanjivg) | [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/) | Vector stroke-order SVG paths used for Kanji animation, writing practice grading, and geometric handwriting recognition. |
| **Tatoeba** (`jpn`, `vie`, `eng` & links) | [Tatoeba Project](https://tatoeba.org/) | [CC BY 2.0 FR](https://creativecommons.org/licenses/by/2.0/fr/) | Bilingual Japanese–Vietnamese (and fallback English) example sentences with precomputed furigana segments. |
| **Unihan Database (`kVietnamese`)** | [Unicode Consortium](https://www.unicode.org/charts/unihan.html) | [Unicode License v3](https://www.unicode.org/license.html) | Vietnamese Hán-Việt readings for Kanji characters. |
| **KanjiDictVN** | [trungnt2910/KanjiDictVN](https://github.com/trungnt2910/KanjiDictVN) | Community open-source (see upstream repo) | Vietnamese Kanji meanings and Hán-Việt reading overlays. |
| **Japanese–Vietnamese Yomitan Dictionaries** (`hoang8f_jdict`, `javidic`) | [vimitan/tu-dien-nhat-viet-yomitan](https://github.com/vimitan/tu-dien-nhat-viet-yomitan) | Community open-source (see upstream repo) | Vietnamese vocabulary definitions and usage glosses. |
| **JLPT N5–N1 Vietnamese Vocab** | [meiiie/hoc-tieng-nhat](https://github.com/meiiie/hoc-tieng-nhat) | Community open-source (see upstream repo) | JLPT level classification and Vietnamese vocabulary gloss overlays. |
| **OpenJLPT** | [evanclan/OpenJLPT](https://github.com/evanclan/OpenJLPT) | Community open-source (see upstream repo) | Base JLPT grammar patterns, formation rules, and level metadata (enriched with curated Vietnamese explanations and nuance notes). |

> **Share-Alike Notice:** Compiled dictionary data derived from **JMdict_e** / **KANJIDIC2** (CC BY-SA 4.0) and **KanjiVG** (CC BY-SA 3.0) inherits the respective Creative Commons Share-Alike terms. Example sentences sourced from **Tatoeba** are attributed to Tatoeba contributors under CC BY 2.0 FR.

---

## Swift Package Dependencies

| Library | Author | License | Usage |
|---|---|---|---|
| **GRDB.swift** (`7.x`) | [Gwendal Roué](https://github.com/groue/GRDB.swift) | [MIT License](https://github.com/groue/GRDB.swift/blob/master/LICENSE) | Read-only SQLite + FTS5 query engine for `dictionary.sqlite`. |

---

## Fonts & System Frameworks

- **Hiragino Mincho ProN** and **SF Pro / SF Rounded** are provided by Apple operating systems at runtime (not redistributed in this repository).
- **Apple FoundationModels**, **Translation**, **Vision**, **PencilKit**, **Speech**, **SwiftData**, **ActivityKit**, and **WidgetKit** are system frameworks linked dynamically on iOS.
