#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
考研英语阅读 App · 每日选文任务（GitHub Actions 版）

抓 5 个源的候选 -> 按交付版校准打分（OOV_SAT=0.15；简单 <40 / 中等 40–62 /
困难 >62，见 calibration/calibration-report.md）-> 简单/中等/困难各选 1 篇
-> 抽封面 -> 组装 App 每日 JSON（schema 与 app/lib/feed.dart 的
parseDailyFeed 严格一致）-> 写出 daily.json，并把本次选中的 URL 追加进
history.json（去重账本，与 daily.json 同目录，随产物一起发布）。

复用 pipeline.py 的抓取/提取/打分/选篇资格逻辑，本文件只负责：
每日日期（Asia/Shanghai）、history 去重、App schema 组装、产物落盘。

用法:
    .venv/bin/python daily_job.py [--out-dir ../daily-preview]
                                  [--history <path>] [--per-source 8]
                                  [--delay 1.2]
可重复运行；history 不存在时自动新建。单篇抓取失败跳过并记录，不整轮崩；
一整轮选不出任何文章时以退出码 1 失败，且不覆盖已有的 daily.json/history.json。
"""
import argparse
import importlib.util
import json
import math
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent


def _load_pipeline():
    spec = importlib.util.spec_from_file_location("pipeline", BASE_DIR / "pipeline.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


P = _load_pipeline()

# 源池：与 pipeline.SOURCES 一致，但去掉 Scientific American——它的两个 RSS
# 地址均已失效（rss.sciam.com 连接失败、官网 syndication 404），M1 报告与
# 校准报告均有记录，按既定结论不硬刚；其余 5 源冗余供稿。
SOURCES = [s for s in P.SOURCES if s["name"] != "Scientific American"]
EXCLUDED_SOURCES = [s["name"] for s in P.SOURCES if s["name"] == "Scientific American"]


def beijing_now():
    """北京时间。优先 zoneinfo；沙盒/精简环境无 tzdata 时退回固定 UTC+8
    （中国无夏令时，固定偏移与 Asia/Shanghai 等价）。"""
    try:
        from zoneinfo import ZoneInfo

        return datetime.now(ZoneInfo("Asia/Shanghai"))
    except Exception:  # noqa: BLE001
        return datetime.now(timezone(timedelta(hours=8)))


# ---------------- history（去重账本） ----------------

def load_history(path):
    """读 history.json，返回 {"version":1, "urls":[...], "log":[...]}。
    不存在/损坏时返回空账本（损坏情况由调用方记进运行日志）。
    兼容早期若只有纯 URL 数组的格式。"""
    if not path.exists():
        return {"version": 1, "urls": [], "log": []}, False
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except Exception:  # noqa: BLE001
        return {"version": 1, "urls": [], "log": []}, True
    if isinstance(data, list):
        return {"version": 1, "urls": [str(u) for u in data], "log": []}, False
    urls = [str(u) for u in data.get("urls", [])]
    log = data.get("log", []) if isinstance(data.get("log", []), list) else []
    return {"version": 1, "urls": urls, "log": log}, False


# ---------------- 候选抓取（复用 pipeline，逐篇容错） ----------------

def fetch_all_candidates(per_source, delay, run_log):
    candidates = []
    seen_links = set()
    for source in SOURCES:
        log = {"name": source["name"], "feeds": [], "attempted": 0,
               "fulltext_ok": 0, "cover_ok": 0, "discarded": []}
        print(f"[source] {source['name']}")
        entries = P.fetch_candidates(source, per_source, delay, log)
        for e in entries:
            log["attempted"] += 1
            if e["link"] in seen_links:
                log["discarded"].append({"title": e["title"][:80],
                                         "reason": "跨源重复链接，跳过"})
                continue
            try:
                resp = P.http_get(e["link"], timeout=30)
                paras, method = P.extract_paragraphs(resp.text, e["title"])
            except Exception as exc:  # noqa: BLE001
                log["discarded"].append(
                    {"title": e["title"][:80],
                     "reason": f"页面抓取失败 {type(exc).__name__}: {str(exc)[:120]}"})
                time.sleep(delay)
                continue
            seen_links.add(e["link"])
            full_words = sum(len(p.split()) for p in paras)
            if full_words < P.MIN_FULLTEXT_WORDS:
                log["discarded"].append(
                    {"title": e["title"][:80],
                     "reason": f"正文仅 {full_words} 词 (<{P.MIN_FULLTEXT_WORDS}), 方法={method}"})
                time.sleep(delay)
                continue
            log["fulltext_ok"] += 1
            cover = P.extract_cover(resp.text, e["link"], e.get("image") or "")
            if cover:
                log["cover_ok"] += 1
            excerpt, exc_words, truncated = P.make_excerpt(paras)
            metrics = P.score_text(excerpt, KNOWN_FORMS)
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
                "metrics": metrics,
                "band": P.band_of(metrics["score"]),
            })
            print(f"   ok [{metrics['score']:>5}] {e['title'][:60]}")
            time.sleep(delay)
        run_log["sources"].append(log)
    return candidates


# ---------------- 选篇（与 pipeline.main 同一策略） ----------------

def select_three(candidates):
    """返回 (selected: {band: article}, notes: [str])。
    资格：截取词数 >=450 才参选；先在本档参选池取最贴近档中心者；
    本档为空则在参选池内放宽取最近；参选池整体为空才退回全体候选。"""
    notes = []
    eligible = [i for i, c in enumerate(candidates)
                if c["excerpt_words"] >= P.EXCERPT_MIN]
    short_count = len(candidates) - len(eligible)
    if short_count:
        notes.append(f"全文/截取不足 {P.EXCERPT_MIN} 词的候选共 {short_count} 篇, "
                     f"只计入打分表, 不参与选篇")
    selected, used_idx = {}, set()
    for band in ("easy", "medium", "hard"):
        center = P.BAND_CENTER[band]
        in_band = sorted((abs(candidates[i]["metrics"]["score"] - center), i)
                         for i in eligible
                         if candidates[i]["band"] == band and i not in used_idx)
        if in_band:
            idx = in_band[0][1]
        else:
            pool = sorted((abs(candidates[i]["metrics"]["score"] - center), i)
                          for i in eligible if i not in used_idx)
            note_prefix = (f"{P.BAND_CN[band]}档本档无参选候选, "
                           f"放宽在参选池取最接近档中心({center})的")
            if not pool:
                pool = sorted((abs(c["metrics"]["score"] - center), i)
                              for i, c in enumerate(candidates) if i not in used_idx)
                note_prefix = (f"{P.BAND_CN[band]}档参选池已空, "
                               f"退回全体候选取最接近档中心({center})的")
            if not pool:
                notes.append(f"{P.BAND_CN[band]}档: 无任何候选可用")
                continue
            idx = pool[0][1]
            notes.append(
                f"{note_prefix}《{candidates[idx]['title'][:40]}》"
                f"(实际分数 {candidates[idx]['metrics']['score']}, "
                f"属{candidates[idx]['band']}档)")
        used_idx.add(idx)
        selected[band] = candidates[idx]
    return selected, notes


# ---------------- App schema 组装 ----------------

def to_app_article(slot_band, art, date_str):
    """组装单篇 App 文章对象（字段与 app/lib/feed.dart parseDailyFeed 及
    内置 assets/articles.json 严格一致）。
    band 写「按分数复核出的档」（App 本来就以分数复核为准、声明只作参考），
    与内置样例的口径相同；slot_band 只决定它在三篇里的位置与 id 前缀。"""
    score = art["metrics"]["score"]
    words = art["excerpt_words"]
    out = {
        "id": f"{slot_band}-{P.slugify(art['title'])}",
        "title": art["title"],
        "source": art["source"],
        "url": art["link"],
    }
    if art.get("cover"):
        out["cover"] = art["cover"]
    out.update({
        "date": date_str,
        "band": P.BAND_CN[P.band_of(score)],
        "score": score,
        "wordCount": words,
        "minutes": math.ceil(words / 120),
        "paragraphs": art["excerpt_paras"],
    })
    return out


# ---------------- 主流程 ----------------

KNOWN_FORMS = None  # main() 里赋值（load_known_forms 较慢，避免 import 期执行）


def main():
    global KNOWN_FORMS
    ap = argparse.ArgumentParser()
    ap.add_argument("--out-dir", default=str(BASE_DIR.parent / "daily-preview"))
    ap.add_argument("--history", default=None,
                    help="history.json 路径（默认 <out-dir>/history.json）")
    ap.add_argument("--current", default=None,
                    help="当前已发布的 daily.json 路径；其 date 已是今天时跳过本轮（多档定时冗余用）")
    ap.add_argument("--per-source", type=int, default=8)
    ap.add_argument("--delay", type=float, default=1.2)
    args = ap.parse_args()

    out_dir = Path(args.out_dir)
    history_path = Path(args.history) if args.history else out_dir / "history.json"
    now = beijing_now()
    date_str = now.date().isoformat()
    run_log = {"run_at": now.isoformat(timespec="seconds"), "date": date_str,
               "sources": [], "notes": []}
    print(f"[run] {run_log['run_at']} (Asia/Shanghai)")

    # 冗余定时守卫：今天已经发布过就整轮跳过，避免后跑的定时把先跑的成果换掉。
    if args.current:
        try:
            cur = json.loads(Path(args.current).read_text(encoding="utf-8"))
            if cur.get("date") == date_str:
                print(f"[skip] daily.json 已是今天 ({date_str})，本轮不再选文")
                run_log["notes"].append("同日已发布，跳过本轮")
                out_dir.mkdir(parents=True, exist_ok=True)
                (out_dir / "run-log.json").write_text(
                    json.dumps(run_log, ensure_ascii=False, indent=2),
                    encoding="utf-8")
                return 0
        except Exception as e:
            print(f"[warn] 读取 --current 失败 ({e})，照常选文")

    P.ensure_ecdict()
    KNOWN_FORMS, headword_count = P.load_known_forms()
    print(f"[vocab] ECDICT headwords(ky及以下)={headword_count}, "
          f"known forms={len(KNOWN_FORMS)}")
    run_log["vocab_headwords"] = headword_count

    history, history_corrupt = load_history(history_path)
    if history_corrupt:
        run_log["notes"].append("history.json 存在但解析失败, 本轮按空账本处理")
    used_urls = set(history["urls"])
    run_log["history_urls_before"] = len(used_urls)
    print(f"[history] {history_path} 已用 URL {len(used_urls)} 条")

    candidates = fetch_all_candidates(args.per_source, args.delay, run_log)
    run_log["candidates_total"] = len(candidates)
    print(f"[candidates] total={len(candidates)}")

    fresh = [c for c in candidates if c["link"] not in used_urls]
    dropped = len(candidates) - len(fresh)
    if dropped:
        run_log["notes"].append(f"history 去重: 排除已用过的候选 {dropped} 篇")
        print(f"[history] 排除已用候选 {dropped} 篇, 剩余 {len(fresh)} 篇")

    selected, notes = select_three(fresh)
    run_log["notes"].extend(notes)
    for n in notes:
        print(f"[note] {n}")

    if not selected:
        run_log["fatal"] = "本轮未选出任何文章, 不覆盖既有产物"
        out_dir.mkdir(parents=True, exist_ok=True)
        (out_dir / "run-log.json").write_text(
            json.dumps(run_log, ensure_ascii=False, indent=2), encoding="utf-8")
        print("[fatal] 未选出任何文章, 退出码 1")
        return 1

    articles = [to_app_article(band, selected[band], date_str)
                for band in ("easy", "medium", "hard") if band in selected]
    daily = {"date": date_str, "articles": articles}

    for band in ("easy", "medium", "hard"):
        art = selected.get(band)
        if not art:
            continue
        history["urls"].append(art["link"])
        history["log"].append({
            "date": date_str,
            "band": band,
            "score": art["metrics"]["score"],
            "title": art["title"],
            "url": art["link"],
        })
    run_log["selected"] = [
        {"slot": band, "band_of_score": art["band"], "title": art["title"],
         "source": art["source"], "score": art["metrics"]["score"],
         "wordCount": art["excerpt_words"], "cover": bool(art.get("cover"))}
        for band, art in ((b, selected.get(b)) for b in ("easy", "medium", "hard"))
        if art is not None
    ]

    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "daily.json").write_text(
        json.dumps(daily, ensure_ascii=False, indent=2), encoding="utf-8")
    history_path.parent.mkdir(parents=True, exist_ok=True)
    history_path.write_text(
        json.dumps(history, ensure_ascii=False, indent=2), encoding="utf-8")
    (out_dir / "run-log.json").write_text(
        json.dumps(run_log, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"[write] {out_dir / 'daily.json'} ({len(articles)} 篇, date={date_str})")
    print(f"[write] {history_path} (累计已用 {len(history['urls'])} 条)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
