#!/usr/bin/env python3
"""
build_dictionary.py
Builds the read-only `dictionary.sqlite` bundle database and `widget_kanji.json` for KotoVN.

Modes:
  --mode full   : Production database from Database/raw/ (JMdict + J-V Yomitan + hoc-tieng-nhat
                  + KANJIDIC2 + KanjiDictVN + Unihan kVietnamese/Variants + KanjiVG
                  + OpenJLPT + Tatoeba)
  --mode sample : Fast sample DB for lightweight smoke tests
"""

from __future__ import annotations

import argparse
import csv
import gzip
import itertools
import json
import re
import sqlite3
import sys
import time
import unicodedata
import xml.etree.ElementTree as ET
import zipfile
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable, Iterator

SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = SCRIPT_DIR.parent
DEFAULT_SCHEMA = PROJECT_ROOT / "Database" / "schema.sql"
DEFAULT_OUTPUT = PROJECT_ROOT / "Kotonou" / "Resources" / "dictionary.sqlite"
DEFAULT_WIDGET_JSON = PROJECT_ROOT / "KotonouWidgets" / "Resources" / "widget_kanji.json"
DEFAULT_RAW_DIR = PROJECT_ROOT / "Database" / "raw"
DEFAULT_CURATED_DIR = PROJECT_ROOT / "Database" / "curated"
BATCH_SIZE = 5000

# Canonical JMdict verbose English POS string -> compact JMdict tag mapping
VERBOSE_POS_MAP: dict[str, str] = {
    "ichidan verb": "v1",
    "ichidan verb - kureru special class": "v1-s",
    "ichidan verb - zuru verb (alternative form of -jiru verbs)": "vz",
    "godan verb with 'u' ending": "v5u",
    "godan verb with 'u' ending (special class)": "v5u-s",
    "godan verb with 'ku' ending": "v5k",
    "godan verb - iku/yuku special class": "v5k-s",
    "godan verb with 'gu' ending": "v5g",
    "godan verb with 'su' ending": "v5s",
    "godan verb with 'tsu' ending": "v5t",
    "godan verb with 'nu' ending": "v5n",
    "godan verb with 'bu' ending": "v5b",
    "godan verb with 'mu' ending": "v5m",
    "godan verb with 'ru' ending": "v5r",
    "godan verb with 'ru' ending (irregular verb)": "v5r-i",
    "godan verb - -aru special class": "v5aru",
    "godan verb - uru old class verb (old form of eru)": "v5uru",
    "kuru verb - special class": "vk",
    "noun or participle which takes the aux. verb suru": "vs",
    "suru verb - included": "vs-i",
    "suru verb - special class": "vs-s",
    "su verb - precursor to the modern suru": "vs-c",
    "transitive verb": "vt",
    "intransitive verb": "vi",
    "auxiliary verb": "aux-v",
    "auxiliary adjective": "aux-adj",
    "adjective (keiyoushi)": "adj-i",
    "adjective (keiyoushi) - yoi/ii class": "adj-ix",
    "adjectival nouns or quasi-adjectives (keiyodoshi)": "adj-na",
    "nouns which may take the genitive case particle 'no'": "adj-no",
    "pre-noun adjectival (rentaishi)": "adj-pn",
    "'taru' adjective": "adj-t",
    "noun or verb acting prenominally": "adj-f",
    "archaic/formal form of na-adjective": "adj-nari",
    "'ku' adjective (archaic)": "adj-ku",
    "'shiku' adjective (archaic)": "adj-shiku",
    "adverb (fukushi)": "adv",
    "adverb taking the 'to' particle": "adv-to",
    "noun (common) (futsuumeishi)": "n",
    "expressions (phrases, clauses, etc.)": "exp",
}

ISOLATED_PARTICLES = {"で", "を", "が", "に", "は", "の", "と", "も"}


def normalize_pos_tags(tags: list[str]) -> list[str]:
    """Normalize verbose JMdict English POS strings to compact canonical codes without duplicates."""
    out: list[str] = []
    seen: set[str] = set()
    for raw in tags:
        if not isinstance(raw, str):
            continue
        cleaned = raw.strip()
        if not cleaned:
            continue
        mapped = VERBOSE_POS_MAP.get(cleaned.lower(), cleaned)
        if mapped not in seen:
            seen.add(mapped)
            out.append(mapped)
    return out


def _is_kana_char(ch: str) -> bool:
    code = ord(ch)
    return (0x3040 <= code <= 0x309F) or (0x30A0 <= code <= 0x30FF) or ch == "ー"


def _has_kanji(text: str) -> bool:
    return any(is_kanji(ch) or ch == "々" for ch in text)


def _split_okurigana_segment(surface: str, hira_reading: str) -> list[dict[str, str]]:
    """Split leading/trailing plain kana off a kanji+kana token so ruby stays strictly over kanji."""
    if not surface or not _has_kanji(surface):
        return [{"t": surface}] if surface else []
    if not hira_reading:
        return [{"t": surface}]

    # Peel matching leading kana
    prefix_len = 0
    while (
        prefix_len < len(surface)
        and prefix_len < len(hira_reading)
        and not is_kanji(surface[prefix_len])
        and surface[prefix_len] != "々"
    ):
        s_hira = katakana_to_hiragana(surface[prefix_len])
        if s_hira == hira_reading[prefix_len]:
            prefix_len += 1
        else:
            break

    # Peel matching trailing kana
    suffix_len = 0
    while (
        suffix_len < len(surface) - prefix_len
        and suffix_len < len(hira_reading) - prefix_len
    ):
        s_ch = surface[-(suffix_len + 1)]
        r_ch = hira_reading[-(suffix_len + 1)]
        if not is_kanji(s_ch) and s_ch != "々" and katakana_to_hiragana(s_ch) == r_ch:
            suffix_len += 1
        else:
            break

    segs: list[dict[str, str]] = []
    if prefix_len > 0:
        segs.append({"t": surface[:prefix_len]})
    core_end = len(surface) - suffix_len
    rd_end = len(hira_reading) - suffix_len
    core_text = surface[prefix_len:core_end]
    core_rd = hira_reading[prefix_len:rd_end]
    if core_text:
        if _has_kanji(core_text) and core_rd and katakana_to_hiragana(core_text) != core_rd:
            segs.append({"t": core_text, "r": core_rd})
        else:
            segs.append({"t": core_text})
    if suffix_len > 0:
        segs.append({"t": surface[core_end:]})
    return segs


def _merge_plain_segments(segs: list[dict[str, str]]) -> list[dict[str, str]]:
    merged: list[dict[str, str]] = []
    for seg in segs:
        if not seg.get("t"):
            continue
        if "r" not in seg and merged and "r" not in merged[-1]:
            merged[-1]["t"] += seg["t"]
        else:
            merged.append(dict(seg))
    return merged


def _infer_example_register(jp_text: str, source: str) -> str:
    s = jp_text.strip()
    if any(tok in s for tok in ("ございます", "いたします", "申し上げ", "召し上が", "いらっしゃい", "いただけますか")):
        return "polite"
    if any(tok in s for tok in ("です", "ます", "ません", "ました", "ましょう", "ください")):
        return "polite"
    if any(tok in s for tok in ("である", "であった", "において", "によって", "ため、", "ゆえに", "ざるを得ない", "をもって")):
        return "written"
    if any(tok in s for tok in ("じゃん", "ちゃう", "じゃう", "とく", "なきゃ", "なくちゃ", "ってば", "だよね", "かな。", "よ。", "ね。", "だよ", "もん")):
        return "casual"
    if source == "javidic" and len(s) <= 22:
        return "daily"
    if len(s) <= 20:
        return "daily"
    return "casual" if s.endswith(("だ。", "た。", "る。", "ない。", "か？", "よ", "ね")) else "written"


def _clean_grammar_pattern_key(pattern_kana: str) -> list[str]:
    cleaned = (
        pattern_kana.replace("〜", "")
        .replace("～", "")
        .replace("~", "")
        .replace("(", "")
        .replace(")", "")
        .replace("（", "")
        .replace("）", "")
    )
    parts = [p.strip() for p in re.split(r"[/・、]", cleaned) if p.strip()]
    return [p for p in parts if len(p) >= 2] or parts


# ---------------------------------------------------------------------------
# Vietnamese Tone & Text Normalization Helpers
# ---------------------------------------------------------------------------

_VI_TONE_UY_MAP = {
    "uỳ": "ùy", "uý": "úy", "uỷ": "ủy", "uỹ": "ũy", "uỵ": "ụy",
    "UỲ": "ÙY", "UÝ": "ÚY", "UỶ": "ỦY", "UỸ": "ŨY", "UỴ": "ỤY",
}

_VI_TONE_OA_OE_END_MAP = {
    "oà": "òa", "oá": "óa", "oả": "ỏa", "oã": "õa", "oạ": "ọa",
    "oè": "òe", "oé": "óe", "oẻ": "ỏe", "oẽ": "õe", "oẹ": "ọe",
    "OÀ": "ÒA", "OÁ": "ÓA", "OẢ": "ỎA", "OÃ": "ÕA", "OẠ": "ỌA",
    "OÈ": "ÒE", "OÉ": "ÓE", "OẺ": "ỎE", "OẼ": "ÕE", "OẸ": "ỌE",
}


def normalize_vietnamese_tone_modern(text: str) -> str:
    """
    Normalize Vietnamese tone placement consistently to modern standard orthography:
      - `uỳ/uý/uỷ/uỹ/uỵ` -> `ùy/úy/ủy/ũy/ụy` when NOT preceded by `q/Q` (so `uỷ` -> `ủy`, `quý` stays `quý`).
      - Open `oa`/`oe` syllables at end of word (`hoà` -> `hòa`, `toà` -> `tòa`), while keeping closed
        syllables (`hoàn`, `toàn`, `hoạt`) untouched.
    """
    if not text:
        return ""
    s = unicodedata.normalize("NFC", text)
    # 1. uy not preceded by q
    s = re.sub(
        r"(?<![qQ])(uỳ|uý|uỷ|uỹ|uỵ|UỲ|UÝ|UỶ|UỸ|UỴ)",
        lambda m: _VI_TONE_UY_MAP[m.group(1)],
        s,
    )
    # 2. Open oa / oe at end of word (not preceded by q for oa)
    s = re.sub(
        r"(?<![qQ])(oà|oá|oả|oã|oạ|OÀ|OÁ|OẢ|OÃ|OẠ)(?![a-zA-ZÀ-ỹĐđ])",
        lambda m: _VI_TONE_OA_OE_END_MAP[m.group(1)],
        s,
    )
    s = re.sub(
        r"(oè|oé|oẻ|oẽ|oẹ|OÈ|OÉ|OẺ|OẼ|OẸ)(?![a-zA-ZÀ-ỹĐđ])",
        lambda m: _VI_TONE_OA_OE_END_MAP[m.group(1)],
        s,
    )
    return s


def normalize_vietnamese_ascii(text: str) -> str:
    """Strip Vietnamese diacritics (including đ -> d) and lowercase for ASCII FTS."""
    if not text:
        return ""
    text = text.replace("đ", "d").replace("Đ", "D")
    nfd = unicodedata.normalize("NFD", text)
    stripped = "".join(ch for ch in nfd if unicodedata.category(ch) != "Mn")
    return unicodedata.normalize("NFC", stripped).lower().strip()


_VI_DIACRITICS_RE = re.compile(
    r"[ăâêôơưđĂÂÊÔƠƯĐáàảãạắằẳẵặấầẩẫậéèẻẽẹếềểễệíìỉĩịóòỏõọốồổỗộớờởỡợúùủũụứừửữựýỳỷỹỵ]"
)


def looks_vietnamese(text: str) -> bool:
    return bool(_VI_DIACRITICS_RE.search(text))


def is_kanji(ch: str) -> bool:
    code = ord(ch)
    return (
        0x4E00 <= code <= 0x9FFF
        or 0x3400 <= code <= 0x4DBF
        or 0xF900 <= code <= 0xFAFF
    )


def extract_kanji_chars(text: str) -> list[str]:
    seen: set[str] = set()
    result: list[str] = []
    for ch in text:
        if is_kanji(ch) and ch not in seen:
            seen.add(ch)
            result.append(ch)
    return result


def extract_kanji_sequence_with_iteration(headword: str) -> list[str]:
    """
    Extract Kanji characters from `headword` in exact reading order, resolving `々`
    by repeating the preceding Kanji character (`人々` -> ['人', '人']).
    Ignores hiragana, katakana, and punctuation.
    """
    seq: list[str] = []
    for ch in headword:
        if is_kanji(ch):
            seq.append(ch)
        elif ch == "々" and seq:
            seq.append(seq[-1])
    return seq


_RAW_POS_CODES = {
    "n", "n-adv", "n-t", "n-pref", "n-suf", "n-pr", "adj-na", "adj-no",
    "adj-i", "adj-ix", "adj-pn", "adj-f", "adj-t", "adj-ku", "adj-shiku",
    "adj-nari", "adj-kari", "adv", "adv-to", "num", "v1", "v1-s", "v5",
    "v5aru", "v5b", "v5g", "v5k", "v5k-s", "v5m", "v5n", "v5r", "v5r-i",
    "v5s", "v5t", "v5u", "v5u-s", "v5uru", "vs", "vs-c", "vs-i", "vs-s",
    "vk", "vn", "vr", "vi", "vt", "vz", "col", "fem", "male", "pol", "hon",
    "hum", "uk", "exp", "prt", "int", "conj", "pref", "suf", "ctr", "pn",
    "abbr", "sl", "arch", "obs", "obsc", "derog", "vulg", "fam", "chn", "id",
    "on-mim", "aux", "aux-v", "aux-adj", "yoji", "sens", "m-sl", "ok", "rare",
    "unc", "cop", "cop-da", "p", "ma", "1", "2", "3", "buddh", "christn",
    "shinto", "quote", "proverb", "net-sl", "joc", "poet", "dated", "hist",
}


def is_raw_pos_tag_line(text: str) -> bool:
    tokens = [tok.strip().lower() for tok in re.split(r"[\s,;]+", text) if tok.strip()]
    if not tokens:
        return True
    return all(tok in _RAW_POS_CODES for tok in tokens)


def merge_jlpt(existing: int | None, candidate: int | None) -> int | None:
    """
    Merge JLPT levels keeping the easiest / lowest level (`5=N5 > 4=N4 > 3=N3 > 2=N2 > 1=N1`).
    """
    if existing is None:
        return candidate
    if candidate is None:
        return existing
    return max(existing, candidate)


def katakana_to_hiragana(text: str) -> str:
    out: list[str] = []
    for ch in text:
        code = ord(ch)
        if 0x30A1 <= code <= 0x30F6:
            out.append(chr(code - 0x60))
        else:
            out.append(ch)
    return "".join(out)


_DIGRAPHS = {
    "きゃ": "kya", "きゅ": "kyu", "きょ": "kyo",
    "しゃ": "sha", "しゅ": "shu", "しょ": "sho",
    "ちゃ": "cha", "ちゅ": "chu", "ちょ": "cho",
    "にゃ": "nya", "にゅ": "nyu", "にょ": "nyo",
    "ひゃ": "hya", "ひゅ": "hyu", "ひょ": "hyo",
    "みゃ": "mya", "みゅ": "myu", "みょ": "myo",
    "りゃ": "rya", "りゅ": "ryu", "りょ": "ryo",
    "ぎゃ": "gya", "ぎゅ": "gyu", "ぎょ": "gyo",
    "じゃ": "ja",  "じゅ": "ju",  "じょ": "jo",
    "びゃ": "bya", "びゅ": "byu", "びょ": "byo",
    "ぴゃ": "pya", "ぴゅ": "pyu", "ぴょ": "pyo",
    "ふぁ": "fa",  "ふぃ": "fi",  "ふぇ": "fe",  "ふぉ": "fo",
    "てぃ": "ti",  "でぃ": "di",  "とぅ": "tu",  "どぅ": "du",
    "うぃ": "wi",  "うぇ": "we",  "うぉ": "wo",
    "しぇ": "she", "じぇ": "je",  "ちぇ": "che",
    "つぁ": "tsa", "つぃ": "tsi", "つぇ": "tse", "つぉ": "tso",
}

_MONOGRAPHS = {
    "あ": "a", "い": "i", "う": "u", "え": "e", "お": "o",
    "か": "ka", "き": "ki", "く": "ku", "け": "ke", "こ": "ko",
    "さ": "sa", "し": "shi", "す": "su", "せ": "se", "そ": "so",
    "た": "ta", "ち": "chi", "つ": "tsu", "て": "te", "と": "to",
    "な": "na", "に": "ni", "ぬ": "nu", "ね": "ne", "の": "no",
    "は": "ha", "ひ": "hi", "ふ": "fu", "へ": "he", "ほ": "ho",
    "ま": "ma", "み": "mi", "む": "mu", "め": "me", "も": "mo",
    "や": "ya", "ゆ": "yu", "よ": "yo",
    "ら": "ra", "り": "ri", "る": "ru", "れ": "re", "ろ": "ro",
    "わ": "wa", "を": "wo", "ん": "n",
    "が": "ga", "ぎ": "gi", "ぐ": "gu", "げ": "ge", "ご": "go",
    "ざ": "za", "じ": "ji", "ず": "zu", "ぜ": "ze", "ぞ": "zo",
    "だ": "da", "ぢ": "ji", "づ": "zu", "で": "de", "ど": "do",
    "ば": "ba", "び": "bi", "ぶ": "bu", "べ": "be", "ぼ": "bo",
    "ぱ": "pa", "ぴ": "pi", "ぷ": "pu", "ぺ": "pe", "ぽ": "po",
    "ぁ": "a", "ぃ": "i", "ぅ": "u", "ぇ": "e", "ぉ": "o",
    "ゃ": "ya", "ゅ": "yu", "ょ": "yo", "ゎ": "wa",
    "ゔ": "vu",
}


def kana_to_romaji(kana: str) -> str:
    hira = katakana_to_hiragana(kana)
    out: list[str] = []
    i = 0
    n = len(hira)
    while i < n:
        ch = hira[i]
        if ch in ("っ", "ッ"):
            if i + 1 < n:
                nxt = _DIGRAPHS.get(hira[i + 1 : i + 3]) or _MONOGRAPHS.get(hira[i + 1], "")
                if nxt:
                    out.append("t" if nxt.startswith("ch") else nxt[0])
            i += 1
            continue
        if ch == "ー":
            if out and out[-1]:
                last_char = out[-1][-1]
                if last_char in "aeiou":
                    out.append(last_char)
            i += 1
            continue
        if i + 1 < n and hira[i : i + 2] in _DIGRAPHS:
            out.append(_DIGRAPHS[hira[i : i + 2]])
            i += 2
            continue
        if ch in _MONOGRAPHS:
            out.append(_MONOGRAPHS[ch])
        elif ch.isalnum() or ch in (" ", "-"):
            out.append(ch.lower())
        i += 1
    return "".join(out)


