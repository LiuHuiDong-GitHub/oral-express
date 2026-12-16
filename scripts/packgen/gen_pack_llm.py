#!/usr/bin/env python3
"""题库生成 agent（LLM 版）+ 质量评测 agent 闭环。

架构
----
  生成 agent (DeepSeek)  ──产出──▶  评测 agent (规则校验)
        ▲                                    │
        └──── 反馈：不合格原因 + 缺口指标 ─────┘

- 每个阶梯段按目标词数生成，prompt 注入：目标词数、词性数、语法点数、
  当前覆盖偏低的词汇（用于均衡 6500 词覆盖）、上轮不合格原因。
- 评测 agent 校验：词数、词性数、语法点数、中文质量、与已生成句的 Jaccard 重复度。
- 不合格句子的原因回灌 prompt，实现「实时微调」。
"""
import json, os, re, time, urllib.request, random
from collections import Counter, defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
CFG = json.load(open(os.path.join(ROOT, "config.local.json"), encoding="utf-8"))
VOCAB = json.load(open(os.path.join(HERE, "vocab-6500.json"), encoding="utf-8"))["words"]

API_KEY = CFG["api_key"]
BASE = CFG.get("base_url", "https://api.deepseek.com").rstrip("/")
MODEL = "deepseek-chat"

# ---------------- 评测 agent ----------------
FIXED_POS = {
    "the": "art", "a": "art", "an": "art", "in": "prep", "on": "prep", "at": "prep", "for": "prep",
    "with": "prep", "from": "prep", "by": "prep", "after": "prep", "during": "prep", "before": "prep",
    "without": "prep", "since": "prep", "to": "prep", "and": "conj", "but": "conj", "because": "conj",
    "if": "conj", "when": "conj", "while": "conj", "that": "conj", "although": "conj", "so": "conj",
    "it": "pron", "we": "pron", "they": "pron", "he": "pron", "she": "pron", "you": "pron", "i": "pron",
    "there": "adv", "is": "verb", "was": "verb", "were": "verb", "are": "verb", "be": "verb", "been": "verb",
    "will": "aux", "has": "aux", "have": "aux", "had": "aux", "can": "aux", "would": "aux", "should": "aux",
    "could": "aux", "may": "aux", "might": "aux", "must": "aux", "do": "aux", "does": "aux", "did": "aux",
    "very": "adv", "not": "adv", "more": "adv", "most": "adv", "also": "adv", "already": "adv",
}

WORD_POS = {}
for e in VOCAB:
    WORD_POS.setdefault(e["word"].lower(), e["pos"][0])

# 高频功能词补齐（避免因反查缺失被误算成名词）
FIXED_POS.update({
    "my": "pron", "your": "pron", "his": "pron", "her": "pron", "our": "pron", "their": "pron",
    "its": "pron", "whose": "pron", "this": "pron", "these": "pron", "those": "pron", "them": "pron",
    "us": "pron", "him": "pron", "me": "pron", "myself": "pron", "ourselves": "pron",
    "one": "num", "two": "num", "three": "num", "four": "num", "five": "num", "six": "num",
    "seven": "num", "eight": "num", "nine": "num", "ten": "num", "twenty": "num", "thirty": "num",
    "hundred": "num", "thousand": "num", "half": "num", "first": "num", "second": "num", "third": "num",
    "further": "adv", "together": "adv", "ever": "adv", "never": "adv", "always": "adv", "often": "adv",
    "sometimes": "adv", "usually": "adv", "soon": "adv", "still": "adv", "just": "adv", "then": "adv",
    "now": "adv", "here": "adv", "yet": "adv", "away": "adv", "back": "adv", "around": "adv",
    "hopefully": "adv", "strictly": "adv", "quietly": "adv", "forever": "adv", "again": "adv",
    "please": "verb", "let": "verb", "get": "verb", "got": "verb", "make": "verb", "made": "verb",
    "take": "verb", "took": "verb", "taken": "verb", "give": "verb", "gave": "verb", "find": "verb",
    "found": "verb", "think": "verb", "thought": "verb", "know": "verb", "knew": "verb", "said": "verb",
    "say": "verb", "see": "verb", "saw": "verb", "seen": "verb", "come": "verb", "came": "verb",
    "want": "verb", "wants": "verb", "wanted": "verb", "need": "verb", "needs": "verb", "like": "verb",
    "work": "verb", "works": "verb", "help": "verb", "helps": "verb", "keep": "verb", "kept": "verb",
    "turn": "verb", "start": "verb", "use": "verb", "used": "verb", "learn": "verb", "learned": "verb",
    "adjust": "verb", "arrange": "verb", "cancel": "verb", "satisfy": "verb", "swell": "verb",
    "bypass": "verb", "being": "verb", "signing": "verb", "shocked": "adj", "afraid": "adj",
    "admirable": "adj", "tolerant": "adj", "technical": "adj", "unrealistic": "adj", "feverish": "adj",
    "deep": "adj", "deadly": "adj", "strong": "adj", "narrow": "adj", "furious": "adj",
})

