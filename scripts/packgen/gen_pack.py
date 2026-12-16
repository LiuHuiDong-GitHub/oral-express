#!/usr/bin/env python3
"""题库生成器 v2：语义槽位约束 + 长度阶梯拼装 + 词汇/语法双规则。

相比 v1 的关键改进
------------------
1. 词表按**语义类别**（person / object / place / time / abstract / tool）分池，
   句干槽位只从匹配语义的池子里取词，避免「寝具抓住扶手椅」这类无语义搭配。
2. 中文只取释义第一个义项并彻底清理词典标记，模板避免「的的」等叠加。
3. 长度由「核心句干 + 可选成分」拼装命中目标阶梯；构成成分决定语法点集合。
4. 产出失败时继续重试而不是中断该阶梯。
"""
import json, os, random, re
from collections import Counter, defaultdict

HERE = os.path.dirname(os.path.abspath(__file__))
VOCAB = json.load(open(os.path.join(HERE, "vocab-6500.json"), encoding="utf-8"))["words"]

PERSON_HINT = ["人", "者", "员", "家", "师", "生", "工", "商", "友", "父", "母", "官", "兵", "客", "主", "童", "男", "女", "族", "徒"]
PLACE_HINT = ["地点", "场", "室", "馆", "园", "站", "区", "国", "城", "省", "村", "镇", "街", "路", "港", "岸", "海", "山", "河", "校", "店", "厅"]
TIME_HINT = ["时间", "日", "年", "月", "期", "时刻", "季", "周", "晨", "夜", "钟", "午"]
OBJ_HINT = ["物", "品", "器", "具", "机", "车", "书", "桌", "椅", "门", "窗", "杯", "箱", "包", "衣", "饭", "水", "果", "肉", "鱼", "鸟", "花", "树", "纸", "笔", "钱", "药", "货", "木", "石", "船", "票", "灯", "网", "线", "图", "板", "键", "屏"]

def clean_cn(s):
    if not s: return ""
    s = str(s).split("\n")[0]
    s = re.sub(r"\[[^\]]*\]", " ", s)
    s = re.sub(r"\b(n|v|vt|vi|a|adj|adv|prep|conj|pron|art|num|aux|int|pl|abbr)\.", " ", s)
    s = re.sub(r"[（(][^）)]*[）)]", "", s)
    for sep in ("；", ";", ",", "、", "/"):
        s = s.split(sep)[0]
    s = s.strip(" .;,，。:：")
    return s

def sem_class(e):
    cn = e["cn1"]
    if any(k in cn for k in PERSON_HINT): return "person"
    if any(k in cn for k in TIME_HINT): return "time"
    if any(k in cn for k in PLACE_HINT): return "place"
    if any(k in cn for k in OBJ_HINT): return "object"
    return "abstract"

for e in VOCAB:
    e["cn1"] = clean_cn(e.get("cn", "")) or e["word"]
    e["sem"] = sem_class(e)

BY = defaultdict(list)
for e in VOCAB:
    if not e["cn1"] or len(e["cn1"]) > 14:
        continue
    for p in e["pos"]:
        BY[(p, e["sem"])].append(e)
        BY[(p, "*")].append(e)

def pool(pos, sem="*"):
    return BY.get((pos, sem)) or BY.get((pos, "*")) or []

