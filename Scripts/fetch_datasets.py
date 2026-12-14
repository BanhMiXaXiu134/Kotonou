#!/usr/bin/env python3
"""
fetch_datasets.py
Downloads and caches open-source Japanese & Vietnamese dictionary datasets
into `Database/raw/` using only the Python standard library.

Sources:
  - JMdict (EDRDG): JMdict_e.gz
  - KANJIDIC2 (EDRDG): kanjidic2.xml.gz
  - KanjiVG (GitHub Releases): kanjivg.xml.gz
  - Unihan (Unicode.org): Unihan.zip (kVietnamese Hán-Việt readings)
  - KanjiDictVN (trungnt2910): KANJIDIC_vietnamese.zip (Vietnamese Kanji meanings + Hán-Việt)
  - Japanese-Vietnamese Yomitan Dictionaries (vimitan): hoang8f_jdict.zip, javidic.zip
  - JLPT N5-N1 Vietnamese Vocab (meiiie/hoc-tieng-nhat): n5.json .. n1.json
  - OpenJLPT (evanclan/OpenJLPT): openjlpt.sqlite (500+ JLPT grammar patterns + JLPT levels)
  - Tatoeba (Exports): jpn + vie (+ eng fallback) sentence pairs -> tatoeba_jpn_vie.tsv
"""

from __future__ import annotations

import argparse
import bz2
import csv
import json
import shutil
import sys
import tarfile
import urllib.request
import zipfile
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = SCRIPT_DIR.parent
DEFAULT_RAW_DIR = PROJECT_ROOT / "Database" / "raw"

USER_AGENT = "Kotonou-DatasetFetcher/2.0 (+personal-offline-dictionary)"

DATASET_URLS = {
    "jmdict": [
        "https://www.edrdg.org/pub/Nihongo/JMdict_e.gz",
        "http://ftp.edrdg.org/pub/Nihongo/JMdict_e.gz",
    ],
    "kanjidic2": [
        "https://www.edrdg.org/kanjidic/kanjidic2.xml.gz",
        "http://ftp.edrdg.org/pub/Nihongo/kanjidic2.xml.gz",
    ],
    "kanjivg_latest_api": "https://api.github.com/repos/KanjiVG/kanjivg/releases/latest",
    "unihan": "https://www.unicode.org/Public/UCD/latest/ucd/Unihan.zip",
    "kanjidict_vn_api": "https://api.github.com/repos/trungnt2910/KanjiDictVN/releases/latest",
    "hoang8f_jdict": "https://raw.githubusercontent.com/vimitan/tu-dien-nhat-viet-yomitan/main/dicts/hoang8f_jdict.zip",
    "javidic": "https://raw.githubusercontent.com/vimitan/tu-dien-nhat-viet-yomitan/main/dicts/javidic.zip",
    "openjlpt": "https://raw.githubusercontent.com/evanclan/OpenJLPT/main/data/openjlpt.sqlite",
    "hoc_tieng_nhat_base": "https://raw.githubusercontent.com/meiiie/hoc-tieng-nhat/main/data",
    "tatoeba_jpn": "https://downloads.tatoeba.org/exports/per_language/jpn/jpn_sentences.tsv.bz2",
    "tatoeba_vie": "https://downloads.tatoeba.org/exports/per_language/vie/vie_sentences.tsv.bz2",
    "tatoeba_eng": "https://downloads.tatoeba.org/exports/per_language/eng/eng_sentences.tsv.bz2",
    "tatoeba_links": "https://downloads.tatoeba.org/exports/links.tar.bz2",
}


def download_file(url: str, dest: Path, force: bool = False, timeout: int = 90) -> Path:
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists() and dest.stat().st_size > 0 and not force:
        print(f"[cache] {dest.name} ({dest.stat().st_size / 1024:.1f} KB)")
        return dest

    print(f"[download] {url} -> {dest.name}")
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    tmp_path = dest.with_suffix(dest.suffix + ".part")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp, open(tmp_path, "wb") as out:
            shutil.copyfileobj(resp, out, length=1024 * 64)
        tmp_path.replace(dest)
        print(f"[saved] {dest.name} ({dest.stat().st_size / (1024 * 1024):.2f} MB)")
        return dest
    except Exception:
        if tmp_path.exists():
            tmp_path.unlink()
        raise


