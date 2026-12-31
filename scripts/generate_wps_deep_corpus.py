from pathlib import Path
from zipfile import ZipFile
import struct,zlib
out=Path(__file__).resolve().parent.parent / 'tests' / 'fixtures' / 'wps-deep'; out.mkdir(parents=True, exist_ok=True)
def png(w,h,rgb):
    raw=b''.join(b'\0'+bytes(rgb)*w for _ in range(h))
    def ch(t,d):
        return struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d)&0xffffffff)
    return b'\x89PNG\r\n\x1a\n'+ch(b'IHDR',struct.pack('>IIBBBBB',w,h,8,2,0,0,0))+ch(b'IDAT',zlib.compress(raw,9))+ch(b'IEND',b'')

def zipw(path, parts):
    with ZipFile(path,'w') as z:
      for n,d in parts.items(): z.writestr(n,d)
# docx
W='http://schemas.openxmlformats.org/wordprocessingml/2006/main'; R='http://schemas.openxmlformats.org/officeDocument/2006/relationships'; P='http://schemas.openxmlformats.org/drawingml/2006/main'; A='http://schemas.openxmlformats.org/drawingml/2006/main'
doc=f'''<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="{W}" xmlns:r="{R}" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="{A}" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body>
<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Enterprise Report</w:t></w:r></w:p>
<w:p><w:r><w:rPr><w:highlight w:val="yellow"/></w:rPr><w:t>Executive summary highlight</w:t></w:r></w:p>
<w:tbl><w:tblPr><w:tblW w:w="9000" w:type="dxa"/></w:tblPr><w:tr><w:tc><w:tcPr><w:shd w:fill="2E74B5"/></w:tcPr><w:p><w:r><w:rPr><w:color w:val="FFFFFF"/></w:rPr><w:t>Blue header</w:t></w:r></w:p></w:tc><w:tc><w:tcPr><w:shd w:fill="2E74B5"/></w:tcPr><w:p><w:r><w:rPr><w:color w:val="FFFFFF"/></w:rPr><w:t>Revenue</w:t></w:r></w:p></w:tc></w:tr><w:tr><w:tc><w:p><w:r><w:t>Enterprise</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>2026</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
<w:p><w:r><w:drawing><wp:inline><wp:extent cx="4000000" cy="1800000"/><wp:docPr id="1" name="Orange bar"/><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="1" name="bar.png"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="rId1"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="4000000" cy="1800000"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
<w:sectPr/></w:body></w:document>'''.encode()
styles=f'''<?xml version="1.0"?><w:styles xmlns:w="{W}"><w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:rPr><w:color w:val="2E74B5"/><w:sz w:val="32"/></w:rPr></w:style></w:styles>'''.encode()
ct=f'''<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/></Types>'''.encode()
rels=f'''<?xml version="1.0"?><Relationships xmlns="{R}"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>'''.encode()
drels=f'''<?xml version="1.0"?><Relationships xmlns="{R}"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/bar.png"/></Relationships>'''.encode()
zipw(out/'enterprise-report.docx',{'[Content_Types].xml':ct,'_rels/.rels':rels,'word/document.xml':doc,'word/styles.xml':styles,'word/_rels/document.xml.rels':drels,'word/media/bar.png':png(420,180,(230,126,34))})
# xlsx with pink + blue filled cells
M='http://schemas.openxmlformats.org/spreadsheetml/2006/main'; XR='http://schemas.openxmlformats.org/officeDocument/2006/relationships'
styles=f'''<?xml version="1.0"?><styleSheet xmlns="{M}"><fonts count="1"><font><sz val="11"/><name val="Arial"/></font></fonts><fills count="4"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FFFEE2E2"/><bgColor indexed="64"/></patternFill></fill><fill><patternFill patternType="solid"><fgColor rgb="FF2E74B5"/><bgColor indexed="64"/></patternFill></fill></fills><borders count="1"><border><left/><right/><top/><bottom/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="3"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/><xf numFmtId="0" fontId="0" fillId="2" borderId="0" applyFill="1"/><xf numFmtId="0" fontId="0" fillId="3" borderId="0" applyFill="1"/></cellXfs></styleSheet>'''.encode()
rows=[]
rows.append('<row r="1" ht="24"><c r="A1" t="inlineStr"><is><t>Financial Dashboard</t></is></c></row>')
for r in range(2,5):
    cells=''.join(f'<c r="{chr(64+c)}{r}" s="1" t="inlineStr"><is><t>Alert</t></is></c>' for c in range(5,9))
    rows.append(f'<row r="{r}" ht="28">{cells}</row>')
for r in range(5,16):
    cells=''.join(f'<c r="{chr(64+c)}{r}" s="2" t="inlineStr"><is><t>{r}</t></is></c>' for c in range(1,8))
    rows.append(f'<row r="{r}" ht="30">{cells}</row>')
sheet=f'''<?xml version="1.0"?><worksheet xmlns="{M}"><sheetFormatPr defaultColWidth="14"/><sheetData>{''.join(rows)}</sheetData></worksheet>'''.encode()
ct=f'''<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>'''.encode()
rels=f'''<?xml version="1.0"?><Relationships xmlns="{XR}"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>'''.encode()
wb=f'''<?xml version="1.0"?><workbook xmlns="{M}" xmlns:r="{XR}"><sheets><sheet name="Dashboard" sheetId="1" r:id="rId1"/></sheets></workbook>'''.encode()
wbr=f'''<?xml version="1.0"?><Relationships xmlns="{XR}"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>'''.encode()
zipw(out/'financial-dashboard.xlsx',{'[Content_Types].xml':ct,'_rels/.rels':rels,'xl/workbook.xml':wb,'xl/_rels/workbook.xml.rels':wbr,'xl/styles.xml':styles,'xl/worksheets/sheet1.xml':sheet})
# pptx green shape
PNS='http://schemas.openxmlformats.org/presentationml/2006/main'; ANS='http://schemas.openxmlformats.org/drawingml/2006/main'; PR='http://schemas.openxmlformats.org/officeDocument/2006/relationships'
slide=f'''<?xml version="1.0"?><p:sld xmlns:p="{PNS}" xmlns:a="{ANS}"><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/><p:sp><p:nvSpPr><p:cNvPr id="2" name="Green Bar"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x="7000000" y="1500000"/><a:ext cx="4000000" cy="3500000"/></a:xfrm><a:solidFill><a:srgbClr val="168F72"/></a:solidFill><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></p:spPr><p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>Product Launch</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>'''.encode()
ct=f'''<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/ppt/presentation.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/><Override PartName="/ppt/slides/slide1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/></Types>'''.encode()
rels=f'''<?xml version="1.0"?><Relationships xmlns="{PR}"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="ppt/presentation.xml"/></Relationships>'''.encode()
pre=f'''<?xml version="1.0"?><p:presentation xmlns:p="{PNS}" xmlns:r="{PR}"><p:sldIdLst><p:sldId id="256" r:id="rId1"/></p:sldIdLst><p:sldSz cx="12192000" cy="6858000"/></p:presentation>'''.encode()
prrels=f'''<?xml version="1.0"?><Relationships xmlns="{PR}"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide1.xml"/></Relationships>'''.encode()
zipw(out/'product-launch.pptx',{'[Content_Types].xml':ct,'_rels/.rels':rels,'ppt/presentation.xml':pre,'ppt/_rels/presentation.xml.rels':prrels,'ppt/slides/slide1.xml':slide})
print(out)
