"""End-to-end desktop verification for ODT, ODP, and RTF opening, PDF export, and fail-closed rejection."""
import json
from pathlib import Path
import subprocess
import tempfile
from zipfile import ZipFile

import aster_journeys as j
from gate_ga import require


def make_odf(dest: Path, mime: str, manifest: str, content: str):
    with ZipFile(dest, "w") as zf:
        zf.writestr("mimetype", mime)
        zf.writestr("META-INF/manifest.xml", manifest)
        zf.writestr("content.xml", content)


def main():
    manifest = '<?xml version="1.0"?><manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0"/>'
    enc_manifest = '<?xml version="1.0"?><manifest:manifest><manifest:encryption-data/></manifest:manifest>'

    with tempfile.TemporaryDirectory(prefix="koffice-odf-rtf-") as tmp:
        root = Path(tmp)

        # 1) ODT open + PDF export + reopen PDF
        odt = root / "合同草案.odt"
        odt_pdf = root / "odt导出.pdf"
        make_odf(
            odt,
            "application/vnd.oasis.opendocument.text",
            manifest,
            '<?xml version="1.0"?><office:document-content><office:body><office:text>'
            '<text:h>ODT 标题</text:h><text:p>ODT 正文内容</text:p>'
            '</office:text></office:body></office:document-content>',
        )
        st_odt = j.desktop([odt], [dict(action="export_pdf", output=str(odt_pdf))])
        require(st_odt["surface"] == "document" and odt_pdf.is_file() and odt_pdf.read_bytes().startswith(b"%PDF-"),
                f"ODT open/export failed: {st_odt}")
        require(j.reopen(odt_pdf)["pdfPages"] >= 1, "ODT exported PDF reopen failed")

        # 2) ODP open + PDF export + reopen PDF
        odp = root / "演示预览.odp"
        odp_pdf = root / "odp导出.pdf"
        make_odf(
            odp,
            "application/vnd.oasis.opendocument.presentation",
            manifest,
            '<?xml version="1.0"?><office:document-content><office:body><office:presentation>'
            '<draw:page><draw:frame><text:p>ODP 封面页</text:p></draw:frame></draw:page>'
            '</office:presentation></office:body></office:document-content>',
        )
        st_odp = j.desktop([odp], [dict(action="export_pdf", output=str(odp_pdf))])
        require(st_odp["surface"] == "document" and odp_pdf.is_file() and odp_pdf.read_bytes().startswith(b"%PDF-"),
                f"ODP open/export failed: {st_odp}")
        require(j.reopen(odp_pdf)["pdfPages"] >= 1, "ODP exported PDF reopen failed")

        # 3) RTF open (with CJK \uN escape) + PDF export + reopen PDF
        rtf = root / "备忘录.rtf"
        rtf_pdf = root / "rtf导出.pdf"
        rtf.write_text(r"{\rtf1\ansi{\fonttbl{\f0 Arial;}}\uc1 Hello \u20013?\u25991?\par Second line}", encoding="ascii")
        st_rtf = j.desktop([rtf], [dict(action="export_pdf", output=str(rtf_pdf))])
        require(st_rtf["surface"] == "document" and rtf_pdf.is_file() and rtf_pdf.read_bytes().startswith(b"%PDF-"),
                f"RTF open/export failed: {st_rtf}")
        require(j.reopen(rtf_pdf)["pdfPages"] >= 1, "RTF exported PDF reopen failed")

        # 4) Negative controls: encrypted ODT and malformed RTF rejected fail-closed
        enc = root / "加密.odt"
        make_odf(enc, "application/vnd.oasis.opendocument.text", enc_manifest, "<office:document-content/>")
        bad_rtf = root / "损坏.rtf"
        bad_rtf.write_text(r"{\rtf1 unclosed brace", encoding="ascii")
        for bad in (enc, bad_rtf):
            proc = subprocess.run([j.APP, "--open", bad, "--json"], capture_output=True, text=True, timeout=20)
            require(proc.returncode != 0, f"expected fail-closed refusal for {bad.name}")

    print(json.dumps({"ok": True, "formats": ["odt", "odp", "rtf"], "negative_controls": 2}, sort_keys=True))


if __name__ == "__main__":
    main()
