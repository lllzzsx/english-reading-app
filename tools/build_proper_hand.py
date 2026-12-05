#!/usr/bin/env python3
"""专名手补清单（prop 层编辑添加，可重复运行）。

背景：supplement-report.md 第二节指出 Internet / Google / Pacific /
Newton 等高频专名被 prop 漏斗的词频/标记门槛挡在外面；M11 又加点名
Pokemon（用户真机文章里点到 Pokémon）。核对结果（2026-12-05）：

  - ECDICT 里这五个词都只有小写行、没有大写行，prop 漏斗（只收大写行）
    结构上就收不到；
  - 其中 internet / pacific 的小写行带考研标签，已作为 ky 词在词典内，
    小写点查本来就能命中；google / pokemon 无标签无排名， ext 也进不去，
    是真空白；newton 小写行在 ext 里（物理单位义）。

本脚本把这五个词按大写键补成 prop 条目：字段全部取自 ECDICT 对应
小写行、用 build_assets 同一组函数生成（不编造释义）；kind 先走
build_supplement.classify_kind 的译文规则，只有两处按常识编辑标注
（在 KIND_OVERRIDES 里写死并注明理由）。产物
worddata/supplement/proper-hand.json，由 extend_dict_tiers.py 在合并时
并入 prop 层；重跑 build_supplement.py 不会动这个文件。

用法：python3 tools/build_proper_hand.py
"""

import csv
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from build_assets import ECDICT, ROOT, clean_definition, clean_translation, parse_exchange, parse_pos
from build_supplement import classify_kind

# 大写键 -> ECDICT 小写行词目
HAND_LIST = {
    "Google": "google",
    "Internet": "internet",
    "Newton": "newton",
    "Pacific": "pacific",
    "Pokemon": "pokemon",
}

# kind 编辑标注（其余走 classify_kind 的译文规则）：
# - Pacific：译文首义「太平洋」过不了规则 3 的结尾字表（洋不在表内），
#   规则给「专名」；太平洋是地名无疑，编辑标注为地名。
# - Newton：ECDICT 小写行只有物理单位义，规则给「专名」；文章里大写的
#   Newton 绝大多数指牛顿其人，编辑标注为人名。
KIND_OVERRIDES = {
    "Pacific": "地名",
    "Newton": "人名",
}

OUT = ROOT / "worddata" / "supplement" / "proper-hand.json"


def main():
    wanted = set(HAND_LIST.values())
    rows = {}
    with open(ECDICT, newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            w = (row.get("word") or "").strip()
            if w in wanted and w not in rows:
                rows[w] = row
    missing = wanted - set(rows)
    if missing:
        raise SystemExit(f"ECDICT 里找不到小写行：{sorted(missing)}")

    out = {}
    for key, src_word in HAND_LIST.items():
        row = rows[src_word]
        forms, _ = parse_exchange(row.get("exchange") or "")
        tr = clean_translation(row.get("translation") or "")
        entry = {
            "w": key,
            "ph": (row.get("phonetic") or "").strip(),
            "pos": parse_pos(row.get("translation") or "",
                             row.get("definition") or ""),
            "tr": tr,
            "forms": forms,
        }
        definition = clean_definition(row.get("definition") or "")
        if definition:
            entry["def"] = definition
        entry["tier"] = "prop"
        entry["kind"] = KIND_OVERRIDES.get(key) or classify_kind(tr)
        out[key] = entry

    OUT.write_text(json.dumps(out, ensure_ascii=False, separators=(",", ":")),
                   encoding="utf-8")
    for k, v in out.items():
        print(f"{k}: kind={v['kind']} tr={v['tr'][:40]!r}")
    print(f"[write] {OUT} ({len(out)} 条)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
