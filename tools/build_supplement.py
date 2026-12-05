#!/usr/bin/env python3
"""补充层（ext）+ 专名层（prop）数据包生成脚本（可重复运行）。

背景：现有词典只收 ECDICT 中带考研及以下标签（zk/gk/cet4/cet6/ky）的
7,415 条，文章里点到 informal 这类「无考研标签的常用词」会显示未收录。
本脚本按 worddata/supplement/supplement-report.md 记录的漏斗口径，从
ECDICT 全库补两层：

  - ext（非考研常用词）：小写词形合格、不在现有 7,415 词内、无考研标签、
    中文释义清洗后非空、bnc/frq 任一排名在 1..EXT_LIMIT 内；
  - prop（专有名词）：首字母大写行，排除全大写缩写/单字母/含数字/含空格/
    词形不合格，中文释义非空，且 collins>=1 星或 oxford=1 或
    bnc/frq 任一排名在 1..PROP_LIMIT 内；kind 只凭译文文本粗分类。

字段生成直接复用 build_assets.py 的 parse_pos / clean_translation /
clean_definition / parse_exchange，与现有资产完全同口径；条目字段序
w, ph, pos, tr, forms, def?, tier（prop 另加 kind 在最后）。

门槛沿革：首版 ext 12,000 / prop 15,000（supplement-report.md）；
M11 扩围（用户真机点到 doodles 查无此词——doodle 只有 gre 标签，
bnc 26555 / frq 21799）后 ext 放宽到 30,000、prop 同步放宽到 30,000。
复现校验：用旧门槛跑出的结果必须与首版 supplement.json / proper.json
逐条深相等（--check_against 指向旧文件目录时自动比对），口径漂移即报错。

用法：
  python3 tools/build_supplement.py [--ext-limit 30000] [--prop-limit 30000]
      [--out-dir ../../worddata/supplement] [--check-against <dir>]
输出 supplement.json / proper.json 到 --out-dir，并打印漏斗计数。
"""

import argparse
import csv
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from build_assets import (ECDICT, ROOT, SCOPE_TAGS, clean_definition,
                          clean_translation, parse_exchange, parse_pos)
from extend_dict_definitions import load_current_dict

# ext 词形：小写字母打头打尾，内部可含连字符/撇号（build_assets 口径再收紧首尾）。
EXT_WORD_RE = re.compile(r"[a-z](?:[a-z\-']*[a-z])?")
# prop 词形：大写字母打头、字母结尾，内部可含连字符/撇号与大小写字母。
PROP_WORD_RE = re.compile(r"[A-Z][A-Za-z\-']*[A-Za-z]")


def _rank(raw) -> int:
    try:
        return int(raw or 0)
    except (TypeError, ValueError):
        return 0


def _entry(word, row, tier, kind=None):
    forms, _ = parse_exchange(row.get("exchange") or "")
    entry = {
        "w": word,
        "ph": (row.get("phonetic") or "").strip(),
        "pos": parse_pos(row.get("translation") or "",
                         row.get("definition") or ""),
        "tr": clean_translation(row.get("translation") or ""),
        "forms": forms,
    }
    definition = clean_definition(row.get("definition") or "")
    if definition:
        entry["def"] = definition
    entry["tier"] = tier
    if kind is not None:
        entry["kind"] = kind
    return entry


def classify_kind(tr: str) -> str:
    """只凭译文文本粗分类 kind（口径与 supplement-report.md 第二节一致）。"""
    if re.search(r"人名|男子名|女子名|男名|女名|姓氏", tr):
        return "人名"
    if re.search(r"地名|国名|首都", tr):
        return "地名"
    first = tr.split("\n")[0]
    first = re.sub(r"^\s*(n|vt|vi|v|adj|a|adv|prep|pron|conj|num|int)\s*[.．、]\s*",
                   "", first)
    first = first.split(",")[0].split("，")[0].split(";")[0].split("；")[0].strip()
    if len(first) <= 8 and first.endswith(("国", "市", "州", "省", "岛", "地区")):
        return "地名"
    return "专名"