def open_maybe_gz(path: Path):
    if path.suffix == ".gz":
        return gzip.open(path, "rb")
    return open(path, "rb")


def parse_jlpt_str(val: Any) -> int | None:
    if isinstance(val, int) and 1 <= val <= 5:
        return val
    if isinstance(val, str):
        m = re.search(r"([1-5])", val)
        if m:
            return int(m.group(1))
    return None


def parse_brace_furigana(text: str) -> list[dict[str, Any]]:
    if not text or "{" not in text:
        return []
    segments: list[dict[str, Any]] = []
    pos = 0
    for m in re.finditer(r"\{([^|{}]+)\|([^{}]+)\}", text):
        if m.start() > pos:
            segments.append({"t": text[pos : m.start()], "r": None})
        segments.append({"t": m.group(1), "r": m.group(2)})
        pos = m.end()
    if pos < len(text):
        segments.append({"t": text[pos:], "r": None})
    return segments


# ---------------------------------------------------------------------------
# Curated Hán-Việt Primary Maps & Shinjitai Fallbacks
# ---------------------------------------------------------------------------

SHINJITAI_TO_KYUJITAI: dict[str, str] = {
    "亜": "亞", "悪": "惡", "圧": "壓", "囲": "圍", "医": "醫", "為": "爲", "壱": "壹", "隠": "隱",
    "栄": "榮", "営": "營", "衛": "衛", "塩": "鹽", "応": "應", "欧": "歐", "殴": "毆", "桜": "櫻",
    "奥": "奧", "横": "橫", "温": "溫", "穏": "穩", "仮": "假", "価": "價", "絵": "繪", "拡": "擴",
    "覚": "覺", "岳": "嶽", "勧": "勸", "巻": "卷", "歓": "歡", "缶": "罐", "帰": "歸", "気": "氣",
    "偽": "僞", "戯": "戲", "犠": "犧", "旧": "舊", "拠": "據", "挙": "舉", "狭": "狹", "響": "響",
    "暁": "曉", "区": "區", "駆": "驅", "勲": "勳", "薫": "薰", "径": "徑", "恵": "惠", "渓": "溪",
    "継": "繼", "蛍": "螢", "軽": "輕", "鶏": "雞", "芸": "藝", "撃": "擊", "欠": "缺", "県": "縣",
    "検": "檢", "権": "權", "献": "獻", "険": "險", "顕": "顯", "厳": "嚴", "効": "效", "広": "廣",
    "恒": "恆", "鉱": "礦", "号": "號", "黒": "黑", "歳": "歲", "済": "濟", "砕": "碎", "斎": "齋",
    "剤": "劑", "雑": "雜", "参": "參", "惨": "慘", "桟": "棧", "蚕": "蠶", "賛": "贊", "残": "殘",
    "糸": "絲", "歯": "齒", "児": "兒", "辞": "辭", "湿": "濕", "実": "實", "舎": "舍", "写": "寫",
    "釈": "釋", "寿": "壽", "収": "收", "従": "從", "渋": "澁", "獣": "獸", "縦": "縱", "粛": "肅",
    "処": "處", "奨": "獎", "将": "將", "焼": "燒", "称": "稱", "証": "證", "乗": "乘", "剰": "剩",
    "壌": "壤", "嬢": "孃", "浄": "淨", "条": "條", "畳": "疊", "譲": "讓", "醸": "釀", "嘱": "囑",
    "触": "觸", "寝": "寢", "慎": "愼", "晋": "晉", "真": "眞", "尽": "盡", "図": "圖", "粋": "粹",
    "酔": "醉", "随": "隨", "髄": "髓", "数": "數", "枢": "樞", "声": "聲", "静": "靜", "斉": "齊",
    "摂": "攝", "窃": "竊", "専": "專", "戦": "戰", "浅": "淺", "潜": "潛", "繊": "纖", "践": "踐",
    "銭": "錢", "禅": "禪", "双": "雙", "壮": "壯", "層": "層", "捜": "搜", "挿": "插", "巣": "巢",
    "争": "爭", "痩": "瘦", "窓": "窗", "総": "總", "聡": "聰", "荘": "莊", "装": "裝", "騒": "騷",
    "増": "增", "臓": "臟", "蔵": "藏", "贈": "贈", "即": "卽", "属": "屬", "続": "續", "堕": "墮",
    "対": "對", "体": "體", "帯": "帶", "滞": "滯", "台": "臺", "滝": "瀧", "択": "擇", "沢": "澤",
    "単": "單", "担": "擔", "胆": "膽", "団": "團", "弾": "彈", "断": "斷", "痴": "癡", "遅": "遲",
    "昼": "晝", "虫": "蟲", "鋳": "鑄", "庁": "廳", "徴": "徵", "聴": "聽", "鎮": "鎭", "逓": "遞",
    "鉄": "鐵", "転": "轉", "点": "點", "伝": "傳", "党": "黨", "盗": "盜", "灯": "燈", "当": "當",
    "闘": "鬪", "独": "獨", "読": "讀", "届": "屆", "縄": "繩", "弐": "貳", "悩": "惱", "脳": "腦",
    "覇": "霸", "拝": "拜", "廃": "廢", "売": "賣", "麦": "麥", "発": "發", "髪": "髮", "抜": "拔",
    "晩": "晚", "蛮": "蠻", "秘": "祕", "浜": "濱", "瓶": "甁", "仏": "佛", "払": "拂", "変": "變",
    "辺": "邊", "弁": "辨", "舗": "舖", "穂": "穗", "宝": "寶", "豊": "豐", "没": "沒", "翻": "飜",
    "毎": "每", "万": "萬", "満": "滿", "麺": "麵", "戻": "戾", "黙": "默", "訳": "譯", "薬": "藥",
    "与": "與", "予": "豫", "余": "餘", "誉": "譽", "揺": "搖", "様": "樣", "謡": "謠", "来": "來",
    "頼": "賴", "乱": "亂", "覧": "覽", "竜": "龍", "両": "兩", "猟": "獵", "緑": "綠", "涙": "淚",
    "励": "勵", "礼": "禮", "霊": "靈", "齢": "齡", "暦": "曆", "歴": "歷", "恋": "戀", "錬": "鍊",
    "炉": "爐", "労": "勞", "郎": "郞", "録": "錄", "湾": "灣", "会": "會", "学": "學", "国": "國",
    "関": "關", "観": "觀", "経": "經", "験": "驗", "駅": "驛", "楽": "樂", "画": "畫", "桜": "櫻",
}

# Curated primary Hán-Việt overrides for notoriously ambiguous Joyo Kanji
CURATED_PRIMARY_HAN_VIET: dict[str, str] = {
    "会": "HỘI", "長": "TRƯỞNG", "見": "KIẾN", "反": "PHẢN", "行": "HÀNH", "重": "TRỌNG",
    "楽": "LẠC", "解": "GIẢI", "説": "THUYẾT", "数": "SỐ", "中": "TRUNG", "分": "PHÂN",
    "度": "ĐỘ", "間": "GIAN", "合": "HỢP", "切": "THIẾT", "着": "TRƯỚC", "空": "KHÔNG",
    "朝": "TRIỀU", "正": "CHÍNH", "好": "HẢO", "悪": "ÁC", "易": "DỊCH", "率": "SUẤT",
    "降": "GIÁNG", "省": "TỈNH", "差": "SAI", "参": "THAM", "伝": "TRUYỀN", "転": "CHUYỂN",
    "発": "PHÁT", "咲": "TIẾU", "委": "ỦY", "意": "Ý", "本": "BẢN", "生": "SINH",
    "時": "THỜI", "実": "THỰC", "沢": "TRẠCH", "広": "QUẢNG", "違": "VI", "強": "CƯỜNG",
    "観": "QUAN", "係": "HỆ", "員": "VIÊN", "様": "DẠNG", "勉": "MIỄN", "活": "HOẠT",
    "日": "NHẬT", "人": "NHÂN", "音": "ÂM", "読": "ĐỘC", "売": "MẠI", "続": "TỤC",
    "関": "QUAN", "経": "KINH", "済": "TẾ", "験": "NGHIỆM", "図": "ĐỒ", "館": "QUÁN",
    "接": "TIẾP", "安": "AN", "全": "TOÀN", "社": "XÃ", "愛": "ÁI", "銀": "NGÂN",
    "旅": "LỮ", "択": "TRẠCH", "駅": "DỊCH", "雑": "TẠP", "訳": "DỊCH", "総": "TỔNG",
    "表": "BIỂU", "書": "THƯ", "便": "TIỆN", "調": "ĐIỀU", "校": "HIỆU", "興": "HƯNG",
    "弾": "ĐÀN", "供": "CUNG", "積": "TÍCH", "覚": "GIÁC", "塞": "TẮC", "鮮": "TIÊN",
    "盛": "THỊNH", "蔵": "TÀNG", "処": "XỬ", "任": "NHIỆM", "担": "ĐẢM", "冠": "QUAN",
    "巻": "QUYỂN", "宿": "TÚC", "属": "THUỘC", "復": "PHỤC", "折": "CHIẾT", "掃": "TẢO",
    "探": "THÁM", "散": "TÁN", "景": "CẢNH", "暴": "BẠO", "模": "MÔ", "横": "HOÀNH",
    "殺": "SÁT", "混": "HỖN", "減": "GIẢM", "準": "CHUẨN", "演": "DIỄN", "熟": "THỤC",
    "甘": "CAM", "番": "PHIÊN", "相": "TƯƠNG", "確": "XÁC", "禁": "CẤM", "称": "XƯNG",
    "種": "CHỦNG", "穀": "CỐC", "結": "KẾT", "給": "CẤP", "縫": "PHÙNG", "縮": "SÚC",
    "織": "CHỨC", "置": "TRÍ", "罰": "PHẠT", "署": "THỰ", "義": "NGHĨA", "翻": "PHIÊN",
    "育": "DỤC", "背": "BỐI", "勝": "THẮNG", "脈": "MẠCH", "臨": "LÂM", "般": "BAN",
    "著": "TRỨ", "落": "LẠC", "葉": "DIỆP", "薄": "BẠC", "薬": "DƯỢC", "血": "HUYẾT",
    "要": "YẾU", "親": "THÂN", "訂": "ĐÍNH", "記": "KÝ", "許": "HỨA", "評": "BÌNH",
    "試": "THÍ", "詰": "CẬT", "認": "NHẬN", "語": "NGỮ", "誤": "NGỘ", "談": "ĐÀM",
    "論": "LUẬN", "諸": "CHƯ", "講": "GIẢNG", "謝": "TẠ", "識": "THỨC", "警": "CẢNH",
    "議": "NGHỊ", "護": "HỘ", "谷": "CỐC", "豊": "PHONG", "負": "PHỤ", "財": "TÀI",
    "貧": "BẦN", "貨": "HÓA", "販": "PHIẾN", "貫": "QUÁN", "責": "TRÁCH", "貯": "TRỮ",
    "貴": "QUÝ", "買": "MÃI", "貸": "THẢI", "費": "PHÍ", "貿": "MẬU", "賀": "HẠ",
    "賃": "NHẪM", "資": "TƯ", "賛": "TÁN", "賞": "THƯỞNG", "質": "CHẤT", "購": "CẤU",
    "贈": "TẶNG", "越": "VIỆT", "超": "SIÊU", "趣": "THÚ", "足": "TÚC", "距": "CỰ",
    "跡": "TÍCH", "路": "LỘ", "跳": "KHIÊU", "践": "TIỄN", "踊": "DŨNG", "踏": "ĐẠP",
    "身": "THÂN", "車": "XA", "軍": "QUÂN", "軒": "HIÊN", "軟": "NHUYỄN", "軽": "KHINH",
    "較": "GIÁC", "載": "TẢI", "輝": "HUY", "輩": "BỐI", "輪": "LUÂN", "輸": "THU",
    "轄": "HẠT", "辛": "TÂN", "辞": "TỪ", "込": "NHẬP", "迎": "NGHÊNH", "近": "CẬN",
    "返": "PHẢN", "迫": "BÁCH", "述": "THUẬT", "迷": "MÊ", "追": "TRUY", "退": "THOÁI",
    "送": "TỐNG", "逃": "ĐÀO", "逆": "NGHỊCH", "透": "THẤU", "逐": "TRỤC", "途": "ĐỒ",
    "通": "THÔNG", "速": "TỐC", "造": "TẠO", "連": "LIÊN", "逮": "ĐÃI", "週": "CHU",
    "進": "TIẾN", "逸": "DẬT", "遂": "TOẠI", "遅": "TRÌ", "遇": "NGỘ", "遊": "DU",
    "運": "VẬN", "過": "QUÁ", "道": "ĐẠO", "達": "ĐẠT", "遠": "VIỄN", "遣": "KHIỂN",
    "適": "THÍCH", "遭": "TAO", "遮": "GIÀ", "遵": "TUÂN", "遷": "THIÊN", "選": "TUYỂN",
    "遺": "DI", "避": "TỊ", "還": "HOÀN", "辺": "BIÊN", "邦": "BANG", "邪": "TÀ",
    "邸": "ĐỂ", "郊": "GIAO", "郎": "LANG", "郡": "QUẬN", "部": "BỘ", "郭": "QUÁCH",
    "郵": "BƯU", "郷": "HƯƠNG", "都": "ĐÔ", "配": "PHỐI", "酒": "TỬU", "酔": "TÚY",
    "酢": "TẠC", "酪": "LẠC", "酬": "THÙ", "酵": "DIẾU", "酷": "KHỐC", "酸": "TOAN",
    "醸": "NHƯỠNG", "釈": "THÍCH", "里": "LÝ", "野": "DÃ", "量": "LƯỢNG", "金": "KIM",
    "針": "CHÂM", "釣": "ĐIẾU", "鈍": "ĐỘN", "鈴": "LINH", "鉄": "THIẾT", "鉱": "KHOÁNG",
    "銃": "SÚNG", "銅": "ĐỒNG", "銘": "MINH", "銭": "TIỀN", "鋭": "DUỆ", "鋳": "CHÚ",
    "鋼": "CƯƠNG", "錠": "ĐĨNH", "錦": "CẨM", "錬": "LUYỆN", "錯": "THÁC", "録": "LỤC",
    "鍋": "OA", "鍛": "ĐOÁN", "鎖": "TỎA", "鎮": "TRẤN", "鏡": "KÍNH", "鐘": "CHUNG",
    "鑑": "GIÁM", "門": "MÔN", "閉": "BẾ", "開": "KHAI", "閑": "NHÀN", "閣": "CÁC",
    "閥": "PHIỆT", "閲": "DUYỆT", "闘": "ĐẤU", "防": "PHÒNG", "阻": "TRỞ", "附": "PHỤ",
    "限": "HẠN", "院": "VIỆN", "陣": "TRẬN", "除": "TRỪ", "陥": "HÃM", "陪": "BỒI",
    "陰": "ÂM", "陳": "TRẦN", "陵": "LĂNG", "陶": "ĐÀO", "陸": "LỤC", "険": "HIỂM",
    "陽": "DƯƠNG", "隅": "NGUNG", "隆": "LONG", "隊": "ĐỘI", "階": "GIAI", "随": "TÙY",
    "隔": "CÁCH", "隙": "KHÍCH", "際": "TẾ", "障": "CHƯỚNG", "隠": "ẨN", "隣": "LÂN",
    "隻": "CHÍCH", "雄": "HÙNG", "雅": "NHÃ", "集": "TẬP", "雇": "CỐ", "雌": "THƯ",
    "離": "LY", "難": "NAN", "雨": "VŨ", "雪": "TUYẾT", "雲": "VÂN", "零": "LINH",
    "雷": "LÔI", "電": "ĐIỆN", "需": "NHU", "震": "CHẤN", "霊": "LINH", "霜": "SƯƠNG",
    "霧": "VỤ", "露": "LỘ", "青": "THANH", "静": "TĨNH", "非": "PHI", "面": "DIỆN",
    "革": "CÁCH", "靴": "NGOA", "韓": "HÀN", "韻": "VẬN", "響": "HƯỞNG", "頂": "ĐỈNH",
    "項": "HẠNG", "順": "THUẬN", "須": "TU", "預": "DỰ", "頑": "NGOAN", "頒": "BAN",
    "頓": "ĐỐN", "領": "LĨNH", "頭": "ĐẦU", "頬": "GIÁP", "頻": "TẦN", "頼": "LẠI",
    "題": "ĐỀ", "額": "NGẠCH", "顎": "NGẠC", "顔": "NHAN", "顕": "HIỂN", "願": "NGUYỆN",
    "類": "LOẠI", "顧": "CỐ", "風": "PHONG", "飛": "PHI", "食": "THỰC", "飢": "CƠ",
    "飯": "PHẠN", "飲": "ẨM", "飼": "TỰ", "飽": "BÃO", "飾": "SỨC", "餅": "BÍNH",
    "養": "DƯỠNG", "餌": "NHỊ", "餓": "NGẠ", "首": "THỦ", "香": "HƯƠNG", "馬": "MÃ",
    "駄": "ĐÀ", "駆": "KHU", "駐": "TRÚ", "駒": "CÂU", "騎": "KỴ", "騒": "TAO",
    "騰": "ĐẰNG", "驚": "KINH", "骨": "CỐT", "髄": "TỦY", "高": "CAO", "髪": "PHÁT",
    "鬼": "QUỶ", "魂": "HỒN", "魅": "MỊ", "魔": "MA", "魚": "NGƯ", "鯨": "KÌNH",
    "鳥": "ĐIỂU", "鳴": "MINH", "鶏": "KÊ", "鶴": "HẠC", "鹿": "LỘC", "麗": "LỆ",
    "麦": "MẠCH", "麺": "MIẾN", "麻": "MA", "黄": "HOÀNG", "黒": "HẮC", "黙": "MẶC",
    "鼓": "CỔ", "鼻": "TỊ", "斉": "TỀ", "歯": "XỈ", "齢": "LINH", "龍": "LONG",
    "竜": "LONG", "亀": "QUY", "畑": "ĐIỀN",
    # High-frequency daily Joyo additions
    "和": "HÒA", "話": "THOẠI", "王": "VƯƠNG", "玉": "NGỌC", "天": "THIÊN", "気": "KHÍ",
    "地": "ĐỊA", "火": "HỎA", "水": "THỦY", "木": "MỘC", "土": "THỔ", "山": "SƠN",
    "川": "XUYÊN", "田": "ĐIỀN", "力": "LỰC", "口": "KHẨU", "目": "MỤC", "耳": "NHĨ",
    "手": "THỦ", "心": "TÂM", "名": "DANH", "字": "TỰ", "文": "VĂN", "学": "HỌC",
    "年": "NIÊN", "月": "NGUYỆT", "先": "TIÊN", "大": "ĐẠI", "小": "TIỂU", "上": "THƯỢNG",
    "下": "HẠ", "左": "TẢ", "右": "HỮU", "前": "TIỀN", "後": "HẬU", "内": "NỘI",
    "外": "NGOẠI", "東": "ĐÔNG", "西": "TÂY", "南": "NAM", "北": "BẮC", "国": "QUỐC",
    "新": "TÂN", "古": "CỔ", "多": "ĐA", "少": "THIỂU", "白": "BẠCH", "赤": "XÍCH",
    "明": "MINH", "暗": "ÁM", "休": "HƯU", "体": "THỂ", "何": "HÀ", "今": "KIM",
    "来": "LAI", "帰": "QUY", "出": "XUẤT", "入": "NHẬP", "立": "LẬP", "座": "TỌA",
    "聞": "VĂN", "言": "NGÔN", "思": "TƯ", "知": "TRI", "作": "TÁC", "使": "SỬ",
    "持": "TRÌ", "待": "ĐÃI", "止": "CHỈ", "歩": "BỘ", "走": "TẨU", "起": "KHỞI",
    "寝": "TẨM", "働": "ĐỘNG", "教": "GIÁO", "習": "TẬP", "考": "KHẢO", "映": "ÁNH",
    "画": "HỌA", "写": "TẢ", "真": "CHÂN", "電": "ĐIỆN", "話": "THOẠI", "家": "GIA",
    "族": "TỘC", "父": "PHỤ", "母": "MẪU", "兄": "HUYNH", "弟": "ĐỆ", "姉": "TỶ",
    "妹": "MUỘI", "友": "HỮU", "達": "ĐẠT", "私": "TƯ", "彼": "BỈ", "女": "NỮ",
    "男": "NAM", "子": "TỬ", "犬": "KHUYỂN", "猫": "MIÊU", "花": "HOA", "草": "THẢO",
    "森": "SÂM", "林": "LÂM", "海": "HẢI", "空": "KHÔNG", "星": "TINH", "光": "QUANG",
    "色": "SẮC", "声": "THANH", "茶": "TRÀ", "肉": "NHỤC", "酒": "TỬU", "米": "MỄ",
    "円": "VIÊN", "百": "BÁCH", "千": "THIÊN", "万": "VẠN", "一": "NHẤT", "二": "NHỊ",
    "三": "TAM", "四": "TỨ", "五": "NGŨ", "六": "LỤC", "七": "THẤT", "八": "BÁT",
    "九": "CỬU", "十": "THẬP", "半": "BÁN", "毎": "MỖI", "週": "CHU", "曜": "DIỆU",
    "春": "XUÂN", "夏": "HẠ", "秋": "THU", "冬": "ĐÔNG", "朝": "TRIỀU", "昼": "TRÚ",
    "晩": "VÃN", "夜": "DẠ", "午": "NGỌ", "早": "TẢO", "遅": "TRÌ", "近": "CẬN",
    "遠": "VIỄN", "強": "CƯỜNG", "弱": "NHƯỢC", "暑": "THỬ", "寒": "HÀN", "暖": "NOÃN",
    "冷": "LÃNH", "広": "QUẢNG", "狭": "HIỆP", "太": "THÁI", "細": "TẾ",
    "短": "ĐOẢN", "軽": "KHINH", "重": "TRỌNG", "低": "ĐÊ", "高": "CAO", "安": "AN",
    "危": "NGUY", "忙": "MANG", "暇": "HẠ", "楽": "LẠC", "苦": "KHỔ", "痛": "THỐNG",
    "悲": "BI", "喜": "HỶ", "怒": "NỘ", "笑": "TIẾU", "泣": "KHẤP", "死": "TỬ",
    "病": "BỆNH", "元": "NGUYÊN", "神": "THẦN", "仏": "PHẬT", "寺": "TỰ", "堂": "ĐƯỜNG",
    "室": "THẤT", "屋": "ỐC", "店": "ĐIẾM", "場": "TRƯỜNG", "所": "SỞ", "駅": "DỊCH",
    "道": "ĐẠO", "橋": "KIỀU", "町": "ĐINH", "村": "THÔN", "市": "THỊ", "区": "KHU",
    "県": "HUYỆN", "都": "ĐÔ", "京": "KINH", "東": "ĐÔNG", "洋": "DƯƠNG", "世": "THẾ",
    "界": "GIỚI", "代": "ĐẠI", "理": "LÝ", "科": "KHOA", "技": "KỸ", "術": "THUẬT",
    "工": "CÔNG", "業": "NGHIỆP", "商": "THƯƠNG", "農": "NÔNG", "政": "CHÍNH", "治": "TRỊ",
    "法": "PHÁP", "律": "LUẬT", "制": "CHẾ", "度": "ĐỘ", "権": "QUYỀN", "利": "LỢI",
    "義": "NGHĨA", "務": "VỤ", "約": "ƯỚC", "束": "THÚC", "決": "QUYẾT", "定": "ĐỊNH",
    "変": "BIẾN", "化": "HÓA", "進": "TIẾN", "歩": "BỘ", "成": "THÀNH", "功": "CÔNG",
    "失": "THẤT", "敗": "BẠI", "勝": "THẮNG", "負": "PHỤ", "戦": "CHIẾN", "争": "TRANH",
    "平": "BÌNH", "和": "HÒA", "自": "TỰ", "由": "DO", "然": "NHIÊN", "必": "TẤT",
    "要": "YẾU", "可": "KHẢ", "能": "NĂNG", "不": "BẤT", "無": "VÔ", "非": "PHI",
    "未": "VỊ", "有": "HỮU", "在": "TẠI", "存": "TỒN", "現": "HIỆN", "実": "THỰC",
    "真": "CHÂN", "偽": "NGỤY", "仮": "GIẢ", "正": "CHÍNH", "誤": "NGỘ", "特": "ĐẶC",
    "別": "BIỆT", "共": "CỘNG", "通": "THÔNG", "同": "ĐỒNG", "異": "DỊ", "類": "LOẠI",
    "種": "CHỦNG", "族": "TỘC", "系": "HỆ", "統": "THỐNG", "組": "TỔ", "織": "CHỨC",
    "構": "CẤU", "造": "TẠO", "設": "THIẾT", "計": "KẾ", "資": "TƯ", "料": "LIỆU",
    "情": "TÌNH", "報": "BÁO", "連": "LIÊN", "絡": "LẠC", "伝": "TRUYỀN", "達": "ĐẠT",
    "指": "CHỈ", "導": "ĐẠO", "支": "CHI", "援": "VIỆN", "助": "TRỢ", "協": "HIỆP",
    "力": "LỰC", "労": "LAO", "働": "ĐỘNG", "給": "CẤP", "料": "LIỆU", "値": "TRỊ",
    "価": "GIÁ", "格": "CÁCH", "質": "CHẤT", "量": "LƯỢNG", "数": "SỐ", "増": "TĂNG",
    "減": "GIẢM", "加": "GIA", "倍": "BỘI", "割": "CÁT", "率": "SUẤT", "比": "TỶ",
    "較": "GIÁC", "例": "LỆ", "題": "ĐỀ", "問": "VẤN", "答": "ĐÁP", "解": "GIẢI",
    "決": "QUYẾT", "説": "THUYẾT", "明": "MINH", "注": "CHÚ", "意": "Ý", "感": "CẢM",
    "想": "TƯỞNG", "念": "NIỆM", "記": "KÝ", "憶": "ỨC", "忘": "VONG", "希": "HY",
    "望": "VỌNG", "夢": "MỘNG", "信": "TÍN", "頼": "LẠI", "疑": "NGHI", "心": "TÂM",
    "配": "PHỐI", "恐": "KHỦNG", "驚": "KINH", "困": "KHỐN", "難": "NAN", "易": "DỊ",
    "簡": "GIẢN", "単": "ĐƠN", "複": "PHỨC", "雑": "TẠP", "深": "THÂM", "浅": "THIỂN",
    "清": "THANH", "美": "MỸ", "汚": "Ô", "静": "TĨNH", "騒": "TAO", "危": "NGUY",
    "険": "HIỂM", "害": "HẠI", "利": "LỢI", "益": "ÍCH", "損": "TỔN", "得": "ĐẮC",
    "保": "BẢO", "護": "HỘ", "守": "THỦ", "防": "PHÒNG", "救": "CỨU", "治": "TRỊ",
    "療": "LIỆU", "健": "KIỆN", "康": "KHANG", "命": "MỆNH", "環": "HOÀN", "境": "CẢNH",
    "態": "THÁI", "状": "TRẠNG", "況": "HUỐNG", "条": "ĐIỀU", "件": "KIỆN", "基": "CƠ",
    "準": "CHUẨN", "規": "QUY", "則": "TẮC", "原": "NGUYÊN", "因": "NHÂN", "結": "KẾT",
    "果": "QUẢ", "目": "MỤC", "的": "ĐÍCH", "段": "ĐOẠN", "階": "GIAI", "順": "THUẬN",
    "序": "TỰ", "位": "VỊ", "置": "TRÍ", "方": "PHƯƠNG", "向": "HƯỚNG", "面": "DIỆN",
    "側": "TRẮC", "端": "ĐOAN", "央": "ƯƠNG", "角": "GIÁC", "線": "TUYẾN", "点": "ĐIỂM",
    "形": "HÌNH", "姿": "TƯ", "勢": "THẾ", "格": "CÁCH", "調": "ĐIỀU", "整": "CHỈNH",
    "備": "BỊ", "設": "THIẾT", "置": "TRÍ", "建": "KIẾN", "築": "TRÚC", "修": "TU",
    "繕": "THIỆN", "改": "CẢI", "善": "THIỆN", "革": "CÁCH", "新": "TÂN", "創": "SÁNG",
    "造": "TẠO", "産": "SẢN", "製": "CHẾ", "輸": "THU", "出": "XUẤT", "入": "NHẬP",
    "貿": "MẬU", "易": "DỊCH", "市": "THỊ", "場": "TRƯỜNG", "客": "KHÁCH", "品": "PHẨM",
    "物": "VẬT", "貨": "HÓA", "金": "KIM", "銀": "NGÂN", "銅": "ĐỒNG", "鉄": "THIẾT",
    "石": "THẠCH", "油": "DU", "炭": "THÁN", "紙": "CHỈ", "布": "BỐ", "衣": "Y",
    "服": "PHỤC", "靴": "NGOA", "帽": "MẠO", "眼": "NHÃN", "鏡": "KÍNH", "時": "THỜI",
    "計": "KẾ", "機": "CƠ", "械": "GIỚI", "器": "KHÍ", "具": "CỤ", "車": "XA",
    "船": "THUYỀN", "飛": "PHI", "行": "HÀNH", "空": "KHÔNG", "港": "CẢNG", "郵": "BƯU",
    "局": "CỤC", "銀": "NGÂN", "行": "HÀNH", "病": "BỆNH", "院": "VIỆN", "校": "HIỆU",
    "園": "VIÊN", "館": "QUÁN", "庁": "SẢNH", "省": "TỈNH", "府": "PHỦ", "議": "NGHỊ",
    "院": "VIỆN", "選": "TUYỂN", "挙": "CỬ", "票": "PHIẾU", "税": "THUẾ", "財": "TÀI",
    "政": "CHÍNH", "経": "KINH", "済": "TẾ", "銀": "NGÂN", "株": "CHU", "券": "KHOÁN",
    "契": "KHẾ", "約": "ƯỚC", "責": "TRÁCH", "任": "NHIỆM", "罪": "TỘI", "罰": "PHẠT",
    "警": "CẢNH", "察": "SÁT", "裁": "TÀI", "判": "PHÁN", "軍": "QUÂN", "隊": "ĐỘI",
    "兵": "BINH", "武": "VŨ", "防": "PHÒNG", "衛": "VỆ", "領": "LĨNH", "土": "THỔ",
}

