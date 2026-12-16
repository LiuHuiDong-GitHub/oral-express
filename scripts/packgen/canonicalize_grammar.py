#!/usr/bin/env python3
"""语法标签归一化：把 LLM 自由命名的标签收敛到标准语法体系。"""
import json, os, re, sys
from collections import Counter

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))

TENSE = {
    "simple_past": ["simple_past", "past_tense"],
    "simple_present": ["simple_present", "present_tense"],
    "simple_future": ["simple_future", "future_tense"],
    "present_perfect": ["present_perfect"],
    "past_perfect": ["past_perfect"],
    "future_perfect": ["future_perfect"],
    "present_continuous": ["present_continuous", "present_progressive"],
    "past_continuous": ["past_continuous", "past_progressive"],
    "future_continuous": ["future_continuous"],
}

RULES = [
    # 从句
    ("attributive_clause", ["attributive", "relative_clause"]),
    ("object_clause", ["object_clause", "noun_clause_object"]),
    ("subject_clause", ["subject_clause"]),
    ("predicative_clause", ["predicative_clause"]),
    ("appositive_clause", ["appositive"]),
    ("adverbial_clause", ["adverbial_clause", "temporal_clause", "time_clause", "conditional_clause",
                          "reason_clause", "concessive_clause", "purpose_clause", "comparison_clause"]),
    # 非谓语
    ("participial_clause", ["participial_clause", "participle_clause"]),
    ("present_participle", ["present_participle", "participle"]),
    ("past_participle", ["past_participle"]),
    ("infinitive", ["infinitive"]),
    ("gerund", ["gerund"]),
    # 语态 / 结构
    ("passive_voice", ["passive"]),
    ("active_voice", ["active_voice"]),
    ("comparative", ["comparative"]),
    ("superlative", ["superlative"]),
    ("inversion", ["inversion", "inverted"]),
    ("emphasis", ["emphasis", "emphatic", "cleft"]),
    ("imperative", ["imperative"]),
    ("interrogative", ["interrogative", "question"]),
    ("tag_question", ["tag_question", "question_tag"]),
    ("modal_usage", ["modal"]),
    ("subjunctive", ["subjunctive", "unreal"]),
    ("condition", ["condition", "if_clause"]),
    # 成分 / 句型
    ("svo", ["svo"]), ("svc", ["svc"]), ("sv", ["sv"]),
    ("svoo", ["svoo", "double_object"]), ("svoc", ["svoc", "object_complement"]),
    ("there_be", ["there_be"]), ("it_extraposition", ["extraposition", "it_extraposition", "anticipatory_it"]),
    ("parallel_structure", ["parallel", "coordination"]),
    ("subject", ["subject"]), ("predicate", ["predicate"]), ("object", ["object"]),
    ("complement", ["complement"]), ("appositive", ["appositive_noun"]),
    ("adverbial", ["adverbial", "modifier"]),
    ("preposition_usage", ["preposition"]),
    ("phrasal_verb", ["phrasal_verb"]),
    ("adjective_usage", ["adjectiv", "adjectival"]),
    ("adverb_usage", ["adverb"]),
    ("noun_usage", ["noun", "nominal"]),
    ("pronoun_usage", ["pronoun"]),
    ("article_usage", ["article", "determiner"]),
    ("numeral_usage", ["numeral"]),
    ("cause_effect", ["cause", "effect", "reason"]),
    ("contrast", ["contrast", "opposition"]),
    ("concession", ["concession"]),
    ("purpose", ["purpose"]),
    ("sequence", ["sequence", "time_order"]),
    ("condition_logic", ["conditional"]),
    ("collocation", ["collocation"]),
    ("metaphor", ["metaphor", "figurative"]),
    ("degree", ["degree", "intensif"]),
    ("negation", ["negation", "negative"]),
]

def canonical(tag):
    t = tag.strip().lower().replace("-", "_").replace(" ", "_")
    if not t: return None
    if t in TENSE:
        return t
    for canon, keys in RULES:
        for k in keys:
            if k in t:
                return canon
    if t in TENSE.values():
        return t
    return "special_structure"

def process(path):
    raw = json.load(open(path, encoding="utf-8"))
    rows = raw["sentences"]
    before = Counter()
    after = Counter()
    changed = 0
    for r in rows:
        tags = [t for t in (r.get("grammar") or "").split("+") if t]
        before.update(tags)
        new = []
        for t in tags:
            c = canonical(t)
            if c and c not in new:
                new.append(c)
        if not new:
            new = ["simple_sentence"]
        if new != tags:
            changed += 1
        r["grammar"] = "+".join(new)
        r["gcount"] = len(new)
        after.update(new)
    json.dump(raw, open(path, "w", encoding="utf-8"), ensure_ascii=False)
    print(f"{os.path.basename(path)}: 标签 {len(before)} 种 -> {len(after)} 种，改写 {changed}/{len(rows)} 句")
    print(f"   Top10: {after.most_common(10)}")

if __name__ == "__main__":
    for name in ("sentences.json", "listening.json"):
        p = os.path.join(ROOT, "data", name)
        if os.path.exists(p):
            process(p)
