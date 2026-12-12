"""Build the offline prototype and its typeset sample formulas."""
import base64
import hashlib
import html
import json
import pathlib
import re
import struct
import subprocess
import xml.etree.ElementTree as ET

HERE = pathlib.Path(__file__).resolve().parent
WORK = HERE.parents[1] / 'artifacts' / 'chat-prototype-v02-math'
WORK.mkdir(parents=True, exist_ok=True)
vendor = HERE / 'vendor'
for package in json.loads((vendor / 'vendor-lock.json').read_text(encoding='utf-8')).values():
    for filename, checksum in package['files'].items():
        if hashlib.sha256((vendor / filename).read_bytes()).hexdigest() != checksum:
            raise RuntimeError(f'Vendor integrity check failed: {filename}')
data = json.loads((HERE / 'transcripts.json').read_text(encoding='utf-8'))
# The caption uses the same software icon as the original Windows executable.
icon = (HERE.parents[1] / 'src/TeXeed.App/Assets/TeXeed.ico').read_bytes()
for offset in range(6, 6 + 16 * struct.unpack_from('<H', icon, 4)[0], 16):
    width, height, _, _, _, _, length, start = struct.unpack_from('<BBBBHHII', icon, offset)
    if (width, height) == (32, 32) and icon[start:start + 8] == b'\x89PNG\r\n\x1a\n':
        data['captionIcon'] = 'data:image/png;base64,' + base64.b64encode(icon[start:start + length]).decode('ascii')
        break
else:
    raise RuntimeError('The software icon lacks a 32-pixel PNG representation.')
data['visualPreview'] = json.loads((HERE / 'visual-preview.json').read_text(encoding='utf-8'))
data['prompts'] = json.loads((HERE / 'prompts.json').read_text(encoding='utf-8'))
pattern = re.compile(r'\\\[(.*?)\\\]|\\\((.*?)\\\)|\$\$(.*?)\$\$|\$([^$\n]+)\$', re.S)
formulas = {}
all_turns = data['turns'] + [turn for conversation in data['sampleConversations'] + data['visualPreview']['conversations'] for turn in conversation['turns']]
for scenario in all_turns + [dict(question='', answer=data['playback']['answer'])]:
    for source in [scenario['question'], scenario['answer']]:
        for m in pattern.finditer(source):
            tex = next(g for g in m.groups() if g is not None).strip()
            key = (tex, m.group(1) is not None or m.group(3) is not None)
            if key not in formulas:
                formulas[key] = len(formulas) + 1

document = [r'\documentclass{article}', r'\usepackage{amsmath,amssymb}', r'\usepackage[CJKmath=true]{xeCJK}',
            r'\IfFontExistsTF{Source Han Serif SC}{\setCJKmainfont{Source Han Serif SC}}{'
            r'\IfFontExistsTF{Noto Serif CJK SC}{\setCJKmainfont{Noto Serif CJK SC}}{'
            r'\IfFontExistsTF{SimSun}{\setCJKmainfont{SimSun}}{\setCJKmainfont{FandolSong-Regular.otf}}}}',
            r'\tracinglostchars=2', r'\begin{document}']
for (tex, display), i in formulas.items():
    style = r'\displaystyle' if display else r'\textstyle'
    body = re.sub(r'\\(?:tag\*?|label)\{[^{}]+\}', '', tex) if display else tex
    document += [r'\begingroup', r'\setbox0=\hbox{$' + style + '\n' + body + '\n$}',
                 r'\typeout{METRIC-' + str(i) + r': \the\wd0,\the\ht0,\the\dp0}',
                 r'\shipout\box0', r'\endgroup']
document += [r'\end{document}']
(WORK / 'formula.tex').write_text('\n'.join(document), encoding='utf-8')
result = subprocess.run(['xelatex', '-no-pdf', '-no-shell-escape', '-interaction=nonstopmode',
                         '-halt-on-error', 'formula.tex'], cwd=WORK, capture_output=True, timeout=90)
log = result.stdout.decode('utf-8', errors='replace')
if result.returncode or 'Missing character:' in log:
    raise RuntimeError(log[-6000:])