VERB_IRR = {"go": ("goes", "went", "gone"), "have": ("has", "had", "had"), "do": ("does", "did", "done"),
            "make": ("makes", "made", "made"), "take": ("takes", "took", "taken"), "give": ("gives", "gave", "given"),
            "get": ("gets", "got", "gotten"), "see": ("sees", "saw", "seen"), "come": ("comes", "came", "come"),
            "find": ("finds", "found", "found"), "think": ("thinks", "thought", "thought"),
            "know": ("knows", "knew", "known"), "say": ("says", "said", "said"),
            "build": ("builds", "built", "built"), "write": ("writes", "wrote", "written"),
            "read": ("reads", "read", "read"), "send": ("sends", "sent", "sent"), "keep": ("keeps", "kept", "kept"),
            "leave": ("leaves", "left", "left"), "meet": ("meets", "met", "met"), "teach": ("teaches", "taught", "taught"),
            "bring": ("brings", "brought", "brought"), "buy": ("buys", "bought", "bought"),
            "hold": ("holds", "held", "held"), "choose": ("chooses", "chose", "chosen"),
            "understand": ("understands", "understood", "understood"), "run": ("runs", "ran", "run"),
            "become": ("becomes", "became", "become"), "begin": ("begins", "began", "begun")}

def vform(e, form):
    w = e["word"]; ex = e.get("exchange") or {}
    if form == "3s": return ex.get("3") or VERB_IRR.get(w, (w + "s",))[0]
    if form == "past": return ex.get("p") or VERB_IRR.get(w, (w, w + "ed"))[1]
    if form == "pp": return ex.get("d") or VERB_IRR.get(w, (w, w, w + "ed"))[2]
    if form == "ing": return ex.get("i") or (w + "ing")
    return w

def nform(e, plural=False):
    if not plural: return e["word"]
    ex = e.get("exchange") or {}
    return ex.get("s") or (e["word"] + "es" if e["word"].endswith(("s", "x", "ch", "sh")) else e["word"] + "s")

# 固定小词表（保证自然）
TIMES_EN = ["yesterday", "today", "this morning", "last week", "every day", "after lunch", "at noon", "tomorrow"]
TIMES_ZH = ["昨天", "今天", "今天早上", "上周", "每天", "午饭后", "中午", "明天"]
PLACES_EN = ["in the office", "at the station", "in the classroom", "at home", "in the library", "at the airport"]
PLACES_ZH = ["在办公室", "在车站", "在教室", "在家", "在图书馆", "在机场"]
ADVS_EN = ["quickly", "carefully", "again", "already", "early", "slowly"]
ADVS_ZH = ["很快", "仔细地", "又一次", "已经", "很早", "慢慢地"]
PREPS = ["in", "on", "at", "for", "with", "from", "after", "during"]

FIXED_POS = {
    "the": "art", "a": "art", "an": "art",
    "in": "prep", "on": "prep", "at": "prep", "for": "prep", "with": "prep", "from": "prep",
    "by": "prep", "after": "prep", "during": "prep", "before": "prep", "without": "prep", "since": "prep", "to": "prep",
    "and": "conj", "but": "conj", "because": "conj", "if": "conj", "when": "conj", "while": "conj", "that": "conj", "which": "pron",
    "it": "pron", "we": "pron", "they": "pron", "he": "pron", "she": "pron", "you": "pron", "there": "adv",
    "is": "verb", "was": "verb", "were": "verb", "are": "verb", "be": "verb",
    "will": "aux", "has": "aux", "have": "aux", "can": "aux", "would": "aux", "should": "aux",
    "very": "adv", "not": "adv", "yesterday": "adv", "today": "adv", "tomorrow": "adv",
    "every": "adj", "last": "adj", "this": "adj", "some": "adj", "any": "adj", "all": "adj",
    "more": "adv", "most": "adv", "again": "adv", "already": "adv", "early": "adv",
    "slowly": "adv", "quickly": "adv", "carefully": "adv", "a lot": "adv", "noon": "noun", "morning": "noun",
}

WORD_POS = {}
for e in VOCAB:
    WORD_POS.setdefault(e["word"].lower(), e["pos"][0])

def sentence_pos_types(en):
    types = set()
    for w in re.findall(r"[A-Za-z']+", en):
        wl = w.lower()
        types.add(FIXED_POS.get(wl) or WORD_POS.get(wl) or "noun")
    return types