# Verified compound Hán-Việt readings (context-accurate overrides)
CURATED_COMPOUND_HAN_VIET: dict[str, str] = {
    "音楽": "ÂM NHẠC",
    "音楽家": "ÂM NHẠC GIA",
    "楽器": "NHẠC KHÍ",
    "楽譜": "NHẠC PHỔ",
    "銀行": "NGÂN HÀNG",
    "旅行": "LỮ HÀNH",
    "行列": "HÀNG LIỆT",
    "学校": "HỌC HIỆU",
    "会計": "KẾ TOÁN",
    "会社": "HỘI XÃ",
    "社会": "XÃ HỘI",
    "委員会": "ỦY VIÊN HỘI",
    "委員長": "ỦY VIÊN TRƯỞNG",
    "意見": "Ý KIẾN",
    "違反": "VI PHẠM",
    "安全": "AN TOÀN",
    "日本": "NHẬT BẢN",
    "日本語": "NHẬT BẢN NGỮ",
    "勉強": "MIỄN CƯỜNG",
    "生活": "SINH HOẠT",
    "経済": "KINH TẾ",
    "経験": "KINH NGHIỆM",
    "関係": "QUAN HỆ",
    "発表": "PHÁT BIỂU",
    "図書館": "ĐỒ THƯ QUÁN",
    "接続": "TIẾP TỤC",
    "人々": "NHÂN NHÂN",
    "時々": "THỜI THỜI",
    "様々": "DẠNG DẠNG",
    "日々": "NHẬT NHẬT",
    "成長": "THÀNH TRƯỞNG",
    "身長": "THÂN TRƯỜNG",
    "長所": "TRƯỜNG SỞ",
    "長期": "TRƯỜNG KỲ",
    "重複": "TRÙNG PHỨC",
    "現在": "HIỆN TẠI",
    "表現": "BIỂU HIỆN",
    "気分": "KHÍ PHẦN",
    "部分": "BỘ PHẬN",
    "成分": "THÀNH PHẦN",
    "安心": "AN TÂM",
    "平和": "BÌNH HÒA",
    "天気": "THIÊN KHÍ",
    "元気": "NGUYÊN KHÍ",
    "電話": "ĐIỆN THOẠI",
    "時間": "THỜI GIAN",
    "場所": "TRƯỜNG SỞ",
    "大学": "ĐẠI HỌC",
    "学生": "HỌC SINH",
    "先生": "TIÊN SINH",
    "約束": "ƯỚC THÚC",
    "環境": "HOÀN CẢNH",
    "改善": "CẢI THIỆN",
    "可能性": "KHẢ NĂNG TÍNH",
    "抽象的": "TRỪU TƯỢNG ĐÍCH",
}


# ---------------------------------------------------------------------------
# Unihan, KanjiDictVN, hoc-tieng-nhat, Yomitan J-V, OpenJLPT Loaders
# ---------------------------------------------------------------------------

def load_unihan_data(unihan_zip: Path) -> tuple[dict[str, list[str]], dict[str, list[str]]]:
    """
    Load Unihan `kVietnamese` readings and `kTraditionalVariant` / `kZVariant` mappings.
    """
    readings: dict[str, list[str]] = {}
    variants: dict[str, list[str]] = {}
    if not unihan_zip.exists():
        return readings, variants

    with zipfile.ZipFile(unihan_zip, "r") as zf:
        if "Unihan_Readings.txt" in zf.namelist():
            with zf.open("Unihan_Readings.txt") as fh:
                for raw in fh:
                    line = raw.decode("utf-8", errors="ignore")
                    if not line.startswith("U+"):
                        continue
                    parts = line.rstrip("\n").split("\t")
                    if len(parts) >= 3 and parts[1] == "kVietnamese":
                        try:
                            char = chr(int(parts[0][2:], 16))
                        except ValueError:
                            continue
                        tokens = []
                        for tok in parts[2].split():
                            clean = normalize_vietnamese_tone_modern(tok.strip()).upper()
                            if clean and re.match(r"^[A-ZÀ-ỸĐ]+$", clean) and clean not in tokens:
                                tokens.append(clean)
                        if tokens:
                            readings[char] = tokens

        if "Unihan_Variants.txt" in zf.namelist():
            with zf.open("Unihan_Variants.txt") as fh:
                for raw in fh:
                    line = raw.decode("utf-8", errors="ignore")
                    if not line.startswith("U+"):
                        continue
                    parts = line.rstrip("\n").split("\t")
                    if len(parts) >= 3 and parts[1] in ("kTraditionalVariant", "kZVariant", "kSemanticVariant"):
                        try:
                            char = chr(int(parts[0][2:], 16))
                        except ValueError:
                            continue
                        var_chars: list[str] = variants.setdefault(char, [])
                        for m in re.finditer(r"U\+([0-9A-F]{4,5})", parts[2]):
                            vchar = chr(int(m.group(1), 16))
                            if vchar != char and vchar not in var_chars:
                                var_chars.append(vchar)

    print(f"[load] Unihan: {len(readings)} kVietnamese, {len(variants)} variant mappings")
    return readings, variants


def _clean_kanji_meaning(raw_meaning: str) -> str:
    """Strip leading `[reading]` tags and stray annotations from KanjiDictVN meanings."""
    cleaned = re.sub(r"\[[^\]]*\]\s*", "", raw_meaning).strip()
    cleaned = re.sub(r"\s{2,}", " ", cleaned).strip(" ;,")
    return cleaned


def load_kanjidict_vn_raw(zip_path: Path) -> dict[str, dict[str, Any]]:
    """
    Load KanjiDictVN raw entries preserving reading tokens, tag frequencies, and cleaned meanings.
    """
    result: dict[str, dict[str, Any]] = {}
    if not zip_path.exists():
        return result

    with zipfile.ZipFile(zip_path, "r") as zf:
        for name in sorted(zf.namelist()):
            if not name.startswith("kanji_bank_") or not name.endswith(".json"):
                continue
            rows = json.loads(zf.read(name).decode("utf-8"))
            for row in rows:
                if len(row) < 5:
                    continue
                lit = str(row[0]).strip()
                if not lit:
                    continue

                raw_hv = str(row[1]).strip()
                hv_tokens: list[str] = []
                for t in re.split(r"[\s,/]+", raw_hv):
                    t_norm = normalize_vietnamese_tone_modern(t.strip()).upper()
                    if t_norm and re.match(r"^[A-ZÀ-ỸĐ]+$", t_norm) and t_norm not in hv_tokens:
                        hv_tokens.append(t_norm)

                meanings_raw = row[4] if isinstance(row[4], list) else []
                tag_counts: Counter[str] = Counter()
                clean_meanings: list[str] = []
                is_cross_ref_only = True

                for m in meanings_raw:
                    m_str = str(m).strip()
                    for tm in re.finditer(r"\[([^\]]+)\]", m_str):
                        tag_tok = normalize_vietnamese_tone_modern(tm.group(1).strip()).upper()
                        if tag_tok and re.match(r"^[A-ZÀ-ỸĐ]+$", tag_tok):
                            tag_counts[tag_tok] += 1
                    cleaned = _clean_kanji_meaning(m_str)
                    if not cleaned:
                        continue
                    if "Hán văn Nhật Bản dùng như chữ" in cleaned:
                        continue
                    is_cross_ref_only = False
                    if cleaned not in clean_meanings:
                        clean_meanings.append(cleaned)

                radical_char = None
                if len(row) >= 6 and isinstance(row[5], dict):
                    rad_str = str(row[5].get("Radical", ""))
                    for ch in rad_str:
                        if is_kanji(ch) or (0x2E80 <= ord(ch) <= 0x2FDF):
                            radical_char = ch
                            break

                result[lit] = {
                    "tokens": hv_tokens,
                    "tag_counts": tag_counts,
                    "meanings": [] if is_cross_ref_only else clean_meanings,
                    "radical_char": radical_char,
                }

    print(f"[load] KanjiDictVN: {len(result)} characters")
    return result