def build_ext(rows, existing: set, tagged_words: set, limit: int):
    stats = {"form_ok": 0, "in_dict": 0, "tagged": 0, "empty_tr": 0,
             "freq_out": 0, "kept": 0}
    out = {}
    for row in rows:
        w = (row.get("word") or "").strip()
        if not EXT_WORD_RE.fullmatch(w):
            continue
        stats["form_ok"] += 1
        if w in out:
            continue
        if w in existing:
            stats["in_dict"] += 1
            continue
        if w in tagged_words:
            stats["tagged"] += 1
            continue
        tr = clean_translation(row.get("translation") or "")
        if not tr:
            stats["empty_tr"] += 1
            continue
        bnc, frq = _rank(row.get("bnc")), _rank(row.get("frq"))
        if not (1 <= bnc <= limit or 1 <= frq <= limit):
            stats["freq_out"] += 1
            continue
        out[w] = _entry(w, row, "ext")
        stats["kept"] += 1
    return out, stats


def build_prop(rows, limit: int):
    stats = {"capital": 0, "form_ok": 0, "empty_tr": 0, "filter_out": 0,
             "kept": 0}
    out = {}
    for row in rows:
        w = (row.get("word") or "").strip()
        if not w or not ("A" <= w[0] <= "Z"):
            continue
        stats["capital"] += 1
        if w in out:
            continue
        if (len(w) < 2 or w.isupper() or any(ch.isdigit() for ch in w)
                or " " in w or not PROP_WORD_RE.fullmatch(w)):
            continue
        stats["form_ok"] += 1
        tr = clean_translation(row.get("translation") or "")
        if not tr:
            stats["empty_tr"] += 1
            continue
        collins = _rank(row.get("collins"))
        oxford = (row.get("oxford") or "").strip() == "1"
        bnc, frq = _rank(row.get("bnc")), _rank(row.get("frq"))
        if not (collins >= 1 or oxford or 1 <= bnc <= limit
                or 1 <= frq <= limit):
            stats["filter_out"] += 1
            continue
        out[w] = _entry(w, row, "prop", kind=classify_kind(tr))
        stats["kept"] += 1
    return out, stats


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ext-limit", type=int, default=30000)
    ap.add_argument("--prop-limit", type=int, default=30000)
    ap.add_argument("--out-dir",
                    default=str(ROOT / "worddata" / "supplement"))
    ap.add_argument("--check-against", default=None,
                    help="与该目录下的旧 supplement.json/proper.json 逐条比对")
    args = ap.parse_args()

    with open(ECDICT, newline="", encoding="utf-8") as f:
        rows = list(csv.DictReader(f))
    existing = set(load_current_dict().keys())
    tagged_words = set()
    for row in rows:
        tags = set((row.get("tag") or "").split())
        if tags & SCOPE_TAGS:
            w = (row.get("word") or "").strip().lower()
            if w:
                tagged_words.add(w)

    ext, ext_stats = build_ext(rows, existing, tagged_words, args.ext_limit)
    prop, prop_stats = build_prop(rows, args.prop_limit)
    print(f"ext  (limit {args.ext_limit}): {ext_stats}")
    print(f"prop (limit {args.prop_limit}): {prop_stats}")

    if args.check_against:
        base = Path(args.check_against)
        for name, new in (("supplement.json", ext), ("proper.json", prop)):
            old = json.loads((base / name).read_text(encoding="utf-8"))
            if old == new:
                print(f"[check] {name}: 与旧文件逐条深相等（{len(new)} 条）")
            else:
                only_old = sorted(set(old) - set(new))
                only_new = sorted(set(new) - set(old))
                diff = sorted(k for k in set(old) & set(new)
                              if old[k] != new[k])
                print(f"[check] {name}: 不一致！旧 {len(old)} / 新 {len(new)}；"
                      f"仅旧有 {len(only_old)}（如 {only_old[:5]}），"
                      f"仅新有 {len(only_new)}（如 {only_new[:5]}），"
                      f"同键值不同 {len(diff)}（如 {diff[:5]}）")
                return 1

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    for name, data in (("supplement.json", ext), ("proper.json", prop)):
        p = out_dir / name
        p.write_text(json.dumps(data, ensure_ascii=False,
                                separators=(",", ":")),
                     encoding="utf-8")
        print(f"[write] {p} ({len(data)} 条, {p.stat().st_size} B)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
