-- ============================================================================
-- KotoVN Read-Only Dictionary Schema (SQLite 3.43+ / FTS5 unicode61 & trigram)
-- Target: macOS 14+ & iOS 17+ (GRDB.swift Read-Only Bundle Database)
-- ============================================================================

PRAGMA foreign_keys = ON;
PRAGMA encoding = 'UTF-8';
PRAGMA page_size = 4096;

-- ----------------------------------------------------------------------------
-- 1. Metadata
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS metadata (
    key   TEXT PRIMARY KEY NOT NULL,
    value TEXT NOT NULL
);

-- ----------------------------------------------------------------------------
-- 2. Vocabulary (JMdict + Vietnamese glosses)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS vocab (
    id                 INTEGER PRIMARY KEY,         -- JMdict ent_seq or deterministic ID
    headword           TEXT NOT NULL,               -- Primary display form (e.g., "日本語", "食べる", "ありがとう")
    reading            TEXT NOT NULL,               -- Primary kana reading (e.g., "にほんご", "たべる")
    furigana_json      TEXT NOT NULL DEFAULT '[]',  -- JSON array: [{"t":"日","r":"に"},{"t":"本","r":"ほん"},{"t":"語","r":"ご"}]
    alt_forms          TEXT NOT NULL DEFAULT '[]',  -- JSON array of alternative kanji/kana forms
    romaji             TEXT NOT NULL,               -- Hepburn romaji (e.g., "nihongo")
    jlpt_level         INTEGER CHECK (jlpt_level BETWEEN 1 AND 5), -- 5=N5 .. 1=N1, NULL if unranked
    is_common          INTEGER NOT NULL DEFAULT 0,  -- 1 if common word (ichi1/news1/spec1)
    frequency_rank     INTEGER,                     -- Lower = more frequent; NULL if unranked
    pos_tags           TEXT NOT NULL DEFAULT '[]',  -- JSON array of POS tags
    primary_gloss_vi   TEXT NOT NULL,               -- Short 1-line gloss for fast autocomplete rows
    meanings_vi        TEXT NOT NULL,               -- All Vietnamese meanings joined for FTS
    meanings_vi_ascii  TEXT NOT NULL,               -- Diacritic-stripped Vietnamese meanings (e.g., "tieng nhat")
    han_viet           TEXT NOT NULL DEFAULT '',    -- Compound Hán-Việt reading (e.g., "ỦY VIÊN HỘI", "NHÂN NHÂN")
    han_viet_ascii     TEXT NOT NULL DEFAULT '',    -- Diacritic-stripped Hán-Việt for FTS (e.g., "uy vien hoi")
    senses_json        TEXT NOT NULL DEFAULT '[]'   -- Structured senses: [{"pos":["n"],"gloss_vi":["..."],"notes":"..."}]
);

-- B-tree indexes for instant prefix lookups & ranked sorting
CREATE INDEX IF NOT EXISTS idx_vocab_headword       ON vocab(headword);
CREATE INDEX IF NOT EXISTS idx_vocab_reading        ON vocab(reading);
CREATE INDEX IF NOT EXISTS idx_vocab_romaji         ON vocab(romaji);
CREATE INDEX IF NOT EXISTS idx_vocab_han_viet_ascii ON vocab(han_viet_ascii);
CREATE INDEX IF NOT EXISTS idx_vocab_jlpt           ON vocab(jlpt_level, is_common DESC, frequency_rank ASC);
CREATE INDEX IF NOT EXISTS idx_vocab_common         ON vocab(is_common DESC, frequency_rank ASC);

-- FTS5 (unicode61): Vietnamese (with/without diacritics), Hán-Việt, Romaji, space-separated tokens
CREATE VIRTUAL TABLE IF NOT EXISTS vocab_fts USING fts5(
    headword,
    reading,
    alt_forms,
    romaji,
    han_viet,
    han_viet_ascii,
    meanings_vi,
    meanings_vi_ascii,
    content='vocab',
    content_rowid='id',
    tokenize='unicode61'
);

-- FTS5 (trigram): Substring matching inside unspaced Japanese Kanji/Kana (3+ chars)
CREATE VIRTUAL TABLE IF NOT EXISTS vocab_trigram_fts USING fts5(
    headword,
    reading,
    alt_forms,
    content='vocab',
    content_rowid='id',
    tokenize='trigram'
);