def resolve_kanji_han_viet(
    literal: str,
    kanjidict_vn: dict[str, dict[str, Any]],
    unihan_hv: dict[str, list[str]],
    unihan_variants: dict[str, list[str]],
) -> tuple[str, str, str, str | None]:
    """
    Strictly select single primary `han_viet`, comma-separated `han_viet_alt`,
    cleaned `meaning_vi`, and `radical_char` for a Kanji literal.

    Priority:
      1. Curated Joyo primary map (`CURATED_PRIMARY_HAN_VIET`)
      2. KanjiDictVN (`literal`, then Shinjitai->Kyujitai / Unihan variants),
         ranking multi-reading candidates by Unihan agreement & definition tag count
      3. Unihan `kVietnamese` last-resort fallback
    """
    kd_direct = kanjidict_vn.get(literal)
    variant_chars: list[str] = []
    if literal in SHINJITAI_TO_KYUJITAI:
        variant_chars.append(SHINJITAI_TO_KYUJITAI[literal])
    for v in unihan_variants.get(literal, []):
        if v not in variant_chars:
            variant_chars.append(v)

    kd_variant = None
    for vc in variant_chars:
        candidate = kanjidict_vn.get(vc)
        if candidate and (candidate["tokens"] or candidate["meanings"]):
            kd_variant = candidate
            break

    # Collect candidate readings and meanings
    tokens: list[str] = []
    tag_counts: Counter[str] = Counter()
    if kd_direct and kd_direct["tokens"]:
        tokens.extend(kd_direct["tokens"])
        tag_counts.update(kd_direct["tag_counts"])
    elif kd_variant and kd_variant["tokens"]:
        tokens.extend(kd_variant["tokens"])
        tag_counts.update(kd_variant["tag_counts"])

    # Also gather variant tokens if missing meanings/tags
    if not tag_counts and kd_variant:
        tag_counts.update(kd_variant["tag_counts"])

    unihan_list = unihan_hv.get(literal) or []
    if not tokens and unihan_list:
        tokens.extend(unihan_list)

    # Deduplicate tokens preserving insertion
    dedup_tokens: list[str] = []
    for t in tokens:
        if t not in dedup_tokens:
            dedup_tokens.append(t)
    for ut in unihan_list:
        if ut not in dedup_tokens:
            dedup_tokens.append(ut)

    # Pick primary reading
    primary = ""
    if literal in CURATED_PRIMARY_HAN_VIET:
        primary = normalize_vietnamese_tone_modern(CURATED_PRIMARY_HAN_VIET[literal]).upper()
        if primary not in dedup_tokens:
            dedup_tokens.insert(0, primary)
    elif dedup_tokens:
        unihan_primary = unihan_list[0] if unihan_list else None
        # Rank KanjiDictVN readings:
        # 1) Matches Unihan kVietnamese primary (when present in KanjiDictVN tokens)
        # 2) Highest definition tag count in KanjiDictVN
        # 3) Original order
        kd_set = set((kd_direct or {}).get("tokens", []) or (kd_variant or {}).get("tokens", []))
        if unihan_primary and unihan_primary in kd_set:
            primary = unihan_primary
        else:
            primary = max(
                dedup_tokens,
                key=lambda tok: (
                    1 if tok in kd_set else 0,
                    tag_counts.get(tok, 0),
                    -dedup_tokens.index(tok),
                ),
            )

    alt_list = [t for t in dedup_tokens if t != primary]
    han_viet_alt = ", ".join(alt_list)

    # Clean meaning_vi: prefer direct KanjiDictVN clean meanings, fall back to variant clean meanings
    clean_meanings: list[str] = []
    if kd_direct and kd_direct["meanings"]:
        clean_meanings = kd_direct["meanings"]
    elif kd_variant and kd_variant["meanings"]:
        clean_meanings = kd_variant["meanings"]

    meaning_vi = "; ".join(clean_meanings[:6])
    radical_char = (kd_direct or {}).get("radical_char") or (kd_variant or {}).get("radical_char")
    return primary, han_viet_alt, meaning_vi, radical_char


def load_hoc_tieng_nhat(
    raw_dir: Path,
) -> tuple[dict[str, dict[str, Any]], dict[str, int], list[dict[str, Any]]]:
    """
    Load meiiie/hoc-tieng-nhat JLPT N5..N1 JSONs.
    Merges JLPT levels with `merge_jlpt` (easiest level wins: N5 > N4 > ... > N1).
    """
    vi_by_key: dict[str, dict[str, Any]] = {}
    jlpt_map: dict[str, int] = {}
    linked_examples: list[dict[str, Any]] = []
    seen_ex_ids: set[int] = set()
    next_synth_ex_id = 700_000_000

    for lvl_num in (5, 4, 3, 2, 1):
        p = raw_dir / f"htn_n{lvl_num}.json"
        if not p.exists():
            continue
        items = json.loads(p.read_text(encoding="utf-8"))
        for item in items:
            kanji = (item.get("kanji") or "").strip()
            kana = (item.get("kana") or "").strip()
            v_gloss = (item.get("v") or "").strip()
            pos = (item.get("pos") or "").strip()
            jmdict_id = item.get("jmdict")
            level = parse_jlpt_str(item.get("level")) or lvl_num

            if jmdict_id:
                k_id = str(jmdict_id)
                jlpt_map[k_id] = merge_jlpt(jlpt_map.get(k_id), level) or level
            if kanji and kana:
                k_pair = f"{kanji}|{kana}"
                jlpt_map[k_pair] = merge_jlpt(jlpt_map.get(k_pair), level) or level
            elif kana:
                k_kana = f"{kana}|{kana}"
                jlpt_map[k_kana] = merge_jlpt(jlpt_map.get(k_kana), level) or level

            if v_gloss:
                entry_info = {
                    "gloss_vi": [normalize_vietnamese_tone_modern(g.strip()) for g in re.split(r"[;]", v_gloss) if g.strip()],
                    "pos": [p_item.strip() for p_item in pos.split(",") if p_item.strip()] if pos else [],
                    "jlpt": level,
                }
                if jmdict_id:
                    vi_by_key.setdefault(str(jmdict_id), entry_info)
                if kanji and kana:
                    vi_by_key.setdefault(f"{kanji}|{kana}", entry_info)
                elif kana:
                    vi_by_key.setdefault(f"{kana}|{kana}", entry_info)

            ex = item.get("example")
            if isinstance(ex, dict) and jmdict_id and str(jmdict_id).isdigit():
                ex_id = ex.get("id")
                jp_text = (ex.get("text") or "").strip()
                tr = ex.get("translation") if isinstance(ex.get("translation"), dict) else {}
                vi_text = (tr.get("text") or "").strip()
                if jp_text and vi_text:
                    if ex_id is not None and str(ex_id).isdigit():
                        ex_int = int(ex_id)
                    else:
                        ex_int = next_synth_ex_id
                        next_synth_ex_id += 1
                    if ex_int not in seen_ex_ids:
                        seen_ex_ids.add(ex_int)
                        furi_raw = ex.get("furigana") or []
                        furi = [
                            {"t": seg.get("base", ""), "r": seg.get("ruby")}
                            for seg in furi_raw
                            if isinstance(seg, dict) and seg.get("base")
                        ]
                        linked_examples.append({
                            "id": ex_int,
                            "jp_text": jp_text,
                            "jp_furigana": furi,
                            "jp_reading": "",
                            "vi_text": normalize_vietnamese_tone_modern(vi_text),
                            "source": "htn_tatoeba_vie",
                            "vocab_ids": [int(jmdict_id)],
                            "grammar_ids": [],
                        })
    print(f"[load] hoc-tieng-nhat N5-N1: {len(vi_by_key)} keys, {len(linked_examples)} linked J-V examples")
    return vi_by_key, jlpt_map, linked_examples


def _extract_yomitan_text(gloss_item: Any) -> str:
    if isinstance(gloss_item, str):
        return gloss_item
    if isinstance(gloss_item, dict):
        content = gloss_item.get("content")
        if isinstance(content, str):
            return content
        if isinstance(content, list):
            return " ".join(_extract_yomitan_text(c) for c in content)
        if isinstance(content, dict):
            return _extract_yomitan_text(content)
    if isinstance(gloss_item, list):
        return " ".join(_extract_yomitan_text(c) for c in gloss_item)
    return ""


def load_javidic_zip(
    zip_path: Path,
) -> tuple[dict[str, list[dict[str, Any]]], list[dict[str, Any]]]:
    senses_by_key: dict[str, list[dict[str, Any]]] = {}
    extracted_examples: list[dict[str, Any]] = []
    next_ex_id = 900_000_000
    seen_ex_text: set[str] = set()

    if not zip_path.exists():
        return senses_by_key, extracted_examples

    with zipfile.ZipFile(zip_path, "r") as zf:
        for name in sorted(zf.namelist()):
            if not name.startswith("term_bank_") or not name.endswith(".json"):
                continue
            rows = json.loads(zf.read(name).decode("utf-8"))
            for row in rows:
                if len(row) < 7:
                    continue
                term = str(row[0]).strip()
                reading = str(row[1]).strip() or term
                pos_raw = str(row[2]).strip()
                gloss_list = row[5] if isinstance(row[5], list) else []
                seq = row[6]

                pos_tags = [p for p in pos_raw.split() if p]
                vi_glosses: list[str] = []

                for g_item in gloss_list:
                    text = _extract_yomitan_text(g_item)
                    if not text:
                        continue
                    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
                    i = 0
                    while i < len(lines):
                        ln = lines[i]
                        if (ln.startswith("「") and ln.endswith("」")) or (ln.startswith("〘") and ln.endswith("〙")):
                            i += 1
                            continue
                        if ln.endswith(":") and i + 1 < len(lines):
                            jp_ex = ln[:-1].strip()
                            vi_ex = lines[i + 1].strip().rstrip(" .")
                            if (
                                len(jp_ex) >= 4
                                and len(vi_ex) >= 4
                                and jp_ex not in seen_ex_text
                                and isinstance(seq, int)
                                and seq > 0
                                and len(extracted_examples) < 40_000
                            ):
                                seen_ex_text.add(jp_ex)
                                extracted_examples.append({
                                    "id": next_ex_id,
                                    "jp_text": jp_ex,
                                    "jp_furigana": [],
                                    "jp_reading": "",
                                    "vi_text": normalize_vietnamese_tone_modern(vi_ex),
                                    "source": "javidic",
                                    "vocab_ids": [seq],
                                    "grammar_ids": [],
                                })
                                next_ex_id += 1
                            i += 2
                            continue
                        cleaned = normalize_vietnamese_tone_modern(re.sub(r"^[\-\*•]+\s*", "", ln).strip().rstrip("."))
                        if cleaned and not is_raw_pos_tag_line(cleaned) and cleaned not in vi_glosses:
                            vi_glosses.append(cleaned)
                        i += 1

                if not vi_glosses:
                    continue

                sense_objs = [{"pos": pos_tags, "gloss_vi": vi_glosses[:5], "notes": ""}]
                if isinstance(seq, int) and seq > 0:
                    senses_by_key.setdefault(str(seq), sense_objs)
                senses_by_key.setdefault(f"{term}|{reading}", sense_objs)

    print(f"[load] javidic.zip: {len(senses_by_key)} keys, {len(extracted_examples)} J-V examples")
    return senses_by_key, extracted_examples


def load_hoang8f_jdict_zip(zip_path: Path) -> dict[str, list[dict[str, Any]]]:
    senses_by_key: dict[str, list[dict[str, Any]]] = {}
    if not zip_path.exists():
        return senses_by_key

    with zipfile.ZipFile(zip_path, "r") as zf:
        for name in sorted(zf.namelist()):
            if not name.startswith("term_bank_") or not name.endswith(".json"):
                continue
            rows = json.loads(zf.read(name).decode("utf-8"))
            for row in rows:
                if len(row) < 7:
                    continue
                term = str(row[0]).strip()
                reading = str(row[1]).strip() or term
                pos_raw = str(row[2]).strip()
                gloss_list = row[5] if isinstance(row[5], list) else []
                seq = row[6]

                pos_tags = [p for p in pos_raw.split() if p]
                vi_glosses: list[str] = []

                for g_item in gloss_list:
                    text = _extract_yomitan_text(g_item)
                    if not text:
                        continue
                    for raw_ln in text.splitlines():
                        ln = raw_ln.strip()
                        if not ln or ln.startswith("*"):
                            continue
                        cleaned = normalize_vietnamese_tone_modern(re.sub(r"^[\-\•]+\s*", "", ln).strip())
                        if cleaned and not is_raw_pos_tag_line(cleaned) and looks_vietnamese(cleaned) and cleaned not in vi_glosses:
                            vi_glosses.append(cleaned)

                if not vi_glosses:
                    continue

                sense_objs = [{"pos": pos_tags, "gloss_vi": vi_glosses[:5], "notes": ""}]
                if isinstance(seq, int) and seq > 0:
                    senses_by_key.setdefault(str(seq), sense_objs)
                senses_by_key.setdefault(f"{term}|{reading}", sense_objs)

    print(f"[load] hoang8f_jdict.zip (Vietnamese entries): {len(senses_by_key)} keys")
    return senses_by_key


def load_openjlpt(
    sqlite_path: Path,
) -> tuple[dict[str, int], dict[str, dict[str, Any]], list[dict[str, Any]], list[dict[str, Any]]]:
    vocab_jlpt: dict[str, int] = {}
    kanji_meta: dict[str, dict[str, Any]] = {}
    grammar_rows: list[dict[str, Any]] = []
    grammar_examples: list[dict[str, Any]] = []

    if not sqlite_path.exists():
        return vocab_jlpt, kanji_meta, grammar_rows, grammar_examples

    conn = sqlite3.connect(f"file:{sqlite_path}?mode=ro", uri=True)
    try:
        for word, reading, level, jmdict_id in conn.execute(
            "SELECT word, reading, level, jmdict_id FROM vocab"
        ):
            lvl = parse_jlpt_str(level)
            if not lvl:
                continue
            if jmdict_id:
                k_id = str(jmdict_id)
                vocab_jlpt[k_id] = merge_jlpt(vocab_jlpt.get(k_id), lvl) or lvl
            if word and reading:
                k_pair = f"{word}|{reading}"
                vocab_jlpt[k_pair] = merge_jlpt(vocab_jlpt.get(k_pair), lvl) or lvl
            elif word:
                k_word = f"{word}|{word}"
                vocab_jlpt[k_word] = merge_jlpt(vocab_jlpt.get(k_word), lvl) or lvl
            elif reading:
                k_read = f"{reading}|{reading}"
                vocab_jlpt[k_read] = merge_jlpt(vocab_jlpt.get(k_read), lvl) or lvl

        for char, level, radical in conn.execute("SELECT character, level, radical FROM kanji"):
            if not char:
                continue
            lvl = parse_jlpt_str(level)
            existing_lvl = kanji_meta.get(char, {}).get("jlpt_level")
            kanji_meta[char] = {
                "jlpt_level": merge_jlpt(existing_lvl, lvl),
                "radical_char": radical,
            }

        curated_vi_grammar = get_curated_vietnamese_grammar_map()
        next_gid = 100
        next_ex_id = 800_000_000

        for _, pattern, reading, romaji, level, meaning, formation, examples_json, notes in conn.execute(
            "SELECT id, pattern, reading, romaji, level, meaning, formation, examples, notes FROM grammar ORDER BY level DESC, id ASC"
        ):
            pattern_clean = (pattern or "").strip()
            if not pattern_clean:
                continue
            plain_kana = (reading or pattern_clean).replace("〜", "").replace("~", "").strip()
            plain_kana = re.sub(r"（[^）]*）|\([^)]*\)", "", plain_kana).strip() or pattern_clean
            lvl = parse_jlpt_str(level)

            vi_override = curated_vi_grammar.get(pattern_clean) or curated_vi_grammar.get(plain_kana)
            if vi_override:
                short_vi = vi_override["short_meaning_vi"]
                expl_vi = vi_override["explanation_vi"]
                form_str = vi_override.get("formation") or (formation or "")
                notes_str = vi_override.get("notes_vi") or (notes or "")
            else:
                en_meaning = (meaning or "").strip()
                en_notes = (notes or "").strip()
                short_vi = f"[EN] {en_meaning}" if en_meaning else pattern_clean
                expl_vi = f"[EN] {en_meaning}" + (f"\n\n{en_notes}" if en_notes else "")
                form_str = (formation or "").strip()
                notes_str = ""

            gid = next_gid
            next_gid += 1
            grammar_rows.append({
                "id": gid,
                "pattern": pattern_clean,
                "pattern_kana": plain_kana,
                "pattern_romaji": (romaji or kana_to_romaji(plain_kana)).strip().lower(),
                "jlpt_level": lvl,
                "short_meaning_vi": short_vi,
                "explanation_vi": expl_vi,
                "formation": form_str,
                "notes_vi": notes_str,
            })

            if examples_json:
                try:
                    ex_list = json.loads(examples_json)
                except Exception:
                    ex_list = []
                for ex in ex_list:
                    if not isinstance(ex, dict):
                        continue
                    jp = (ex.get("ja") or "").strip()
                    en = (ex.get("en") or "").strip()
                    furi_str = (ex.get("furigana") or "").strip()
                    if jp and en:
                        grammar_examples.append({
                            "id": next_ex_id,
                            "jp_text": jp,
                            "jp_furigana": parse_brace_furigana(furi_str),
                            "jp_reading": "",
                            "vi_text": f"[EN] {en}",
                            "source": "openjlpt",
                            "vocab_ids": [],
                            "grammar_ids": [gid],
                        })
                        next_ex_id += 1
    finally:
        conn.close()

    print(f"[load] OpenJLPT: {len(vocab_jlpt)} vocab JLPT, {len(kanji_meta)} kanji, {len(grammar_rows)} grammar")
    return vocab_jlpt, kanji_meta, grammar_rows, grammar_examples