# 句干：(en, zh, 语法点, 基础词数, 结构key)
CORES = [
    ("{P} {v1} the {O}.", "{P}{v1zh}了{O}。", ["svo", "simple_past", "subject", "predicate", "object"], 4, "svo"),
    ("{P} {v1} the {O} every day.", "{P}每天{v1zh}{O}。", ["svo", "simple_present", "adverbial"], 6, "svo_time"),
    ("{P} is very {A}.", "{P}非常{Azh}。", ["svc", "simple_present", "adjective_usage"], 4, "svc"),
    ("{P} and {P2} {v1} the {O}.", "{P}和{P2}{v1zh}了{O}。", ["svo", "simple_past", "parallel_structure"], 6, "svo_par"),
    ("The {O} is very {A}.", "这个{O}非常{Azh}。", ["svc", "simple_present", "article_usage"], 5, "svc_obj"),
    ("{P} {v1} a {A} {O}.", "{P}{v1zh}了一个{Azh}的{O}。", ["svo", "simple_past", "attribute"], 5, "svo_attr"),
    ("There is a {O} in the {PL}.", "{PL}里有一个{O}。", ["there_be", "simple_present", "preposition_usage"], 7, "there_be"),
    ("It is {A} to {v2} the {O}.", "{v2zh}这个{O}是{Azh}的。", ["it_extraposition", "infinitive"], 6, "it_to"),
    ("{P} {v1} the {O} with a {T}.", "{P}用{T}{v1zh}了{O}。", ["svo", "simple_past", "preposition_usage"], 7, "svo_with"),
    ("{P} will {v2} the {O} tomorrow.", "{P}明天会{v2zh}{O}。", ["svo", "simple_future", "modal_usage"], 6, "future"),
    ("The {O} was {v3} by {P}.", "这个{O}被{P}{v3zh}。", ["passive_voice", "simple_past"], 6, "passive"),
    ("{P} {v1} that the {O} is {A}.", "{P}认为这个{O}是{Azh}的。", ["object_clause", "simple_present"], 7, "obj_clause"),
    ("If {P} {v1}, we will {v2} the {O}.", "如果{P}{v1zh}，我们就{v2zh}这个{O}。", ["adverbial_clause", "condition", "simple_future"], 8, "if_clause"),
    ("The {O} that {P} {v1} yesterday was {A}.", "{P}昨天{v1zh}的那个{O}是{Azh}的。", ["attributive_clause", "simple_past"], 8, "attr_clause"),
    ("{P} has {v3} the {O} since last year.", "{P}从去年起就{v3zh}这个{O}。", ["present_perfect", "svo", "preposition_usage"], 7, "perfect"),
    ("It is {A} for {P} to {v2} the {O}.", "对{P}来说，{v2zh}这个{O}是{Azh}的。", ["it_extraposition", "infinitive", "preposition_usage"], 8, "it_for_to"),
    ("{P} {v1} the {O} because the {O2} is {A}.", "{P}{v1zh}了{O}，因为这个{O2}很{Azh}。", ["adverbial_clause", "cause_effect", "simple_past"], 9, "because"),
    ("{P} {v1} the {O} carefully before the meeting.", "{P}在会议前仔细地{v1zh}了{O}。", ["svo", "simple_past", "adverb_usage", "preposition_usage"], 8, "svo_adv"),
]

