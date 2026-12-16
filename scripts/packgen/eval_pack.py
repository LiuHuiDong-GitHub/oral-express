#!/usr/bin/env python3
"""题库质量评测 agent：出具分布、覆盖、重复度、均衡性报告。"""
import json, os, re, sys, statistics
from collections import Counter, defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
VOCAB = json.load(open(os.path.join(HERE, "vocab-6500.json"), encoding="utf-8"))
EXEC = __import__("gen_pack_llm")

def norm_cdf(z):
    return 0.5 * (1 + __import__("math").erf(z / (2 ** 0.5)))

def ks_test(samples, mu, sigma):
    """对样本做正态性 KS 检验（返回 D 统计量与近似 p 值）。"""
    import math
    xs = sorted(samples)
    n = len(xs)
    if n < 5: return 1.0, 0.0
    D = 0.0
    for i, x in enumerate(xs, 1):
        cdf = norm_cdf((x - mu) / sigma)
        D = max(D, abs(cdf - i / n), abs((i - 1) / n - cdf))
    # Kolmogorov 近似
    lam = (math.sqrt(n) + 0.12 + 0.11 / math.sqrt(n)) * D
    p = 2 * sum((-1) ** (k - 1) * math.exp(-2 * k * k * lam * lam) for k in range(1, 100))
    return D, max(0.0, min(1.0, p))

def report(rows, title="题库评测报告"):
    print("=" * 68)
    print(f"  {title}")
    print("=" * 68)
    print(f"句子总数：{len(rows)}")

    # 1) 长度阶梯
    print("\n【1. 长度阶梯分布】")
    bands = Counter(r["band"] for r in rows)
    for b in ["L1", "L2", "L3", "L4", "L5", "L6", "L7", "L8"]:
        print(f"  {b}: {bands.get(b, 0)} 句")
    lens = [r["wc"] for r in rows]
    print(f"  词数范围 {min(lens)}-{max(lens)}，均值 {statistics.mean(lens):.1f}")

    # 2) 词性数量正态性
    print("\n【2. 每句词性数量（目标 4~7，正态中心 5）】")
    pc = Counter(r["pos_count"] for r in rows)
    for k in sorted(pc): print(f"  {k} 个词性: {pc[k]} 句")
    D, p = ks_test([r["pos_count"] for r in rows], 5, 0.9)
    print(f"  均值 {statistics.mean([r['pos_count'] for r in rows]):.2f} | KS D={D:.3f} p={p:.3f} "
          f"{'✅ 符合正态' if p > 0.05 else '⚠️ 偏离正态'}")

    # 3) 语法数量正态性
    print("\n【3. 每句语法点数量（目标 2~8，正态中心 3.5）】")
    gc = Counter(r["grammar_count"] for r in rows)
    for k in sorted(gc): print(f"  {k} 个语法点: {gc[k]} 句")
    D2, p2 = ks_test([r["grammar_count"] for r in rows], 3.5, 1.1)
    print(f"  均值 {statistics.mean([r['grammar_count'] for r in rows]):.2f} | KS D={D2:.3f} p={p2:.3f} "
          f"{'✅ 符合正态' if p2 > 0.05 else '⚠️ 偏离正态'}")

    # 4) 词汇覆盖
    print("\n【4. 词汇覆盖（6500 词表）】")
    used = Counter()
    for r in rows:
        for w in re.findall(r"[A-Za-z']+", r["en"]):
            used[w.lower()] += 1
    vocab_set = {e["word"].lower() for e in VOCAB["words"]}
    hit = vocab_set & set(used)
    print(f"  命中词表 {len(hit)} / {len(vocab_set)} = {len(hit)/len(vocab_set)*100:.1f}%")
    print(f"  用词总次数 {sum(used.values())}，不同词 {len(used)}")
    top = [(w, c) for w, c in used.most_common(6)]
    print(f"  高频词：{top}")
    over = [w for w, c in used.items() if c > len(rows) * 0.05 and w not in ('the','a','to','is','of','in')]
    print(f"  复用超过 5% 句数的实词：{over[:8] or '无'}")

    # 5) 重复度
    print("\n【5. 句间重复度（Jaccard，内容词）】")
    sets = [EXEC.content_set(r["en"]) for r in rows]
    mx = 0.0; hi_pairs = 0; checked = 0
    for i in range(len(sets)):
        for j in range(i + 1, min(len(sets), i + 400)):
            checked += 1
            s = len(sets[i] & sets[j]) / max(1, len(sets[i] | sets[j]))
            mx = max(mx, s)
            if s >= 0.6: hi_pairs += 1
    print(f"  抽查 {checked} 对，最高相似度 {mx:.2f}，≥0.6 的对数 {hi_pairs}（{hi_pairs/max(1,checked)*100:.2f}%）")

    # 6) 语法标签覆盖
    print("\n【6. 语法点覆盖均衡度】")
    gtags = Counter(t for r in rows for t in r["grammars"])
    print(f"  出现的语法标签 {len(gtags)} 种")
    if gtags:
        vals = list(gtags.values())
        cv = statistics.pstdev(vals) / max(1e-9, statistics.mean(vals))
        print(f"  各标签出现次数：均值 {statistics.mean(vals):.1f}，变异系数 CV={cv:.2f} "
              f"{'✅ 较均衡' if cv < 0.8 else '⚠️ 偏集中'}")
        print(f"  Top5：{gtags.most_common(5)}")
        all_tags = [t for ts in EXEC.__dict__.get('ALL_GRAMMAR_TAGS', []) for t in [ts]] or []
        missing = [t for t in (json.load(open(os.path.join(HERE, "grammar_tags.json"), encoding="utf-8"))["tags"]
                               if os.path.exists(os.path.join(HERE, "grammar_tags.json")) else []) if t not in gtags]
        if missing:
            print(f"  未覆盖标签 {len(missing)} 个，例如：{missing[:6]}")

    # 7) 抽样
    print("\n【7. 抽样检查（每段 2 句）】")
    for b in ["L1", "L2", "L3", "L4", "L5", "L6", "L7", "L8"]:
        sample = [r for r in rows if r["band"] == b][:2]
        for r in sample:
            print(f"  [{b}] {r['en']}")
            print(f"        {r['zh']}")
    print()

def load_any(path):
    """兼容样本格式（数组）与正式题库格式（pack）。"""
    raw = json.load(open(path, encoding="utf-8"))
    rows = raw["sentences"] if isinstance(raw, dict) else raw
    norm = []
    for r in rows:
        if isinstance(r.get("grammar"), str) and "grammars" not in r:
            r["grammars"] = [t for t in r["grammar"].split("+") if t]
        r.setdefault("band", r.get("len", "?"))
        r.setdefault("pos_count", r.get("pos", 0))
        r.setdefault("grammar_count", r.get("gcount", len(r.get("grammars") or [])))
        r.setdefault("wc", len(__import__("re").findall(r"[A-Za-z']+", r.get("en", ""))))
        norm.append(r)
    return norm

if __name__ == "__main__":
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "sample-300.json")
    rows = load_any(path)
    report(rows, f"题库评测报告 · {os.path.basename(path)}")