def get_curated_vietnamese_grammar_map() -> dict[str, dict[str, str]]:
    entries = [
        {
            "pattern": "〜ている", "kana": "ている",
            "short_meaning_vi": "đang làm gì / trạng thái đang tiếp diễn",
            "formation": "V-て + いる / います",
            "explanation_vi": "Diễn tả: (1) Hành động đang diễn ra tại thời điểm nói; (2) Trạng thái kết quả còn duy trì; (3) Thói quen hoặc nghề nghiệp lặp đi lặp lại.",
            "notes_vi": "Trong khẩu ngữ thường lược âm い thành 〜てる (食べてる, 勉強してる).",
        },
        {
            "pattern": "〜たい", "kana": "たい",
            "short_meaning_vi": "muốn làm gì đó",
            "formation": "V(bỏ ます) + たい",
            "explanation_vi": "Diễn tả mong muốn, nguyện vọng của bản thân người nói muốn thực hiện một hành động (chia như tính từ đuôi い).",
            "notes_vi": "Ngôi thứ 3 dùng 〜たがっている.",
        },
        {
            "pattern": "〜てしまう", "kana": "てしまう",
            "short_meaning_vi": "lỡ làm gì / hoàn thành xong xuôi",
            "formation": "V-て + しまう (khẩu ngữ: 〜ちゃう / 〜じゃう)",
            "explanation_vi": "(1) Tiếc nuối khi lỡ làm việc không mong muốn; (2) Hoàn thành trọn vẹn một hành động.",
            "notes_vi": "Khẩu ngữ: てしまう → ちゃう, でしまう → じゃう.",
        },
        {
            "pattern": "〜ことができる", "kana": "ことができる",
            "short_meaning_vi": "có thể làm gì đó",
            "formation": "V(thể từ điển) + ことができる / N + ができる",
            "explanation_vi": "Diễn tả năng lực hoặc khả năng thực hiện một hành động (trang trọng hơn động từ thể khả năng).",
            "notes_vi": "",
        },
        {
            "pattern": "〜なければならない", "kana": "なければならない",
            "short_meaning_vi": "phải làm gì đó",
            "formation": "V(thể ない bỏ い) + ければならない",
            "explanation_vi": "Diễn tả nghĩa vụ, sự bắt buộc phải làm theo quy tắc hoặc trách nhiệm.",
            "notes_vi": "Khẩu ngữ: 〜なきゃ / 〜なくちゃ.",
        },
        {
            "pattern": "〜わけではない", "kana": "わけではない",
            "short_meaning_vi": "không hẳn là / không có nghĩa là",
            "formation": "V/A(thể thông thường) + わけではない",
            "explanation_vi": "Phủ định một phần hoặc bác bỏ suy luận/hiểu lầm mà người nghe có thể nghĩ tới.",
            "notes_vi": "Thường đi kèm 必ずしも (không nhất thiết).",
        },
        {
            "pattern": "〜ばかり", "kana": "ばかり",
            "short_meaning_vi": "toàn là / chỉ toàn / vừa mới",
            "formation": "N + ばかり / V-て + ばかりいる / V-た + ばかり",
            "explanation_vi": "Với N / V-て: chỉ toàn làm một việc gì (sắc thái chê nhẹ). Với V-た: vừa mới làm xong.",
            "notes_vi": "",
        },
        {
            "pattern": "〜は", "kana": "は",
            "short_meaning_vi": "trợ từ chỉ chủ đề câu (thì, là)",
            "formation": "Danh từ + は",
            "explanation_vi": "Đánh dấu chủ đề chính của câu (phát âm là 'wa'). Giới thiệu đối tượng mà phần vị ngữ phía sau giải thích.",
            "notes_vi": "Phân biệt với が (nhấn mạnh chủ thể mới).",
        },
        {
            "pattern": "〜が", "kana": "が",
            "short_meaning_vi": "trợ từ chỉ chủ ngữ / nhưng",
            "formation": "Danh từ + が / Mệnh đề 1 + が + Mệnh đề 2",
            "explanation_vi": "(1) Đánh dấu chủ ngữ khi giới thiệu thông tin mới hoặc dùng với từ nghi vấn; (2) Nối hai mệnh đề mang nghĩa 'nhưng'.",
            "notes_vi": "Dùng với 好き, ほしい, わかる, 上手.",
        },
        {
            "pattern": "〜てください", "kana": "てください",
            "short_meaning_vi": "hãy làm gì đó (yêu cầu lịch sự)",
            "formation": "V-て + ください",
            "explanation_vi": "Dùng để nhờ vả, hướng dẫn hoặc yêu cầu người nghe thực hiện một hành động lịch sự.",
            "notes_vi": "",
        },
        {
            "pattern": "〜てもいい", "kana": "てもいい",
            "short_meaning_vi": "làm gì đó cũng được (xin phép)",
            "formation": "V-て + もいい(です)",
            "explanation_vi": "Dùng để xin phép (〜てもいいですか) hoặc cho phép ai đó làm việc gì.",
            "notes_vi": "",
        },
        {
            "pattern": "〜てはいけない", "kana": "てはいけない",
            "short_meaning_vi": "không được phép làm gì",
            "formation": "V-て + はいけない / はいけません",
            "explanation_vi": "Diễn tả sự cấm đoán theo quy định, luật lệ hoặc lời khuyên mạnh.",
            "notes_vi": "",
        },
        {
            "pattern": "〜たことがある", "kana": "たことがある",
            "short_meaning_vi": "đã từng làm gì (kinh nghiệm)",
            "formation": "V-た + ことがある / あります",
            "explanation_vi": "Diễn tả trải nghiệm trong quá khứ (đã từng làm việc gì đó ít nhất một lần).",
            "notes_vi": "",
        },
        {
            "pattern": "〜ほうがいい", "kana": "ほうがいい",
            "short_meaning_vi": "nên làm / không nên làm (lời khuyên)",
            "formation": "V-た / V-ない + ほうがいい",
            "explanation_vi": "Đưa ra lời khuyên hoặc gợi ý lựa chọn tốt hơn cho người nghe.",
            "notes_vi": "",
        },
        {
            "pattern": "〜と思う", "kana": "とおもう",
            "short_meaning_vi": "tôi nghĩ rằng...",
            "formation": "Thể thông thường + と思う / と思います",
            "explanation_vi": "Diễn tả suy nghĩ, quan điểm hoặc phán đoán cá nhân của người nói.",
            "notes_vi": "",
        },
        {
            "pattern": "〜から", "kana": "から",
            "short_meaning_vi": "vì... nên... / từ (thời gian, địa điểm)",
            "formation": "Mệnh đề (lý do) + から + Kết quả",
            "explanation_vi": "Nêu lý do mang tính chủ quan của người nói, hoặc chỉ điểm bắt đầu về thời gian/không gian.",
            "notes_vi": "",
        },
        {
            "pattern": "〜ので", "kana": "ので",
            "short_meaning_vi": "vì... nên... (khách quan, lịch sự)",
            "formation": "V/A-i(thông thường) + ので / N・A-na + なので",
            "explanation_vi": "Diễn tả nguyên nhân–kết quả khách quan, mềm mại và lịch sự hơn から.",
            "notes_vi": "",
        },
        {
            "pattern": "〜ようになる", "kana": "ようになる",
            "short_meaning_vi": "trở nên có thể / bắt đầu trở nên",
            "formation": "V(thể từ điển / khả năng / ない) + ようになる",
            "explanation_vi": "Diễn tả sự thay đổi dần dần về năng lực hoặc thói quen.",
            "notes_vi": "",
        },
        {
            "pattern": "〜ようにする", "kana": "ようにする",
            "short_meaning_vi": "cố gắng làm / chú ý không làm",
            "formation": "V(thể từ điển / ない) + ようにする",
            "explanation_vi": "Diễn tả nỗ lực có ý thức để hình thành hoặc duy trì một thói quen.",
            "notes_vi": "",
        },
        {
            "pattern": "〜てみる", "kana": "てみる",
            "short_meaning_vi": "thử làm gì đó",
            "formation": "V-て + みる",
            "explanation_vi": "Diễn tả việc thử thực hiện một hành động để xem kết quả ra sao.",
            "notes_vi": "",
        },
        {
            "pattern": "〜ておく", "kana": "ておく",
            "short_meaning_vi": "làm sẵn trước / cứ để nguyên",
            "formation": "V-て + おく (khẩu ngữ: 〜とく)",
            "explanation_vi": "Chuẩn bị sẵn một việc gì trước cho mục đích sắp tới, hoặc giữ nguyên trạng thái.",
            "notes_vi": "",
        },
        {
            "pattern": "〜かもしれない", "kana": "かもしれない",
            "short_meaning_vi": "có lẽ / có khả năng là",
            "formation": "Thể thông thường (bỏ だ với N/A-na) + かもしれない",
            "explanation_vi": "Diễn tả phỏng đoán không chắc chắn (~30–50% khả năng).",
            "notes_vi": "",
        },
        {
            "pattern": "〜はずだ", "kana": "はずだ",
            "short_meaning_vi": "chắc chắn là / lẽ ra phải là",
            "formation": "V/A-i + はずだ / A-na + なはずだ / N + のはずだ",
            "explanation_vi": "Diễn tả suy đoán có căn cứ logic rõ ràng từ người nói.",
            "notes_vi": "",
        },
        {
            "pattern": "〜ために", "kana": "ために",
            "short_meaning_vi": "để (mục đích) / vì (nguyên nhân)",
            "formation": "V(thể từ điển) + ために / N + のために",
            "explanation_vi": "Diễn tả mục đích có ý chí (với V-る) hoặc nguyên nhân (với V-た / N).",
            "notes_vi": "",
        },
        {
            "pattern": "〜のに", "kana": "のに",
            "short_meaning_vi": "mặc dù... vậy mà...",
            "formation": "V/A-i + のに / N・A-na + なのに",
            "explanation_vi": "Diễn tả kết quả trái ngược với dự đoán, kèm sắc thái ngạc nhiên hoặc thất vọng.",
            "notes_vi": "",
        },
    ]
    out: dict[str, dict[str, str]] = {}
    for e in entries:
        out[e["pattern"]] = e
        out[e["kana"]] = e
    return out


# ---------------------------------------------------------------------------
# Compound Hán-Việt Builder
# ---------------------------------------------------------------------------

def compute_vocab_han_viet(
    headword: str,
    primary_gloss_vi: str,
    kanji_readings_map: dict[str, tuple[str, list[str]]],
) -> str:
    """
    Build clean uppercase compound Hán-Việt for a vocabulary `headword`.
      1. Curated compound override (`音楽` -> `ÂM NHẠC`, `銀行` -> `NGÂN HÀNG`, etc.).
      2. Extract Kanji in order, resolving `々` (`人々` -> `NHÂN NHÂN`, `時々` -> `THỜI THỜI`),
         ignoring hiragana/katakana/okurigana/punctuation.
      3. Never emit partial/broken Hán-Việt if any Kanji lacks a primary reading.
      4. Context-match against `primary_gloss_vi` for 2–4 Kanji compounds when gloss equals
         an exact combination of each Kanji's valid readings.
    """
    if headword in CURATED_COMPOUND_HAN_VIET:
        return normalize_vietnamese_tone_modern(CURATED_COMPOUND_HAN_VIET[headword]).upper()

    seq = extract_kanji_sequence_with_iteration(headword)
    if not seq:
        return ""

    primaries: list[str] = []
    all_options: list[list[str]] = []
    for ch in seq:
        info = kanji_readings_map.get(ch)
        if not info or not info[0]:
            return ""
        prim, alts = info
        primaries.append(prim)
        opts = [prim] + [a for a in alts if a != prim]
        all_options.append(opts)

    # Context-aware disambiguation for 2..4 Kanji compounds whose gloss directly reflects Hán-Việt
    if 2 <= len(seq) <= 4 and any(len(o) > 1 for o in all_options):
        gloss_norm = normalize_vietnamese_ascii(re.split(r"[,;/(]", primary_gloss_vi)[0])
        if gloss_norm:
            # Cap combinations to avoid combinatorial blowup
            total_combos = 1
            for opts in all_options:
                total_combos *= len(opts)
            if total_combos <= 64:
                for combo in itertools.product(*all_options):
                    joined_ascii = normalize_vietnamese_ascii(" ".join(combo))
                    if joined_ascii == gloss_norm:
                        return " ".join(combo)

    return " ".join(primaries)


# ---------------------------------------------------------------------------
# Core XML / TSV Stream Parsers
# ---------------------------------------------------------------------------

def _jmdict_priority_rank(pri_tags: list[str], jlpt_level: int | None) -> tuple[int, int | None]:
    is_common = 0
    best_rank: int | None = None

    for tag in pri_tags:
        if tag == "ichi1":
            is_common = 1
            best_rank = min(best_rank or 999999, 500)
        elif tag == "news1":
            is_common = 1
            best_rank = min(best_rank or 999999, 650)
        elif tag == "spec1":
            is_common = 1
            best_rank = min(best_rank or 999999, 750)
        elif tag.startswith("nf") and tag[2:].isdigit():
            nf = int(tag[2:])
            is_common = 1
            best_rank = min(best_rank or 999999, 100 + nf * 50)
        elif tag in ("ichi2", "news2", "spec2", "gai1"):
            is_common = 1
            best_rank = min(best_rank or 999999, 3000)

    if jlpt_level:
        jlpt_rank = {5: 300, 4: 800, 3: 1600, 2: 2800, 1: 4200}.get(jlpt_level, 5000)
        best_rank = min(best_rank, jlpt_rank) if best_rank is not None else jlpt_rank
        if jlpt_level >= 3:
            is_common = 1

    return is_common, best_rank


def iter_jmdict(
    jmdict_path: Path,
    htn_vi: dict[str, dict[str, Any]],
    javidic_vi: dict[str, list[dict[str, Any]]],
    hoang8f_vi: dict[str, list[dict[str, Any]]],
    jlpt_map: dict[str, int],
    kanji_readings_map: dict[str, tuple[str, list[str]]],
    limit: int | None = None,
) -> Iterator[dict[str, Any]]:
    yielded = 0

    with open_maybe_gz(jmdict_path) as fh:
        context = ET.iterparse(fh, events=("end",))
        for _, elem in context:
            if elem.tag != "entry":
                continue

            ent_seq_el = elem.find("ent_seq")
            if ent_seq_el is None or not ent_seq_el.text:
                elem.clear()
                continue
            ent_id = int(ent_seq_el.text.strip())
            key_seq = str(ent_id)

            kanji_forms: list[str] = []
            pri_tags: list[str] = []
            for k_ele in elem.findall("k_ele"):
                keb = k_ele.findtext("keb")
                if keb:
                    kanji_forms.append(keb)
                for pri in k_ele.findall("ke_pri"):
                    if pri.text:
                        pri_tags.append(pri.text)

            reading_forms: list[str] = []
            for r_ele in elem.findall("r_ele"):
                reb = r_ele.findtext("reb")
                if reb:
                    reading_forms.append(reb)
                for pri in r_ele.findall("re_pri"):
                    if pri.text:
                        pri_tags.append(pri.text)

            if not reading_forms:
                elem.clear()
                continue

            headword = kanji_forms[0] if kanji_forms else reading_forms[0]
            reading = reading_forms[0]
            alt_forms = [f for f in (kanji_forms + reading_forms) if f != headword]
            key_hr = f"{headword}|{reading}"

            hr_candidates: list[str] = [key_hr]
            if kanji_forms:
                for kf in kanji_forms:
                    for rf in reading_forms:
                        pair = f"{kf}|{rf}"
                        if pair != key_hr:
                            hr_candidates.append(pair)
            else:
                for rf in reading_forms:
                    pair = f"{rf}|{rf}"
                    if pair != key_hr:
                        hr_candidates.append(pair)

            # Merge JLPT strictly by ent_seq + exact word|reading pairs (never bare kana homographs)
            curated_jlpt_overrides = {
                "日本": 5, "1582710": 5,
                "勉強": 5, "会社": 5, "図書館": 5,
                "時々": 5, "音楽": 5, "銀行": 5, "旅行": 5,
            }
            jlpt_level = merge_jlpt(
                jlpt_map.get(key_seq),
                curated_jlpt_overrides.get(headword) or curated_jlpt_overrides.get(key_seq),
            )
            for pair in hr_candidates:
                jlpt_level = merge_jlpt(jlpt_level, jlpt_map.get(pair))
            is_common, freq_rank = _jmdict_priority_rank(pri_tags, jlpt_level)

            en_senses: list[dict[str, Any]] = []
            jmdict_pos: list[str] = []
            for sense_el in elem.findall("sense"):
                pos_list = [p.text for p in sense_el.findall("pos") if p.text]
                for p in pos_list:
                    if p not in jmdict_pos:
                        jmdict_pos.append(p)
                glosses = [g.text for g in sense_el.findall("gloss") if g.text]
                if glosses:
                    en_senses.append({"pos": pos_list, "gloss_vi": [f"[EN] {g}" for g in glosses], "notes": ""})

            senses: list[dict[str, Any]] = []
            seen_glosses: set[str] = set()

            def add_sense(pos_list: list[str], glosses: list[str], notes: str = "") -> None:
                fresh = [g for g in glosses if g and not is_raw_pos_tag_line(g) and g.lower() not in seen_glosses]
                if not fresh:
                    return
                for g in fresh:
                    seen_glosses.add(g.lower())
                senses.append({"pos": pos_list or jmdict_pos[:2], "gloss_vi": fresh, "notes": notes})

            htn_entry = htn_vi.get(key_seq)
            if not htn_entry:
                for pair in hr_candidates:
                    htn_entry = htn_vi.get(pair)
                    if htn_entry:
                        break
            if htn_entry:
                add_sense(htn_entry["pos"], htn_entry["gloss_vi"])

            javidic_list = javidic_vi.get(key_seq)
            if not javidic_list:
                for pair in hr_candidates:
                    javidic_list = javidic_vi.get(pair)
                    if javidic_list:
                        break
            if javidic_list:
                for s in javidic_list:
                    add_sense(s.get("pos", []), s.get("gloss_vi", []), s.get("notes", ""))

            hoang_list = hoang8f_vi.get(key_seq)
            if not hoang_list:
                for pair in hr_candidates:
                    hoang_list = hoang8f_vi.get(pair)
                    if hoang_list:
                        break
            if hoang_list:
                for s in hoang_list:
                    add_sense(s.get("pos", []), s.get("gloss_vi", []), s.get("notes", ""))

            if not senses:
                senses = en_senses

            all_pos: list[str] = []
            all_glosses: list[str] = []
            for s in senses:
                for p in s.get("pos", []):
                    if p not in all_pos:
                        all_pos.append(p)
                all_glosses.extend(s.get("gloss_vi", []))

            if not all_glosses:
                elem.clear()
                continue

            primary_gloss_vi = all_glosses[0]
            meanings_vi = "; ".join(all_glosses[:8])
            furigana = [{"t": headword, "r": reading if kanji_forms else None}]
            han_viet = compute_vocab_han_viet(headword, primary_gloss_vi, kanji_readings_map)

            yield {
                "id": ent_id,
                "headword": headword,
                "reading": reading,
                "furigana": furigana,
                "alt_forms": alt_forms[:6],
                "romaji": kana_to_romaji(reading),
                "jlpt_level": jlpt_level,
                "is_common": is_common,
                "frequency_rank": freq_rank,
                "pos_tags": all_pos[:4],
                "primary_gloss_vi": primary_gloss_vi,
                "meanings_vi": meanings_vi,
                "han_viet": han_viet,
                "senses": senses[:6],
            }

            elem.clear()
            yielded += 1
            if limit and yielded >= limit:
                break


