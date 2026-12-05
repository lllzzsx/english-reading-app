#!/usr/bin/env python3
"""M11 一次性脚本：把两层词典数据包并入现网词典资产，并重建索引。

背景：用户 2026-12-04 定下词典分两层——考研词带「考研」标签、非考研
常用词不带、专有名词也要能查，单词收藏与复习按同一分类。数据包由
tools/build_supplement.py（ext 词频门槛 M11 扩围至 bnc/frq 1..30,000，
共 23,617 条；prop 大写行漏斗同步放宽至 30,000，共 3,782 条）与
tools/build_proper_hand.py（手补 5 条）产出，放在 worddata/supplement/。
build_assets.py 已同步学会这套合并（load_tier_layers / apply_tier_layers，
全新构建自带），本脚本只对现网资产做同样的外科式合并：

  合并现有 dict 分片 -> 打 tier + 并入 ext/prop/手补 -> 重新分片；
  lemma_index 在旧表基础上把新条目的 forms 展开进去（旧映射优先）；
  known_forms 重生成 = 旧表 ∪ 全部条目键（小写）∪ 全部 forms 值，
  两者都按 split_assets_small 的字母分片口径（每片 < 84,000 B）重切。

校验（脚本内置，失败即非零退出且不落盘）：
  - 现网词条任一条已带 tier 即中止（防重复合并）；
  - 合并后 ky 条目去掉 tier 与合并前逐字段深相等（老字段零改动，
    cnt 5,329 / def 7,399 / ex 7,415 / root 4,910 等覆盖数不回退）；
  - ext 数据包本身在扩围时已校验：原 12,000 门槛的 5,908 条逐条深相等
    （build_supplement.py 旧门槛复现与原文件逐条一致、扩围后原条目
    0 丢失 0 变形，见 M11 报告）；
  - doodle 在 ext 层且 forms 含 doodles；informal 在 ext 层；
  - 三类资产落盘后逐片重读：每片 < 84,000 B、key 不相交/数组拼接一致、
    合并结果与待写出对象逐 key/逐元素深相等。

用法：python3 tools/extend_dict_tiers.py
输出末尾打印 DICT_PIECES / LEMMA_PIECES / KNOWN_PIECES，供同步修改
services.dart / pubspec.yaml / lemma_test 等处的分片清单。
"""

import json
import re
import sys
from copy import deepcopy
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from build_assets import apply_tier_layers, load_tier_layers
from extend_dict_definitions import ASSETS, load_current_dict
from split_assets_small import greedy_shards as letter_greedy
from split_assets_small import item_size, suffix
from split_assets_tiny import (MAX_PART_BYTES, clear_old_numbered_shards,
                               dump_bytes, greedy_shards)


def load_letter_object(name: str) -> dict:
    merged = {}
    for p in sorted(ASSETS.glob(f"{name}_?.json")):
        part = json.loads(p.read_text(encoding="utf-8"))
        overlap = merged.keys() & part.keys()
        if overlap:
            raise ValueError(f"{name} 现有分片 key 有交集：{len(overlap)} 个")
        merged.update(part)
    if not merged:
        raise FileNotFoundError(f"assets/ 下没有 {name}_?.json 分片")
    return merged


def load_letter_array(name: str) -> list:
    out = []
    for p in sorted(ASSETS.glob(f"{name}_?.json")):
        out.extend(json.loads(p.read_text(encoding="utf-8")))
    if not out:
        raise FileNotFoundError(f"assets/ 下没有 {name}_?.json 分片")
    return out


def write_letter_object(name: str, obj: dict) -> int:
    keys = list(obj.keys())
    shards = letter_greedy(
        keys, lambda k: len(dump_bytes({k: obj[k]})) - 2)
    for p in ASSETS.glob(f"{name}_?.json"):
        p.unlink()
    total = 0
    for i, shard_keys in enumerate(shards):
        part = {k: obj[k] for k in shard_keys}
        b = dump_bytes(part)
        assert len(b) < MAX_PART_BYTES, f"{name}_{suffix(i)} 超片：{len(b)}"
        (ASSETS / f"{name}_{suffix(i)}.json").write_bytes(b)
        total += len(b)
    reread = load_letter_object(name)
    assert reread == obj, f"{name} 落盘重读与待写出对象不一致"
    print(f"[{name}] {len(obj)} key -> {len(shards)} 片, 共 {total} B")
    return len(shards)


