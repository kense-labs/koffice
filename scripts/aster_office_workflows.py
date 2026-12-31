"""Production desktop workflows checked against independently read physical office files."""
from pathlib import Path
from tempfile import TemporaryDirectory
import json
import shutil
import subprocess
import xml.etree.ElementTree as ET

import aster_journeys as j
from gate_ga import require
from test_aster_cell_styles import invoke
from test_sheet_alignment import SHEET, parts, write
from test_sheet_navigation import click
from toolchain import ROOT, aster_office_baseline

CLI = ROOT / "target/bin/koffice-cli"
DOC = "word/document.xml"
W = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"


def refuse(path, steps):
    script = path.with_name("invalid.json")
    script.write_text(json.dumps([*steps, j.SAVE]))
    before = path.read_bytes()
    proc = subprocess.run([j.APP, "--open", path, "--script", script, "--json"],
                          cwd=path.parent, capture_output=True, timeout=30)
    error = json.loads(proc.stdout or proc.stderr)["error"]
    require(proc.returncode != 0 and error["code"] == "use.office.script_failed"
            and error["details"]["phase"] == "execution" and path.read_bytes() == before,
            f"expected atomic execution refusal: {error}")


def review(folder):
    path = folder / "审阅.docx"
    invoke(CLI, "create", path)
    invoke(CLI, "add", path, "/body", "--type", "paragraph", "--text", "Quarter")
    data = parts(path)
    pattern = b"<w:t>Quarter</w:t>"
    require(data[DOC].count(pattern) == 1, "missing reference paragraph")
    frag = ('<w:t>Quarter</w:t></w:r><w:ins w:id="11" w:author="Lu"><w:r><w:rPr><w:b/></w:rPr>'
            '<w:t> 新计划</w:t></w:r></w:ins><w:del w:id="12" w:author="Xi">'
            '<w:r><w:delText xml:space="preserve"> 保留 &amp; 日期</w:delText></w:r></w:del><w:r><w:t>。</w:t>')
    data[DOC] = data[DOC].replace(pattern, frag.replace('<w:t> 新', '<w:t xml:space="preserve"> 新').encode())
    write(path, data)
    para = next(i for i, p in enumerate(j.xml(path,DOC).findall("./{*}body/{*}p"),1)
                if p.find(".//{*}ins") is not None)
    add = dict(action="add_comment", paragraph=para, text="核对日期", author="Lin")
    replace = dict(action="replace_all", find="Quarter", replace="季度")
    pair = [dict(action="decide_revision", id=11, accept=False), dict(action="decide_revision", id=12, accept=True)]
    # Resolve opposite decisions by id in a separate copy, preserving the original for UI input.
    other = folder / "相反决定.docx"
    shutil.copyfile(path, other)
    j.desktop([other], [*pair, j.SAVE])
    require("".join(t.text or "" for t in j.xml(other,DOC).iter(W+"t")) == "Quarter。", "unexpected opposite decisions")
    refuse(other, [pair[0]])
    initial = [add, click(320,18), click(463,70), click(596,70)]
    state = j.desktop([path], [*initial, j.UNDO, j.REDO, replace,
                               dict(action="reply_comment", id=1, text="已核对", author="Xu"),
                               dict(action="resolve_comment", id=1, resolved=True), j.SAVE])
    require(state["undoDepth"] == 6 and not state["dirty"], "revision history changed")
    fresh = j.reopen(path)
    xml = j.xml(path,DOC)
    p = xml.findall("./{*}body/{*}p")[para-1]
    require(not list(xml.iter(W+"ins")) and not list(xml.iter(W+"del")) and
            p.find(".//{*}b") is not None and p.find(".//{*}delText") is None, "revision markup or styling incorrect")
    anchors = [p.find(f".//{{*}}{tag}").get(W+"id") for tag in ("commentRangeStart","commentRangeEnd","commentReference")]
    tags = [n.tag for n in p]
    require(tags.index(W+"commentRangeStart") < tags.index(W+"r") < tags.index(W+"commentRangeEnd"),
            "comment did not span the edited paragraph")
    notes = j.xml(path,"word/comments.xml")
    return dict(text="".join(t.text or "" for t in p.iter(W+"t")), anchors=anchors,
                comments=[t.text for t in notes.iter(W+"t")],
                counts=[fresh[k] for k in ("comments","replies","resolvedComments")])


