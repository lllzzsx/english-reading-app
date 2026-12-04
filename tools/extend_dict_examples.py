#!/usr/bin/env python3
"""M9 一次性脚本：把 geminiNero 的「例句 + 词根词缀」数据集
（worddata/merged.tsv）合并进精简词典，并重新分片。

背景：例句与词根词缀是 ECDICT 根本没有的字段。geminiNero 按简报 2
（worddata/gemini-brief-2.md）为全部 7,415 个词条各写了 1 条例句
（英 + 中译）和词根词缀/构成拆分，经 worddata/qa-report-2.md 全量校验
（行数/词序逐行比对基准词表全对；仅 false / true 两行被 Google Sheets
布尔化成 FALSE / TRUE，位置无误）与 50 条抽查（例句自然、义项对准、
词源无编造）后验收通过。build_assets.py 已同步学会这套合并
（load_examples / apply_examples / compose_root，全新构建自带），
本脚本只对现网资产做同样的外科式注入：合并现有分片 -> 注入 ex/root
-> 用 split_assets_tiny 同一套贪心算法重切。

ex 形状（对齐 lib/models.dart 的 DictEntry._parseExamples 对象形）：
  [{"s": 英文例句, "t": 中文翻译}]
root 形状（单个字符串）：「词根词缀」与「构成拆分」都有效时以「；」拼合，
只有一栏有效时用那一栏，两栏都是 — / 空时不写 root 键。

校验（脚本内置，失败即非零退出且不落盘）：
  - merged.tsv 行数 == 基准词表词数（7,415），且逐行词序一致
    （仅允许 false / true 两行的 Sheets 布尔化差异，脚本内写死名单）；
  - 合并后 key 集合与顺序与注入前完全一致；
  - 每个词条去掉 ex / root 后与注入前逐字段深相等（老字段零改动，
    cnt / def 等一个不丢）；
  - ex / root 只出现在数据集命中的词条上，且值与数据集逐字一致；
  - 每个分片从磁盘重读可解析、字节数 < 84,000，key 两两不相交，
    合并结果与待写出对象逐 key 深相等。

用法：python3 tools/extend_dict_examples.py
输出末行打印 PIECE_COUNT=<n>，供同步修改 services.dart / lemma_test /
pubspec 的分片清单。
"""

import csv
import json
import sys
from copy import deepcopy
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from build_assets import EXAMPLES_TSV, ROOT, apply_examples, load_examples
from split_assets_tiny import MAX_PART_BYTES, clear_old_numbered_shards, dump_bytes, greedy_shards
from extend_dict_definitions import load_current_dict

WORDLIST_TSV = ROOT / "worddata" / "word-list.tsv"
# qa-report-2 第 1 节记录的 Sheets 布尔化两行（全局行号，1 起，数据行口径）：
# 第 6 批第 400 行 = 全局 2400 (false)，第 18 批第 55 行 = 全局 6855 (true)。
BOOL_COERCED = {2400: "false", 6855: "true"}


def check_alignment() -> None:
    """merged.tsv 与基准词表逐行对齐校验（词序错位即整批不可信，必须先过）。"""
    with open(WORDLIST_TSV, newline="", encoding="utf-8") as f:
        baseline = [row["word"] for row in csv.DictReader(f, delimiter="\t")]
    with open(EXAMPLES_TSV, newline="", encoding="utf-8") as f:
        merged = [row["word"] for row in csv.DictReader(f, delimiter="\t")]
    if len(merged) != len(baseline):
        raise SystemExit(f"对齐校验失败：merged.tsv {len(merged)} 行 != 基准 {len(baseline)} 行")
    for i, (got, want) in enumerate(zip(merged, baseline), start=1):
        if got == want:
            continue
        if BOOL_COERCED.get(i) == want and got == want.upper():
            continue
        raise SystemExit(f"对齐校验失败：第 {i} 行 '{got}' != 基准 '{want}'")
    print(f"词序对齐校验通过：{len(baseline)} 行（布尔化还原 {len(BOOL_COERCED)} 处）")


def main() -> int:
    check_alignment()
    original = load_current_dict()
    print(f"现有词典：{len(original)} 词条")
    table = load_examples()
    print(f"例句数据集：{len(table)} 行（{EXAMPLES_TSV}）")
    in_dict = [w for w in table if w in original]
    not_in_dict = [w for w in table if w not in original]
    print(f"命中词典：{len(in_dict)}；未命中：{len(not_in_dict)}"
          + (f"（{', '.join(not_in_dict[:10])}…）" if not_in_dict else ""))
    if not_in_dict:
        print("校验失败：数据集里有词典没有的词，先查清再合并")
        return 1

    extended = deepcopy(original)
    stats = apply_examples(extended, table)
    print(f"写入 ex：{stats['ex']}；写入 root：{stats['root']}")

    # ---- 落盘前校验 ----
    if list(extended.keys()) != list(original.keys()):
        print("校验失败：key 集合或顺序变了")
        return 1
    for w, old in original.items():
        new = extended[w]
        stripped = {k: v for k, v in new.items() if k not in ("ex", "root")}
        if stripped != old:
            print(f"校验失败：词条 {w} 的老字段被改动")
            return 1
        item = table.get(w, {})
        if ("ex" in new) != ("ex" in item) or ("root" in new) != ("root" in item):
            print(f"校验失败：词条 {w} 的 ex/root 出现情况与数据集不符")
            return 1
        if "ex" in new and new["ex"] != item["ex"]:
            print(f"校验失败：词条 {w} 的 ex 值与数据集不一致")
            return 1
        if "root" in new and new["root"] != item["root"]:
            print(f"校验失败：词条 {w} 的 root 值与数据集不一致")
            return 1

    shards = greedy_shards(extended)
    clear_old_numbered_shards("dict")
    paths = []
    for index, shard in enumerate(shards):
        path = Path(__file__).resolve().parent.parent / "assets" / f"dict_{index:02d}.json"
        path.write_bytes(dump_bytes(shard))
        paths.append(path)

    # ---- 落盘后从磁盘重读校验 ----
    merged: dict = {}
    for path in paths:
        raw = path.read_bytes()
        if len(raw) >= MAX_PART_BYTES:
            print(f"校验失败：{path.name} 为 {len(raw)} 字节 >= {MAX_PART_BYTES}")
            return 1
        part = json.loads(raw.decode("utf-8"))
        overlap = merged.keys() & part.keys()
        if overlap:
            print(f"校验失败：新分片 key 有交集 {len(overlap)} 个")
            return 1
        merged.update(part)
    if list(merged.keys()) != list(extended.keys()) or merged != extended:
        print("校验失败：磁盘合并结果与待写出对象不一致")
        return 1

    sizes = ", ".join(f"{p.name} {p.stat().st_size}B" for p in paths)
    print(f"新分片 {len(paths)} 片：{sizes}")
    print("全部校验通过。")
    print(f"PIECE_COUNT={len(paths)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