# 可选附加成分：(en片段, zh片段, 语法点, 词数, struct)
EXTRAS = [
    (" {TIME}", "，{TIMEzh}", ["adverbial", "simple_present"], 2, "time"),
    (" {PLACE}", "{PLACEzh}", ["adverbial", "preposition_usage"], 2, "place"),
    (" {ADV}", "{ADVzh}", ["adverb_usage"], 1, "adv"),
    (" and the {O2}", "，还有{O2}", ["parallel_structure"], 3, "and_obj"),
    (" for the {P2}", "为了{P2}", ["preposition_usage", "purpose"], 3, "for_p"),
    (" in the {PL2}", "在{PL2}里", ["preposition_usage", "adverbial"], 3, "in_place"),
    (" without any {O2}", "没有任何{O2}", ["preposition_usage", "contrast"], 3, "without"),
    (" which {v1} a lot", "，它{v1zh}很多", ["attributive_clause"], 4, "which"),
    (" to {v2} the {O2}", "去{v2zh}{O2}", ["infinitive", "purpose"], 4, "purpose_to"),
    (" because it is {A}", "，因为它{Azh}", ["adverbial_clause", "cause_effect"], 4, "because_it"),
    (" before the {O2}", "在{O2}之前", ["preposition_usage", "sequence"], 3, "before"),
]


