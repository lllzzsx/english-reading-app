#!/usr/bin/env python3
"""M2 数据层构建脚本（可重复运行）。

输入:
  - ../../pipeline/data/ecdict.csv        ECDICT 全量词典（管线已缓存）
  - ../../calibration/candidates-rerun/*.md  校准后选出的 3 篇样例（易/中/难各 1）

输出（写入 ../assets/）:
  - articles.json     App 今日页用的 3 篇文章（标题/来源/难度/分段正文）
  - dict.json         ECDICT 精简词典（tag 含 zk/gk/cet4/cet6/ky 的单词条）
  - lemma_index.json  词形 -> 原形 还原索引（由 exchange 字段构建）

词条字段:
  w 单词, ph 音标, pos [词性], tr 中文释义(清洗后, 多行用 \n 分隔),
  def 英文释义(ECDICT definition 清洗后; 该词没有时不写此键, M6 新增),
  forms {s 复数, p 过去式, d 过去分词, i 现在分词, 3 三单, r 比较级, t 最高级},
  der [衍生词/词族词]（启发式生成, 见 build_derivatives 说明; 非权威数据）

可数性: ECDICT 无此数据 -> 不生成该字段, App 端按规范不显示（不编造）。
"""
import csv
import json
import re
import sys
from pathlib import Path

BASE = Path(__file__).resolve().parent.parent          # app/
ROOT = BASE.parent                                       # english-reading-app/
ECDICT = ROOT / "pipeline" / "data" / "ecdict.csv"
ART_DIR = ROOT / "calibration" / "candidates-rerun"
OUT = BASE / "assets"

SCOPE_TAGS = {"zk", "gk", "cet4", "cet6", "ky"}
FORM_KEYS = {"s": "s", "p": "p", "d": "d", "i": "i", "3": "third", "r": "r", "t": "t"}

POS_MAP = {
    "n": "n.", "v": "v.", "vt": "vt.", "vi": "vi.", "a": "adj.", "adj": "adj.",
    "adv": "adv.", "ad": "adv.", "prep": "prep.", "pron": "pron.",
    "conj": "conj.", "num": "num.", "int": "int.", "aux": "aux.",
    "art": "art.", "det": "det.", "modal": "modal v.",
}
POS_RE = re.compile(r"^\s*(n|vt|vi|v|adj|a|adv|ad|prep|pron|conj|num|int|aux|art|det)\s*[.．、]", re.I)
DOMAIN_TAG_RE = re.compile(r"\[(网络|计|医|化|生|法|经|军|航|电|机|植|动|矿|建|语|数|物|乐|体|宗|哲|心|史|地|天|气|水|测|印|纺|食品|农业|林业|渔业|商业|工业|交通|邮政|铁道|冶金|石油|造纸|皮革|玻璃|塑料|橡胶|涂料|药|解|外|内|儿|妇|眼|耳|口|骨|传|遗|生化|药理|生理|病理|临床)[^\]]*\]")


def parse_pos(translation: str, definition: str):
    poss = []
    for text in (translation, definition):
        for line in (text or "").replace("\\n", "\n").split("\n"):
            m = POS_RE.match(line.strip())
            if m:
                p = POS_MAP.get(m.group(1).lower())
                if p and p not in poss:
                    poss.append(p)
    return poss


def clean_translation(raw: str) -> str:
    t = (raw or "").replace("\\n", "\n")
    lines = []
    for line in t.split("\n"):
        line = DOMAIN_TAG_RE.sub("", line).strip()
        line = re.sub(r"\s+", " ", line)
        if line:
            lines.append(line)
    # 控制体积: 最多 5 行, 每行最多 120 字
    lines = [ln[:120] for ln in lines[:5]]
    return "\n".join(lines)


def clean_definition(raw: str) -> str:
    """清洗 ECDICT 英文释义（M6 新增 def 字段）: 字面 \\n 还原成真换行,
    逐行压空白, 控制体积: 最多 6 行、每行最多 250 字、总长不超过 600 字。
    释义自带的词性前缀（如 "v. forsake, leave behind"）保留, 它是
    WordNet 式 gloss 的一部分, 删了反而对不上义项。"""
    d = (raw or "").replace("\\n", "\n")
    lines = []
    for line in d.split("\n"):
        line = re.sub(r"\s+", " ", line).strip()
        if line:
            lines.append(line[:250])
    out = "\n".join(lines[:6])
    return out[:600].rstrip()


def parse_exchange(exchange: str):
    """返回 (forms dict, lemma or None)。exchange 形如 p:went/d:gone/0:go/1:p"""
    forms = {}
    lemma = None
    for part in (exchange or "").split("/"):
        if ":" not in part:
            continue
        k, v = part.split(":", 1)
        k, v = k.strip(), v.strip().lower()
        if not v or " " in v:
            continue
        if k == "0":
            lemma = v
        elif k in FORM_KEYS:
            forms[FORM_KEYS[k]] = v
    return forms, lemma


