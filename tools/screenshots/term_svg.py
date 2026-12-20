#!/usr/bin/env python3
"""把示例终端输出画成 SVG，给使用指南配图。

用法：python3 term_svg.py 输入.txt 输出.svg "窗口标题"
输入里可以用 {g}…{/}（绿）、{c}…{/}（青）、{y}…{/}（黄）、{d}…{/}（灰）、{b}…{/}（加粗白）标颜色，
单独一行 [[QR]] 会画一个二维码占位框。图里只放示例内容，不要放真实的地址和密钥。
"""
import re
import sys
import unicodedata
from xml.sax.saxutils import escape

COLORS = {'g': '#50fa7b', 'c': '#8be9fd', 'y': '#f1fa8c', 'd': '#8a8fa8', 'b': '#ffffff'}
FG = '#e6e6ef'
CELL_W, LINE_H, PAD, TOP = 8.4, 20, 18, 44
QR_ROWS = 7


def cells(s):
    return sum(2 if unicodedata.east_asian_width(ch) in 'WF' else 1 for ch in s)


def main(src, dst, title):
    lines = open(src, encoding='utf-8').read().rstrip('\n').split('\n')
    plain = [re.sub(r'\{[gcydb/]\}', '', l) for l in lines]
    width_cells = max(max(cells(l) for l in plain), 60)
    rows = sum(QR_ROWS if l.strip() == '[[QR]]' else 1 for l in lines)
    w = int(width_cells * CELL_W + PAD * 2)
    h = int(TOP + rows * LINE_H + PAD)
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}">',
           f'<rect width="{w}" height="{h}" rx="10" fill="#1e1f29"/>',
           f'<rect width="{w}" height="32" rx="10" fill="#2b2d3a"/><rect y="22" width="{w}" height="10" fill="#2b2d3a"/>']
    for i, c in enumerate(['#ff5f57', '#febc2e', '#28c840']):
        out.append(f'<circle cx="{18 + i * 20}" cy="16" r="6" fill="{c}"/>')
    out.append(f'<text x="{w / 2}" y="21" fill="#a9abbd" font-size="13" text-anchor="middle" '
               f'font-family="-apple-system, \'Segoe UI\', \'PingFang SC\', \'Microsoft YaHei\', sans-serif">{escape(title)}</text>')
    out.append('<g font-family="ui-monospace, Menlo, Consolas, \'PingFang SC\', \'Microsoft YaHei\', monospace" font-size="14">')
    y = TOP
    for line in lines:
        if line.strip() == '[[QR]]':
            box = QR_ROWS * LINE_H - 8
            x0 = PAD + 2
            out.append(f'<rect x="{x0}" y="{y - 10}" width="{box}" height="{box}" rx="6" fill="none" stroke="#8a8fa8" stroke-dasharray="5 4"/>')
            out.append(f'<text x="{x0 + box + 16}" y="{y + box / 2 - 12}" fill="{COLORS["d"]}">这里会显示配对二维码</text>')
            out.append(f'<text x="{x0 + box + 16}" y="{y + box / 2 + 10}" fill="{COLORS["d"]}">（每台电脑都不一样，别发给别人）</text>')
            y += QR_ROWS * LINE_H
            continue
        parts = re.split(r'(\{[gcydb/]\})', line)
        spans, color = [], None
        for p in parts:
            m = re.fullmatch(r'\{([gcydb/])\}', p)
            if m:
                color = None if m.group(1) == '/' else m.group(1)
                continue
            if not p:
                continue
            attrs = f' fill="{COLORS[color]}"' if color else ''
            if color == 'b':
                attrs += ' font-weight="600"'
            spans.append(f'<tspan{attrs}>{escape(p)}</tspan>')
        out.append(f'<text x="{PAD}" y="{y + 4}" fill="{FG}" xml:space="preserve">{"".join(spans)}</text>')
        y += LINE_H
    out.append('</g></svg>')
    open(dst, 'w', encoding='utf-8').write('\n'.join(out) + '\n')


if __name__ == '__main__':
    main(*sys.argv[1:4])