-- Sync triggers for vocab FTS5 tables
CREATE TRIGGER IF NOT EXISTS vocab_ai AFTER INSERT ON vocab BEGIN
    INSERT INTO vocab_fts(rowid, headword, reading, alt_forms, romaji, han_viet, han_viet_ascii, meanings_vi, meanings_vi_ascii)
    VALUES (new.id, new.headword, new.reading, new.alt_forms, new.romaji, new.han_viet, new.han_viet_ascii, new.meanings_vi, new.meanings_vi_ascii);
    INSERT INTO vocab_trigram_fts(rowid, headword, reading, alt_forms)
    VALUES (new.id, new.headword, new.reading, new.alt_forms);
END;

CREATE TRIGGER IF NOT EXISTS vocab_ad AFTER DELETE ON vocab BEGIN
    INSERT INTO vocab_fts(vocab_fts, rowid, headword, reading, alt_forms, romaji, han_viet, han_viet_ascii, meanings_vi, meanings_vi_ascii)
    VALUES ('delete', old.id, old.headword, old.reading, old.alt_forms, old.romaji, old.han_viet, old.han_viet_ascii, old.meanings_vi, old.meanings_vi_ascii);
    INSERT INTO vocab_trigram_fts(vocab_trigram_fts, rowid, headword, reading, alt_forms)
    VALUES ('delete', old.id, old.headword, old.reading, old.alt_forms);
END;

CREATE TRIGGER IF NOT EXISTS vocab_au AFTER UPDATE ON vocab BEGIN
    INSERT INTO vocab_fts(vocab_fts, rowid, headword, reading, alt_forms, romaji, han_viet, han_viet_ascii, meanings_vi, meanings_vi_ascii)
    VALUES ('delete', old.id, old.headword, old.reading, old.alt_forms, old.romaji, old.han_viet, old.han_viet_ascii, old.meanings_vi, old.meanings_vi_ascii);
    INSERT INTO vocab_trigram_fts(vocab_trigram_fts, rowid, headword, reading, alt_forms)
    VALUES ('delete', old.id, old.headword, old.reading, old.alt_forms);
    INSERT INTO vocab_fts(rowid, headword, reading, alt_forms, romaji, han_viet, han_viet_ascii, meanings_vi, meanings_vi_ascii)
    VALUES (new.id, new.headword, new.reading, new.alt_forms, new.romaji, new.han_viet, new.han_viet_ascii, new.meanings_vi, new.meanings_vi_ascii);
    INSERT INTO vocab_trigram_fts(rowid, headword, reading, alt_forms)
    VALUES (new.id, new.headword, new.reading, new.alt_forms);
END;

-- ----------------------------------------------------------------------------
-- 3. Kanji (KANJIDIC2 + Sino-Vietnamese / Hán Việt + KanjiVG Stroke Paths)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS kanji (
    id                 INTEGER PRIMARY KEY AUTOINCREMENT,
    literal            TEXT NOT NULL UNIQUE,        -- Single Kanji character (e.g., "学")
    han_viet           TEXT NOT NULL,               -- Single primary Sino-Vietnamese reading, e.g., "HỌC"
    han_viet_ascii     TEXT NOT NULL,               -- ASCII primary Hán Việt, e.g., "hoc"
    han_viet_alt       TEXT NOT NULL DEFAULT '',    -- Secondary/alternate readings, e.g., "CỐI"
    han_viet_alt_ascii TEXT NOT NULL DEFAULT '',    -- ASCII secondary readings for FTS search
    onyomi             TEXT NOT NULL DEFAULT '[]',  -- JSON array of Katakana strings
    kunyomi            TEXT NOT NULL DEFAULT '[]',  -- JSON array of Hiragana strings
    onyomi_romaji      TEXT NOT NULL DEFAULT '',    -- Space-separated romaji for search
    kunyomi_romaji     TEXT NOT NULL DEFAULT '',    -- Space-separated romaji for search
    meaning_vi         TEXT NOT NULL,               -- Clean Vietnamese meaning summary (no [...] prefixes)
    meaning_vi_ascii   TEXT NOT NULL,               -- Diacritic-stripped Vietnamese meaning
    radical_number     INTEGER,                     -- Kangxi radical number (1..214)
    radical_char       TEXT,                        -- Radical glyph
    stroke_count       INTEGER NOT NULL,
    jlpt_level         INTEGER CHECK (jlpt_level BETWEEN 1 AND 5),
    grade              INTEGER,                     -- School grade (1..8)
    frequency_rank     INTEGER,
    stroke_paths_json  TEXT NOT NULL DEFAULT '[]',  -- JSON array of SVG path 'd' strings (KanjiVG 109x109 viewBox)
    components_json    TEXT NOT NULL DEFAULT '[]'   -- JSON array of radical/sub-component glyphs
);