def build_dict():
    entries = {}          # word -> entry
    lemma_index = {}      # form -> lemma（由原形词条的 exchange 展开）
    own_lemma = {}        # form -> lemma（词形行自身 0: 字段的断言, 优先级最高）
    with open(ECDICT, newline="", encoding="utf-8") as f:
        rows = list(csv.DictReader(f))

    # 第一遍: 全量扫描每个词形行自身的 0:lemma 断言（如 went 行自带 0:go）
    for row in rows:
        w = (row.get("word") or "").strip().lower()
        if not w or " " in w or not re.fullmatch(r"[a-z][a-z\-']*", w):
            continue
        _, lemma = parse_exchange(row.get("exchange") or "")
        if lemma and lemma != w:
            own_lemma.setdefault(w, lemma)

    # 第二遍: 范围内词条 + 由词条 exchange 展开的词形映射
    for row in rows:
        tags = set((row.get("tag") or "").split())
        if not (tags & SCOPE_TAGS):
            continue
        w = (row.get("word") or "").strip().lower()
        if not w or " " in w or not re.fullmatch(r"[a-z][a-z\-']*", w):
            continue
        if w in entries:
            continue
        forms, _ = parse_exchange(row.get("exchange") or "")
        tr = clean_translation(row.get("translation") or "")
        if not tr:
            continue
        entries[w] = {
            "w": w,
            "ph": (row.get("phonetic") or "").strip(),
            "pos": parse_pos(row.get("translation") or "", row.get("definition") or ""),
            "tr": tr,
            "forms": forms,
        }
        # 英文释义（M6）: ECDICT 有就带上, 没有就不写这个键（不编造）。
        definition = clean_definition(row.get("definition") or "")
        if definition:
            entries[w]["def"] = definition
        for form in forms.values():
            if form != w:
                lemma_index.setdefault(form, w)
    return entries, lemma_index, own_lemma


DERIV_SUFFIXES = (
    "tion", "sion", "ness", "ment", "ity", "ies", "ism", "ist", "ship",
    "hood", "dom", "er", "or", "ar", "ive", "able", "ible", "ous", "ful",
    "less", "al", "ic", "ly", "ty", "cy", "ry", "sy", "est",
)


def stem_of(w: str) -> str:
    if w.endswith("e") and len(w) > 4:
        return w[:-1]
    return w


def build_derivatives(entries):
    """启发式词族: 与原词共享词干前缀(>=4 字符且 >= 词长-3)、且带常见派生后缀的词条。
    这是近似词族而非权威衍生词表, 报告中如实注明。"""
    words = sorted(entries.keys())
    by_prefix = {}
    for w in words:
        by_prefix.setdefault(w[:4], []).append(w)
    for w in words:
        stem = stem_of(w)
        if len(stem) < 4:
            entries[w]["der"] = []
            continue
        ders = []
        for cand in by_prefix.get(w[:4], []):
            if cand == w or len(cand) <= len(stem):
                continue
            if not cand.startswith(stem):
                continue
            suffix = cand[len(stem):]
            # creat(e)+ion 这类: 词干以 t/s 结尾时后缀呈 'ion', 实为 -tion/-sion
            if suffix == "ion" and stem[-1] in "ts":
                suffix = "tion"
            if suffix in DERIV_SUFFIXES or (len(suffix) >= 3 and suffix[-2:] in ("er", "or", "ly", "al", "ic")):
                ders.append(cand)
        entries[w]["der"] = ders[:6]


BAND_OF_FILE = {"easy": "简单", "medium": "中等", "hard": "困难"}


def parse_article(path: Path):
    text = path.read_text(encoding="utf-8")
    title = re.search(r"^# (.+)$", text, re.M).group(1).strip()
    meta = dict(re.findall(r"^- ([^:]+): (.+)$", text, re.M))
    body = text.split("\n---\n", 1)[1] if "\n---\n" in text else text
    paras = []
    for chunk in body.split("\n\n"):
        p = re.sub(r"\s+", " ", chunk).strip()
        if len(p) < 30:
            continue
        if "Photo by" in p and len(p) < 120:
            continue
        paras.append(p)
    band_key = path.name.split("-")[0]
    score = float(re.search(r"([\d.]+)", meta.get("难度分", "0")).group(1))
    m_wc = re.search(r"截取词数: (\d+)", text)
    wc = int(m_wc.group(1)) if m_wc else sum(len(p.split()) for p in paras)
    return {
        "id": path.stem,
        "title": title,
        "source": meta.get("来源", ""),
        "url": meta.get("原文链接", ""),
        # 封面图: 管线从原文页面 og:image 提取, 老样例没有这一行时为空字符串,
        # App 端 cover 为空显示占位图, 不报错。
        "cover": meta.get("封面图", ""),
        # 文章归属日期(文章库按日期分组用): 取样例的抓取日期, 老样例缺失时为空。
        "date": meta.get("抓取日期", ""),
        "band": BAND_OF_FILE.get(band_key, ""),
        "score": score,
        "wordCount": wc,
        "minutes": max(2, round(wc / 110)),
        "paragraphs": paras,
    }


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    entries, lemma_index, own_lemma = build_dict()
    build_derivatives(entries)
    articles = [parse_article(p) for p in sorted(ART_DIR.glob("*.md"))
                if p.name.split("-")[0] in BAND_OF_FILE]
    articles.sort(key=lambda a: a["score"])

    (OUT / "articles.json").write_text(
        json.dumps(articles, ensure_ascii=False), encoding="utf-8")
    (OUT / "dict.json").write_text(
        json.dumps(entries, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    (OUT / "lemma_index.json").write_text(
        json.dumps(lemma_index, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    (OUT / "own_lemma.json").write_text(
        json.dumps(own_lemma, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")

    for name in ("articles.json", "dict.json", "lemma_index.json", "own_lemma.json"):
        p = OUT / name
        print(f"{name}: {p.stat().st_size/1024:.0f} KiB")
    print(f"dict entries: {len(entries)}, lemma mappings: {len(lemma_index)}, own-lemma: {len(own_lemma)}")
    print(f"articles: {[(a['band'], a['score'], len(a['paragraphs'])) for a in articles]}")
    with_der = sum(1 for e in entries.values() if e["der"])
    print(f"entries with derivatives: {with_der} ({with_der/len(entries):.0%})")


if __name__ == "__main__":
    sys.exit(main())