def analysis(folder):
    path = folder / "分析.xlsx"
    invoke(CLI,"create",path)
    # Sort the uploaded grid before attaching the rule and the chart.
    source = "区域\t金额\n西\t3\n东\t4\n东\t2"
    j.desktop([path],[dict(action="paste_range",row=0,col=0,text=source),
                      dict(action="select_cell",row=1,col=1), click(320,18), click(54,69),j.SAVE])
    rows = j.xml(path,SHEET).findall(".//{*}row")
    require([r.find("{*}c[@r='B%d']/{*}v" % i).text for i,r in enumerate(rows[1:],2)] == ["2","3","4"],
            "numeric sort did not preserve header")
    invoke(CLI,"add",path,"/Sheet1","--type","data-validation","--range","B2:B4",
           "--validation-type","whole","--operator","gt","--formula1","0","--show-error","true")
    invoke(CLI,"add",path,"/Sheet1","--type","conditional-format","--range","B2:B4",
           "--rule-type","cell-is","--operator","gt","--formula1","2","--fill","32A862")
    invoke(CLI,"add-part",path,"/Sheet1","--type","chart")
    # Use a second writer only to supply an independent chart fixture. Commit
    # its two XML parts through KOffice, retaining KOffice's relationship graph.
    import xlsxwriter
    from PIL import Image
    donor = folder / "chart-input.xlsx"
    with xlsxwriter.Workbook(donor) as writer:
        worksheet = writer.add_worksheet()
        for i,(region,value) in enumerate([("东",2),("西",3),("东",4)],1):
            worksheet.write_row(i,0,[region,value])
        chart = writer.add_chart({"type":"column"})
        chart.add_series({"categories":"=Sheet1!$A$2:$A$4","values":"=Sheet1!$B$2:$B$4"})
        worksheet.insert_chart("B7",chart)
    for key in ("xl/charts/chart1.xml","xl/drawings/drawing1.xml"):
        source_xml = folder / "fixture.xml"
        source_xml.write_bytes(parts(donor)[key])
        invoke(CLI,"raw-set",path,key,"--input",source_xml)
    original = parts(path)
    charts = [k for k in original if k.startswith("xl/charts/") and k.endswith(".xml")]
    require(len(charts)==1 and ET.fromstring(original[charts[0]]).tag.endswith("}chartSpace"), "missing chart")
    selection = dict(action="select_range",row=1,col=0,rows=3,cols=3)
    steps = [dict(selection,row=0,rows=4,cols=2), click(320,18),click(278,69),
             dict(action="fill_range",row=1,col=2,rows=3,cols=1,text="=B2*2"),
             selection,click(610,69),j.UNDO,j.REDO,j.SAVE]
    j.desktop([path],steps)
    j.reopen(path)
    frame = folder / "reopen.png"
    j.desktop([path],[],capture=frame)
    with Image.open(frame) as im:
        ink = im.convert("RGB").crop((75,250,990,795))
        require(sum(rgb == (46,116,181) for rgb in ink.getdata()) > 800, "missing chart columns")
    x = j.xml(path,SHEET)
    require(parts(path)[charts[0]] == original[charts[0]],"lost chart")
    for selector in ("dataValidation","conditionalFormatting"):
        require(invoke(aster_office_baseline(),"query",path,selector)["matches"]==1, "rule lost on reopen")
    def cell(coord):
        n = x.find(f".//{{*}}c[@r='{coord}']")
        require(n is not None, f"missing cell {coord}")
        return n.findtext("{*}v") or n.findtext(".//{*}t")
    refuse(path,[selection,dict(action="pivot_range",row=1,col=4,aggregate="sum")])
    refuse(path,[selection,dict(action="pivot_range",row=1,col=0,aggregate="max")])
    refuse(path,[selection,dict(action="pivot_range",row=1,col=8,aggregate="unknown")])
    for mode, expected in (("sum",12),("count",2),("average",6),("min",4),("max",8)):
        variant = path.with_name(mode+".xlsx")
        shutil.copyfile(path,variant)
        j.desktop([variant],[selection,dict(action="pivot_range",row=1,col=8,aggregate=mode),j.SAVE])
        output = j.xml(variant,SHEET)
        require(float(output.findtext(".//{*}c[@r='J2']/{*}v"))==expected, f"wrong {mode} aggregate")
    from test_aster_filter_sort import RULE
    invoke(CLI,"set",path,"/Sheet1/autofilter","--filter",RULE)
    rule = j.xml(path,SHEET).find(".//{*}customFilter")
    require(rule is not None and rule.get("val")=="3" and rule.get("operator")=="greaterThan","wrong filter criteria")
    return dict(values=[cell(a) for a in ("C2","C3","C4","E2","F2","E3","F3")],
                filter=x.find("{*}autoFilter").get("ref"),
                rules=[x.find(".//{*}"+s).get("sqref") for s in ("dataValidation","conditionalFormatting")],
                charts=len(charts))



