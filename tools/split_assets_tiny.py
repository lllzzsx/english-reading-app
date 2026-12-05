#!/usr/bin/env python3
"""一次性脚本（第三轮）：把 dict / own_lemma 再拆成每片 < 84KB 的序号分片。
（序号位数：初版两位；M11 合并两层词典后 dict 片数过百，改三位，见
clear_old_numbered_shards 的注释。own_lemma 尚未过百，磁盘上仍是两位。）

背景：前两轮拆分后，推送通道的实际瓶颈进一步确认不是 GitHub 的 1MB 上限，
而是推送命令的单个参数长度上限，原始文件必须 < 85KB 才能传。M3e 留下的
`dict_a.json` / `dict_b.json`（各约 680KB）与 `own_lemma_a.json` /
`own_lemma_b.json`（各约 637KB）仍远超此线。本脚本把这两个中间结果先按
`_a`、`_b` 的顺序合并回完整对象，再沿用前两轮的保序贪心算法切成
`dict_00.json`、`dict_01.json`…… 与 `own_lemma_00.json`、
`own_lemma_01.json`……。

切分与序列化：
  - 保持合并后的原 key 顺序，逐 key 累加序列化字节；
  - 当前分片再加一个条目会达到 84,000 字节时收尾并开启下一片；
  - 序列化使用 ensure_ascii=False + 紧凑分隔符，与前两轮一致。

校验（脚本内置，失败即非零退出）：
  - 每个分片从磁盘独立重读后可解析为 JSON 对象，且字节数 < 84,000；
  - 全部分片 key 两两不相交，key 顺序与合并前完全一致；
  - 合并结果与拆分前逐 key 深相等。

用法：python3 tools/split_assets_tiny.py
注意：本脚本只读取并生成文件，不删除四个中间文件；校验通过后由执行者删除。
"""

import json
import re
import sys
from pathlib import Path

ASSETS = Path(__file__).resolve().parent.parent / "assets"
TARGETS = {
    "dict": ("dict_a.json", "dict_b.json"),
    "own_lemma": ("own_lemma_a.json", "own_lemma_b.json"),
}
MAX_PART_BYTES = 84_000


def dump_bytes(obj) -> bytes:
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def load_merged(source_names) -> dict:
    merged = {}
    for source_name in source_names:
        source = ASSETS / source_name
        if not source.exists():
            raise FileNotFoundError(f"中间文件不存在：{source}")
        part = json.loads(source.read_text(encoding="utf-8"))
        if not isinstance(part, dict):
            raise TypeError(f"{source_name} 顶层不是 JSON 对象")
        overlap = merged.keys() & part.keys()
        if overlap:
            raise ValueError(f"中间文件 key 有交集：{len(overlap)} 个")
        merged.update(part)
    return merged


def greedy_shards(original: dict):
    """按 key 原顺序贪心切分，返回 [{key: value, ...}, ...]。"""
    shards = []
    current = {}
    current_size = 2  # '{' + '}'

    for key, value in original.items():
        # 单条目在对象内部的字节数：完整单条目对象去掉外层大括号。
        item_size = len(dump_bytes({key: value})) - 2
        comma_size = 1 if current else 0
        if current and current_size + comma_size + item_size >= MAX_PART_BYTES:
            shards.append(current)
            current = {}
            current_size = 2
            comma_size = 0
        current[key] = value
        current_size += comma_size + item_size

    if current:
        shards.append(current)
    return shards


def clear_old_numbered_shards(name: str) -> None:
    # M11 起 dict 分片改三位序号（合并两层后片数过百，两位不够用）；
    # own_lemma 仍是两位序号的历史分片，不经本函数清理（name 不同名）。
    pattern = re.compile(rf"^{re.escape(name)}_\d{{3}}\.json$")
    for path in ASSETS.iterdir():
        if pattern.match(path.name):
            path.unlink()


def split_one(name: str, source_names) -> bool:
    original = load_merged(source_names)
    shards = greedy_shards(original)

    clear_old_numbered_shards(name)
    paths = []
    for index, shard in enumerate(shards):
        path = ASSETS / f"{name}_{index:03d}.json"
        path.write_bytes(dump_bytes(shard))
        paths.append(path)

    # 从磁盘独立重读校验，不依赖内存中的 shards。
    reread_parts = []
    ok = True
    for path in paths:
        raw = path.read_bytes()
        if len(raw) >= MAX_PART_BYTES:
            print(f"[{name}] 校验失败：{path.name} 为 {len(raw)} 字节，>= {MAX_PART_BYTES}")
            ok = False
        parsed = json.loads(raw.decode("utf-8"))
        if not isinstance(parsed, dict):
            print(f"[{name}] 校验失败：{path.name} 顶层不是 JSON 对象")
            ok = False
        reread_parts.append(parsed)

    seen = set()
    for part in reread_parts:
        overlap = seen & set(part)
        if overlap:
            print(f"[{name}] 校验失败：分片 key 有交集 {len(overlap)} 个")
            ok = False
        seen.update(part)

    merged = {}
    for part in reread_parts:
        merged.update(part)
    if list(merged.keys()) != list(original.keys()):
        print(f"[{name}] 校验失败：合并后的 key 集合或顺序与拆分前不一致")
        ok = False
    else:
        different = [key for key in original if merged[key] != original[key]]
        if different:
            print(
                f"[{name}] 校验失败：{len(different)} 个 key 的 value 不一致，"
                f"如 {different[:3]}"
            )
            ok = False

    details = []
    for index, (path, part) in enumerate(zip(paths, reread_parts)):
        details.append(
            f"{name}_{index:03d}.json {path.stat().st_size} 字节 / {len(part)} key"
        )
    print(
        f"[{name}] 拆分前 {len(dump_bytes(original))} 字节 / {len(original)} key -> "
        + "; ".join(details)
        + f"; 合并校验：{'逐 key 完全一致' if ok else '失败'}"
    )
    return ok


def main() -> int:
    try:
        results = {
            name: split_one(name, source_names)
            for name, source_names in TARGETS.items()
        }
    except (FileNotFoundError, TypeError, ValueError, json.JSONDecodeError) as exc:
        print(f"拆分失败：{exc}")
        return 1

    if all(results.values()):
        print("全部拆分与校验通过。")
        return 0
    print("有目标未通过，见上方输出。")
    return 1


if __name__ == "__main__":
    sys.exit(main())