metrics = {int(m[0]): tuple(float(x) for x in m[1:]) for m in re.findall(
    r'METRIC-(\d+):\s*([\d.]+)pt,\s*([\d.]+)pt,\s*([\d.]+)pt', log)}
subprocess.run(['dvisvgm', '--no-fonts', '--no-specials', '--exact-bbox', '--bbox=min',
                '--page=1-', '--cache=none', '--output=formula-%1p.svg', 'formula.xdv'],
               cwd=WORK, check=True, capture_output=True, timeout=90)
serial = 0
def math_markup(tex, display):
    global serial
    serial += 1
    i = formulas[(tex, display)]
    root = ET.parse(WORK / f'formula-{i}.svg').getroot()
    ET.register_namespace('', 'http://www.w3.org/2000/svg')
    ET.register_namespace('xlink', 'http://www.w3.org/1999/xlink')
    width, height, depth = metrics[i]
    root.set('width', f'{width / 10:.5f}em')
    root.set('height', f'{(height + depth) / 10:.5f}em')
    root.set('style', f'vertical-align:-{depth / 10:.5f}em;fill:currentColor')
    root.set('aria-hidden', 'true')
    if re.search(r'[\u3400-\u9fff\U00020000-\U000323af]', tex):
        root.set('data-cjk-face', 'serif')
    svg = ET.tostring(root, encoding='unicode')
    svg = re.sub(r'\bid="([^"]+)"', lambda m: f'id="m{serial}-{m[1]}"', svg)
    svg = re.sub(r'href="#([^"]+)"', lambda m: f'href="#m{serial}-{m[1]}"', svg)
    escaped = html.escape(tex, quote=True)
    return f'<span class="math" data-tex="{escaped}" data-display="{str(display).lower()}" role="math" aria-label="{escaped}" tabindex="0">{svg}</span>'

def render(source, prefix):
    tokens = []
    def take(m):
        tex = next(g for g in m.groups() if g is not None).strip()
        display = m.group(1) is not None or m.group(3) is not None
        tokens.append((math_markup(tex, display), display))
        return ('\n\n' if display else '') + f'@@M{len(tokens)-1}@@' + ('\n\n' if display else '')
    source = pattern.sub(take, source)
    def inline(text):
        fragments = []
        marker = '@@INLINE'
        while marker in text:
            marker += '@'
        def keep(markup):
            fragments.append(markup)
            return f'{marker}{len(fragments)-1}@@'
        text = re.sub(r'`([^`]+)`', lambda m: keep('<code>' + html.escape(m[1]) + '</code>'), text)
        def take_image(match):
            alt, source, title = match.group(1), match.group(2).strip('<>').strip(), match.group(3)
            scheme = re.match(r'^([a-z][a-z0-9+.-]*):', re.sub(r'[\x00-\x20\x7f]', '', source), re.I)
            if scheme and scheme.group(1).lower() == 'data':
                return '[图片] ' + alt
            if scheme and scheme.group(1).lower() not in ('http', 'https'):
                return match.group(0)
            return keep('<img class="zoomable-image" tabindex="0" role="button" aria-haspopup="dialog" loading="lazy" decoding="async" referrerpolicy="no-referrer" src="' + html.escape(source, quote=True) + '" alt="' + html.escape(alt, quote=True) + '"' + (' title="' + html.escape(title, quote=True) + '"' if title else '') + '>')
        text = re.sub(r'!\[([^\]\n]*)\]\((<[^>\n]+>|[^\s)]+)(?:\s+"([^"\n]*)")?\)', take_image, text)
        text = html.escape(text)
        text = re.sub(r'\*\*(.+?)\*\*', r'<strong>\1</strong>', text)
        text = re.sub(re.escape(marker) + r'(\d+)@@', lambda m: fragments[int(m[1])], text)
        return re.sub(r'@@M(\d+)@@', lambda m: tokens[int(m[1])][0], text)
    blocks = []
    equation = 0
    for chunk in re.split(r'\n\s*\n', source.strip()):
        lines = chunk.splitlines()
        mt = re.fullmatch(r'@@M(\d+)@@', chunk.strip())
        if mt and tokens[int(mt[1])][1]:
            equation += 1
            content = f'<div class="equation">{tokens[int(mt[1])][0]}<span class="equation-number">({equation})</span></div>'
        elif chunk.strip() == '---':
            content = '<hr>'
        elif heading := re.match(r'^ {0,3}(#{1,6})(?:[ \t]+|$)(.*)', lines[0]):
            level = len(heading[1])
            title = re.sub(r'(?:^|[ \t]+)#+[ \t]*$', '', heading[2]).strip()
            content = f'<h{level}>{inline(title)}</h{level}>'
        elif lines[0].startswith('|'):
            rows = [line.strip('|').split('|') for line in lines if not re.match(r'^\|[\s:|\-]+\|$', line)]
            content = '<div class="table-wrap" tabindex="0" role="region" aria-label="可横向滚动的表格"><table><thead><tr>' + ''.join('<th>'+inline(c.strip())+'</th>' for c in rows[0]) + '</tr></thead><tbody>'
            content += ''.join('<tr>'+''.join('<td>'+inline(c.strip())+'</td>' for c in row)+'</tr>' for row in rows[1:]) + '</tbody></table></div>'
        elif all(re.match(r'^\d+\. ', line) for line in lines):
            content = '<ol>' + ''.join('<li>'+inline(re.sub(r'^\d+\. ', '', line))+'</li>' for line in lines)+'</ol>'
        elif all(line.startswith('- ') for line in lines):
            content = '<ul>' + ''.join('<li>'+inline(line[2:])+'</li>' for line in lines)+'</ul>'
        elif lines[0].startswith('>'):
            content = '<blockquote>'+inline(' '.join(line.lstrip('> ') for line in lines))+'</blockquote>'
        else:
            content = '<p>'+inline(' '.join(lines))+'</p>'
        block_id = f'{prefix}-p{len(blocks)}'
        blocks.append(f'<section class="passage" id="{block_id}" data-block="{block_id}"><div class="passage-body">{content}</div><div class="margin-notes"></div></section>')
    return '\n'.join(blocks)

