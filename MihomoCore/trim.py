#!/usr/bin/env python3
"""扶摇 mihomo 裁剪: 给不用协议文件加 !fuyao_trim 标签, parser 换精简版。
保留: vless/hysteria2/trojan/ss/direct/dns/reject + reality/ech/base/util。
用法: python3 trim.py src   (在 mihomo-trim 目录)
"""
import os, sys
src = sys.argv[1] if len(sys.argv) > 1 else 'src'
KEEP = {'vless.go','hysteria2.go','trojan.go','shadowsocks.go','direct.go','dns.go',
        'reject.go','reality.go','ech.go','base.go','util.go','singmux.go','shadowtls.go','restls.go','jls.go'}
out = os.path.join(src, 'adapter/outbound')
trimmed = []
for f in sorted(os.listdir(out)):
    if not f.endswith('.go') or f.endswith('_test.go') or f in KEEP:
        continue
    p = os.path.join(out, f)
    s = open(p).read()
    if 'fuyao_trim' in s:
        continue
    # 已有 build tag 的文件(easytier/naive/tailscale/zerotier 及其 stub)靠 no_* 标签裁, 不动
    if s.startswith('//go:build'):
        continue
    open(p, 'w').write('//go:build !fuyao_trim\n\n' + s)
    trimmed.append(f)
print('tagged:', ' '.join(trimmed))
