#!/usr/bin/env python3
"""全量题库构建：口语 15000 + 听力 10000，8 并发，共享去重池。

用法: python3 build_all.py oral|listen|all [--per 1875]
"""
import json, os, sys, time, threading
from concurrent.futures import ThreadPoolExecutor
from collections import Counter

import gen_pack_llm as G

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))

POS_GRAM = {b[0]: (b[3], b[4]) for b in G.LADDER}

class SharedEvaluator(G.Evaluator):
    """线程安全 + 跨题库共享去重池。"""
    def __init__(self, dup_th=0.6):
        super().__init__(dup_th)
        self.lock = threading.Lock()

    def check(self, item, lo, hi, pos_rng=(4, 7), gram_rng=(2, 8)):
        with self.lock:
            return super().check(item, lo, hi, pos_rng, gram_rng)

    def accept(self, item, band):
        with self.lock:
            return super().accept(item, band)

def gen_band(ev, band, lo, hi, per, kind, feedback_hint=""):
    pos_rng, gram_rng = POS_GRAM[band]
    got, feedback, fails = 0, [], 0
    rows = []
    while got < per and fails < 400:
        need = min(25, per - got)
        items = G.call_llm(G.make_prompt(lo, hi, need, need, feedback, pos_rng, gram_rng))
        if not items:
            fails += 1
            time.sleep(1)
            continue
        ok = 0
        for it in items:
            if got >= per: break
            reasons = ev.check(it, lo, hi, pos_rng, gram_rng)
            if reasons:
                feedback = reasons
                continue
            rows.append(ev.accept(it, band))
            got += 1; ok += 1
        if ok == 0:
            fails += 1
        print(f"    {kind}-{band}: {got}/{per}", flush=True)
    if got < per:
        print(f"  [警告] {kind}-{band} 只产出 {got}/{per}", flush=True)
    return band, rows

def build(kind, total, ev, workers=8):
    per = total // len(G.LADDER)
    print(f"== 开始生成 {kind}: {total} 句（每段 {per}）==", flush=True)
    t0 = time.time()
    result = {}
    with ThreadPoolExecutor(max_workers=workers) as ex:
        futs = [ex.submit(gen_band, ev, b[0], b[1], b[2], per, kind) for b in G.LADDER]
        for f in futs:
            band, rows = f.result()
            result[band] = rows
    print(f"== {kind} 生成完成，用时 {(time.time()-t0)/60:.1f} 分钟 ==", flush=True)

    # 组装：按长度排序 + 5% 跨段调换
    ordered = []
    order = [b[0] for b in G.LADDER]
    for band in order:
        ordered.extend(result.get(band, []))

    import random
    rng = random.Random(hash(kind) & 0xFFFF)
    swap_n = int(len(ordered) * 0.05)
    band_of = {id(r): r["band"] for r in ordered}
    for _ in range(swap_n):
        i, j = rng.randrange(len(ordered)), rng.randrange(len(ordered))
        if band_of[id(ordered[i])] != band_of[id(ordered[j])]:
            ordered[i], ordered[j] = ordered[j], ordered[i]
    print(f"   5% 跨段调换：{swap_n} 次", flush=True)

    sentences = []
    for idx, r in enumerate(ordered, 1):
        sentences.append({
            "id": idx,
            "zh": r["zh"],
            "en": r["en"],
            "alts": r.get("alts") or [],
            "len": r["band"],
            "grammar": "+".join(r["grammars"]),
            "wc": r["wc"],
            "pos": r["pos_count"],
            "gcount": r["grammar_count"],
        })
    counts = Counter(s["len"] for s in sentences)
    pack = {
        "version": 2,
        "kind": kind,
        "total": len(sentences),
        "counts": {b: counts.get(b, 0) for b in order},
        "sentences": sentences,
    }
    out = os.path.join(ROOT, "data", "listening.json" if kind == "listen" else "sentences.json")
    json.dump(pack, open(out, "w", encoding="utf-8"), ensure_ascii=False)
    print(f"   已写出 {out}（{len(sentences)} 句）", flush=True)
    return pack, ev

if __name__ == "__main__":
    what = sys.argv[1] if len(sys.argv) > 1 else "all"
    per_override = None
    if "--per" in sys.argv:
        per_override = int(sys.argv[sys.argv.index("--per") + 1])

    ev = SharedEvaluator()
    t0 = time.time()
    if what in ("oral", "all"):
        total = per_override * 8 if per_override else 15000
        build("oral", total, ev)
    if what in ("listen", "all"):
        total = per_override * 8 if per_override else 10000
        build("listen", total, ev)
    print(f"\n全部完成，总用时 {(time.time()-t0)/60:.1f} 分钟")
    print("淘汰原因：", dict(ev.reject_reasons.most_common(8)))