def parse_kanjivg_paths(kanjivg_path: Path | None) -> dict[str, list[str]]:
    strokes_by_char: dict[str, list[str]] = {}
    if not kanjivg_path or not kanjivg_path.exists():
        return strokes_by_char

    def extract_paths(root: ET.Element) -> list[str]:
        paths: list[str] = []
        for el in root.iter():
            tag = el.tag.split("}")[-1]
            if tag == "path":
                d = el.attrib.get("d")
                if d:
                    paths.append(d.strip())
        return paths

    if kanjivg_path.is_dir():
        for svg_file in kanjivg_path.glob("*.svg"):
            stem = svg_file.stem.split("-")[0]
            try:
                char = chr(int(stem, 16))
            except ValueError:
                continue
            tree = ET.parse(svg_file)
            paths = extract_paths(tree.getroot())
            if paths:
                strokes_by_char[char] = paths
    else:
        with open_maybe_gz(kanjivg_path) as fh:
            context = ET.iterparse(fh, events=("end",))
            for _, elem in context:
                tag = elem.tag.split("}")[-1]
                if tag == "kanji":
                    kid = elem.attrib.get("id", "")
                    m = re.search(r"([0-9a-fA-F]{4,5})$", kid)
                    if m:
                        char = chr(int(m.group(1), 16))
                        paths = extract_paths(elem)
                        if paths:
                            strokes_by_char[char] = paths
                    elem.clear()

    print(f"[load] KanjiVG stroke paths: {len(strokes_by_char)} characters")
    return strokes_by_char


def parse_kanjidic2(
    kanjidic_path: Path,
    kanjidict_vn: dict[str, dict[str, Any]],
    unihan_hv: dict[str, list[str]],
    unihan_variants: dict[str, list[str]],
    openjlpt_kanji: dict[str, dict[str, Any]],
    kanjivg_map: dict[str, list[str]],
) -> list[dict[str, Any]]:
    kanji_rows: list[dict[str, Any]] = []
    with open_maybe_gz(kanjidic_path) as fh:
        context = ET.iterparse(fh, events=("end",))
        for _, elem in context:
            if elem.tag != "character":
                continue
            literal = elem.findtext("literal")
            if not literal:
                elem.clear()
                continue

            radical_num = None
            for rad in elem.findall("./radical/rad_value"):
                if rad.attrib.get("rad_type") == "classical" and rad.text:
                    radical_num = int(rad.text)
                    break

            misc = elem.find("misc")
            stroke_count = 0
            grade = None
            freq = None
            jlpt = None
            if misc is not None:
                sc = misc.findtext("stroke_count")
                stroke_count = int(sc) if sc else 0
                gr = misc.findtext("grade")
                grade = int(gr) if gr else None
                fr = misc.findtext("freq")
                freq = int(fr) if fr else None
                jl = misc.findtext("jlpt")
                if jl:
                    jlpt = {4: 5, 3: 4, 2: 2, 1: 1}.get(int(jl))

            onyomi: list[str] = []
            kunyomi: list[str] = []
            en_meanings: list[str] = []
            rm = elem.find("reading_meaning")
            if rm is not None:
                for rmgroup in rm.findall("rmgroup"):
                    for r in rmgroup.findall("reading"):
                        r_type = r.attrib.get("r_type")
                        if r.text:
                            if r_type == "ja_on":
                                onyomi.append(r.text)
                            elif r_type == "ja_kun":
                                kunyomi.append(r.text)
                    for m in rmgroup.findall("meaning"):
                        if "m_lang" not in m.attrib and m.text:
                            en_meanings.append(m.text)

            primary_hv, alt_hv, clean_meaning_vi, kd_radical = resolve_kanji_han_viet(
                literal,
                kanjidict_vn=kanjidict_vn,
                unihan_hv=unihan_hv,
                unihan_variants=unihan_variants,
            )

            oj_info = openjlpt_kanji.get(literal, {})
            meaning_vi = clean_meaning_vi or (f"[EN] {'; '.join(en_meanings[:5])}" if en_meanings else "")
            final_jlpt = merge_jlpt(oj_info.get("jlpt_level"), jlpt)
            radical_char = oj_info.get("radical_char") or kd_radical

            kanji_rows.append({
                "literal": literal,
                "han_viet": primary_hv,
                "han_viet_alt": alt_hv,
                "onyomi": onyomi,
                "kunyomi": kunyomi,
                "meaning_vi": meaning_vi,
                "radical_number": radical_num,
                "radical_char": radical_char,
                "stroke_count": stroke_count,
                "jlpt_level": final_jlpt,
                "grade": grade,
                "frequency_rank": freq,
                "stroke_paths": kanjivg_map.get(literal, []),
                "components": [],
            })
            elem.clear()

    print(f"[load] KANJIDIC2 merged: {len(kanji_rows)} Kanji")
    return kanji_rows


def iter_tatoeba_tsv(path: Path, limit: int | None = None) -> Iterator[dict[str, Any]]:
    yielded = 0
    with open(path, "r", encoding="utf-8") as f:
        reader = csv.reader(f, delimiter="\t")
        for idx, cols in enumerate(reader, start=1):
            if not cols or cols[0].startswith("#"):
                continue
            if len(cols) >= 3 and cols[0].isdigit():
                ex_id, jp_text, vi_text = int(cols[0]), cols[1].strip(), cols[2].strip()
                source = cols[3].strip() if len(cols) >= 4 else "tatoeba"
            elif len(cols) >= 2:
                ex_id, jp_text, vi_text = idx, cols[0].strip(), cols[1].strip()
                source = "tatoeba"
            else:
                continue
            yield {
                "id": ex_id,
                "jp_text": jp_text,
                "jp_furigana": [],
                "jp_reading": "",
                "vi_text": normalize_vietnamese_tone_modern(vi_text),
                "source": source,
                "vocab_ids": [],
                "grammar_ids": [],
            }
            yielded += 1
            if limit and yielded >= limit:
                break


# ---------------------------------------------------------------------------
# Sample Dataset (for --mode sample)
# ---------------------------------------------------------------------------

def get_sample_dataset() -> dict[str, Any]:
    vocab = [
        {
            "id": 1576290, "headword": "日本語", "reading": "にほんご",
            "furigana": [{"t": "日", "r": "に"}, {"t": "本", "r": "ほん"}, {"t": "語", "r": "ご"}],
            "alt_forms": [], "jlpt_level": 5, "is_common": 1, "frequency_rank": 120,
            "pos_tags": ["n"], "primary_gloss_vi": "tiếng Nhật", "meanings_vi": "tiếng Nhật; Nhật ngữ",
            "han_viet": "NHẬT BẢN NGỮ",
            "senses": [{"pos": ["Danh từ"], "gloss_vi": ["tiếng Nhật", "Nhật ngữ"], "notes": ""}],
        },
        {
            "id": 1358280, "headword": "食べる", "reading": "たべる",
            "furigana": [{"t": "食", "r": "た"}, {"t": "べる", "r": None}],
            "alt_forms": [], "jlpt_level": 5, "is_common": 1, "frequency_rank": 60,
            "pos_tags": ["v1"], "primary_gloss_vi": "ăn", "meanings_vi": "ăn; dùng bữa",
            "han_viet": "THỰC",
            "senses": [{"pos": ["Động từ"], "gloss_vi": ["ăn", "dùng bữa"], "notes": ""}],
        },
        {
            "id": 1209560, "headword": "学校", "reading": "がっこう",
            "furigana": [{"t": "学", "r": "がっ"}, {"t": "校", "r": "こう"}],
            "alt_forms": [], "jlpt_level": 5, "is_common": 1, "frequency_rank": 110,
            "pos_tags": ["n"], "primary_gloss_vi": "trường học", "meanings_vi": "trường học",
            "han_viet": "HỌC HIỆU",
            "senses": [{"pos": ["Danh từ"], "gloss_vi": ["trường học"], "notes": ""}],
        },
    ]
    kanji = [
        {
            "literal": "日", "han_viet": "NHẬT", "han_viet_alt": "NHỰT",
            "onyomi": ["ニチ", "ジツ"], "kunyomi": ["ひ", "-か"],
            "meaning_vi": "mặt trời, ngày, Nhật Bản", "radical_number": 72, "radical_char": "日",
            "stroke_count": 4, "jlpt_level": 5, "grade": 1, "frequency_rank": 1,
            "stroke_paths": [
                "M 31.5,24.5 L 31.5,84.5",
                "M 33.5,26.0 L 74.5,26.0 L 74.5,83.0",
                "M 33.5,53.0 L 73.5,53.0",
                "M 33.5,81.0 L 73.5,81.0",
            ],
            "components": ["日"],
        },
        {
            "literal": "学", "han_viet": "HỌC", "han_viet_alt": "",
            "onyomi": ["ガク"], "kunyomi": ["まな.ぶ"],
            "meaning_vi": "học tập, trường học", "radical_number": 39, "radical_char": "子",
            "stroke_count": 8, "jlpt_level": 5, "grade": 1, "frequency_rank": 63,
            "stroke_paths": [], "components": [],
        },
    ]
    grammar = [
        {
            "id": 1, "pattern": "〜ている", "pattern_kana": "ている", "pattern_romaji": "teiru",
            "jlpt_level": 5, "short_meaning_vi": "đang làm gì / trạng thái tiếp diễn",
            "explanation_vi": "Diễn tả hành động đang diễn ra hoặc trạng thái kết quả.",
            "formation": "V-て + いる", "notes_vi": "",
        },
    ]
    examples = [
        {
            "id": 5001, "jp_text": "私は毎日日本語を勉強しています。", "jp_furigana": [],
            "jp_reading": "わたしはまいにちにほんごをべんきょうしています。",
            "vi_text": "Tôi học tiếng Nhật mỗi ngày.", "source": "sample",
            "vocab_ids": [1576290], "grammar_ids": [1],
        },
    ]
    return {"vocab": vocab, "kanji": kanji, "grammar": grammar, "examples": examples}


# ---------------------------------------------------------------------------
# Database Builder
# ---------------------------------------------------------------------------

def _batched(iterable: Iterable[Any], batch_size: int) -> Iterator[list[Any]]:
    batch: list[Any] = []
    for item in iterable:
        batch.append(item)
        if len(batch) >= batch_size:
            yield batch
            batch = []
    if batch:
        yield batch


