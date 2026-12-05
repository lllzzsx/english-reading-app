#!/usr/bin/env python3
"""M6 一次性脚本：给精简词典补上 ECDICT 英文释义（def 字段）并重新分片。

背景：M2 建词典时只留了中文释义（tr），ECDICT 的 definition 列被丢掉，
查词详情页因此只有中文。build_assets.py 已同步学会 def（clean_definition
+ build_dict 写 def 键），全新构建会自带；但现网资产是经多轮拆分/回填的
产物，直接重跑 build_assets 会连带重写 articles.json 等文件。本脚本只动
词典分片：合并现有 dict_NN.json -> 按 build_dict 完全相同的选行口径从
ECDICT 取回每个词的英文释义 -> 注入 def -> 用 split_assets_tiny 的同一套
贪心算法重新切成 < 84KB 的两位序号分片。

校验（脚本内置，失败即非零退出且不落盘）：
  - 合并后 key 集合与顺序与注入前完全一致；
  - 每个词条去掉 def 后与注入前逐字段深相等（老字段一字不动）；
  - 每个分片从磁盘重读可解析、字节数 < 84,000；
  - 全部分片 key 两两不相交，合并与待写出对象逐 key 深相等。

用法：python3 tools/extend_dict_definitions.py
输出末行打印 PIECE_COUNT=<n>，供同步修改 services.dart / lemma_test /
pubspec 的分片清单。
"""

import csv
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from build_assets import ECDICT, SCOPE_TAGS, clean_definition, clean_translation
from split_assets_tiny import MAX_PART_BYTES, clear_old_numbered_shards, dump_bytes, greedy_shards

ASSETS = Path(__file__).resolve().parent.parent / "assets"
WORD_RE = re.compile(r"[a-z][a-z\-']*")


def load_current_dict() -> dict:
    pieces = sorted(ASSETS.glob("dict_[0-9][0-9][0-9].json"))
    if not pieces:
        raise FileNotFoundError("assets/ 下没有 dict_NN.json 分片")
    merged: dict = {}
    for p in pieces:
        part = json.loads(p.read_text(encoding="utf-8"))
        overlap = merged.keys() & part.keys()
        if overlap:
            raise ValueError(f"现有分片 key 有交集：{len(overlap)} 个")
        merged.update(part)
    return merged


def extract_definitions(lemmas: set) -> dict:
    """按 build_dict 第二遍完全相同的选行口径取释义：
    csv 顺序里第一个「tag 命中范围、词形合法、中文释义非空」的行胜出。
    返回 {word: 清洗后的英文释义}，ECDICT 没给释义的词不在表里。"""
    remaining = set(lemmas)
    found: dict = {}
    with open(ECDICT, newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            if not remaining:
                break
            w = (row.get("word") or "").strip().lower()
            if w not in remaining:
                continue
            if not WORD_RE.fullmatch(w):
                continue
            tags = set((row.get("tag") or "").split())
            if not (tags & SCOPE_TAGS):
                continue
            if not clean_translation(row.get("translation") or ""):
                continue
            remaining.discard(w)
            definition = clean_definition(row.get("definition") or "")
            if definition:
                found[w] = definition
    return found


def main() -> int:
    original = load_current_dict()
    print(f"现有词典：{len(original)} 词条")
    definitions = extract_definitions(set(original.keys()))
    print(f"ECDICT 英文释义覆盖：{len(definitions)} / {len(original)}")

    # 注入 def：键序与 build_assets 全新构建一致（w, ph, pos, tr, forms, def, der）。
    extended: dict = {}
    for w, entry in original.items():
        new_entry = {
            "w": entry["w"],
            "ph": entry["ph"],
            "pos": entry["pos"],
            "tr": entry["tr"],
            "forms": entry["forms"],
        }
        if w in definitions:
            new_entry["def"] = definitions[w]
        new_entry["der"] = entry["der"]
        extended[w] = new_entry

    # ---- 落盘前校验 ----
    if list(extended.keys()) != list(original.keys()):
        print("校验失败：key 集合或顺序变了")
        return 1
    for w, old in original.items():
        stripped = {k: v for k, v in extended[w].items() if k != "def"}
        if stripped != old:
            print(f"校验失败：词条 {w} 的老字段被改动")
            return 1

    shards = greedy_shards(extended)
    clear_old_numbered_shards("dict")
    paths = []
    for index, shard in enumerate(shards):
        path = ASSETS / f"dict_{index:03d}.json"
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