def write_letter_array(name: str, arr: list) -> int:
    shards = letter_greedy(arr, item_size)
    for p in ASSETS.glob(f"{name}_?.json"):
        p.unlink()
    total = 0
    for i, shard in enumerate(shards):
        b = dump_bytes(shard)
        assert len(b) < MAX_PART_BYTES, f"{name}_{suffix(i)} 超片：{len(b)}"
        (ASSETS / f"{name}_{suffix(i)}.json").write_bytes(b)
        total += len(b)
    reread = load_letter_array(name)
    assert reread == arr, f"{name} 落盘重读与待写出数组不一致"
    print(f"[{name}] {len(arr)} 元素 -> {len(shards)} 片, 共 {total} B")
    return len(shards)


def coverage(entries) -> dict:
    return {
        "cnt": sum(1 for e in entries.values() if e.get("cnt")),
        "def": sum(1 for e in entries.values() if e.get("def")),
        "ex": sum(1 for e in entries.values() if e.get("ex")),
        "root": sum(1 for e in entries.values() if e.get("root")),
    }


def main():
    before = load_current_dict()
    if any("tier" in e for e in before.values()):
        raise SystemExit("现网词条已带 tier，疑似已合并过，中止（防重复合并）")
    cov_before = coverage(before)
    print(f"[before] {len(before)} 条, 覆盖 {cov_before}")

    ext, prop, hand = load_tier_layers()
    print(f"[layers] ext {len(ext)} / prop {len(prop)} / hand {len(hand)}")

    lemma_before = load_letter_object("lemma_index")
    known_before = load_letter_array("known_forms")
    print(f"[index] lemma_index {len(lemma_before)}, "
          f"known_forms {len(known_before)}")

    entries = deepcopy(before)
    lemma_index = dict(lemma_before)
    stats = apply_tier_layers(entries, lemma_index, ext, prop, hand)
    print(f"[merge] {stats}")

    # ---- 校验：ky 老字段零改动（去掉 tier 后逐条深相等）----
    for key, old in before.items():
        new = dict(entries[key])
        assert new.pop("tier") == "ky"
        assert new == old, f"ky 条目老字段被改动：{key}"
    # 覆盖数只在 ky 子集上比（新层条目自带 def 会把全表 def 覆盖正常抬高，
    # 那不是回退；回退与否看 ky 子集与合并前是否一致）。
    cov_after = coverage({k: entries[k] for k in before})
    assert cov_after == cov_before, f"ky 覆盖数回退：{cov_before} -> {cov_after}"
    print(f"[check] ky {len(before)} 条老字段零改动，覆盖数不变 {cov_after}；"
          f"全表覆盖 {coverage(entries)}")

    # ---- 校验：点名条目 ----
    assert entries["informal"]["tier"] == "ext"
    assert entries["doodle"]["tier"] == "ext"
    assert entries["doodle"]["forms"].get("s") == "doodles"
    assert lemma_index.get("doodles") == "doodle", "doodles 应能还原到 doodle"
    assert lemma_index.get("informals") == "informal"
    for key in hand:
        assert entries[key]["tier"] == "prop" and entries[key].get("kind")
    print("[check] informal / doodle / doodles 还原 / 手补 5 条 均通过")

    # ---- known_forms 重生成（旧表 ∪ 条目键小写 ∪ 全部 forms 值）----
    known = set(known_before)
    for key, entry in entries.items():
        known.add(key.lower())
        known.update((entry.get("forms") or {}).values())
    known_forms = sorted(known)
    print(f"[known] {len(known_before)} -> {len(known_forms)}")

    # ---- 落盘：dict 编号分片 ----
    shards = greedy_shards(entries)
    clear_old_numbered_shards("dict")
    total_bytes = 0
    for i, shard in enumerate(shards):
        b = dump_bytes(shard)
        assert len(b) < MAX_PART_BYTES, f"dict_{i:03d} 超片：{len(b)}"
        (ASSETS / f"dict_{i:03d}.json").write_bytes(b)
        total_bytes += len(b)
    reread = load_current_dict()
    assert reread == entries, "dict 落盘重读与待写出对象不一致"
    print(f"[dict] {len(entries)} 条 -> {len(shards)} 片, 共 {total_bytes} B")

    lemma_pieces = write_letter_object("lemma_index", lemma_index)
    known_pieces = write_letter_array("known_forms", known_forms)

    tiers = {}
    for e in entries.values():
        tiers[e["tier"]] = tiers.get(e["tier"], 0) + 1
    print(f"[tiers] {tiers}")
    print(f"DICT_PIECES={len(shards)} LEMMA_PIECES={lemma_pieces} "
          f"KNOWN_PIECES={known_pieces}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