class Generator:
    def __init__(self, seed=2026, usage_cap=45, dup_th=0.6):
        self.rng = random.Random(seed)
        self.usage = Counter()
        self.usage_cap = usage_cap
        self.dup_th = dup_th
        self.seen_sets = []
        self.grammar_count = Counter()
        self.struct_count = Counter()

    def _pick(self, pos, sem="*"):
        ps = pool(pos, sem)
        if not ps: return None
        cand = [e for e in ps if self.usage[e["word"]] < self.usage_cap]
        if not cand: cand = ps
        e = self.rng.choice(cand)
        self.usage[e["word"]] += 1
        return e

    def _build(self, core, extras, lo, hi):
        rng = self.rng
        tpl_en, tpl_zh = core[0].rstrip("."), core[1].rstrip("。")
        tags = list(core[2]); wc = core[3]; structs = [core[4]]
        used_extras = set()
        for ex in extras:
            tpl_en += ex[0]; tpl_zh += ex[1]
            tags += ex[2]; wc += ex[3]; structs.append(ex[4])
            used_extras.add(ex[4])
        tpl_en += "."

        slots = {}
        en_vals, zh_vals = {}, {}

        def get_noun(key, sem, plural=False):
            if key in slots: return slots[key]
            e = self._pick("noun", sem)
            if not e: return None
            slots[key] = e
            en_vals[key] = nform(e, plural)
            zh_vals[key] = e["cn1"]
            return e

        def get_verb(key):
            if key in slots: return slots[key]
            e = self._pick("verb")
            if not e: return None
            slots[key] = e
            return e

        def get_adj(key):
            if key in slots: return slots[key]
            e = self._pick("adj")
            if not e: return None
            slots[key] = e
            en_vals[key] = e["word"]
            zh_vals[key] = e["cn1"]
            return e

        # 名词槽
        for key, sem in (("P", "person"), ("P2", "person"), ("O", "object"), ("O2", "abstract"),
                         ("T", "object"), ("PL", "place"), ("PL2", "place")):
            if "{" + key + "}" in tpl_en:
                if not get_noun(key, sem): return None
        # 动词槽
        for key in ("v1", "v1zh", "v2", "v2zh", "v3", "v3zh"):
            if "{" + key + "}" in tpl_zh or "{" + key + "}" in tpl_en:
                base = key.rstrip("zh") if key.endswith("zh") else key
                v = get_verb(base)
                if not v: return None
                if base == "v1": en_vals[base] = vform(v, "past"); zh_vals["v1zh"] = v["cn1"]
                elif base == "v2": en_vals[base] = vform(v, "0"); zh_vals["v2zh"] = v["cn1"]
                else: en_vals[base] = vform(v, "pp"); zh_vals["v3zh"] = v["cn1"]
        if "{v1zh}" in tpl_zh and "v1" not in slots: return None
        # 形容词槽
        for key in ("A", "Azh"):
            if "{" + key + "}" in tpl_en or "{" + key + "}" in tpl_zh:
                if not get_adj("A"): return None
        # 固定小词
        if "{TIME}" in tpl_en:
            i = rng.randrange(len(TIMES_EN)); en_vals["TIME"] = TIMES_EN[i]; zh_vals["TIMEzh"] = TIMES_ZH[i]
        if "{PLACE}" in tpl_en:
            i = rng.randrange(len(PLACES_EN)); en_vals["PLACE"] = PLACES_EN[i]; zh_vals["PLACEzh"] = PLACES_ZH[i]
        if "{ADV}" in tpl_en:
            i = rng.randrange(len(ADVS_EN)); en_vals["ADV"] = ADVS_EN[i]; zh_vals["ADVzh"] = ADVS_ZH[i]

        def render(tpl, vals, is_zh):
            def rep(m):
                k = m.group(1)
                return vals.get(k, "")
            return re.sub(r"\{([A-Za-z0-9]+)\}", rep, tpl)

        en = render(tpl_en, en_vals, False)
        zh = render(tpl_zh, zh_vals, True)
        en = re.sub(r"\s+", " ", en).replace(" ,", ",").replace(" .", ".").replace("..", ".").strip()
        zh = zh.replace("。。", "。").replace("，。", "。").replace("的的", "的")
        if "  " in en or re.search(r"\s\.", en): return None
        if len(re.findall(r"[A-Za-z']+", en)) == 0: return None
        pos_types = sentence_pos_types(en)
        return en, zh, pos_types, list(set(tags)), structs

    def make(self, lo, hi):
        for _ in range(120):
            core = self.rng.choice(CORES)
            k = self.rng.choice([0, 0, 1, 1, 2, 2, 3])
            extras = self.rng.sample(EXTRAS, k) if k else []
            r = self._build(core, extras, lo, hi)
            if not r: continue
            en, zh, pos_types, tags, structs = r
            wc = len(re.findall(r"[A-Za-z']+", en))
            if not (lo <= wc <= hi): continue
            if not (2 <= len(tags) <= 8): continue
            if not (4 <= len(pos_types) <= 7): continue
            if not (3 <= len(re.findall(r"[\u4e00-\u9fff]", zh)) <= 60): continue
            ws = set(w.lower() for w in re.findall(r"[A-Za-z']+", en)) - {"the", "a", "is", "was", "to", "and", "in", "of", "it", "by", "for", "has", "will", "that", "which", "because", "there", "we"}
            if any(len(ws & o) / max(1, len(ws | o)) >= self.dup_th for o in self.seen_sets):
                continue
            self.seen_sets.append(ws)
            for t in tags: self.grammar_count[t] += 1
            for s in structs: self.struct_count[s] += 1
            return {"en": en, "zh": zh, "wc": wc, "pos_count": len(pos_types),
                    "grammar_count": len(tags), "grammars": sorted(tags), "structs": sorted(set(structs))}
        return None

    def gen(self, per_band, ladder):
        out = []
        for name, lo, hi in ladder:
            made, fails = 0, 0
            while made < per_band and fails < 80:
                s = self.make(lo, hi)
                if s:
                    s["band"] = name; out.append(s); made += 1
                else:
                    fails += 1
            if made < per_band:
                print(f"  [警告] {name}({lo}-{hi}) 只产出 {made}/{per_band}")
        return out


LADDER = [("L1", 5, 7), ("L2", 8, 10), ("L3", 11, 13), ("L4", 14, 16),
          ("L5", 17, 19), ("L6", 20, 22), ("L7", 23, 25), ("L8", 26, 27)]

if __name__ == "__main__":
    import sys
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 300
    per = max(1, n // 8)
    g = Generator()
    rows = g.gen(per, LADDER)
    json.dump(rows, open(os.path.join(HERE, "sample-300.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    print(f"生成 {len(rows)} 句（每段目标 {per}）")
    for r in rows[:10]:
        print(f"  [{r['band']}] {r['en']}\n       {r['zh']}   (词{r['wc']} 词性{r['pos_count']} 语法{r['grammar_count']})")