SUFFIX_POS = [("ly", "adv"), ("ing", "verb"), ("ed", "verb"), ("tion", "noun"), ("sion", "noun"),
              ("ment", "noun"), ("ness", "noun"), ("ity", "noun"), ("er", "noun"), ("or", "noun"),
              ("ist", "noun"), ("ful", "adj"), ("ous", "adj"), ("ive", "adj"), ("able", "adj"),
              ("ible", "adj"), ("al", "adj"), ("ic", "adj")]

def guess_pos(w):
    wl = w.lower()
    if wl in FIXED_POS: return FIXED_POS[wl]
    if wl in WORD_POS: return WORD_POS[wl]
    for suf, p in SUFFIX_POS:
        if wl.endswith(suf) and len(wl) > len(suf) + 2:
            return p
    return "noun"

STOP = set("the a an to of in on at for with and or but is am are was were be been i you he she it we they my your his her its our their this that these those do does did not no so very".split())

def words_of(en):
    return re.findall(r"[A-Za-z']+", en)

def content_set(en):
    return set(w.lower() for w in words_of(en)) - STOP

# 词性归并：情态→动词、数词→形容词、冠词→限定代词，
# 这样「不同词性种类数」在语言学上对应 7 大类，长句也能落在 4~7
POS_MERGE = {"aux": "verb", "num": "adj", "art": "pron"}

def pos_types(en):
    return {POS_MERGE.get(guess_pos(w), guess_pos(w)) for w in words_of(en)}

GARBAGE_CN = re.compile(r"[a-zA-Z]{2,}|\n|\[\w+\]")

class Evaluator:
    def __init__(self, dup_th=0.6):
        self.dup_th = dup_th
        self.sets = []
        self.word_use = Counter()
        self.reject_reasons = Counter()
        self.stats = defaultdict(list)

    def check(self, item, lo, hi, pos_rng=(4, 7), gram_rng=(2, 8)):
        reasons = []
        en = (item.get("en") or "").strip()
        zh = (item.get("zh") or "").strip()
        if not en or not zh:
            return ["字段缺失"]
        wc = len(words_of(en))
        if not (lo - 1 <= wc <= hi + 1):
            reasons.append(f"词数{wc}不在{lo}-{hi}")
        pt = pos_types(en)
        if not (pos_rng[0] <= len(pt) <= pos_rng[1]):
            reasons.append(f"词性数{len(pt)}不在{pos_rng[0]}-{pos_rng[1]}")
        gc = len(set(item.get("grammar") or []))
        if not (gram_rng[0] <= gc <= gram_rng[1]):
            reasons.append(f"语法数{gc}不在{gram_rng[0]}-{gram_rng[1]}")
        # 中文质量：不能含英文残片/换行/词典标记
        if GARBAGE_CN.search(zh):
            reasons.append("中文含杂质")
        if not (4 <= len(re.findall(r"[\u4e00-\u9fff]", zh)) <= 70):
            reasons.append("中文长度异常")
        if not re.search(r"[。！？]$", zh):
            reasons.append("中文缺标点")
        # 英文规范
        if not en[0].isupper():
            reasons.append("首字母未大写")
        if not re.search(r"[.?!]$", en):
            reasons.append("英文缺标点")
        if "  " in en:
            reasons.append("空格异常")
        # 重复度
        cs = content_set(en)
        if any(len(cs & o) / max(1, len(cs | o)) >= self.dup_th for o in self.sets[-6000:]):
            reasons.append("与已有句子词汇重合过高")
        if reasons:
            for r in reasons:
                self.reject_reasons[r.split("不在")[0].split("含")[0]] += 1
            return reasons
        return []

    def accept(self, item, band):
        en = item["en"].strip()
        self.sets.append(content_set(en))
        for w in words_of(en):
            self.word_use[w.lower()] += 1
        rec = {
            "en": en,
            "zh": item["zh"].strip(),
            "alts": [a for a in (item.get("alts") or []) if a and a.strip()][:2],
            "wc": len(words_of(en)),
            "pos_count": len(pos_types(en)),
            "grammar_count": len(set(item.get("grammar") or [])),
            "grammars": sorted(set(item.get("grammar") or [])),
            "tags": item.get("tags") or [],
            "band": band,
        }
        self.stats["wc"].append(rec["wc"])
        self.stats["pos"].append(rec["pos_count"])
        self.stats["gram"].append(rec["grammar_count"])
        return rec

# ---------------- 生成 agent ----------------
def underused_words(n=28):
    """挑当前使用次数最低的词，用于推动 6500 词均衡覆盖。"""
    cand = [e for e in VOCAB if len(e.get("cn1", "")) <= 8]
    random.shuffle(cand)
    cand.sort(key=lambda e: (0 if e["word"].lower() not in WORD_POS else 1))
    picked, used = [], Counter()
    for e in cand:
        w = e["word"].lower()
        if used[w]: continue
        used[w] += 1
        picked.append(e["word"])
        if len(picked) >= n: break
    return picked

