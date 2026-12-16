#!/usr/bin/env python3
"""从 ECDICT + IT 词 + 自建面试词构建 6500 词分级词表。"""
import csv, json, re, os, sys
from collections import Counter, defaultdict

csv.field_size_limit(10**8)
HERE = os.path.dirname(os.path.abspath(__file__))

POS_MAP = {
    'n': 'noun', 'a': 'adj', 'adj': 'adj', 'vt': 'verb', 'vi': 'verb', 'v': 'verb',
    'adv': 'adv', 'prep': 'prep', 'conj': 'conj', 'pron': 'pron', 'num': 'num',
    'art': 'art', 'aux': 'aux', 'int': 'interj',
}
POS_RE = re.compile(r'(?:^|\n)\s*([a-z]{1,5})\.\s*([^\n]*)')

def parse_entry(row):
    word = row['word'].strip()
    trans = row['translation'] or ''
    parts = POS_RE.findall(trans)
    pos = []
    gloss = []
    for p, text in parts:
        p = p.lower()
        if p in POS_MAP and POS_MAP[p] not in pos:
            pos.append(POS_MAP[p])
        if text.strip():
            gloss.append((POS_MAP.get(p, p), text.strip().split('；')[0].split(',')[0].strip()))
    if not pos:
        return None
    # 词形变化
    ex = {}
    for chunk in (row['exchange'] or '').split('/'):
        if ':' in chunk:
            k, v = chunk.split(':', 1)
            if v:
                ex[k] = v
    return {
        'word': word,
        'pos': pos,
        'cn': gloss[0][1] if gloss else '',
        'trans_full': trans.split('\n')[0][:60],
        'tag': (row['tag'] or '').split(),
        'exchange': ex,
    }

def main():
    rows = list(csv.DictReader(open(os.path.join(HERE, 'ecdict.csv'), encoding='utf-8', errors='ignore')))
    def ok(w): return bool(re.fullmatch(r"[a-zA-Z][a-zA-Z'-]{1,19}", w))

    by_word = {}
    for r in rows:
        w = r['word'].strip()
        if not ok(w) or not (r['tag'] or '').strip():
            continue
        e = parse_entry(r)
        if e:
            by_word[w.lower()] = e

    # 分级优先级：初中 > 高中 > 四级 > 雅思 > 六级
    def level_of(e):
        t = set(e['tag'])
        for lv in ('zk', 'gk', 'cet4', 'ielts', 'cet6'):
            if lv in t:
                return lv
        return None

    buckets = defaultdict(list)
    for w, e in by_word.items():
        lv = level_of(e)
        if lv:
            e['level'] = lv
            buckets[lv].append(e)

    print('分级可用词量：', {k: len(v) for k, v in buckets.items()})

    # 配额：初中全要，高中全要，四级全要，雅思补足到 6100（留 400 给 IT/面试）
    selected = []
    seen = set()
    for lv in ('zk', 'gk', 'cet4', 'ielts', 'cet6'):
        for e in sorted(buckets[lv], key=lambda x: x['word']):
            if len(selected) >= 6141:
                break
            if e['word'] in seen:
                continue
            seen.add(e['word'])
            selected.append(e)

    # IT 词
    it_words = []
    for fn in ('it-words.json', 'itVocabulary.json'):
        p = os.path.join(HERE, fn)
        if os.path.exists(p):
            for item in json.load(open(p, encoding='utf-8')):
                name = (item.get('name') or '').strip().lower()
                if re.fullmatch(r"[a-z][a-z'-]{1,19}", name) and name not in seen:
                    seen.add(name)
                    trans = item.get('trans') or []
                    it_words.append({'word': name, 'pos': ['noun'], 'cn': (trans[0] if trans else '')[:30],
                                     'tag': ['it'], 'level': 'it', 'exchange': {}, 'trans_full': (trans[0] if trans else '')})
    selected.extend(it_words[:250])
    print("IT 词并入：", len(it_words[:250]))

    # 自建面试词（人工清单，见 interview_words.json）
    iv = json.load(open(os.path.join(HERE, 'interview_words.json'), encoding='utf-8'))
    iv_added = 0
    for e in iv:
        if e['word'] not in seen:
            seen.add(e['word'])
            e['level'] = 'interview'
            e['tag'] = ['interview']
            selected.append(e)
            iv_added += 1
    print('面试词并入：', iv_added)

    pos_counter = Counter(p for e in selected for p in e['pos'])
    print('词性分布：', dict(pos_counter.most_common()))
    print('词表总数：', len(selected))

    out = os.path.join(HERE, 'vocab-6500.json')
    json.dump({'total': len(selected),
               'level_counts': dict(Counter(e['level'] for e in selected)),
               'words': selected}, open(out, 'w', encoding='utf-8'), ensure_ascii=False)
    print('已写出', out)
    return selected

if __name__ == '__main__':
    main()