CREATE INDEX IF NOT EXISTS idx_kanji_literal        ON kanji(literal);
CREATE INDEX IF NOT EXISTS idx_kanji_han_viet_ascii ON kanji(han_viet_ascii);
CREATE INDEX IF NOT EXISTS idx_kanji_jlpt_strokes   ON kanji(jlpt_level, stroke_count);
CREATE INDEX IF NOT EXISTS idx_kanji_strokes        ON kanji(stroke_count);

CREATE VIRTUAL TABLE IF NOT EXISTS kanji_fts USING fts5(
    literal,
    han_viet,
    han_viet_ascii,
    han_viet_alt,
    han_viet_alt_ascii,
    onyomi,
    kunyomi,
    onyomi_romaji,
    kunyomi_romaji,
    meaning_vi,
    meaning_vi_ascii,
    content='kanji',
    content_rowid='id',
    tokenize='unicode61'
);

CREATE TRIGGER IF NOT EXISTS kanji_ai AFTER INSERT ON kanji BEGIN
    INSERT INTO kanji_fts(rowid, literal, han_viet, han_viet_ascii, han_viet_alt, han_viet_alt_ascii, onyomi, kunyomi, onyomi_romaji, kunyomi_romaji, meaning_vi, meaning_vi_ascii)
    VALUES (new.id, new.literal, new.han_viet, new.han_viet_ascii, new.han_viet_alt, new.han_viet_alt_ascii, new.onyomi, new.kunyomi, new.onyomi_romaji, new.kunyomi_romaji, new.meaning_vi, new.meaning_vi_ascii);
END;

CREATE TRIGGER IF NOT EXISTS kanji_ad AFTER DELETE ON kanji BEGIN
    INSERT INTO kanji_fts(kanji_fts, rowid, literal, han_viet, han_viet_ascii, han_viet_alt, han_viet_alt_ascii, onyomi, kunyomi, onyomi_romaji, kunyomi_romaji, meaning_vi, meaning_vi_ascii)
    VALUES ('delete', old.id, old.literal, old.han_viet, old.han_viet_ascii, old.han_viet_alt, old.han_viet_alt_ascii, old.onyomi, old.kunyomi, old.onyomi_romaji, old.kunyomi_romaji, old.meaning_vi, old.meaning_vi_ascii);
END;

CREATE TRIGGER IF NOT EXISTS kanji_au AFTER UPDATE ON kanji BEGIN
    INSERT INTO kanji_fts(kanji_fts, rowid, literal, han_viet, han_viet_ascii, han_viet_alt, han_viet_alt_ascii, onyomi, kunyomi, onyomi_romaji, kunyomi_romaji, meaning_vi, meaning_vi_ascii)
    VALUES ('delete', old.id, old.literal, old.han_viet, old.han_viet_ascii, old.han_viet_alt, old.han_viet_alt_ascii, old.onyomi, old.kunyomi, old.onyomi_romaji, old.kunyomi_romaji, old.meaning_vi, old.meaning_vi_ascii);
    INSERT INTO kanji_fts(rowid, literal, han_viet, han_viet_ascii, han_viet_alt, han_viet_alt_ascii, onyomi, kunyomi, onyomi_romaji, kunyomi_romaji, meaning_vi, meaning_vi_ascii)
    VALUES (new.id, new.literal, new.han_viet, new.han_viet_ascii, new.han_viet_alt, new.han_viet_alt_ascii, new.onyomi, new.kunyomi, new.onyomi_romaji, new.kunyomi_romaji, new.meaning_vi, new.meaning_vi_ascii);
END;

-- Junction table: links each Kanji to compound vocab words (powers Kanji Detail + 1-char Kanji search in Vocab)
CREATE TABLE IF NOT EXISTS kanji_vocab_links (
    kanji_literal TEXT NOT NULL,
    vocab_id      INTEGER NOT NULL REFERENCES vocab(id) ON DELETE CASCADE,
    priority      INTEGER NOT NULL DEFAULT 0, -- Higher = better compound word to display first
    PRIMARY KEY (kanji_literal, vocab_id)
);