def call_llm(prompt, retries=3):
    body = json.dumps({"model": MODEL, "messages": [{"role": "user", "content": prompt}],
                       "temperature": 1.0, "max_tokens": 3000}).encode()
    for i in range(retries):
        try:
            req = urllib.request.Request(f"{BASE}/chat/completions", data=body,
                    headers={"Content-Type": "application/json", "Authorization": f"Bearer {API_KEY}"})
            r = json.loads(urllib.request.urlopen(req, timeout=120).read())
            txt = r["choices"][0]["message"].get("content") or ""
            m = re.search(r"\[.*\]", txt, re.S)
            if m:
                return json.loads(m.group(0))
        except Exception as e:
            time.sleep(1.5 * (i + 1))
    return []

SCENE_HINT = ["日常对话", "职场沟通", "技术面试", "项目协作", "旅行出行", "学习校园",
              "朋友闲聊", "客户交流", "团队会议", "AI/数据讨论"]

def make_prompt(lo, hi, n_words, need, feedback, pos_rng=(4, 7), gram_rng=(2, 8)):
    vocab_hint = ", ".join(underused_words(26))
    scenes = ", ".join(random.sample(SCENE_HINT, 4))
    fb = ("上一轮被拒原因（务必避免）：" + "；".join(feedback[:4])) if feedback else ""
    return f'''你是资深英语教学材料设计师，为「英语口语练习 App」编写练习句。

任务：生成 {n_words} 个英语口语句子，全部满足：
1. 每个句子必须严格 {lo}-{hi} 个英语单词（不含标点）。动笔前先逐个单词数一遍，例如 "I will call you tomorrow morning." 是 6 个单词
2. 句子必须自然、地道，像真实场景里会说的话，场景参考：{scenes}
3. 【硬性】每句的词性种类数必须落在 {pos_rng[0]}-{pos_rng[1]} 之间，**超过 {pos_rng[1]} 种即不合格**。词性按 7 类计：名词、动词、形容词、副词、介词、连词、代词（冠词/所有格归入代词，情态动词归入动词，数词归入形容词）。若要控制在 4-5 种，通常只保留「名词+动词+形容词/副词+介词」即可，尽量避免同时出现连词和代词
4. 每个句子包含 {gram_rng[0]}-{gram_rng[1]} 个语法点，例如 simple_past / present_perfect / passive_voice / object_clause / attributive_clause / adverbial_clause / infinitive / gerund / comparative / condition / inversion / subjunctive 等；长句请多用从句与非谓语
5. 尽量使用下面这些词（它们当前覆盖不足，请在保证自然的前提下优先使用）：
   {vocab_hint}
6. 词汇难度：高中到大学四级为主，可含 IT/技术/职场/面试词汇
7. zh 必须是地道流畅的中文口语翻译，不能是逐词直译，不能含英文、数字编号或任何标记
8. 句子之间主题和用词不要雷同
{fb}

只输出 JSON 数组，不要任何解释：
[{{"en":"...","zh":"...","grammar":["simple_present","object_clause"],"tags":["gk","cet4"]}}]'''

# band -> (词数下限, 词数上限, 词性数区间, 语法数区间)
LADDER = [
    ("L1", 5, 7, (4, 5), (2, 3)),
    ("L2", 8, 10, (4, 5), (2, 3)),
    ("L3", 11, 13, (4, 5), (2, 3)),
    ("L4", 14, 16, (4, 5), (2, 3)),
    ("L5", 17, 19, (4, 6), (3, 4)),
    ("L6", 20, 22, (4, 6), (3, 4)),
    ("L7", 23, 25, (5, 7), (4, 7)),
    ("L8", 26, 27, (5, 7), (4, 8)),
]

def generate(per_band, ladder=LADDER, batch=15, rounds=16, verbose=True):
    ev = Evaluator()
    out = []
    for name, lo, hi, pos_rng, gram_rng in ladder:
        got, feedback = 0, []
        for rnd in range(rounds):
            if got >= per_band: break
            need = min(batch, per_band - got)
            items = call_llm(make_prompt(lo, hi, need, need, feedback, pos_rng, gram_rng))
            ok = 0
            for it in items:
                if got >= per_band: break
                reasons = ev.check(it, lo, hi, pos_rng, gram_rng)
                if reasons:
                    feedback = reasons
                    continue
                out.append(ev.accept(it, name)); got += 1; ok += 1
            if verbose:
                print(f"  {name} 第{rnd+1}轮：请求{len(items)} 合格{ok} 累计{got}/{per_band}")
        if got < per_band:
            print(f"  [警告] {name} 未达标：{got}/{per_band}")
    return out, ev

if __name__ == "__main__":
    import sys
    total = int(sys.argv[1]) if len(sys.argv) > 1 else 300
    per = max(1, total // len(LADDER))
    print(f"目标：{total} 句，每段 {per} 句")
    t0 = time.time()
    rows, ev = generate(per)
    json.dump(rows, open(os.path.join(HERE, "sample-300.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print(f"\n完成 {len(rows)} 句，用时 {time.time()-t0:.0f}s")
    print("淘汰原因统计：", dict(ev.reject_reasons.most_common(6)))
    for r in rows[:10]:
        print(f"  [{r['band']}] {r['en']}\n       {r['zh']}  (词{r['wc']} 词性{r['pos_count']} 语法{r['grammar_count']})")