def author(folder):
    """Use the UI to edit a shared master and preserve a second slide's override."""
    from pptx import Presentation
    from pptx.chart.data import CategoryChartData
    from pptx.dml.color import RGBColor
    from pptx.enum.chart import XL_CHART_TYPE
    from pptx.util import Inches
    from pptx.enum.shapes import MSO_SHAPE
    from test_sheet_navigation import arrow
    path = folder / "设计与切换.pptx"
    p = Presentation()
    first, second = [p.slides.add_slide(p.slide_layouts[6]) for _ in range(2)]
    first.shapes.add_textbox(Inches(1), Inches(.4), Inches(8), Inches(.6)).text = "季度回顾"
    line = first.notes_slide.notes_text_frame.paragraphs[0]
    for text, bold in [("旧版", True), ("备注", False)]:
        run = line.add_run()
        run.text = text
        run.font.bold = bold
        run.font.italic = not bold
    fill = second.background.fill
    fill.solid()
    fill.fore_color.rgb = RGBColor.from_string("FAEAC5")
    data = CategoryChartData()
    data.categories = ["春", "夏"]
    data.add_series("销量", [14, 23])
    second.shapes.add_chart(XL_CHART_TYPE.COLUMN_CLUSTERED, Inches(1), Inches(3.6),
                            Inches(8), Inches(3), data)
    p.save(path)
    # Import a titled chart part through the production CLI, along with its existing data.
    title = "四季销量"
    graph = second.shapes[0].chart
    graph.has_title = True
    graph.chart_title.text_frame.text = title
    donor = folder / "带标题图表.pptx"
    p.save(donor)
    chart_key = "ppt/charts/chart1.xml"
    source = folder / "chart.xml"
    source.write_bytes(parts(donor)[chart_key])
    require(source.read_bytes() != parts(path)[chart_key], "chart input has not changed")
    invoke(CLI,"raw-set",path,chart_key,"--input",source)
    original = parts(path)
    invoke(CLI,"add",path,"/slide[2]","--type","table","--rows","2","--columns","2")
    invoke(CLI,"set",path,"/slide[2]/table[1]/tr[1]/tc[1]","--text","销量")
    # Compare the same new shape with and without a keyboard movement.
    base = folder / "基准.pptx"
    shutil.copyfile(path,base)
    insert = [click(145,18),click(392,70)]
    j.desktop([base],[*insert,j.SAVE])
    j.desktop([path],[*insert,arrow("Right"), click(195,18),click(745,70),click(857,70),
                      dict(action="set_notes",index=0,text="新版说明"),
                      click(260,18),click(296,70),j.UNDO,j.REDO,j.SAVE])
    j.reopen(path)
    updated = parts(path)
    for key in original:
        if key.startswith(("ppt/charts/", "ppt/embeddings/", "ppt/slideLayouts/")):
            require(original[key] == updated[key], "unrelated content changed: " + key)
    doc = Presentation(path)
    a,b = doc.slides
    shift = a.shapes[-1].left - Presentation(base).slides[0].shapes[-1].left
    require(shift == 4 * 9525 and a.shapes[-1].auto_shape_type == MSO_SHAPE.ROUNDED_RECTANGLE, f"wrong nudge {shift}")
    runs = a.notes_slide.notes_text_frame.paragraphs[0].runs
    require(len(runs)==2 and runs[0].font.bold and runs[1].font.italic, "lost notes styling")
    master = a.slide_layout.slide_master
    color = str(master.background.fill.fore_color.rgb)
    theme, = [r.target_part for r in master.part.rels.values() if r.reltype.endswith("/theme")]
    accent = ET.fromstring(theme.blob).find(".//{*}accent1/{*}srgbClr").get("val")
    require(a.follow_master_background and str(b.background.fill.fore_color.rgb)=="FAEAC5", "lost override")
    chart, = [shape.chart for shape in b.shapes if shape.has_chart]
    require(chart.chart_title.text_frame.text == title, "chart title missing")
    table, = [shape.table for shape in b.shapes if shape.has_table]
    transition = j.xml(path,"ppt/slides/slide1.xml").find("{*}transition")
    require(transition is not None and transition.find("{*}fade") is not None
            and transition.get("advTm")=="5000", "timed fade missing")
    before = path.read_bytes()
    presenter = dict(action="set_slide_view", mode="presenter")
    state = j.desktop([path],[presenter,arrow("Right")],capture=folder/"presenter.png")
    require(state["activeSlide"]==1 and state["slideView"]=="presenter", "presenter navigation")
    from PIL import Image
    with Image.open(folder/"presenter.png") as image:
        # The chart is below the table in the presenter stage, separate from UI accents.
        plot = image.convert("RGB").crop((85,436,765,695))
        counts = [sum(pixel == (37,99,235) for pixel in plot.crop(rect).getdata())
                  for rect in ((0,0,340,259),(340,0,680,259))]
        require(counts[0] > 5000 and abs(counts[0]/max(1,counts[1])-14/23) < .03,
                f"column chart pixels do not reflect data: {counts}")
    back = j.desktop([path],[presenter,arrow("Right"),arrow("Left"),
                           dict(action="input",type="key",key="Escape")])
    require(back["activeSlide"]==0 and back["slideView"]=="normal" and
            not back["dirty"] and not back["undoDepth"] and path.read_bytes()==before,
            "slide show modified the file")
    for action in [dict(action="set_master_background",color="badhex"),
                   dict(action="set_theme_accent",color="ffffff",index=4),
                   dict(action="set_transition",effect="invalid")]:
        refuse(path,[action])
    alt = folder / "自定义配色.pptx"
    shutil.copyfile(path,alt)
    j.desktop([alt],[dict(action="set_master_background",color="DDEEFF"),
                     dict(action="set_theme_accent",color="336699"),
                     dict(action="set_transition",effect="push",advanceMs=7000),j.SAVE])
    alt_doc = Presentation(alt)
    require(str(alt_doc.slide_master.background.fill.fore_color.rgb)=="DDEEFF" and
            j.xml(alt,str(theme.partname).lstrip("/")).find(".//{*}accent1/{*}srgbClr").get("val")=="336699" and
            j.xml(alt,"ppt/slides/slide1.xml").find("{*}transition[@advTm='7000']/{*}push") is not None,
            "custom design did not survive")
    j.desktop([alt],[dict(action="set_transition",effect="none"), j.SAVE])
    require(j.xml(alt,"ppt/slides/slide1.xml").find("{*}transition") is None,"failed to clear transition")
    return dict(master=color,accent=accent,notes=[r.text for r in runs],shift=shift,
                series=[int(v) for v in chart.series[0].values],cell=table.cell(0,0).text)


def run():
    import aster_office_workflows_ext as ext
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        shutil.copytree(ROOT/"assets",root/"assets")
        results = {"wps.writer-review":review(root), "wps.calc-analysis":analysis(root),
                   "wps.slides-author":author(root)}
        results.update(ext.run(root))
        return results
