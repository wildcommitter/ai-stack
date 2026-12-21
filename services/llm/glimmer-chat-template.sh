#!/usr/bin/env bash
# Extract Muse Glimmer 1.5's chat template from its GGUF and patch the two
# constructs llama.cpp's jinja parser rejects, writing chat_template.jinja next
# to the weights. llama-swap.yaml passes that file via --chat-template-file.
#
# Without it llama-server exits at load with
#   common_chat_templates_init: error: parser: Parser Error: Expected %} (Got false)
# and, once that is fixed, every tool call 500s with
#   NotImplemented: Array unique builtin not implemented
#
# Both rewrites are semantically identical to the original: verified by
# rendering both templates with real jinja2 across 16 tool/message/effort
# combinations (byte-identical output).
#
# Usage: glimmer-chat-template.sh /srv/models/muse-glimmer-1.5-30b-heretic/<model>.gguf
set -euo pipefail
gguf="${1:?usage: $0 <model.gguf>}"
out="$(dirname "$gguf")/chat_template.jinja"

python3 - "$gguf" "$out" <<'PY'
import struct, sys, re
f = open(sys.argv[1], 'rb')
r = lambda n: struct.unpack(n, f.read(struct.calcsize(n)))[0]
f.read(4); r('<I'); r('<Q'); n_kv = r('<Q')
fixed = {0:1, 1:1, 2:2, 3:2, 4:4, 5:4, 6:4, 7:1, 10:8, 11:8, 12:8}
st = lambda: f.read(r('<Q'))
def val(t):
    if t == 8: return st()
    if t == 9:                                   # array
        e = r('<I'); cnt = r('<Q')
        if e in fixed: f.seek(fixed[e] * cnt, 1); return None
        for _ in range(cnt): val(e)
        return None
    return f.read(fixed[t])
tpl = None
for _ in range(n_kv):
    k = st(); v = val(r('<I'))
    if k == b'tokenizer.chat_template': tpl = v.decode(); break
if tpl is None: sys.exit("no tokenizer.chat_template in %s" % sys.argv[1])

# 1. `x is sameas false` -> `x is sameas(false)`: the parser wants a call here.
tpl = re.sub(r'\bsameas (true|false|none)\b', r'sameas(\1)', tpl)

# 2. `| unique(...)` is not implemented: sort, then skip names already seen.
L = tpl.split('\n')
i = next(k for k, l in enumerate(L) if '| unique(' in l)
j = next(k for k in range(i, len(L)) if 'endfor' in L[k])
ind = L[i][:len(L[i]) - len(L[i].lstrip())]
L[i:j+1] = ([ind + '{%- set uq = namespace(seen=[]) -%}',
             ind + '{%- for name in rt.names | sort(case_sensitive=true) -%}',
             ind + '    {%- if name not in uq.seen -%}',
             ind + '    {%- set uq.seen = uq.seen + [name] -%}']
            + L[i+1:j]
            + [ind + '    {%- endif -%}', ind + '{%- endfor -%}'])
open(sys.argv[2], 'w').write('\n'.join(L))
print("wrote", sys.argv[2])
PY
