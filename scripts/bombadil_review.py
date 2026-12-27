"""Assigned review through the SDK C ABI, with independent OOXML checks."""
import hashlib
import json
from pathlib import Path
import re
import tempfile
import xml.etree.ElementTree as ET
from zipfile import ZipFile

from generate_fixtures import make_docx, make_xlsx
from sdk_build import check
from sdk_walk import Library
from toolchain import sha256_file


def encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()


def verify_xml(path, kind, value):
    with ZipFile(path) as archive:
        if kind == "contract":
            tree = ET.fromstring(archive.read("word/document.xml"))
            paragraphs = ["".join(t.text or "" for t in p.iterfind(".//{*}t"))
                          for p in tree.iterfind(".//{*}p")]
            check(paragraphs == [f"合同 {value}", f"合同金额 {125 + value} 元，已核准 <甲&乙>。", "附件不变"],
                  f"Unexpected contract paragraphs: {paragraphs}")
            return {"clause": paragraphs[1]}
        tree = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
        cells = {c.get("r"): c for c in tree.iterfind(".//{*}c")}
        check(len(cells) == len(tree.findall(".//{*}c")) == 3 and
              all(cells[key].get("t", "n") == "n" for key in ("A1", "B1")), "Cell type or count changed")
        amount = cells["A1"].findtext("{*}v")
        formula = cells["B1"].findtext("{*}f")
        total = cells["B1"].findtext("{*}v")
        check(amount == str(125 + value) and formula == "A1*3" and total == str((125 + value) * 3)
              and "".join(cells["C1"].itertext()) == f"报表-{value}", "Number, formula, cache or label changed")
        return {"amount": int(amount), "formula": formula, "total": int(total)}


class AssignedReview:
    def __init__(self, work):
        self.work = work
        self.lib = Library()

    def close(self):
        try:
            check(self.lib.call("runtime_destroy", self.lib.runtime) == 0, "Review session leaked")
        finally:
            self.lib.lib.k_exit()

    def actions(self):
        return ["ai.contract", "ai.report"]

    def step(self, name, value):
        kind = name.split(".")[1]
        ext = "docx" if kind == "contract" else "xlsx"
        with tempfile.TemporaryDirectory(dir=self.work) as tmp:
            path = Path(tmp) / f"source.{ext}"
            output = Path(tmp) / f"reviewed.{ext}"
            if kind == "contract":
                make_docx(path, [f"合同 {value}", "合同金额 待定。", "附件不变"])
                marker = f"{125 + value} 元，已核准 <甲&乙>"
                ops = [dict(action="replace_text", find="待定", text=marker)]
            else:
                marker = f"报表-{value}"
                make_xlsx(path, [[0, 0, marker]])
                ops = [dict(action="set_number", row=0, col=0, number=str(125 + value)),
                       dict(action="set_formula", row=0, col=1, formula="=A1*3")]
            source = path.read_bytes()
            call, read = self.lib.call, self.lib.read
            doc = call("session_open", self.lib.runtime, ext.encode(), source, 0)
            check(doc > 0, "Review input rejected")
            try:
                result = self.approve(doc, kind, value, ops, source)
                saved = read("session_export", doc, 1)
                check(hashlib.sha256(saved).hexdigest() == result["preview_sha256"], "Preview differs from export")
                output.write_bytes(saved)
                check(output.read_bytes() == saved and path.read_bytes() == source, "Host persisted wrong bytes")
                result.update(verify_xml(output, kind, value))
                check(call("session_acknowledge_save", doc, 1) == 0, "Save receipt rejected")
            finally:
                check(call("session_close", doc, 1) == 0, "Review close failed")
            copy = call("session_open", self.lib.runtime, ext.encode(), output.read_bytes(), 1)
            check(copy > 0 and copy != doc, "Missing independent read-only session")
            try:
                snapshot = json.loads(read("session_snapshot", copy))
                found = json.loads(read("session_query", copy, marker.encode()))
                check(snapshot["kind"] == ext and snapshot["readOnly"] and not snapshot["dirty"]
                      and snapshot["revision"] == snapshot["proposal"] == 0 and found["matches"] == 1,
                      "Saved review did not reopen cleanly")
            finally:
                check(call("session_close", copy, 0) == 0, "Read-only close failed")
            return dict(result, kind=kind, value=value, mode="ai", rendered=False,
                        dirty=snapshot["dirty"], readOnly=snapshot["readOnly"], revision=snapshot["revision"],
                        matches=found["matches"], before_sha256=sha256_file(path), after_sha256=sha256_file(output))

    def approve(self, doc, kind, value, ops, source):
        call, read = self.lib.call, self.lib.read
        tenant, document = f"org-{value % 2}", f"{kind}-{value}"
        actor, reviewer = f"assistant-{value}", f"reviewer-{value}"
        check(call("session_bind_review", doc, tenant.encode(), document.encode(), reviewer.encode()) == 0,
              "Review binding failed")
        if kind == "contract":
            ambiguous = encode([dict(ops[0], find="合同")])
            check(call("ai_propose", doc, 0, actor.encode(), ambiguous, 60000) == -8,
                  "Ambiguous contract replacement was accepted")
        proposal = call("ai_propose", doc, 0, actor.encode(), encode(ops), 60000)
        check(proposal > 0, f"Cannot stage {kind}: {proposal}")
        info = json.loads(read("ai_preview", doc, proposal))
        digest = info["reviewDigest"].encode()
        check(info["tenant"] == tenant and info["document"] == document and info["session"] == doc
              and info["actor"] == actor and info["reviewer"] == reviewer and info["id"] == proposal
              and info["baseRevision"] == 0 and not info["approved"] and info["operations"] == ops
              and re.fullmatch(b"[0-9a-f]{64}", digest), "Unbound review")
        preview = read("ai_preview_bytes", doc, proposal)
        legacy = call("ai_decide", doc, proposal, 1)
        wrong = call("ai_review_decide", doc, proposal, actor.encode(), digest, 1)
        changed = (b"0" if digest[0] != 48 else b"1") + digest[1:]
        tampered = call("ai_review_decide", doc, proposal, reviewer.encode(), changed, 1)
        blocked = call("ai_apply", doc, proposal)
        check(legacy == wrong == tampered == -8 and blocked == -12 and read("session_export", doc, 0) == source,
              "Invalid approval changed the document")
        check(call("ai_review_decide", doc, proposal, reviewer.encode(), digest, 1) == 0, "Reviewer refused")
        approved = json.loads(read("ai_preview", doc, proposal))
        check(approved == dict(info, approved=True), "Approval changed its binding or payload")
        revision = call("ai_apply", doc, proposal)
        replay = call("ai_apply", doc, proposal)
        check(revision == 1 and replay == -5 and preview == read("session_export", doc, revision),
              "Approved bytes or single-use decision violated")
        return dict(tenant=info["tenant"], document=info["document"], actor=info["actor"], reviewer=info["reviewer"],
                    legacy=legacy, wrongReviewer=wrong, changedDigest=tampered, blocked=blocked, replay=replay,
                    approved=approved["approved"], applied=revision, preview_sha256=hashlib.sha256(preview).hexdigest())