def build_sqlite(
    output_path: Path,
    schema_path: Path,
    vocab_iter: Iterable[dict[str, Any]],
    kanji_iter: Iterable[dict[str, Any]],
    grammar_iter: Iterable[dict[str, Any]],
    example_iter: Iterable[dict[str, Any]],
    source_summary: str,
) -> dict[str, int]:
    output_path.parent.mkdir(parents=True, exist_ok=True)
    if output_path.exists():
        output_path.unlink()

    schema_sql = schema_path.read_text(encoding="utf-8")
    conn = sqlite3.connect(str(output_path))
    vocab_count = 0
    kanji_count = 0
    grammar_count = 0
    example_count = 0

    try:
        conn.execute("PRAGMA page_size = 4096;")
        conn.execute("PRAGMA synchronous = OFF;")
        conn.execute("PRAGMA temp_store = MEMORY;")
        conn.execute("PRAGMA cache_size = -131072;")
        conn.executescript(schema_sql)

        known_kanji: set[str] = set()
        vocab_id_set: set[int] = set()
        grammar_id_set: set[int] = set()
        seen_example_ids: set[int] = set()

        # 1. Insert Kanji
        for batch in _batched(kanji_iter, BATCH_SIZE):
            with conn:
                conn.executemany(
                    """
                    INSERT OR IGNORE INTO kanji (
                        literal, han_viet, han_viet_ascii,
                        han_viet_alt, han_viet_alt_ascii,
                        onyomi, kunyomi, onyomi_romaji, kunyomi_romaji,
                        meaning_vi, meaning_vi_ascii,
                        radical_number, radical_char, stroke_count,
                        jlpt_level, grade, frequency_rank,
                        stroke_paths_json, components_json
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [
                        (
                            k["literal"],
                            k.get("han_viet", ""),
                            normalize_vietnamese_ascii(k.get("han_viet", "")),
                            k.get("han_viet_alt", ""),
                            normalize_vietnamese_ascii(k.get("han_viet_alt", "")),
                            json.dumps(k.get("onyomi", []), ensure_ascii=False),
                            json.dumps(k.get("kunyomi", []), ensure_ascii=False),
                            " ".join(kana_to_romaji(r) for r in k.get("onyomi", [])),
                            " ".join(kana_to_romaji(r.replace(".", "").replace("-", "")) for r in k.get("kunyomi", [])),
                            k.get("meaning_vi", ""),
                            normalize_vietnamese_ascii(k.get("meaning_vi", "")),
                            k.get("radical_number"),
                            k.get("radical_char"),
                            k.get("stroke_count", 0),
                            k.get("jlpt_level"),
                            k.get("grade"),
                            k.get("frequency_rank"),
                            json.dumps(k.get("stroke_paths", []), ensure_ascii=False),
                            json.dumps(k.get("components", []), ensure_ascii=False),
                        )
                        for k in batch
                    ],
                )
            for k in batch:
                known_kanji.add(k["literal"])
            kanji_count += len(batch)

        # 2. Stream Vocabulary + kanji_vocab_links
        for batch in _batched(vocab_iter, BATCH_SIZE):
            kvl_rows: list[tuple[str, int, int]] = []
            vocab_tuples = []
            for v in batch:
                vid = v["id"]
                if vid in vocab_id_set:
                    continue
                vocab_id_set.add(vid)
                hv = v.get("han_viet", "")
                vocab_tuples.append(
                    (
                        vid,
                        v["headword"],
                        v["reading"],
                        json.dumps(v.get("furigana", []), ensure_ascii=False),
                        json.dumps(v.get("alt_forms", []), ensure_ascii=False),
                        v.get("romaji") or kana_to_romaji(v["reading"]),
                        v.get("jlpt_level"),
                        v.get("is_common", 0),
                        v.get("frequency_rank"),
                        json.dumps(v.get("pos_tags", []), ensure_ascii=False),
                        v["primary_gloss_vi"],
                        v["meanings_vi"],
                        normalize_vietnamese_ascii(v["meanings_vi"]),
                        hv,
                        normalize_vietnamese_ascii(hv),
                        json.dumps(v.get("senses", []), ensure_ascii=False),
                    )
                )
                freq = v.get("frequency_rank") or 99999
                priority = (10000 if v.get("is_common") else 0) + max(0, 5000 - freq)
                for ch in extract_kanji_chars(v["headword"]):
                    if ch in known_kanji:
                        kvl_rows.append((ch, vid, priority))

            with conn:
                conn.executemany(
                    """
                    INSERT OR IGNORE INTO vocab (
                        id, headword, reading, furigana_json, alt_forms, romaji,
                        jlpt_level, is_common, frequency_rank, pos_tags,
                        primary_gloss_vi, meanings_vi, meanings_vi_ascii,
                        han_viet, han_viet_ascii, senses_json
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    vocab_tuples,
                )
                if kvl_rows:
                    conn.executemany(
                        "INSERT OR IGNORE INTO kanji_vocab_links (kanji_literal, vocab_id, priority) VALUES (?, ?, ?)",
                        kvl_rows,
                    )
            vocab_count += len(vocab_tuples)

        # 3. Insert Grammar
        for batch in _batched(grammar_iter, BATCH_SIZE):
            with conn:
                conn.executemany(
                    """
                    INSERT OR IGNORE INTO grammar (
                        id, pattern, pattern_kana, pattern_romaji, jlpt_level,
                        short_meaning_vi, explanation_vi, explanation_vi_ascii,
                        formation, notes_vi
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [
                        (
                            g["id"],
                            g["pattern"],
                            g["pattern_kana"],
                            g.get("pattern_romaji") or kana_to_romaji(g["pattern_kana"]),
                            g.get("jlpt_level"),
                            g["short_meaning_vi"],
                            g["explanation_vi"],
                            normalize_vietnamese_ascii(f"{g['short_meaning_vi']} {g['explanation_vi']}"),
                            g.get("formation", ""),
                            g.get("notes_vi", ""),
                        )
                        for g in batch
                    ],
                )
            for g in batch:
                grammar_id_set.add(g["id"])
            grammar_count += len(batch)

        # 4. Stream Examples & Link Tables
        for batch in _batched(example_iter, BATCH_SIZE):
            vel_rows: list[tuple[int, int]] = []
            gel_rows: list[tuple[int, int]] = []
            example_tuples = []
            for ex in batch:
                ex_id = ex["id"]
                if ex_id in seen_example_ids:
                    for vid in ex.get("vocab_ids", []):
                        if vid in vocab_id_set:
                            vel_rows.append((vid, ex_id))
                    for gid in ex.get("grammar_ids", []):
                        if gid in grammar_id_set:
                            gel_rows.append((gid, ex_id))
                    continue
                seen_example_ids.add(ex_id)
                example_tuples.append(
                    (
                        ex_id,
                        ex["jp_text"],
                        json.dumps(ex.get("jp_furigana", []), ensure_ascii=False),
                        ex.get("jp_reading", ""),
                        ex["vi_text"],
                        normalize_vietnamese_ascii(ex["vi_text"]),
                        ex.get("source", "tatoeba"),
                    )
                )
                for vid in ex.get("vocab_ids", []):
                    if vid in vocab_id_set:
                        vel_rows.append((vid, ex_id))
                for gid in ex.get("grammar_ids", []):
                    if gid in grammar_id_set:
                        gel_rows.append((gid, ex_id))

            with conn:
                if example_tuples:
                    conn.executemany(
                        """
                        INSERT OR IGNORE INTO examples (
                            id, jp_text, jp_furigana_json, jp_reading,
                            vi_text, vi_text_ascii, source
                        ) VALUES (?, ?, ?, ?, ?, ?, ?)
                        """,
                        example_tuples,
                    )
                if vel_rows:
                    conn.executemany(
                        "INSERT OR IGNORE INTO vocab_example_links (vocab_id, example_id) VALUES (?, ?)",
                        vel_rows,
                    )
                if gel_rows:
                    conn.executemany(
                        "INSERT OR IGNORE INTO grammar_example_links (grammar_id, example_id) VALUES (?, ?)",
                        gel_rows,
                    )
            example_count += len(example_tuples)

        # 5. Metadata
        with conn:
            meta = [
                ("schema_version", "4"),
                ("built_at_utc", datetime.now(timezone.utc).isoformat()),
                ("sources", source_summary),
                ("vocab_count", str(vocab_count)),
                ("kanji_count", str(kanji_count)),
                ("grammar_count", str(grammar_count)),
                ("examples_count", str(example_count)),
            ]
            conn.executemany("INSERT INTO metadata (key, value) VALUES (?, ?)", meta)

        print("[optimize] Finalizing read-only SQLite bundle (DELETE journal + ANALYZE + VACUUM)...")
        conn.execute("PRAGMA synchronous = NORMAL;")
        conn.execute("PRAGMA journal_mode = DELETE;")
        conn.execute("ANALYZE;")
        conn.execute("VACUUM;")
    finally:
        conn.close()

    return {
        "vocab": vocab_count,
        "kanji": kanji_count,
        "grammar": grammar_count,
        "examples": example_count,
    }


def export_widget_kanji_json(db_path: Path, widget_json_path: Path, limit: int = 2500) -> None:
    widget_json_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        rows = conn.execute(
            """
            SELECT literal, han_viet, onyomi, kunyomi, meaning_vi, jlpt_level
            FROM kanji
            WHERE han_viet != ''
            ORDER BY
                CASE WHEN jlpt_level IS NOT NULL THEN 0 ELSE 1 END ASC,
                COALESCE(frequency_rank, 999999) ASC,
                id ASC
            LIMIT ?
            """,
            (limit,),
        ).fetchall()

        payload = []
        for literal, han_viet, on_json, kun_json, meaning_vi, jlpt_level in rows:
            short_meaning = meaning_vi.split(";")[0].strip() if meaning_vi else ""
            if len(short_meaning) > 80:
                short_meaning = short_meaning[:77].rstrip() + "..."
            payload.append({
                "literal": literal,
                "hanViet": han_viet,
                "onyomi": json.loads(on_json)[:3] if on_json else [],
                "kunyomi": json.loads(kun_json)[:3] if kun_json else [],
                "meaningVi": short_meaning or meaning_vi,
                "jlptLevel": jlpt_level,
            })

        widget_json_path.write_text(
            json.dumps(payload, ensure_ascii=False, separators=(",", ":")),
            encoding="utf-8",
        )
        print(f"[export] {len(payload)} Kanji -> {widget_json_path} ({widget_json_path.stat().st_size / 1024:.1f} KB)")
    finally:
        conn.close()


def run_audit_and_golden_checks(db_path: Path, full_mode: bool = True) -> None:
    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        size_mb = db_path.stat().st_size / (1024 * 1024)
        print(f"\n=== Database Audit: {db_path} ({size_mb:.2f} MB) ===")
        for tbl in ("vocab", "kanji", "grammar", "examples", "kanji_vocab_links", "vocab_example_links", "grammar_example_links"):
            cnt = conn.execute(f"SELECT COUNT(*) FROM {tbl}").fetchone()[0]
            print(f"  {tbl:<24}: {cnt:,}")

        total_k = conn.execute("SELECT COUNT(*) FROM kanji").fetchone()[0]
        hv_k = conn.execute("SELECT COUNT(*) FROM kanji WHERE han_viet != ''").fetchone()[0]
        malformed_k = conn.execute(
            "SELECT COUNT(*) FROM kanji WHERE han_viet != '' AND (han_viet LIKE '%,%' OR han_viet LIKE '% %' OR han_viet LIKE '%[%' OR han_viet LIKE '%/%')"
        ).fetchone()[0]
        bracket_meanings = conn.execute(
            "SELECT COUNT(*) FROM kanji WHERE meaning_vi LIKE '%[%' AND meaning_vi NOT LIKE '[EN]%'"
        ).fetchone()[0]

        joyo_total = conn.execute("SELECT COUNT(*) FROM kanji WHERE grade IN (1,2,3,4,5,6,8)").fetchone()[0]
        joyo_hv = conn.execute("SELECT COUNT(*) FROM kanji WHERE grade IN (1,2,3,4,5,6,8) AND han_viet != ''").fetchone()[0]
        joyo_svg = conn.execute("SELECT COUNT(*) FROM kanji WHERE grade IN (1,2,3,4,5,6,8) AND stroke_paths_json != '[]'").fetchone()[0]

        print(f"\n  All Kanji Hán-Việt             : {hv_k:,}/{total_k:,} ({(hv_k / max(1, total_k)) * 100:.1f}%)")
        print(f"  Joyo Kanji (grades 1-6,8) HV   : {joyo_hv:,}/{joyo_total:,} ({(joyo_hv / max(1, joyo_total)) * 100:.1f}%)")
        print(f"  Joyo KanjiVG SVG strokes       : {joyo_svg:,}/{joyo_total:,} ({(joyo_svg / max(1, joyo_total)) * 100:.1f}%)")
        print(f"  Malformed primary han_viet     : {malformed_k}")
        print(f"  Leaked [...] in meaning_vi     : {bracket_meanings}")

        if malformed_k != 0:
            bad = conn.execute("SELECT literal, han_viet FROM kanji WHERE han_viet LIKE '%,%' OR han_viet LIKE '% %' OR han_viet LIKE '%[%' OR han_viet LIKE '%/%' LIMIT 10").fetchall()
            raise AssertionError(f"Malformed primary han_viet detected: {bad}")
        if bracket_meanings != 0:
            bad_m = conn.execute("SELECT literal, meaning_vi FROM kanji WHERE meaning_vi LIKE '%[%' AND meaning_vi NOT LIKE '[EN]%' LIMIT 10").fetchall()
            raise AssertionError(f"Bracketed [...] leaked into kanji.meaning_vi: {bad_m}")

        if not full_mode:
            return

        # 25+ Golden Vocab & Kanji Verification
        golden_vocab = [
            ("委員会", "ỦY VIÊN HỘI", None),
            ("委員長", "ỦY VIÊN TRƯỞNG", None),
            ("意見", "Ý KIẾN", None),
            ("違反", "VI PHẠM", None),
            ("安全", "AN TOÀN", None),
            ("日本", "NHẬT BẢN", 5),
            ("勉強", "MIỄN CƯỜNG", 5),
            ("会社", "HỘI XÃ", 5),
            ("社会", "XÃ HỘI", None),
            ("生活", "SINH HOẠT", None),
            ("経済", "KINH TẾ", None),
            ("経験", "KINH NGHIỆM", None),
            ("関係", "QUAN HỆ", None),
            ("発表", "PHÁT BIỂU", None),
            ("図書館", "ĐỒ THƯ QUÁN", 5),
            ("接続", "TIẾP TỤC", None),
            ("人々", "NHÂN NHÂN", None),
            ("時々", "THỜI THỜI", 5),
            ("音楽", "ÂM NHẠC", 5),
            ("銀行", "NGÂN HÀNG", 5),
            ("旅行", "LỮ HÀNH", 5),
        ]

        print("\n=== Golden Vocab Hán-Việt & JLPT Checks ===")
        for word, expected_hv, expected_jlpt in golden_vocab:
            row = conn.execute(
                "SELECT headword, reading, jlpt_level, han_viet, primary_gloss_vi FROM vocab WHERE headword = ? ORDER BY is_common DESC, COALESCE(frequency_rank,999999) ASC LIMIT 1",
                (word,),
            ).fetchone()
            assert row is not None, f"Missing golden vocab: {word}"
            _, reading, jlpt, actual_hv, gloss = row
            assert actual_hv == expected_hv, f"{word}: expected HV '{expected_hv}', got '{actual_hv}'"
            if expected_jlpt is not None:
                assert jlpt == expected_jlpt, f"{word}: expected JLPT N{expected_jlpt}, got N{jlpt}"
            print(f"  [OK] {word:<6} ({reading:<10}) | N{jlpt or '-'} | {actual_hv:<16} | {gloss}")

        golden_kanji = [
            ("咲", "TIẾU", "cười"),
            ("愛", "ÁI", "yêu"),
            ("会", "HỘI", None),
            ("長", "TRƯỞNG", None),
            ("見", "KIẾN", None),
            ("反", "PHẢN", None),
            ("委", "ỦY", None),
            ("発", "PHÁT", None),
            ("続", "TỤC", None),
        ]

        print("\n=== Golden Kanji Checks ===")
        for lit, expected_hv, expected_substr in golden_kanji:
            row = conn.execute(
                "SELECT literal, han_viet, han_viet_alt, meaning_vi FROM kanji WHERE literal = ? LIMIT 1",
                (lit,),
            ).fetchone()
            assert row is not None, f"Missing golden kanji: {lit}"
            _, hv, hv_alt, meaning = row
            assert hv == expected_hv, f"Kanji {lit}: expected HV '{expected_hv}', got '{hv}'"
            assert "[" not in meaning, f"Kanji {lit}: leaked bracket in meaning '{meaning}'"
            if expected_substr:
                assert expected_substr in meaning.lower(), f"Kanji {lit}: expected '{expected_substr}' in '{meaning}'"
            print(f"  [OK] {lit} | {hv} (alt: {hv_alt}) | {meaning[:70]}")

        print("\n=== Golden Hán-Việt Search Checks ===")
        hv_queries = [
            ("ủy viên hội", "委員会"),
            ("uy vien hoi", "委員会"),
            ("uỷ viên hội", "委員会"),
            ("ý kiến", "意見"),
            ("y kien", "意見"),
            ("nhật bản", "日本"),
            ("nhat ban", "日本"),
        ]
        for q, expected_word in hv_queries:
            q_ascii = normalize_vietnamese_ascii(q)
            t0 = time.perf_counter()
            rows = conn.execute(
                "SELECT headword, han_viet FROM vocab WHERE han_viet_ascii = ? ORDER BY is_common DESC, COALESCE(frequency_rank,999999) ASC LIMIT 5",
                (q_ascii,),
            ).fetchall()
            dt = (time.perf_counter() - t0) * 1000.0
            assert any(r[0] == expected_word for r in rows), f"HV search '{q}' did not find {expected_word}: {rows}"
            print(f"  [{dt:5.2f} ms] '{q}' -> {rows[:2]}")
    finally:
        conn.close()


def upgrade_v3_to_v4(
    source_db_path: Path,
    output_path: Path,
    schema_path: Path,
    curated_dir: Path,
) -> dict[str, Any]:
    """Deterministically upgrades dictionary.sqlite v3 -> v4 preserving ALL existing primary IDs."""
    try:
        import fugashi  # type: ignore
    except ImportError as exc:
        raise RuntimeError(
            "fugashi + unidic-lite are required for --mode upgrade. "
            "Run with .venv/bin/python3 Scripts/build_dictionary.py --mode upgrade ..."
        ) from exc

    t0 = time.perf_counter()
    print(f"[upgrade] Source v3 DB: {source_db_path}")
    print(f"[upgrade] Target v4 DB: {output_path}")

    grammar_pack = json.loads((curated_dir / "grammar_enrichment_vi.json").read_text(encoding="utf-8"))
    vocab_patch_pack = json.loads((curated_dir / "vocab_vi_patch.json").read_text(encoding="utf-8"))
    grammar_upgrades: dict[str, dict[str, Any]] = grammar_pack.get("upgrades", {})
    curated_existing_examples: dict[str, list[dict[str, str]]] = grammar_pack.get("curated_existing_examples", {})
    grammar_additions: list[dict[str, Any]] = grammar_pack.get("additions", [])
    vocab_patches: dict[str, str] = vocab_patch_pack.get("patches", {})

    tagger = fugashi.Tagger()

    src = sqlite3.connect(f"file:{source_db_path}?mode=ro", uri=True)
    src.row_factory = sqlite3.Row

    # Copy target to a temp file path safely
    output_path.parent.mkdir(parents=True, exist_ok=True)
    if output_path.exists():
        output_path.unlink()
    dst = sqlite3.connect(str(output_path))

    try:
        dst.execute("PRAGMA page_size = 4096;")
        dst.execute("PRAGMA synchronous = OFF;")
        dst.execute("PRAGMA temp_store = MEMORY;")
        dst.execute("PRAGMA cache_size = -131072;")
        dst.executescript(schema_path.read_text(encoding="utf-8"))

        # 1. Copy Kanji verbatim (preserving IDs)
        print("[upgrade] 1/6 Copying kanji...")
        kanji_rows = src.execute("SELECT * FROM kanji ORDER BY id ASC").fetchall()
        with dst:
            dst.executemany(
                """
                INSERT INTO kanji (
                    id, literal, han_viet, han_viet_ascii, han_viet_alt, han_viet_alt_ascii,
                    onyomi, kunyomi, onyomi_romaji, kunyomi_romaji,
                    meaning_vi, meaning_vi_ascii, radical_number, radical_char, stroke_count,
                    jlpt_level, grade, frequency_rank, stroke_paths_json, components_json
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [tuple(r) for r in kanji_rows],
            )

        # 2. Copy Vocab with canonical POS normalization + curated Vietnamese patches (preserving ALL IDs)
        print("[upgrade] 2/6 Normalizing verb POS tags & applying curated vocab patches...")
        vocab_rows = src.execute("SELECT * FROM vocab ORDER BY id ASC").fetchall()
        vocab_pos_normalized = 0
        vocab_patched_count = 0
        common_vocab_by_surface: dict[str, list[int]] = {}
        noncommon_vocab_by_surface: dict[str, list[int]] = {}
        vocab_reading_override: dict[str, str] = {}
        vocab_is_common_map: dict[int, int] = {}

        vocab_tuples: list[tuple[Any, ...]] = []
        for r in vocab_rows:
            vid = int(r["id"])
            hw = r["headword"]
            rd = r["reading"]
            is_common = int(r["is_common"])
            vocab_is_common_map[vid] = is_common

            if hw and rd and _has_kanji(hw) and hw not in vocab_reading_override:
                if is_common == 1 or len(hw) >= 3:
                    vocab_reading_override[hw] = katakana_to_hiragana(rd)

            # Index headword for morphological example linking
            if len(hw) >= 1 and hw not in ISOLATED_PARTICLES:
                target_map = common_vocab_by_surface if is_common == 1 else noncommon_vocab_by_surface
                if len(hw) >= 2 or _has_kanji(hw):
                    target_map.setdefault(hw, []).append(vid)

            # Normalize pos_tags + senses_json POS
            try:
                raw_pos = json.loads(r["pos_tags"] or "[]")
            except Exception:
                raw_pos = []
            norm_pos = normalize_pos_tags(raw_pos)
            if norm_pos != raw_pos:
                vocab_pos_normalized += 1
            pos_tags_json = json.dumps(norm_pos, ensure_ascii=False, separators=(",", ":"))

            senses_json = r["senses_json"]
            try:
                raw_senses = json.loads(senses_json or "[]")
                senses_changed = False
                for s in raw_senses:
                    if isinstance(s, dict) and isinstance(s.get("pos"), list):
                        np = normalize_pos_tags(s["pos"])
                        if np != s["pos"]:
                            s["pos"] = np
                            senses_changed = True
                if senses_changed:
                    senses_json = json.dumps(raw_senses, ensure_ascii=False, separators=(",", ":"))
            except Exception:
                pass

            primary_gloss = r["primary_gloss_vi"]
            meanings = r["meanings_vi"]
            meanings_ascii = r["meanings_vi_ascii"]
            patch_vi = vocab_patches.get(str(vid))
            if patch_vi:
                en_orig = primary_gloss.replace("[EN] ", "").replace("[EN]", "").strip()
                primary_gloss = patch_vi
                meanings = f"{patch_vi}; {en_orig}" if en_orig else patch_vi
                meanings_ascii = normalize_vietnamese_ascii(meanings)
                vocab_patched_count += 1
                try:
                    raw_senses = json.loads(senses_json or "[]")
                    if raw_senses and isinstance(raw_senses[0], dict):
                        raw_senses[0]["gloss_vi"] = [patch_vi]
                        senses_json = json.dumps(raw_senses, ensure_ascii=False, separators=(",", ":"))
                except Exception:
                    pass

            vocab_tuples.append((
                vid, hw, rd, r["furigana_json"], r["alt_forms"], r["romaji"],
                r["jlpt_level"], is_common, r["frequency_rank"], pos_tags_json,
                primary_gloss, meanings, meanings_ascii,
                r["han_viet"], r["han_viet_ascii"], senses_json,
            ))

        # Ensure known compound reading overrides for accurate ruby segmentation
        vocab_reading_override["売春宿"] = "ばいしゅんやど"

        for batch in _batched(vocab_tuples, BATCH_SIZE):
            with dst:
                dst.executemany(
                    """
                    INSERT INTO vocab (
                        id, headword, reading, furigana_json, alt_forms, romaji,
                        jlpt_level, is_common, frequency_rank, pos_tags,
                        primary_gloss_vi, meanings_vi, meanings_vi_ascii,
                        han_viet, han_viet_ascii, senses_json
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    batch,
                )

        # Copy kanji_vocab_links verbatim
        kvl_rows = src.execute("SELECT kanji_literal, vocab_id, priority FROM kanji_vocab_links").fetchall()
        for batch in _batched(kvl_rows, 20_000):
            with dst:
                dst.executemany(
                    "INSERT INTO kanji_vocab_links (kanji_literal, vocab_id, priority) VALUES (?, ?, ?)",
                    [tuple(r) for r in batch],
                )
        print(f"    vocab={len(vocab_tuples)}, pos_normalized={vocab_pos_normalized}, vi_patched={vocab_patched_count}")

        # 3. Copy & enrich Grammar (preserving IDs 1..528 + adding 529..558)
        print("[upgrade] 3/6 Upgrading grammar v4 & adding new patterns...")
        grammar_rows = src.execute("SELECT * FROM grammar ORDER BY id ASC").fetchall()
        grammar_tuples: list[tuple[Any, ...]] = []
        grammar_search_keys: list[tuple[int, list[str]]] = []
        max_grammar_id = 0

        for r in grammar_rows:
            gid = int(r["id"])
            max_grammar_id = max(max_grammar_id, gid)
            up = grammar_upgrades.get(str(gid))
            if up:
                short_vi = up["short_meaning_vi"]
                expl_vi = up["explanation_vi"]
                nuance_vi = up.get("nuance_vi", "")
                reg_tag = up.get("register_tag", "")
                rel_json = json.dumps(up.get("related_patterns", []), ensure_ascii=False, separators=(",", ":"))
            else:
                short_vi = r["short_meaning_vi"]
                expl_vi = r["explanation_vi"]
                nuance_vi = ""
                reg_tag = ""
                rel_json = "[]"

            expl_ascii = normalize_vietnamese_ascii(f"{short_vi} {expl_vi} {nuance_vi}")
            grammar_tuples.append((
                gid, r["pattern"], r["pattern_kana"], r["pattern_romaji"], r["jlpt_level"],
                short_vi, expl_vi, expl_ascii, r["formation"], r["notes_vi"],
                nuance_vi, rel_json, reg_tag,
            ))
            grammar_search_keys.append((gid, _clean_grammar_pattern_key(r["pattern_kana"])))

        # Deterministic new curated examples (id >= 9_000_000 so zero collision with existing examples.id)
        curated_new_examples: list[dict[str, Any]] = []
        next_curated_ex_id = 9_000_001

        for gid_str, ex_list in curated_existing_examples.items():
            gid = int(gid_str)
            for item in ex_list:
                curated_new_examples.append({
                    "id": next_curated_ex_id,
                    "jp_text": item["jp"],
                    "vi_text": item["vi"],
                    "source": "curated_v4",
                    "register_tag": item.get("register", "daily"),
                    "grammar_ids": [gid],
                })
                next_curated_ex_id += 1

        for add in grammar_additions:
            gid = int(add["id"])
            assert gid > max_grammar_id, f"New grammar id {gid} must be > {max_grammar_id}"
            short_vi = add["short_meaning_vi"]
            expl_vi = add["explanation_vi"]
            nuance_vi = add.get("nuance_vi", "")
            reg_tag = add.get("register_tag", "")
            rel_json = json.dumps(add.get("related_patterns", []), ensure_ascii=False, separators=(",", ":"))
            expl_ascii = normalize_vietnamese_ascii(f"{short_vi} {expl_vi} {nuance_vi}")
            grammar_tuples.append((
                gid, add["pattern"], add["pattern_kana"],
                kana_to_romaji(add["pattern_kana"]), add.get("jlpt_level"),
                short_vi, expl_vi, expl_ascii, add.get("formation", ""), add.get("notes_vi", ""),
                nuance_vi, rel_json, reg_tag,
            ))
            grammar_search_keys.append((gid, _clean_grammar_pattern_key(add["pattern_kana"])))
            for item in add.get("examples", []):
                curated_new_examples.append({
                    "id": next_curated_ex_id,
                    "jp_text": item["jp"],
                    "vi_text": item["vi"],
                    "source": "curated_v4",
                    "register_tag": item.get("register", reg_tag or "daily"),
                    "grammar_ids": [gid],
                })
                next_curated_ex_id += 1

        with dst:
            dst.executemany(
                """
                INSERT INTO grammar (
                    id, pattern, pattern_kana, pattern_romaji, jlpt_level,
                    short_meaning_vi, explanation_vi, explanation_vi_ascii,
                    formation, notes_vi, nuance_vi, related_patterns, register_tag
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                grammar_tuples,
            )

        # 4. Precompute offline furigana + readings + register tags + lemma index for ALL examples
        print("[upgrade] 4/6 Computing offline furigana & readings via fugashi + unidic-lite...")
        ex_rows = src.execute("SELECT id, jp_text, jp_furigana_json, jp_reading, vi_text, vi_text_ascii, source FROM examples ORDER BY id ASC").fetchall()

        # Pre-seed existing links verbatim so ZERO existing examples are dropped!
        existing_vel = src.execute("SELECT vocab_id, example_id FROM vocab_example_links").fetchall()
        existing_gel = src.execute("SELECT grammar_id, example_id FROM grammar_example_links").fetchall()
        vocab_existing_links: dict[int, set[int]] = {}
        for vid, eid in existing_vel:
            vocab_existing_links.setdefault(int(vid), set()).add(int(eid))
        grammar_existing_links: dict[int, set[int]] = {}
        for gid, eid in existing_gel:
            grammar_existing_links.setdefault(int(gid), set()).add(int(eid))

        example_meta: dict[int, tuple[str, str, int, int]] = {}  # id -> (source, register, len, has_vi)
        example_texts_by_id: dict[int, str] = {}
        lemma_to_examples: dict[str, list[int]] = {}

        def analyze_example(jp_text: str) -> tuple[str, str, set[str]]:
            segs: list[dict[str, str]] = []
            rd_parts: list[str] = []
            matched_surfaces: set[str] = set()

            # Check for exact known compound overrides first (e.g. 売春宿 -> ばいしゅんやど)
            if "売春宿" in jp_text:
                parts = jp_text.split("売春宿")
                for p_idx, part in enumerate(parts):
                    if part:
                        sub_rd, sub_segs_json, sub_surfs = analyze_example(part)
                        rd_parts.append(sub_rd)
                        segs.extend(json.loads(sub_segs_json))
                        matched_surfaces.update(sub_surfs)
                    if p_idx + 1 < len(parts):
                        segs.append({"t": "売春宿", "r": "ばいしゅんやど"})
                        rd_parts.append("ばいしゅんやど")
                        matched_surfaces.add("売春宿")
                        matched_surfaces.add("宿")
                merged = _merge_plain_segments(segs)
                return "".join(rd_parts), json.dumps(merged, ensure_ascii=False, separators=(",", ":")), matched_surfaces

            for tok in tagger(jp_text):
                surf = tok.surface
                if not surf:
                    continue
                f = tok.feature
                raw_kana = getattr(f, "kana", None) or getattr(f, "pron", None) or ""
                if raw_kana == "*":
                    raw_kana = ""
                hira = katakana_to_hiragana(raw_kana) if raw_kana else ""

                lemma = getattr(f, "lemma", None) or ""
                if lemma and lemma != "*":
                    lemma_clean = lemma.split("-")[0]
                    if len(lemma_clean) >= 2 or _has_kanji(lemma_clean):
                        matched_surfaces.add(lemma_clean)
                if len(surf) >= 2 or _has_kanji(surf):
                    matched_surfaces.add(surf)

                # If dictionary has an exact kanji override, prefer it
                if surf in vocab_reading_override:
                    hira = vocab_reading_override[surf]

                if hira:
                    rd_parts.append(hira)
                else:
                    rd_parts.append(katakana_to_hiragana(surf))

                if surf in ISOLATED_PARTICLES or not _has_kanji(surf):
                    segs.append({"t": surf})
                else:
                    if not hira and _has_kanji(surf):
                        # Leave unannotated if UniDic has no kana
                        segs.append({"t": surf})
                    else:
                        segs.extend(_split_okurigana_segment(surf, hira))

            merged = _merge_plain_segments(segs)
            return "".join(rd_parts), json.dumps(merged, ensure_ascii=False, separators=(",", ":")), matched_surfaces

        example_tuples: list[tuple[Any, ...]] = []
        examples_with_reading = 0
        new_gel_rows: list[tuple[int, int]] = [(int(g), int(e)) for g, e in existing_gel]

        all_example_inputs: list[tuple[int, str, str, str, str, list[int]]] = [
            (int(r["id"]), r["jp_text"], r["vi_text"], r["source"], "", [])
            for r in ex_rows
        ]
        for cex in curated_new_examples:
            all_example_inputs.append((
                int(cex["id"]), cex["jp_text"], cex["vi_text"],
                cex["source"], cex["register_tag"], cex["grammar_ids"],
            ))

        for eid, jp_text, vi_text, source, forced_reg, forced_gids in all_example_inputs:
            rd, furi_json, surf_set = analyze_example(jp_text)
            if rd.strip():
                examples_with_reading += 1
            reg_tag = forced_reg or _infer_example_register(jp_text, source)
            has_vi = 1 if (vi_text and not vi_text.startswith("[EN]")) else 0
            example_meta[eid] = (source, reg_tag, len(jp_text), has_vi)
            example_texts_by_id[eid] = jp_text

            for tok_str in surf_set:
                if len(tok_str) >= 2 or _has_kanji(tok_str):
                    lst = lemma_to_examples.setdefault(tok_str, [])
                    if len(lst) < 40:
                        lst.append(eid)

            for gid in forced_gids:
                grammar_existing_links.setdefault(gid, set()).add(eid)
                new_gel_rows.append((gid, eid))

            example_tuples.append((
                eid, jp_text, furi_json, rd, vi_text,
                normalize_vietnamese_ascii(vi_text), source, reg_tag,
            ))

        for batch in _batched(example_tuples, BATCH_SIZE):
            with dst:
                dst.executemany(
                    """
                    INSERT INTO examples (
                        id, jp_text, jp_furigana_json, jp_reading,
                        vi_text, vi_text_ascii, source, register_tag
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    batch,
                )
        print(f"    examples={len(example_tuples)}, with_jp_reading={examples_with_reading} ({100.0 * examples_with_reading / max(1, len(example_tuples)):.1f}%)")

        # 5. Diversity-aware multi-register example linking for Vocab & Grammar
        print("[upgrade] 5/6 Expanding diverse vocab & grammar example links...")
        def pick_diverse_examples(candidate_ids: list[int], existing_ids: set[int], target_total: int) -> list[int]:
            need = target_total - len(existing_ids)
            if need <= 0:
                return []
            pool = [eid for eid in candidate_ids if eid not in existing_ids and eid in example_meta]
            if not pool:
                return []
            # Score preferring Vietnamese translations + learner-friendly length
            def base_score(eid: int) -> tuple[int, int]:
                src_name, reg_name, length, has_vi = example_meta[eid]
                len_ok = 2 if (8 <= length <= 46) else (1 if (4 <= length <= 65) else 0)
                return (has_vi * 3 + len_ok, -abs(length - 22))

            pool.sort(key=base_score, reverse=True)
            chosen: list[int] = []
            seen_sources: set[str] = {example_meta[e][0] for e in existing_ids if e in example_meta}
            seen_regs: set[str] = {example_meta[e][1] for e in existing_ids if e in example_meta}
            overflow: list[int] = []

            for eid in pool:
                src_name, reg_name, _, _ = example_meta[eid]
                if src_name not in seen_sources or reg_name not in seen_regs:
                    chosen.append(eid)
                    seen_sources.add(src_name)
                    seen_regs.add(reg_name)
                    if len(chosen) >= need:
                        break
                else:
                    overflow.append(eid)

            for eid in overflow:
                if len(chosen) >= need:
                    break
                chosen.append(eid)
            return chosen

        new_vel_rows: set[tuple[int, int]] = {(int(v), int(e)) for v, e in existing_vel}

        # Common vocab: target 5 diverse examples per word
        for surface, vids in common_vocab_by_surface.items():
            cands = lemma_to_examples.get(surface, [])
            if not cands:
                continue
            for vid in vids:
                existing_ids = vocab_existing_links.get(vid, set())
                picked = pick_diverse_examples(cands, existing_ids, target_total=5)
                for eid in picked:
                    new_vel_rows.add((vid, eid))

        # Non-common vocab: target up to 3 diverse examples where exact lemma matches exist
        for surface, vids in noncommon_vocab_by_surface.items():
            cands = lemma_to_examples.get(surface, [])
            if not cands:
                continue
            for vid in vids:
                existing_ids = vocab_existing_links.get(vid, set())
                picked = pick_diverse_examples(cands, existing_ids, target_total=3)
                for eid in picked:
                    new_vel_rows.add((vid, eid))

        # Explicitly verify 宿 (id=1337190) has lodging/everyday variety AND keeps 売春宿で働くつもりです。
        # Explicitly verify 宿 (id=2650170, しゅく) gets linked examples.
        yado_cands = lemma_to_examples.get("宿", [])
        for special_vid, target_n in ((1337190, 6), (2650170, 4)):
            ex_set = vocab_existing_links.get(special_vid, set())
            for eid in pick_diverse_examples(yado_cands, ex_set, target_total=target_n):
                new_vel_rows.add((special_vid, eid))

        # Guarantee every single grammar entry (1..558) has >= 3 examples
        # Pre-index shorter daily/polite examples for fast substring scan only on under-linked patterns
        all_vi_examples = [
            (eid, jp) for eid, jp in example_texts_by_id.items()
            if example_meta[eid][3] == 1 and 6 <= len(jp) <= 58
        ]
        all_any_examples = [
            (eid, jp) for eid, jp in example_texts_by_id.items()
            if 6 <= len(jp) <= 65
        ]

        grammar_links_set: set[tuple[int, int]] = set(new_gel_rows)
        for gid, keys in grammar_search_keys:
            existing_g = grammar_existing_links.get(gid, set())
            if len(existing_g) >= 3:
                continue
            need = 3 - len(existing_g)
            found: list[int] = []
            for pool_list in (all_vi_examples, all_any_examples):
                for eid, jp in pool_list:
                    if eid in existing_g or eid in found:
                        continue
                    if any(k in jp for k in keys if k):
                        found.append(eid)
                        if len(found) >= need:
                            break
                if len(found) >= need:
                    break
            for eid in found:
                grammar_links_set.add((gid, eid))
                existing_g.add(eid)

        for batch in _batched(sorted(new_vel_rows), 20_000):
            with dst:
                dst.executemany(
                    "INSERT OR IGNORE INTO vocab_example_links (vocab_id, example_id) VALUES (?, ?)",
                    batch,
                )
        for batch in _batched(sorted(grammar_links_set), 10_000):
            with dst:
                dst.executemany(
                    "INSERT OR IGNORE INTO grammar_example_links (grammar_id, example_id) VALUES (?, ?)",
                    batch,
                )

        # 6. Metadata, FTS optimize, ANALYZE, VACUUM & Integrity Check
        print("[upgrade] 6/6 Updating metadata v4, ANALYZE, VACUUM & integrity_check...")
        src_meta = dict(src.execute("SELECT key, value FROM metadata").fetchall())
        with dst:
            meta = [
                ("schema_version", "4"),
                ("built_at_utc", datetime.now(timezone.utc).isoformat()),
                ("sources", src_meta.get("sources", "") + ", curated_v4_vi, fugashi_unidic_lite"),
                ("vocab_count", str(len(vocab_tuples))),
                ("kanji_count", str(len(kanji_rows))),
                ("grammar_count", str(len(grammar_tuples))),
                ("examples_count", str(len(example_tuples))),
            ]
            dst.executemany("INSERT INTO metadata (key, value) VALUES (?, ?)", meta)

        dst.execute("PRAGMA synchronous = NORMAL;")
        dst.execute("PRAGMA journal_mode = DELETE;")
        dst.execute("ANALYZE;")
        dst.execute("VACUUM;")
        integrity = dst.execute("PRAGMA integrity_check;").fetchone()[0]
        print(f"[upgrade] PRAGMA integrity_check = {integrity}")
        if integrity != "ok":
            raise RuntimeError(f"SQLite integrity check failed: {integrity}")
    finally:
        src.close()
        dst.close()

    elapsed = time.perf_counter() - t0
    size_mb = output_path.stat().st_size / (1024 * 1024)
    print(f"[upgrade] Completed in {elapsed:.1f}s -> {output_path} ({size_mb:.2f} MB)")
    return {"elapsed_s": elapsed, "size_mb": size_mb}


def main() -> int:
    parser = argparse.ArgumentParser(description="Build Kotonou dictionary.sqlite")
    parser.add_argument("--mode", choices=["full", "sample", "upgrade"], default="full")
    parser.add_argument("--raw-dir", type=Path, default=DEFAULT_RAW_DIR)
    parser.add_argument("--curated-dir", type=Path, default=DEFAULT_CURATED_DIR)
    parser.add_argument("--source-db", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--schema", type=Path, default=DEFAULT_SCHEMA)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--widget-json", type=Path, default=DEFAULT_WIDGET_JSON)
    parser.add_argument("--limit-vocab", type=int, default=None)
    parser.add_argument("--limit-examples", type=int, default=45_000)
    args = parser.parse_args()

    t0 = time.perf_counter()

    if args.mode == "upgrade":
        upgrade_v3_to_v4(
            source_db_path=args.source_db,
            output_path=args.output,
            schema_path=args.schema,
            curated_dir=args.curated_dir,
        )
        run_audit_and_golden_checks(args.output, full_mode=True)
        return 0

    if args.mode == "sample":
        data = get_sample_dataset()
        build_sqlite(
            output_path=args.output,
            schema_path=args.schema,
            vocab_iter=data["vocab"],
            kanji_iter=data["kanji"],
            grammar_iter=data["grammar"],
            example_iter=data["examples"],
            source_summary="sample",
        )
    else:
        raw = args.raw_dir
        unihan_hv, unihan_variants = load_unihan_data(raw / "Unihan.zip")
        kanjidict_vn = load_kanjidict_vn_raw(raw / "KANJIDIC_vietnamese.zip")
        kanjivg_map = parse_kanjivg_paths(raw / "kanjivg.xml.gz")
        htn_vi, htn_jlpt, htn_examples = load_hoc_tieng_nhat(raw)
        javidic_vi, javidic_examples = load_javidic_zip(raw / "javidic.zip")
        hoang8f_vi = load_hoang8f_jdict_zip(raw / "hoang8f_jdict.zip")
        oj_vocab_jlpt, oj_kanji_meta, oj_grammar, oj_grammar_examples = load_openjlpt(raw / "openjlpt.sqlite")

        # Merge JLPT maps keeping easiest level (`N5=5 > ... > N1=1`)
        merged_jlpt = dict(oj_vocab_jlpt)
        for k, lvl in htn_jlpt.items():
            merged_jlpt[k] = merge_jlpt(merged_jlpt.get(k), lvl) or lvl

        kanji_rows = parse_kanjidic2(
            raw / "kanjidic2.xml.gz",
            kanjidict_vn=kanjidict_vn,
            unihan_hv=unihan_hv,
            unihan_variants=unihan_variants,
            openjlpt_kanji=oj_kanji_meta,
            kanjivg_map=kanjivg_map,
        )

        # Build fast lookup map {literal: (primary_hv, [alt_hv_list])} for vocab compound composition
        kanji_readings_map: dict[str, tuple[str, list[str]]] = {}
        for k in kanji_rows:
            prim = k["han_viet"]
            alts = [a.strip() for a in k["han_viet_alt"].split(",") if a.strip()]
            if prim:
                kanji_readings_map[k["literal"]] = (prim, alts)

        existing_patterns = {g["pattern_kana"] for g in oj_grammar}
        curated = get_curated_vietnamese_grammar_map()
        extra_gid = 1
        seen_curated: set[str] = set()
        for entry in curated.values():
            if entry["kana"] in seen_curated:
                continue
            seen_curated.add(entry["kana"])
            if entry["kana"] not in existing_patterns:
                oj_grammar.insert(0, {
                    "id": extra_gid,
                    "pattern": entry["pattern"],
                    "pattern_kana": entry["kana"],
                    "pattern_romaji": kana_to_romaji(entry["kana"]),
                    "jlpt_level": 5,
                    "short_meaning_vi": entry["short_meaning_vi"],
                    "explanation_vi": entry["explanation_vi"],
                    "formation": entry["formation"],
                    "notes_vi": entry["notes_vi"],
                })
                extra_gid += 1

        vocab_iter = iter_jmdict(
            raw / "JMdict_e.gz",
            htn_vi=htn_vi,
            javidic_vi=javidic_vi,
            hoang8f_vi=hoang8f_vi,
            jlpt_map=merged_jlpt,
            kanji_readings_map=kanji_readings_map,
            limit=args.limit_vocab,
        )

        def combined_examples() -> Iterator[dict[str, Any]]:
            yield from htn_examples
            yield from oj_grammar_examples
            yield from javidic_examples
            tatoeba_tsv = raw / "tatoeba_jpn_vie.tsv"
            if tatoeba_tsv.exists():
                yield from iter_tatoeba_tsv(tatoeba_tsv, limit=args.limit_examples)

        build_sqlite(
            output_path=args.output,
            schema_path=args.schema,
            vocab_iter=vocab_iter,
            kanji_iter=kanji_rows,
            grammar_iter=oj_grammar,
            example_iter=combined_examples(),
            source_summary="JMdict_e, hoc-tieng-nhat, JaViDic, hoang8f_jdict, KANJIDIC2, KanjiDictVN, Unihan, KanjiVG, OpenJLPT, Tatoeba",
        )

    print(f"[done] Build completed in {time.perf_counter() - t0:.2f}s")
    export_widget_kanji_json(args.output, args.widget_json)
    run_audit_and_golden_checks(args.output, full_mode=(args.mode == "full"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
