#!/usr/bin/env python3
import re,sys
from pathlib import Path
p=Path(sys.argv[1])
stages=set()
bad=[]
for line in p.read_text().splitlines():
 m=re.match(r'^\s*FROM\s+(?:--platform=\S+\s+)?(\S+)(?:\s+AS\s+(\S+))?',line,re.I)
 if not m:continue
 base,alias=m.groups()
 if base.lower() not in stages and not base.startswith('dhi.io/'):
  bad.append(base)
 if alias:stages.add(alias.lower())
if bad:
 print('Non-DHI base images:',', '.join(bad))
 sys.exit(1)
