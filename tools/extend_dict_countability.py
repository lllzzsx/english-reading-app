#!/usr/bin/env python3
"""M7 一次性脚本：把 geminiNero 的可数性数据集（countability/merged.tsv）
合并进精简词典，并重新分片。

背景：可数性是 ECDICT 根本没有的字段。geminiNero 按简报标注了词典里
5,329 个名词的可数性（C / U / C,U + 复数 + 备注），经 qa-report.md 全量
校验（行数/顺序/格式全对）与 spotcheck-report.md 抽查 77 项（仅 remove
一处有误，已在 merged.tsv 里修正为 C,U / removes）。build_assets.py 已
同步学会这套合并（load_countability / apply_countability，全新构建自带），
本脚本只对现网资产做同样的外科式注入：合并现有分片 -> 注入 cnt 并按
她的数据修正/补全 forms['s'] -> 用 split_assets_tiny 同一套贪心算法重切。

校验（脚本内置，失败即非零退出且不落盘）：
  - 合并后 key 集合与顺序与注入前完全一致；
  - 每个词条去掉 cnt 后与注入前逐字段深相等，唯一允许的例外是
    forms['s']，且改动词必须落在 qa-report 的 37 词修正名单内、
    或属于词典原本缺 's' 形的补缺；
  - cnt 只出现在 merged.tsv 命中的词条上，存疑（? 后缀）计数与 TSV 一致；
  - 每个分片从磁盘重读可解析、字节数 < 84,000，key 两两不相交，
    合并结果与待写出对象逐 key 深相等。

用法：python3 tools/extend_dict_countability.py
输出末行打印 PIECE_COUNT=<n>，供同步修改 services.dart / lemma_test /
pubspec 的分片清单。
"""

import json
import sys
from copy import deepcopy
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from build_assets import COUNTABILITY_TSV, apply_countability, load_countability
from split_assets_tiny import MAX_PART_BYTES, clear_old_numbered_shards, dump_bytes, greedy_shards
from extend_dict_definitions import load_current_dict

# qa-report.md「Plural cross-check」列出的 37 个复数与旧词典不一致的词。
# forms['s'] 的改动只许发生在这批词上，外加词典原本没有 's' 形的补缺。
QA_PLURAL_DIFF_WORDS = {
    "buffalo", "bureau", "cannon", "cargo", "datum", "fish", "focus",
    "folk", "formula", "fowl", "friday", "fruit", "german", "goldfish",
    "index", "madame", "maximum", "medium", "minimum", "mosquito",
    "motto", "negro", "offspring", "person", "salmon", "sheep",
    "spacecraft", "spectrum", "squid", "stadium", "symposium",
    "thursday", "torpedo", "tuesday", "tuna", "volcano", "wednesday",
}


def main() -> int:
    original = load_current_dict()
    print(f"现有词典：{len(original)} 词条")
    table = load_countability()
    print(f"可数性数据集：{len(table)} 行（{COUNTABILITY_TSV}）")
    in_dict = [w for w in table if w in original]
    not_in_dict = [w for w in table if w not in original]
    print(f"命中词典：{len(in_dict)}；未命中：{len(not_in_dict)}"
          + (f"（{', '.join(not_in_dict[:10])}…）" if not_in_dict else ""))

    extended = deepcopy(original)
    stats = apply_countability(extended, table)
    changed = stats["plural_changed"]
    corrected = {w: v for w, v in changed.items() if v[0] is not None}
    filled = {w: v for w, v in changed.items() if v[0] is None}
    print(f"写入 cnt：{stats['cnt']}（其中存疑 {stats['uncertain']}，App 端不展示）")
    print(f"复数修正：{len(corrected)}；复数补缺：{len(filled)}")

    # ---- 落盘前校验 ----
    if list(extended.keys()) != list(original.keys()):
        print("校验失败：key 集合或顺序变了")
        return 1
    bad_plural = [w for w in corrected if w not in QA_PLURAL_DIFF_WORDS]
    if bad_plural:
        print(f"校验失败：复数改动越界（不在 QA 37 词名单内）：{bad_plural}")
        return 1
    for w, old in original.items():
        new = extended[w]
        stripped = {k: v for k, v in new.items() if k != "cnt"}
        if w in changed:
            old_plural, new_plural = changed[w]
            expect = deepcopy(old)
            if new_plural is not None:
                expect.setdefault("forms", {})["s"] = new_plural
            if stripped != expect:
                print(f"校验失败：词条 {w} 除复数外还有别的字段被改动")
                return 1
        elif stripped != old:
            print(f"校验失败：词条 {w} 的老字段被改动")
            return 1
        has_cnt = "cnt" in new
        if has_cnt != (w in table):
            print(f"校验失败：词条 {w} 的 cnt 出现情况与数据集合不符")
            return 1
        if has_cnt and new["cnt"] != table[w]["cnt"]:
            print(f"校验失败：词条 {w} 的 cnt 值与 TSV 不一致")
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