CREATE INDEX IF NOT EXISTS idx_kvl_kanji_priority ON kanji_vocab_links(kanji_literal, priority DESC);
CREATE INDEX IF NOT EXISTS idx_kvl_vocab          ON kanji_vocab_links(vocab_id);

-- ----------------------------------------------------------------------------
-- 4. Grammar
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS grammar (
    id                   INTEGER PRIMARY KEY AUTOINCREMENT,
    pattern              TEXT NOT NULL,             -- e.g., "〜てしまう"
    pattern_kana         TEXT NOT NULL,             -- Searchable plain kana, e.g., "てしまう"
    pattern_romaji       TEXT NOT NULL,             -- e.g., "teshimau"
    jlpt_level           INTEGER CHECK (jlpt_level BETWEEN 1 AND 5),
    short_meaning_vi     TEXT NOT NULL,             -- Concise summary for list row
    explanation_vi       TEXT NOT NULL,             -- Full Vietnamese explanation
    explanation_vi_ascii TEXT NOT NULL,             -- Diacritic-stripped explanation
    formation            TEXT NOT NULL DEFAULT '',  -- Attachment rule (e.g., "V-て + しまう")
    notes_vi             TEXT NOT NULL DEFAULT '',  -- Usage nuances / cautions
    nuance_vi            TEXT NOT NULL DEFAULT '',  -- Register, usage & contrast notes in Vietnamese
    related_patterns     TEXT NOT NULL DEFAULT '[]',-- Compact JSON array of related grammar patterns
    register_tag         TEXT NOT NULL DEFAULT ''   -- casual, polite, spoken, written, literary, colloquial
);

CREATE INDEX IF NOT EXISTS idx_grammar_jlpt    ON grammar(jlpt_level);
CREATE INDEX IF NOT EXISTS idx_grammar_pattern ON grammar(pattern_kana);

CREATE VIRTUAL TABLE IF NOT EXISTS grammar_fts USING fts5(
    pattern,
    pattern_kana,
    pattern_romaji,
    short_meaning_vi,
    explanation_vi,
    explanation_vi_ascii,
    content='grammar',
    content_rowid='id',
    tokenize='unicode61'
);

CREATE VIRTUAL TABLE IF NOT EXISTS grammar_trigram_fts USING fts5(
    pattern,
    pattern_kana,
    content='grammar',
    content_rowid='id',
    tokenize='trigram'
);

CREATE TRIGGER IF NOT EXISTS grammar_ai AFTER INSERT ON grammar BEGIN
    INSERT INTO grammar_fts(rowid, pattern, pattern_kana, pattern_romaji, short_meaning_vi, explanation_vi, explanation_vi_ascii)
    VALUES (new.id, new.pattern, new.pattern_kana, new.pattern_romaji, new.short_meaning_vi, new.explanation_vi, new.explanation_vi_ascii);
    INSERT INTO grammar_trigram_fts(rowid, pattern, pattern_kana)
    VALUES (new.id, new.pattern, new.pattern_kana);
END;

CREATE TRIGGER IF NOT EXISTS grammar_ad AFTER DELETE ON grammar BEGIN
    INSERT INTO grammar_fts(grammar_fts, rowid, pattern, pattern_kana, pattern_romaji, short_meaning_vi, explanation_vi, explanation_vi_ascii)
    VALUES ('delete', old.id, old.pattern, old.pattern_kana, old.pattern_romaji, old.short_meaning_vi, old.explanation_vi, old.explanation_vi_ascii);
    INSERT INTO grammar_trigram_fts(grammar_trigram_fts, rowid, pattern, pattern_kana)
    VALUES ('delete', old.id, old.pattern, old.pattern_kana);
END;

