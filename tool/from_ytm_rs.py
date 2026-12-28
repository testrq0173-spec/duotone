"""Takes ytm-rs's translations, themes and fonts into assets/ (GPL-3.0, as this app is).

    python tool/from_ytm_rs.py D:/Learn/MusicPC

Only the texts the app asks for with tr('...') are taken, so run it again after using a
new one. Texts of this app's own are in tool/own_words.json.
"""
import glob
import json
import os
import re
import shutil
import sys

src = sys.argv[1]
here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
out = lambda *p: os.path.join(here, 'assets', *p)
code = ''.join(open(f, encoding='utf-8').read() for f in glob.glob(here + '/lib/**/*.dart', recursive=True))
used = set(re.findall(r"'((?:[a-z]+)-[a-z0-9-]+)'", code))
# A toggle asks for its description itself, unless it's given one.
used |= {k + '-desc' for k, rest in re.findall(r"_toggle\(\s*'([a-z-]+)'(.*?)\),?\n", code) if 'about:' not in rest}


def value(s, i, end=''):
    """Fluent's text from i: strings, and [variable, {variant: value}, default]."""
    parts, text = [], ''
    while i < len(s) and not (end and s[i] in end):
        if s[i] != '{':
            text += s[i]
            i += 1
            continue
        i += 1
        m = re.compile(r'\s*"([^"]*)"\s*\}').match(s, i)
        if m:
            text += m[1]
            i = m.end()
            continue
        m = re.compile(r'\s*\$([\w-]+)\s*\}').match(s, i)
        if m:
            text += '{' + m[1] + '}'
            i = m.end()
            continue
        m = re.compile(r'\s*\$([\w-]+)\s*->').match(s, i)
        if not m:
            return None, i
        var, i, variants, default = m[1], m.end(), {}, None
        while True:
            m = re.compile(r'\s*(\*?)\[\s*([\w-]+)\s*\] ?').match(s, i)
            if not m:
                break
            v, i = value(s, m.end(), '[*}')
            if v is None:
                return None, i
            variants[m[2]] = v
            if m[1]:
                default = m[2]
        if i >= len(s):
            return None, i
        i += 1
        parts += [text, [var, variants, default]]
        text = ''
    return parts + [text], i


def flat(parts):
    """One string, or {'$': variable, variant: ..., 'other': ...} with the text around it."""
    for k, p in enumerate(parts):
        if isinstance(p, list):
            var, variants, default = p
            made = {n: flat(parts[:k] + v + parts[k + 1:]) for n, v in variants.items()}
            made['other'] = made.get('other', made[default])
            return {'$': var, **made}
    return re.sub(r'\s+', ' ', ''.join(parts)).strip()


def read(lang):
    words = {}
    for f in glob.glob(f'{src}/locales/{lang}/*.ftl'):
        s = open(f, encoding='utf-8').read()
        for m in re.finditer(r'^([a-z][a-z0-9-]*) =(.*(?:\n(?:[ \t]+.*|\}|(?=\n[ \t])))*)', s, re.M):
            if m[1] in used or m[1] == 'language-name':
                v, _ = value(m[2], 0)
                if v is not None:
                    words[m[1]] = flat(v)
    return words


def branded(k, v):
    if isinstance(v, dict):
        return {n: branded(k, x) for n, x in v.items()}
    return v if k == 'own-jam-server' or k == 'own-about' else v.replace('ytm-rs', 'Duotone')


own = json.load(open(here + '/tool/own_words.json', encoding='utf-8'))
os.makedirs(out('words'), exist_ok=True)
english = None
for lang in sorted(os.listdir(src + '/locales'), key=lambda l: l != 'en-US'):
    words = {k: branded(k, v) for k, v in read(lang).items()}
    words.update({k: v[lang] for k, v in own.items() if lang in v})
    english = english or words
    json.dump(words, open(out('words', lang + '.json'), 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))
    missing = [k for k in english if k not in words]
    if missing:
        print(lang, 'lacks', len(missing), ' '.join(missing[:6]))
wanted = {k for k in used if re.match(r'(settings|ui|nav|player|jam|status|dialog|transfer|recognize|extra|mood|genre|window|home|own|cast|lyrics|widget|backend|airplay)-', k)}
print('texts:', len(english), 'unknown:', sorted(wanted - set(english)))

presets = [json.load(open(f, encoding='utf-8')) for f in glob.glob(src + '/assets/themes/presets/*.json')]
first = ['ytm-rs', 'classic', 'apple-music']
presets.sort(key=lambda p: (first.index(p['id']) if p['id'] in first else 9, p['name'].lower()))
keep = ('id', 'name', 'creators', 'source', 'accent', 'background', 'app', 'lyrics', 'cover', 'now_playing', 'chrome')
json.dump([{k: p[k] for k in keep if p.get(k) is not None} for p in presets],
          open(out('themes.json'), 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))
os.makedirs(out('covers'), exist_ok=True)
for f in glob.glob(src + '/assets/themes/covers/*.jpg'):
    shutil.copy(f, out('covers'))
for f in glob.glob(src + '/assets/fonts/*'):
    if re.search(r'DMSans|Figtree|GoogleSansFlex|InstrumentSans|LICENSE-(dm|fig|goo|ins)', f):
        shutil.copy(f, out('fonts'))
print('themes:', len(presets))