for turn in all_turns:
    turn['answerHtml'] = render(turn['answer'], turn['id'])
    turn['answerHeadingVersion'] = 1
data['playback']['answerHtml'] = render(data['playback']['answer'], 'playback')
data['playback']['answerHeadingVersion'] = 1

encoded = json.dumps(data, ensure_ascii=False).replace('</', '<\\/')
template = (HERE / 'template.html').read_text(encoding='utf-8')
menu_source = (HERE.parents[1] / 'src/TeXeed.Mac/Sources/TeXeedMac/AIAnnotationMenu.swift').read_text(encoding='utf-8')
advances = menu_source.split('static let ascii: [CGFloat] = [', 1)[1].split(']', 1)[0]
widths = [float(n) for n in advances.split(',') if n.strip()]
if len(widths) != 95:
    raise ValueError("Expected printable ASCII widths for annotation menus")
template = template.replace('/*__MENU_ADVANCES__*/', json.dumps(widths))
ordinal = (HERE.parents[1] / 'src/TeXeed.Mac/Sources/TeXeedMac/FilenameOrdinalData.swift').read_text(encoding='utf-8')
ordinal_cases = re.findall(r'\(0x([0-9A-F]+), 0x([0-9A-F]+), ([0-9]+), (-?[0-9]+)\)', ordinal)
ordinal_data = {
    'trim': [int(code, 16) for code in re.findall(r'\\u\{([0-9A-F]+)\}', ordinal)],
    'cases': [[int(first, 16), int(last, 16), int(stride), int(delta)] for first, last, stride, delta in ordinal_cases],
}
ordinal_script = (HERE / 'ordinal-query.js').read_text(encoding='utf-8').replace('/*__ORDINAL_QUERY_DATA__*/', json.dumps(ordinal_data))
script = '\n'.join([(HERE / 'conversation-storage.js').read_text(encoding='utf-8'), (HERE / 'reader-autoscroll.js').read_text(encoding='utf-8'), ordinal_script,
                    (HERE / 'app.js').read_text(encoding='utf-8').replace('/*__TRANSCRIPTS__*/', encoded)])
(HERE / 'index.html').write_text(template.replace('/*__APP__*/', script), encoding='utf-8')
print(f'Built index.html: {len(formulas)} unique TeX formulas, {serial} instances, {(HERE / "index.html").stat().st_size:,} bytes.')