def download_first_working(urls: list[str], dest: Path, force: bool = False) -> Path:
    last_err: Exception | None = None
    for url in urls:
        try:
            return download_file(url, dest, force=force)
        except Exception as err:
            print(f"[warn] Failed {url}: {err}")
            last_err = err
    raise RuntimeError(f"All mirrors failed for {dest.name}: {last_err}")


def fetch_github_release_asset(api_url: str, dest: Path, predicate, force: bool = False) -> Path:
    if dest.exists() and dest.stat().st_size > 0 and not force:
        print(f"[cache] {dest.name} ({dest.stat().st_size / 1024:.1f} KB)")
        return dest

    req = urllib.request.Request(
        api_url,
        headers={"User-Agent": USER_AGENT, "Accept": "application/vnd.github+json"},
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        release = json.loads(resp.read().decode("utf-8"))

    assets = release.get("assets", [])
    asset = next((a for a in assets if predicate(a.get("name", ""))), None)
    if not asset:
        raise RuntimeError(f"No matching release asset found at {api_url}")
    return download_file(asset["browser_download_url"], dest, force=force)


def build_tatoeba_pairs(
    raw_dir: Path,
    include_english_fallback: bool = True,
    max_pairs: int = 60_000,
    force: bool = False,
) -> Path:
    output_tsv = raw_dir / "tatoeba_jpn_vie.tsv"
    if output_tsv.exists() and output_tsv.stat().st_size > 0 and not force:
        print(f"[cache] {output_tsv.name} ({output_tsv.stat().st_size / 1024:.1f} KB)")
        return output_tsv

    jpn_bz2 = download_file(DATASET_URLS["tatoeba_jpn"], raw_dir / "jpn_sentences.tsv.bz2", force=force)
    vie_bz2 = download_file(DATASET_URLS["tatoeba_vie"], raw_dir / "vie_sentences.tsv.bz2", force=force)
    links_tar = download_file(DATASET_URLS["tatoeba_links"], raw_dir / "links.tar.bz2", force=force)
    eng_bz2 = None
    if include_english_fallback:
        eng_bz2 = download_file(DATASET_URLS["tatoeba_eng"], raw_dir / "eng_sentences.tsv.bz2", force=force)

    print("[process] Indexing Tatoeba Japanese, Vietnamese, and English sentences...")
    jpn_map: dict[int, str] = {}
    with bz2.open(jpn_bz2, "rt", encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 3 and parts[0].isdigit():
                jpn_map[int(parts[0])] = parts[2]

    vie_map: dict[int, str] = {}
    with bz2.open(vie_bz2, "rt", encoding="utf-8") as f:
        for line in f:
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 3 and parts[0].isdigit():
                vie_map[int(parts[0])] = parts[2]

    eng_map: dict[int, str] = {}
    if eng_bz2 and eng_bz2.exists():
        with bz2.open(eng_bz2, "rt", encoding="utf-8") as f:
            for line in f:
                parts = line.rstrip("\n").split("\t")
                if len(parts) >= 3 and parts[0].isdigit():
                    eng_map[int(parts[0])] = parts[2]

    print(f"[process] Joining Tatoeba links (jpn={len(jpn_map)}, vie={len(vie_map)}, eng={len(eng_map)})...")
    vie_pairs: dict[int, str] = {}
    eng_fallback_pairs: dict[int, str] = {}

    with tarfile.open(links_tar, "r:bz2") as tf:
        for member in tf.getmembers():
            if not member.isfile():
                continue
            fh = tf.extractfile(member)
            if fh is None:
                continue
            for raw_line in fh:
                parts = raw_line.decode("utf-8", errors="ignore").rstrip("\n").split("\t")
                if len(parts) < 2 or not (parts[0].isdigit() and parts[1].isdigit()):
                    continue
                src_id = int(parts[0])
                dst_id = int(parts[1])
                if src_id in jpn_map:
                    if dst_id in vie_map and src_id not in vie_pairs:
                        vie_pairs[src_id] = vie_map[dst_id]
                    elif dst_id in eng_map and src_id not in eng_fallback_pairs:
                        eng_fallback_pairs[src_id] = eng_map[dst_id]

    written = 0
    with open(output_tsv, "w", encoding="utf-8", newline="") as out:
        writer = csv.writer(out, delimiter="\t")
        for jpn_id, vi_text in vie_pairs.items():
            writer.writerow([jpn_id, jpn_map[jpn_id], vi_text, "tatoeba_vie"])
            written += 1
            if written >= max_pairs:
                break
        if written < max_pairs and include_english_fallback:
            for jpn_id, en_text in eng_fallback_pairs.items():
                if jpn_id in vie_pairs:
                    continue
                writer.writerow([jpn_id, jpn_map[jpn_id], f"[EN] {en_text}", "tatoeba_eng"])
                written += 1
                if written >= max_pairs:
                    break

    print(f"[saved] {output_tsv.name} ({written} pairs: {len(vie_pairs)} jpn-vie, {written - min(written, len(vie_pairs))} jpn-eng)")
    return output_tsv


def main() -> int:
    parser = argparse.ArgumentParser(description="Fetch and cache open-source dictionary datasets into Database/raw/")
    parser.add_argument("--raw-dir", type=Path, default=DEFAULT_RAW_DIR)
    parser.add_argument("--force", action="store_true", help="Re-download even if cached files exist")
    parser.add_argument("--skip-tatoeba", action="store_true", help="Skip large Tatoeba sentence archive")
    parser.add_argument("--max-examples", type=int, default=60_000, help="Max Tatoeba sentence pairs")
    args = parser.parse_args()

    raw_dir = args.raw_dir
    raw_dir.mkdir(parents=True, exist_ok=True)
    print(f"Target raw cache directory: {raw_dir}")

    # 1. Core Japanese datasets (JMdict, KANJIDIC2, KanjiVG)
    download_first_working(DATASET_URLS["jmdict"], raw_dir / "JMdict_e.gz", force=args.force)
    download_first_working(DATASET_URLS["kanjidic2"], raw_dir / "kanjidic2.xml.gz", force=args.force)
    fetch_github_release_asset(
        DATASET_URLS["kanjivg_latest_api"],
        raw_dir / "kanjivg.xml.gz",
        predicate=lambda name: name.endswith(".xml.gz") and "all" not in name.lower(),
        force=args.force,
    )

    # 2. Hán-Việt & Vietnamese Kanji datasets (Unihan + KanjiDictVN)
    download_file(DATASET_URLS["unihan"], raw_dir / "Unihan.zip", force=args.force)
    fetch_github_release_asset(
        DATASET_URLS["kanjidict_vn_api"],
        raw_dir / "KANJIDIC_vietnamese.zip",
        predicate=lambda name: name == "KANJIDIC_vietnamese.zip",
        force=args.force,
    )

    # 3. Japanese-Vietnamese Vocabulary Dictionaries (Yomitan J-V + JLPT N5-N1 Vietnamese)
    download_file(DATASET_URLS["hoang8f_jdict"], raw_dir / "hoang8f_jdict.zip", force=args.force)
    download_file(DATASET_URLS["javidic"], raw_dir / "javidic.zip", force=args.force)
    for level in ("n5", "n4", "n3", "n2", "n1"):
        url = f"{DATASET_URLS['hoc_tieng_nhat_base']}/{level}.json"
        download_file(url, raw_dir / f"htn_{level}.json", force=args.force)

    # 4. OpenJLPT Grammar + JLPT metadata
    download_file(DATASET_URLS["openjlpt"], raw_dir / "openjlpt.sqlite", force=args.force)

    # 5. Tatoeba bilingual examples
    if not args.skip_tatoeba:
        build_tatoeba_pairs(raw_dir, include_english_fallback=True, max_pairs=args.max_examples, force=args.force)

    print("All datasets fetched and cached successfully.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