CREATE TRIGGER IF NOT EXISTS grammar_au AFTER UPDATE ON grammar BEGIN
    INSERT INTO grammar_fts(grammar_fts, rowid, pattern, pattern_kana, pattern_romaji, short_meaning_vi, explanation_vi, explanation_vi_ascii)
    VALUES ('delete', old.id, old.pattern, old.pattern_kana, old.pattern_romaji, old.short_meaning_vi, old.explanation_vi, old.explanation_vi_ascii);
    INSERT INTO grammar_trigram_fts(grammar_trigram_fts, rowid, pattern, pattern_kana)
    VALUES ('delete', old.id, old.pattern, old.pattern_kana);
    INSERT INTO grammar_fts(rowid, pattern, pattern_kana, pattern_romaji, short_meaning_vi, explanation_vi, explanation_vi_ascii)
    VALUES (new.id, new.pattern, new.pattern_kana, new.pattern_romaji, new.short_meaning_vi, new.explanation_vi, new.explanation_vi_ascii);
    INSERT INTO grammar_trigram_fts(grammar_trigram_fts, rowid, pattern, pattern_kana)
    VALUES (new.id, new.pattern, new.pattern_kana);
END;

-- ----------------------------------------------------------------------------
-- 5. Example Sentences (Tatoeba & Curated Examples)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS examples (
    id                INTEGER PRIMARY KEY,
    jp_text           TEXT NOT NULL,
    jp_furigana_json  TEXT NOT NULL DEFAULT '[]',   -- Optional token/furigana breakdown
    jp_reading        TEXT NOT NULL DEFAULT '',     -- Plain kana reading if available
    vi_text           TEXT NOT NULL,
    vi_text_ascii     TEXT NOT NULL,
    source            TEXT NOT NULL DEFAULT 'tatoeba',
    register_tag      TEXT NOT NULL DEFAULT ''      -- daily, polite, casual, written, idiom
);

CREATE VIRTUAL TABLE IF NOT EXISTS examples_fts USING fts5(
    jp_text,
    vi_text,
    vi_text_ascii,
    content='examples',
    content_rowid='id',
    tokenize='unicode61'
);

CREATE VIRTUAL TABLE IF NOT EXISTS examples_trigram_fts USING fts5(
    jp_text,
    content='examples',
    content_rowid='id',
    tokenize='trigram'
);

CREATE TRIGGER IF NOT EXISTS examples_ai AFTER INSERT ON examples BEGIN
    INSERT INTO examples_fts(rowid, jp_text, vi_text, vi_text_ascii)
    VALUES (new.id, new.jp_text, new.vi_text, new.vi_text_ascii);
    INSERT INTO examples_trigram_fts(rowid, jp_text)
    VALUES (new.id, new.jp_text);
END;

CREATE TRIGGER IF NOT EXISTS examples_ad AFTER DELETE ON examples BEGIN
    INSERT INTO examples_fts(examples_fts, rowid, jp_text, vi_text, vi_text_ascii)
    VALUES ('delete', old.id, old.jp_text, old.vi_text, old.vi_text_ascii);
    INSERT INTO examples_trigram_fts(examples_trigram_fts, rowid, jp_text)
    VALUES ('delete', old.id, old.jp_text);
END;

CREATE TRIGGER IF NOT EXISTS examples_au AFTER UPDATE ON examples BEGIN
    INSERT INTO examples_fts(examples_fts, rowid, jp_text, vi_text, vi_text_ascii)
    VALUES ('delete', old.id, old.jp_text, old.vi_text, old.vi_text_ascii);
    INSERT INTO examples_trigram_fts(examples_trigram_fts, rowid, jp_text)
    VALUES ('delete', old.id, old.jp_text);
    INSERT INTO examples_fts(rowid, jp_text, vi_text, vi_text_ascii)
    VALUES (new.id, new.jp_text, new.vi_text, new.vi_text_ascii);
    INSERT INTO examples_trigram_fts(rowid, jp_text)
    VALUES (new.id, new.jp_text);
END;

-- Many-to-many links between Examples and Vocabulary / Grammar
CREATE TABLE IF NOT EXISTS vocab_example_links (
    vocab_id   INTEGER NOT NULL REFERENCES vocab(id) ON DELETE CASCADE,
    example_id INTEGER NOT NULL REFERENCES examples(id) ON DELETE CASCADE,
    PRIMARY KEY (vocab_id, example_id)
);
CREATE INDEX IF NOT EXISTS idx_vel_example ON vocab_example_links(example_id);

CREATE TABLE IF NOT EXISTS grammar_example_links (
    grammar_id INTEGER NOT NULL REFERENCES grammar(id) ON DELETE CASCADE,
    example_id INTEGER NOT NULL REFERENCES examples(id) ON DELETE CASCADE,
    PRIMARY KEY (grammar_id, example_id)
);
CREATE INDEX IF NOT EXISTS idx_gel_example ON grammar_example_links(example_id);
