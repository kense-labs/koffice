# /// script
# requires-python = ">=3.11"
# dependencies = ["python-docx==1.2.0", "openpyxl==3.1.5", "python-pptx==1.0.2", "pypdf==7.4.2", "reportlab==5.2.0", "markdown-it-py==4.4.0"]
# ///
"""Generate private-data-free fixtures and compare independent reads across KOffice saves.

uv run scripts/synthetic_roundtrip.py target/synthetic --generate
uv run scripts/synthetic_roundtrip.py target/synthetic --verify
This diagnostic never produces onsite manifests or writes GA evidence.
"""
import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from hashlib import sha256
import json
from pathlib import Path
import shutil
import subprocess

from docx import Document
from markdown_it import MarkdownIt
from openpyxl import Workbook, load_workbook
from pptx import Presentation
from pypdf import PdfReader
from reportlab.pdfgen.canvas import Canvas

APP = Path(__file__).resolve().parents[1] / 'target/bin/koffice'
FORMATS = ('docx', 'xlsx', 'pptx', 'pdf', 'md')


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def generate(path):
    n = int(path.stem)
    title = f'Synthetic-{n:04d}'
    items = [f'{title} 第 {i+1} 期 / {n*(i+1)}' for i in range(n % 11 + 2)]
    match path.suffix:
        case '.docx':
            doc = Document()
            doc.add_heading(title, 1)
            for i, label in enumerate(items):
                p = doc.add_paragraph(label)
                p.add_run(f'  ({i+n})').bold = bool(i % 2)
            if n % 2:
                table = doc.add_table(rows=len(items), cols=2)
                for i, row in enumerate(table.rows):
                    row.cells[0].text = items[i]
                    row.cells[1].text = str(i*n)
            doc.sections[0].header.paragraphs[0].text = title
            doc.save(path)
        case '.xlsx':
            book = Workbook()
            for j in range(1+n % 3):
                sheet = book.active if not j else book.create_sheet()
                sheet.title = f'业务 {j+1}'
                sheet.append([title, '数量', '单价', '合计'])
                for i, label in enumerate(items, 2):
                    sheet.append([label, i+j, n, f'=B{i}*C{i}'])
                if n % 2:
                    sheet.freeze_panes = 'B2'
            book.save(path)
        case '.pptx':
            deck = Presentation()
            for i in range(1+n % 5):
                slide = deck.slides.add_slide(deck.slide_layouts[1])
                slide.shapes.title.text = f'{title} / {i+1}'
                slide.placeholders[1].text = '\n'.join(items[:3+i])
                slide.notes_slide.notes_text_frame.text = items[-1]
            deck.save(path)
        case '.pdf':
            pdf = Canvas(str(path), invariant=1, pageCompression=n % 2)
            for i in range(1+n % 6):
                pdf.setPageSize((400+n % 70, 550+i*20))
                pdf.drawString(30, 500, f'{title} / {i+1}')
                for j in range(len(items)):
                    pdf.rect(30, 450-j*24, 20+(j+1)*n % 280, 16)
                    pdf.drawString(320, 450-j*24, str((j+1)*n))
                pdf.showPage()
            pdf.save()
        case '.md':
            body = [f'# {title}', '', *[f'- [{"x" if i%2 else " "}] **{v}**' for i,v in enumerate(items)]]
            if n % 2:
                body.extend(['', '> 摘要', '', '~~~json', json.dumps({'period': n}), '~~~'])
            path.write_text('\n'.join(body)+'\n', encoding='utf-8')
    return path.name, digest(path)


def snapshot(path):
    match path.suffix:
        case '.docx':
            doc = Document(path)
            return ([[(r.text, r.bold) for r in p.runs] for p in doc.paragraphs],
                    [[c.text for row in t.rows for c in row.cells] for t in doc.tables],
                    [s.header.paragraphs[0].text for s in doc.sections])
        case '.xlsx':
            book = load_workbook(path)
            return [(s.title, s.freeze_panes, list(s.values)) for s in book]
        case '.pptx':
            deck = Presentation(path)
            return [([s.text for s in slide.shapes if s.has_text_frame],
                     slide.notes_slide.notes_text_frame.text if slide.has_notes_slide else None)
                    for slide in deck.slides]
        case '.pdf':
            return [(page.mediabox.width, page.mediabox.height, page.rotation, page.extract_text())
                    for page in PdfReader(path).pages]
        case '.md':
            return MarkdownIt().render(path.read_text(encoding='utf-8'))


def verify(path):
    output = path.parents[1] / 'saved' / path.name
    result = dict(file=path.name, source_sha256=digest(path), ok=False)
    try:
        baseline = snapshot(path)
        if not baseline or f'Synthetic-{path.stem}' not in str(baseline):
            raise ValueError('empty or incorrect independent input')
        shutil.copyfile(path, output)
        proc = subprocess.run([APP, '--open', output, '--script', output.parent/'save.json'],
                              capture_output=True, timeout=45)
        if proc.returncode:
            raise ValueError((proc.stdout+proc.stderr).decode(errors='replace')[:240])
        state = json.loads(proc.stdout)
        if not state['ok'] or state['saveCount'] != 1 or state['dirty']:
            raise ValueError('save incomplete')
        result['saved_sha256'] = digest(output)
        if snapshot(output) != baseline:
            raise ValueError('independent content mismatch')
        result['ok'] = True
    except Exception as exc:
        result['error'] = str(exc)[:300]
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory', type=Path)
    parser.add_argument('--generate', action='store_true')
    parser.add_argument('--verify', action='store_true')
    parser.add_argument('--per-format', type=int, default=400)
    args = parser.parse_args()
    if not (args.generate or args.verify) or args.per_format < 1:
        parser.error('choose --generate or --verify and a positive count')
    root = args.directory.resolve()
    src = root/'original'
    paths = [src/f'{i:04d}.{ext}' for ext in FORMATS for i in range(1,args.per_format+1)]
    with ProcessPoolExecutor(max_workers=3) as pool:
        if args.generate:
            src.mkdir(parents=True)
            hashes = dict(pool.map(generate, paths, chunksize=4))
            if len(set(hashes.values())) != len(paths):
                raise ValueError('duplicate content')
            (root/'synthetic.json').write_text(json.dumps(dict(synthetic=True, files=hashes),indent=2))
            print('Generated',len(paths),flush=True)
        if args.verify:
            artifact = digest(APP)
            hashes = json.loads((root/'synthetic.json').read_text())['files']
            if {p.name:digest(p) for p in paths} != hashes:
                raise ValueError('input set changed')
            saved = root/'saved'
            saved.mkdir()
            (saved/'save.json').write_text('[{"action":"save"}]')
            counts = Counter()
            with (root/'reopen.jsonl').open('x') as log:
                for result in pool.map(verify, paths, chunksize=3):
                    print(json.dumps(result,ensure_ascii=False),file=log,flush=True)
                    if result['ok']:
                        counts[Path(result['file']).suffix] += 1
            if digest(APP) != artifact:
                raise RuntimeError('binary changed during verification')
            summary = dict(synthetic=True, artifact=artifact, total=len(paths), passed=counts,
                           failed=len(paths)-sum(counts.values()))
            (root/'summary.json').write_text(json.dumps(summary,indent=2))
            print(summary)
            if summary['failed']:
                raise SystemExit(1)


if __name__ == '__main__':
    main()
