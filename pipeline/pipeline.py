#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
考研英语阅读 App · M1 内容管线
抓取(RSS) -> 提正文(trafilatura, bs4 兜底) -> 清洗 -> 截取(450-600词)
-> 难度打分(超纲词比例 + 平均句长 + 长句占比) -> 按简单/中等/困难各选 1 篇
-> 输出样例 md + m1-report.md

词表基准: ECDICT (skywind3000/ECDICT) 中 tag 含 zk/gk/cet4/cet6/ky 任一标签的
词条(考研及以下), 并纳入这些词条 exchange 字段里的词形变化形式。

用法:
    .venv/bin/python pipeline.py [--out ../m1-samples] [--per-source 8] [--delay 1.2]
可重复运行; ECDICT CSV 缓存在 data/ecdict.csv, 缺失时自动下载。
"""
import argparse
import csv
import json
import re
import sys
import time
import unicodedata
from datetime import datetime
from pathlib import Path
from urllib.parse import urljoin

import feedparser
import requests
import trafilatura
from bs4 import BeautifulSoup

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = BASE_DIR / "data"
ECDICT_PATH = DATA_DIR / "ecdict.csv"
ECDICT_URL = "https://raw.githubusercontent.com/skywind3000/ECDICT/master/ecdict.csv"

UA = {
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
                  "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36",
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    "Accept-Language": "en-US,en;q=0.9",
}

# ---------------- 源池 ----------------
SOURCES = [
    {
        "name": "The Conversation",
        "feeds": ["https://theconversation.com/global/articles.atom"],
        "link_filter": None,
    },
    {
        "name": "Aeon",
        "feeds": ["https://aeon.co/feed.rss"],
        "link_filter": "/essays/",  # feed 里混有视频页, 只取 essays 长文
    },
    {
        "name": "Psyche",
        "feeds": ["https://psyche.co/feed.rss"],
        "link_filter": None,
        "link_exclude": "/videos/",  # 视频页只有简介文字, 不是阅读文章
    },
    {
        "name": "The Guardian",
        "feeds": [
            "https://www.theguardian.com/world/rss",
            "https://www.theguardian.com/science/rss",
            "https://www.theguardian.com/society/rss",
        ],
        "link_filter": None,
    },
    {
        "name": "BBC",
        "feeds": [
            "https://feeds.bbci.co.uk/news/world/rss.xml",
            "https://feeds.bbci.co.uk/news/science_and_environment/rss.xml",
            "https://feeds.bbci.co.uk/news/health/rss.xml",
        ],
        "link_filter": None,
    },
    {
        "name": "Scientific American",
        "feeds": [
            "https://rss.sciam.com/ScientificAmerican-News",
            "https://www.scientificamerican.com/platform/syndication/rss/news/",
        ],
        "link_filter": None,
    },
]

MIN_FULLTEXT_WORDS = 300     # 正文少于此丢弃(规范第三节)
EXCERPT_MIN = 450
EXCERPT_MAX = 600
LONG_SENT_WORDS = 35
# 超纲率归一化饱和点: 2026-12-04 用 2021-2025 英语一真题 20 篇 + M1 候选 40 篇校准,
# 60 篇实测超纲率范围 3.7%-15.0%, 旧饱和点 0.25 从未被触及, 等于浪费了该分量约 40%
# 的动态范围、把总分压在 19-66 的窄带里; 改为 0.15 后总分带宽明显拉开。
# 详见 calibration/calibration-report.md。
OOV_SAT = 0.15

KNOWN_TAGS = {"zk", "gk", "cet4", "cet6", "ky"}  # 考研及以下

# ---------------- 词表 ----------------

def ensure_ecdict():
    if ECDICT_PATH.exists() and ECDICT_PATH.stat().st_size > 1_000_000:
        return False
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    print(f"[vocab] downloading ECDICT -> {ECDICT_PATH}")
    with requests.get(ECDICT_URL, headers=UA, timeout=300, stream=True) as r:
        r.raise_for_status()
        with open(ECDICT_PATH, "wb") as f:
            for chunk in r.iter_content(chunk_size=1 << 20):
                f.write(chunk)
    return True


def load_known_forms():
    """返回 (known_forms:set, headword_count:int)。
    known_forms = 已知词条的原形 + exchange 词形变化形式(小写)。"""
    known = set()
    headwords = 0
    with open(ECDICT_PATH, newline="", encoding="utf-8") as f:
        reader = csv.DictReader(f)
        for row in reader:
            tags = set((row.get("tag") or "").split())
            if not (tags & KNOWN_TAGS):
                continue
            word = (row.get("word") or "").strip().lower()
            if not word or " " in word:
                continue
            headwords += 1
            known.add(word)
            # exchange 形如 p:went/d:gone/i:going/3:goes/s:goes
            exchange = row.get("exchange") or ""
            for part in exchange.split("/"):
                if ":" in part:
                    form = part.split(":", 1)[1].strip().lower()
                    if form and " " not in form:
                        known.add(form)
    return known, headwords


# ---------------- 抓取与提取 ----------------

def http_get(url, timeout=30):
    resp = requests.get(url, headers=UA, timeout=timeout)
    resp.raise_for_status()
    return resp


BOILERPLATE_PREFIXES = (
    "disclosure statement", "read more:", "sign up", "copyright",
    "this article is republished", "the conversation", "follow us",
    "share this", "published:", "last updated", "image source",
)

BOILERPLATE_PATTERNS = (
    re.compile(r"^listen to this (essay|article)$", re.I),
    re.compile(r"^\d+\s*min(ute)?\s+(listen|read)$", re.I),
    re.compile(r"^(watch|listen|save|share)$", re.I),
)


def clean_paragraphs(raw_text, title):
    """清洗: 统一引号/空白, 去标题重复行与样板行, 返回段落列表。"""
    text = raw_text.replace("‘", "'").replace("’", "'")
    text = text.replace("“", '"').replace("”", '"')
    text = text.replace("–", "-").replace("—", "-")
    title_norm = re.sub(r"\s+", " ", title).strip().lower()
    paras = []
    for chunk in text.split("\n"):
        p = re.sub(r"\s+", " ", chunk).strip()
        if len(p) < 2:
            continue
        low = p.lower()
        if low == title_norm or low.startswith(title_norm[:60]) and len(p) - len(title) < 30:
            continue
        if any(low.startswith(bp) for bp in BOILERPLATE_PREFIXES):
            continue
        if any(rx.match(p) for rx in BOILERPLATE_PATTERNS):
            continue
        if len(p.split()) < 3 and not p[0].isupper():
            continue
        paras.append(p)
    return paras


def extract_paragraphs(html, title):
    """trafilatura 主提取; 失败时用 bs4 收集 <p> 兜底。返回 (段落列表, 方法)。"""
    txt = trafilatura.extract(html, include_comments=False,
                              include_tables=False, favor_recall=True)
    if txt and len(txt.split()) >= MIN_FULLTEXT_WORDS:
        return clean_paragraphs(txt, title), "trafilatura"
    soup = BeautifulSoup(html, "lxml")
    ps = []
    for p in soup.find_all("p"):
        t = p.get_text(" ", strip=True)
        if len(t.split()) >= 8:
            ps.append(t)
    if ps:
        return clean_paragraphs("\n".join(ps), title), "bs4-fallback"
    if txt:
        return clean_paragraphs(txt, title), "trafilatura-short"
    return [], "none"


def extract_cover(html, page_url, feed_image=""):
    """提取文章封面图 URL: 优先页面 <meta property="og:image">,
    其次 <meta name="twitter:image">, 再退回 feed 条目自带的图片
    (media_content / media_thumbnail / enclosure)。都拿不到返回 ""。
    相对地址按页面 URL 补全; 非 http(s) 的一律不要。"""
    soup = BeautifulSoup(html, "lxml")
    for attrs in ({"property": "og:image"}, {"name": "og:image"},
                  {"name": "twitter:image"}, {"property": "twitter:image"}):
        tag = soup.find("meta", attrs=attrs)
        if tag and (tag.get("content") or "").strip():
            url = urljoin(page_url, tag["content"].strip())
            if url.startswith(("http://", "https://")):
                return url
    feed_image = (feed_image or "").strip()
    if feed_image.startswith(("http://", "https://")):
        return feed_image
    return ""


def feed_entry_image(entry):
    """从 feedparser 条目里找自带图片(media_content/media_thumbnail/enclosures)。"""
    for key in ("media_content", "media_thumbnail"):
        for item in entry.get(key) or []:
            url = (item.get("url") or "").strip()
            if url.startswith(("http://", "https://")):
                return url
    for enc in entry.get("enclosures") or []:
        url = (enc.get("href") or "").strip()
        typ = (enc.get("type") or "").lower()
        if url.startswith(("http://", "https://")) and typ.startswith("image"):
            return url
    return ""


# ---------------- 难度打分 ----------------

WORD_RE = re.compile(r"[A-Za-z]+(?:'[A-Za-z]+)?")
SENT_SPLIT_RE = re.compile(r"(?<=[.!?])\s+(?=[\"'(\[]?[A-Z0-9])")


def split_sentences(text):
    parts = SENT_SPLIT_RE.split(text)
    return [s.strip() for s in parts if len(s.split()) >= 2]


def score_text(paras, known_forms):
    """对最终交付的截取文本打分。返回指标 dict。
    专有名词(非句首大写词)不计入超纲统计, 单独计数。"""
    full = "\n".join(paras)
    sentences = split_sentences(full)
    total_words = 0
    scored_tokens = 0
    oov_tokens = 0
    proper_nouns = 0
    sent_lens = []
    for sent in sentences:
        tokens = WORD_RE.findall(sent)
        sent_lens.append(len(tokens))
        total_words += len(tokens)
        for i, tok in enumerate(tokens):
            if tok == "I":
                scored_tokens += 1
                continue
            if i > 0 and tok[0].isupper() and not tok.isupper():
                proper_nouns += 1
                continue
            w = tok.lower()
            w = re.sub(r"'(s|re|ve|ll|d|m|t)$", "", w)
            w = w.strip("'")
            if not w:
                continue
            scored_tokens += 1
            if w not in known_forms:
                # 规则兜底: 常见派生后缀还原后再查一次
                stem = w
                for suf, rep in (("ies", "y"), ("es", ""), ("s", ""),
                                 ("ing", ""), ("ed", ""), ("ing", "e"), ("ed", "e")):
                    if w.endswith(suf) and len(w) - len(suf) >= 3:
                        stem = w[: len(w) - len(suf)] + rep
                        break
                if stem not in known_forms:
                    oov_tokens += 1
    n_sent = max(len(sent_lens), 1)
    asl = total_words / n_sent
    long_ratio = sum(1 for L in sent_lens if L >= LONG_SENT_WORDS) / n_sent
    oov_ratio = oov_tokens / max(scored_tokens, 1)
    oov_norm = min(oov_ratio / OOV_SAT, 1.0)
    asl_norm = min(max((asl - 10) / 25.0, 0.0), 1.0)
    long_norm = min(long_ratio / 0.50, 1.0)
    score = round(100 * (0.55 * oov_norm + 0.25 * asl_norm + 0.20 * long_norm), 1)
    return {
        "score": score,
        "oov_ratio": round(oov_ratio, 4),
        "avg_sent_len": round(asl, 1),
        "long_sent_ratio": round(long_ratio, 4),
        "sentences": len(sent_lens),
        "scored_tokens": scored_tokens,
        "oov_tokens": oov_tokens,
        "proper_nouns_excluded": proper_nouns,
        "words": total_words,
    }


def band_of(score):
    # 2026-12-04 用 2021-2025 英语一真题 Part A 全 20 篇校准(见 calibration/calibration-report.md):
    # 新公式(超纲饱和点 0.15)下真题分布: min 30.9, Q1 39.5, 中位数 48.1, Q3 64.6, max 82.2;
    # 分数带 57.0 与 62.5 之间有天然空档, 真题困难簇(前 30%)从 62.5 起。
    # 简单<40(≈真题 Q1): 真题 5 篇; 中等 40-62: 真题 9 篇(罩住中位数);
    # 困难>62: 真题 6 篇。旧线(简单<40/中等40-60/困难>60, 饱和点 0.25)下真题
    # 12 篇被判简单、困难仅 2 篇, 且 40 篇外刊候选 0 篇困难, 已废弃。
    if score < 40:
        return "easy"
    if score <= 62:
        return "medium"
    return "hard"


BAND_CENTER = {"easy": 35.0, "medium": 48.0, "hard": 65.0}
BAND_CN = {"easy": "简单", "medium": "中等", "hard": "困难"}


# ---------------- 截取 ----------------

def make_excerpt(paras):
    """从开头按整段连续截取到 450-600 词。返回 (段落列表, 词数, 是否段中截断)。
    若某段加入后会冲破 600 上限且当前仍不足 450, 则对该段按整句截断到 <=600,
    保证总数落在区间内, 并如实标记 truncated=True。"""
    chosen, total, truncated = [], 0, False
    for p in paras:
        if total >= EXCERPT_MIN:
            break
        w = len(p.split())
        if total + w <= EXCERPT_MAX:
            chosen.append(p)
            total += w
            continue
        if total >= EXCERPT_MIN:
            break
        # total < 450 且整段加入会超 600: 按句截断这一段
        budget = EXCERPT_MAX - total
        kept, t = [], 0
        for s in split_sentences(p):
            sw = len(s.split())
            if t + sw > budget:
                break
            kept.append(s)
            t += sw
        if kept:
            chosen.append(" ".join(kept))
            total += t
            truncated = True
        break
    return chosen, total, truncated


# ---------------- 主流程 ----------------

def slugify(title):
    s = unicodedata.normalize("NFKD", title).encode("ascii", "ignore").decode()
    s = re.sub(r"[^a-zA-Z0-9]+", "-", s).strip("-").lower()
    return s[:48] or "article"


def fetch_candidates(source, per_source, delay, log):
    """返回候选文章列表; log 记录该源的成败细节。"""
    entries, feed_errors = [], []
    for feed_url in source["feeds"]:
        try:
            resp = http_get(feed_url, timeout=30)
            parsed = feedparser.parse(resp.content)
            got = [
                {
                    "title": (e.get("title") or "").strip(),
                    "link": e.get("link") or "",
                    "published": e.get("published") or e.get("updated") or "",
                    "image": feed_entry_image(e),
                }
                for e in parsed.entries
                if e.get("link") and e.get("title")
            ]
            log["feeds"].append({"url": feed_url, "status": resp.status_code,
                                 "entries": len(got)})
            entries.extend(got)
        except Exception as exc:  # noqa: BLE001
            feed_errors.append(f"{feed_url}: {type(exc).__name__}: {exc}")
            log["feeds"].append({"url": feed_url, "status": "ERROR",
                                 "entries": 0, "error": str(exc)[:200]})
        time.sleep(delay)
    # 去重 + 链接过滤
    seen, uniq = set(), []
    for e in entries:
        if e["link"] in seen:
            continue
        seen.add(e["link"])
        if source["link_filter"] and source["link_filter"] not in e["link"]:
            continue
        if source.get("link_exclude") and source["link_exclude"] in e["link"]:
            continue
        uniq.append(e)
    log["feed_entries_after_filter"] = len(uniq)
    log["feed_errors"] = feed_errors
    return uniq[:per_source]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(BASE_DIR.parent / "m1-samples"))
    ap.add_argument("--per-source", type=int, default=8)
    ap.add_argument("--delay", type=float, default=1.2)
    args = ap.parse_args()

    out_dir = Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    run_time = datetime.now().astimezone()
    print(f"[run] {run_time.isoformat(timespec='seconds')}")

    downloaded = ensure_ecdict()
    known_forms, headword_count = load_known_forms()
    print(f"[vocab] ECDICT headwords(ky及以下)={headword_count}, "
          f"known forms(incl. inflections)={len(known_forms)}, downloaded_now={downloaded}")

    source_logs = []
    candidates = []
    for source in SOURCES:
        log = {"name": source["name"], "feeds": [], "attempted": 0,
               "fulltext_ok": 0, "cover_ok": 0, "discarded": []}
        print(f"[source] {source['name']}")
        entries = fetch_candidates(source, args.per_source, args.delay, log)
        for e in entries:
            log["attempted"] += 1
            try:
                resp = http_get(e["link"], timeout=30)
                paras, method = extract_paragraphs(resp.text, e["title"])
            except Exception as exc:  # noqa: BLE001
                log["discarded"].append({"title": e["title"][:80],
                                         "reason": f"页面抓取失败 {type(exc).__name__}: {str(exc)[:120]}"})
                time.sleep(args.delay)
                continue
            full_words = sum(len(p.split()) for p in paras)
            if full_words < MIN_FULLTEXT_WORDS:
                log["discarded"].append({"title": e["title"][:80],
                                         "reason": f"正文仅 {full_words} 词 (<{MIN_FULLTEXT_WORDS}), 方法={method}"})
                time.sleep(args.delay)
                continue
            log["fulltext_ok"] += 1
            cover = extract_cover(resp.text, e["link"], e.get("image") or "")
            if cover:
                log["cover_ok"] += 1
            excerpt, exc_words, truncated = make_excerpt(paras)
            metrics = score_text(excerpt, known_forms)
            candidates.append({
                "source": source["name"],
                "title": e["title"],
                "link": e["link"],
                "published": e["published"],
                "cover": cover,
                "full_words": full_words,
                "excerpt_words": exc_words,
                "excerpt_truncated": truncated,
                "excerpt_paras": excerpt,
                "extract_method": method,
                "metrics": metrics,
                "band": band_of(metrics["score"]),
            })
            print(f"   ok [{metrics['score']:>5}] {e['title'][:60]}")
            time.sleep(args.delay)
        source_logs.append(log)

    print(f"[candidates] total={len(candidates)}")

    # ---- 按档选篇 ----
    # 参选资格: 截取词数须 >=450 (全文太短的文章截不到 450, 不参选, 但仍计入打分表)。
    # 先在本档+参选池内取最贴近档中心者; 本档为空则在参选池内放宽取最近;
    # 参选池整体为空才退回全体候选。
    relaxed_notes = []
    eligible = [i for i, c in enumerate(candidates) if c["excerpt_words"] >= EXCERPT_MIN]
    short_count = len(candidates) - len(eligible)
    if short_count:
        relaxed_notes.append(f"全文/截取不足 {EXCERPT_MIN} 词的候选共 {short_count} 篇, "
                               f"只计入打分表, 不参与选篇")
    selected, used_idx = {}, set()
    for band in ("easy", "medium", "hard"):
        center = BAND_CENTER[band]
        in_band = sorted((abs(candidates[i]["metrics"]["score"] - center), i)
                         for i in eligible
                         if candidates[i]["band"] == band and i not in used_idx)
        if in_band:
            idx = in_band[0][1]
        else:
            pool = sorted((abs(candidates[i]["metrics"]["score"] - center), i)
                          for i in eligible if i not in used_idx)
            note_prefix = f"{BAND_CN[band]}档本档无参选候选, 放宽在参选池取最接近档中心({center})的"
            if not pool:
                pool = sorted((abs(c["metrics"]["score"] - center), i)
                               for i, c in enumerate(candidates) if i not in used_idx)
                note_prefix = f"{BAND_CN[band]}档参选池已空, 退回全体候选取最接近档中心({center})的"
            if not pool:
                relaxed_notes.append(f"{BAND_CN[band]}档: 无任何候选可用")
                continue
            idx = pool[0][1]
            relaxed_notes.append(
                f"{note_prefix}《{candidates[idx]['title'][:40]}》"
                f"(实际分数 {candidates[idx]['metrics']['score']}, 属{candidates[idx]['band']}档)")
        used_idx.add(idx)
        selected[band] = candidates[idx]

    # ---- 写样例 ----
    file_by_band = {}
    for band, art in selected.items():
        m = art["metrics"]
        fname = f"{band}-{slugify(art['title'])}.md"
        header = "\n".join([
            f"# {art['title']}",
            "",
            f"- 来源: {art['source']}",
            f"- 原文链接: {art['link']}",
            f"- 封面图: {art.get('cover') or ''}",
            f"- 发布时间: {art['published'] or 'feed 未提供'}",
            f"- 难度档位: {BAND_CN[band]} (该文分数所属档: {art['band']})",
            f"- 难度分: {m['score']} (0-100, 简单<40 / 中等40-62 / 困难>62)",
            f"- 超纲词比例: {m['oov_ratio']:.2%} (计分词 {m['scored_tokens']}, 超纲 {m['oov_tokens']}, 剔除专有名词 {m['proper_nouns_excluded']})",
            f"- 平均句长: {m['avg_sent_len']} 词/句 (共 {m['sentences']} 句)",
            f"- 长句(≥35词)占比: {m['long_sent_ratio']:.2%}",
            f"- 全文词数: {art['full_words']}; 截取词数: {art['excerpt_words']} (目标 450-600)"
            + ("; 末段按整句截断" if art["excerpt_truncated"] else ""),
            f"- 抓取日期: {run_time.date().isoformat()}",
            "",
            "---",
        ])
        text = header + "\n\n" + "\n\n".join(art["excerpt_paras"]) + "\n"
        (out_dir / fname).write_text(text, encoding="utf-8")
        file_by_band[band] = fname
        print(f"[write] {fname}")

    # ---- 写报告 ----
    report = build_report(run_time, downloaded, headword_count, len(known_forms),
                          source_logs, candidates, selected, relaxed_notes, file_by_band)
    (out_dir / "m1-report.md").write_text(report, encoding="utf-8")
    print(f"[write] m1-report.md  (out={out_dir})")
    return 0


def build_report(run_time, downloaded, headwords, forms, source_logs,
                 candidates, selected, relaxed_notes, file_by_band):
    lines = []
    lines.append("# M1 内容管线运行报告")
    lines.append("")
    lines.append(f"- 运行时间: {run_time.isoformat(timespec='seconds')}")
    lines.append(f"- 脚本: pipeline/pipeline.py (可重复运行)")
    lines.append(f"- 词表来源: ECDICT (GitHub skywind3000/ECDICT, ecdict.csv"
                 f"{', 本次新下载' if downloaded else ', 用本地缓存'})")
    lines.append(f"- 已知词集口径: tag 含 zk/gk/cet4/cet6/ky 任一标签的词条 = {headwords} 个原形, "
                 f"加上 exchange 词形变化后共 {forms} 个已知形式")
    lines.append(f"- 打分公式: 难度分 = 100 × (0.55×min(超纲率/0.15,1) + 0.25×clamp((平均句长-10)/25,0,1) "
                 f"+ 0.20×min(长句占比/0.5,1)); 分档: 简单<40 / 中等40-62 / 困难>62 "
                 f"(2026-12-04 用 2021-2025 英语一真题全 20 篇校准, 详见 calibration/calibration-report.md)")
    lines.append(f"- 指标计算对象: 最终交付的截取文本(450-600词), 非全文")
    lines.append(f"- 选篇资格: 截取词数 ≥{EXCERPT_MIN} 的候选才参选(全文太短者只进打分表)")
    lines.append("")
    lines.append("## 各源抓取结果")
    lines.append("")
    lines.append("| 来源 | feed 状态 | 过滤后条目 | 实际尝试 | 全文成功 | 丢弃 |")
    lines.append("|---|---|---|---|---|---|")
    total_attempted = total_ok = 0
    for log in source_logs:
        feed_stat = "; ".join(
            f"{f['url'].split('/')[-1] or f['url']}: {f['status']}/{f['entries']}条"
            for f in log["feeds"])
        lines.append(f"| {log['name']} | {feed_stat} | {log['feed_entries_after_filter']} "
                     f"| {log['attempted']} | {log['fulltext_ok']} | {len(log['discarded'])} |")
        total_attempted += log["attempted"]
        total_ok += log["fulltext_ok"]
    lines.append("")
    lines.append(f"候选文章总数(全文 ≥{MIN_FULLTEXT_WORDS} 词并完成打分): **{len(candidates)}** "
                 f"(尝试 {total_attempted}, 全文成功 {total_ok})")
    cover_total = sum(1 for c in candidates if c.get("cover"))
    cover_rate = f"{cover_total / len(candidates):.0%}" if candidates else "—"
    per_source_cover = "; ".join(
        f"{log['name']} {log.get('cover_ok', 0)}/{log['fulltext_ok']}" for log in source_logs)
    lines.append(f"封面图提取(og:image → twitter:image → feed 自带图): 成功 **{cover_total}/{len(candidates)}** "
                 f"篇, 成功率 **{cover_rate}**(按源 成功/全文成功: {per_source_cover}); "
                 f"提取不到的 cover 字段留空, App 端显示占位图。")
    lines.append("")
    lines.append("### 丢弃明细")
    lines.append("")
    any_discard = False
    for log in source_logs:
        for d in log["discarded"]:
            lines.append(f"- [{log['name']}] 《{d['title']}》— {d['reason']}")
            any_discard = True
        for err in log.get("feed_errors", []):
            lines.append(f"- [{log['name']}] feed 失败: {err[:220]}")
            any_discard = True
    if not any_discard:
        lines.append("- 无")
    lines.append("")
    lines.append("## 全部候选打分(按难度分升序)")
    lines.append("")
    lines.append("| 难度分 | 档 | 超纲率 | 平均句长 | 长句占比 | 截取词数 | 来源 | 标题 |")
    lines.append("|---|---|---|---|---|---|---|---|")
    for c in sorted(candidates, key=lambda x: x["metrics"]["score"]):
        m = c["metrics"]
        lines.append(f"| {m['score']} | {c['band']} | {m['oov_ratio']:.2%} | {m['avg_sent_len']} "
                     f"| {m['long_sent_ratio']:.2%} | {c['excerpt_words']} | {c['source']} "
                     f"| {c['title'][:60]} |")
    lines.append("")
    lines.append("## 入选 3 篇")
    lines.append("")
    for band in ("easy", "medium", "hard"):
        art = selected.get(band)
        if not art:
            lines.append(f"- **{BAND_CN[band]}**: 未能选出(见放宽说明)")
            continue
        m = art["metrics"]
        lines.append(f"- **{BAND_CN[band]}**: 《{art['title']}》 — {art['source']}, "
                     f"难度分 {m['score']}, 超纲率 {m['oov_ratio']:.2%}, 平均句长 {m['avg_sent_len']}, "
                     f"长句占比 {m['long_sent_ratio']:.2%}, 截取 {art['excerpt_words']} 词"
                     f"(全文 {art['full_words']} 词), 封面: {'有' if art.get('cover') else '无'}, "
                     f"文件: {file_by_band.get(band, '-')}")
    lines.append("")
    lines.append("## 放宽 / 异常说明")
    lines.append("")
    if relaxed_notes:
        for n in relaxed_notes:
            lines.append(f"- {n}")
    else:
        lines.append("- 三档均在本档内选出, 无放宽。")
    sciam = next((l for l in source_logs if l["name"] == "Scientific American"), None)
    if sciam and sciam["fulltext_ok"] == 0:
        lines.append("- Scientific American 本次未产出候选: 其 RSS 地址 rss.sciam.com 连接失败、"
                     "scientificamerican.com 的 syndication 地址返回 404, 已按'不硬刚'原则跳过, "
                     "靠其余 5 源冗余供稿。")
    lines.append(f"- 已知口径局限: ECDICT 标签词集只有 {headwords} 个原形, 部分常用词在 ECDICT 中无"
                 " zk/gk/cet4/cet6/ky 标签会被误判为超纲, 超纲率存在系统性高估; 专有名词已剔除统计。")
    lines.append("- 句切分用正则实现, 遇 Mr./U.S. 等缩写可能误切, 平均句长有小量噪声。")
    lines.append("")
    return "\n".join(lines)


if __name__ == "__main__":
    sys.exit(main())
