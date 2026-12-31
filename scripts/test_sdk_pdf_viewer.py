"""Verify PDF controls and read-only transitions against the actual SDK shared library."""
import argparse
import ctypes
import json
from pathlib import Path

from sdk_build import SDK, check
from sdk_walk import Library, Slice
from test_pdf_desktop import fixture, inspect
from pdf_save_labels import save_label

INVALID_FILE, READ_ONLY, STALE, DIRTY, REJECTED, CANCELLED, STORAGE_CONFLICT = -3, -4, -5, -6, -8, -16, -17


def check_save_retry(sdk, data, rotate, refusal):
    """Retain rotation across a failed conditional write, then retry and reopen."""
    call, read = sdk.call, sdk.read
    doc = call("session_open", sdk.runtime, b"pdf", data, 0)
    check(doc > 0 and call("storage_bind", doc, b"original") == 0, "bind PDF host")
    check(call("session_execute", doc, 0, rotate) == 1, "rotate for host write")
    ticket = call("storage_begin", doc, 1, b"original")
    check(ticket > 0, "begin PDF save")
    draft = read("storage_export", doc, ticket)
    check(inspect(draft) == [(420, 90, ["Page 1"]), (421, 90, ["Page 2"]), (422, 180, ["Page 3"])],
          "unexpected PDF draft")
    check(call("storage_finish", doc, ticket, refusal, b"") == refusal and
          call("storage_finish", doc, ticket, 0, b"late") == STALE and
          read("storage_version", doc) == b"original" and call("session_close", doc, 0) == DIRTY,
          "failed write incorrectly acknowledged")
    check(save_label(sdk, doc, True, 375) == "Save failed", "narrow failure label")
    failed = [save_label(sdk, doc), save_label(sdk, doc, False, 640)]
    check(failed == ["Save failed", "保存失败"], f"Failed PDF save not shown: {failed}")
    check(call("session_undo", doc, 1) == 2 and read("session_export", doc, 2) == data and
          call("session_redo", doc, 2) == 3, "failed write changed history")
    retry = call("storage_begin", doc, 3, b"original")
    check(retry > 0 and retry != ticket, "retry reused PDF ticket")
    check(save_label(sdk, doc) == "Save", "Retry retained stale feedback")
    saved = read("storage_export", doc, retry)
    check(saved == draft and call("storage_finish", doc, retry, 0, b"saved") == 0 and
          read("storage_version", doc) == b"saved",
          "retry failed to commit the original draft")
    check(save_label(sdk, doc, True, 320) == "Saved", "narrow retry label")
    accepted = [save_label(sdk, doc), save_label(sdk, doc, False, 640)]
    check(accepted == ["Saved", "已保存"], f"Successful PDF retry not shown: {accepted}")
    check(call("session_close", doc, 0) == 0, "Close saved PDF")
    reopened = call("session_open", sdk.runtime, b"pdf", saved, 0)
    check(reopened > 0 and read("session_export", reopened, 0) == draft and
          save_label(sdk, reopened) == "Save" and call("session_close", reopened, 0) == 0, "reopen saved PDF")
    return failed + accepted


def check_navigation(sdk, doc, locked, editor, viewer, restricted, render):
    call, read = sdk.call, sdk.read

    transitions = []

    def drain():
        events = []
        while call("event_poll", sdk.runtime, Slice(None, 0)) > 0:
            events.append(json.loads(read("event_poll", sdk.runtime)))
        return events

    def page(handle, session, index):
        selection = json.loads(read("editor_selection", handle))
        check(selection == dict(editor=handle, session=session, revision=0, pageIndex=index, pageCount=3),
              f"incorrect view-local page: {selection}")

    def click(handle, session, x, y, index, changed=True):
        check(call("editor_pointer", handle, session, 0, x, y, 0) == 0, "page input rejected")
        page(handle, session, index)
        events = drain()
        if not changed:
            check(not events, f"unexpected event at page boundary: {events}")
            return
        check(len(events) == 1, f"wrong event count: {events}")
        event = events[0]
        transitions.append(event["pageIndex"])
        check(event["type"] == "PageChanged" and event["editor"] == handle and event["session"] == session
              and event["revision"] == 0 and event["dirty"] is False and event["pageIndex"] == index
              and event["pageCount"] == 3 and "sheet" not in event, f"wrong PDF event: {event}")

    snapshots = [read("session_snapshot", s) for s in (doc, locked)]
    initial = render(editor, 1280)
    drain()
    for handle, session in ((viewer, doc), (restricted, locked)):
        for width in (640, 899, 900, 1280):
            check(call("editor_resize", handle, width, 400) == 0, "resize PDF")
            back, forward = (width-120, width-14) if width < 900 else (width-336, width-234)
            page(handle, session, 0)
            first = render(handle, width)
            for x, y, extend in ((-1, 18, 0), (width, 18, 0), (forward, 35, 0), (forward, 18, 1),
                                 (10, 18, 0), (width-1, 399, 0)):
                check(call("editor_pointer", handle, session, 0, x, y, extend) == -2, "invalid navigation")
            check(call("editor_pointer", handle, session, 1, forward, 18, 0) == STALE and not drain(),
                  "stale input changed the view")
            click(handle, session, back, 18, 0, False)
            click(handle, session, forward, 18, 1)
            check(first[width*40*4:] != render(handle, width)[width*40*4:], "page body did not change")
            click(handle, session, forward, 18, 2)
            click(handle, session, forward, 18, 2, False)
            click(handle, session, back, 18, 1)
            click(handle, session, back, 18, 0)
            check(render(handle, width) == first, "first page did not round-trip")
            page(editor, doc, 0)
            check(render(editor, 1280) == initial, "other editor moved")
        check(call("editor_resize", handle, 1280, 800) == 0, "thumbnail view")
        click(handle, session, 40, 250, 1)
        click(handle, session, 40, 250, 1, False)
        check(call("editor_pointer", handle, session, 0, 20, 230, 0) == -2, "thumbnail gutter accepted")
        click(handle, session, 40, 100, 0)
    click(viewer, doc, 1046, 18, 1)
    check(call("editor_set_session", viewer, locked) == 0, "switch PDF")
    page(viewer, locked, 0)
    check(call("editor_pointer", viewer, doc, 0, 1046, 18, 0) == STALE and not drain(), "old tab input accepted")
    check(call("editor_set_session", viewer, doc) == 0, "restore PDF")
    check(snapshots == [read("session_snapshot", s) for s in (doc, locked)], "navigation changed history")
    return transitions


def check_page_review(sdk, data):
    """Capture the target at proposal time, then change pages during assigned review."""
    call, read = sdk.call, sdk.read
    doc = call("session_open", sdk.runtime, b"pdf", data, 0)
    reviewer = b"contract-reviewer"
    check(doc > 0 and call("session_bind_review", doc, b"org", b"contract", reviewer) == 0, "bind review")
    view = call("editor_create", doc, 0)
    check(view > 0 and call("editor_attach", view, 1280, 400) == 0, "attach review editor")

    def next_page(index):
        check(call("editor_pointer", view, doc, 0, 1046, 18, 0) == 0, "review navigation")
        target = json.loads(read("editor_selection", view))
        check(target == dict(editor=view, session=doc, revision=0, pageIndex=index, pageCount=3), target)
        return target

    target = next_page(1)
    command = dict(action="rotate_pdf", page=target["pageIndex"], delta=90)
    proposal = call("ai_propose", doc, target["revision"], b"assistant", json.dumps([command]).encode(), 60000)
    check(proposal > 0, "propose rotation")
    review = json.loads(read("ai_preview", doc, proposal))
    preview = read("ai_preview_bytes", doc, proposal)
    expected = [(420, 0, ["Page 1"]), (421, 180, ["Page 2"]), (422, 180, ["Page 3"])]
    check(review["operations"] == [command] and review["reviewer"] == reviewer.decode()
          and review["baseRevision"] == 0 and not review["approved"] and inspect(preview) == expected,
          "review targeted the wrong page")
    current = next_page(2)
    digest = review["reviewDigest"].encode()
    check(call("ai_review_decide", doc, proposal, b"assistant", digest, 1) == REJECTED
          and call("ai_apply", doc, proposal) == -12 and read("session_export", doc, 0) == data
          and json.loads(read("ai_preview", doc, proposal)) == review, "navigation or self-approval changed proposal")
    check(call("ai_review_decide", doc, proposal, reviewer, digest, 1) == 0
          and call("ai_apply", doc, proposal) == 1 and call("ai_apply", doc, proposal) == STALE,
          "approval must apply exactly once")
    saved = read("session_export", doc, 1)
    check(saved == preview and inspect(saved) == expected
          and json.loads(read("editor_selection", view)) == dict(current, revision=1),
          "approval moved the view or rotated the wrong page")
    check(call("session_undo", doc, 1) == 2 and read("session_export", doc, 2) == data
          and call("session_redo", doc, 2) == 3 and read("session_export", doc, 3) == saved,
          "reviewed rotation history")
    check(call("editor_detach", view) == 0 and call("editor_destroy", view) == 0
          and call("session_close", doc, 1) == 0, "review cleanup")
    reopened = call("session_open", sdk.runtime, b"pdf", saved, 1)
    check(reopened > 0 and inspect(read("session_export", reopened, 0)) == expected
          and call("session_close", reopened, 0) == 0, "reopen reviewed PDF")
    return dict(target=target["pageIndex"], viewed=current["pageIndex"], rotations=[p[1] for p in inspect(saved)])


def run(root):
    sdk = Library(root)
    call, read = sdk.call, sdk.read
    data = fixture()
    rotate = b'{"action":"rotate_pdf","page":0,"delta":90}'

    def render(editor, width):
        length = width * 400 * 4
        buf = ctypes.create_string_buffer(length)
        n = call("editor_render", editor, Slice(ctypes.addressof(buf), length))
        check(n == length, f"Unexpected frame size {n}")
        return buf.raw

    try:
        check(call("runtime_fonts", sdk.runtime, bytes(root / "assets/fonts")) == 0, "load fonts")
        check(call("session_open", sdk.runtime, b"pdf", data[:16], 0) == INVALID_FILE,
              "truncated PDF opened")
        labels = [check_save_retry(sdk, data, rotate, refusal) for refusal in (REJECTED, CANCELLED, STORAGE_CONFLICT)]
        page_review = check_page_review(sdk, data)
        doc, locked = [call("session_open", sdk.runtime, b"pdf", data, flag) for flag in (0, 1)]
        check(min(doc, locked) > 0, "open PDF sessions")
        editor, viewer, restricted = [call("editor_create", s, flag) for s, flag in
                                      ((doc, 0), (doc, 1), (locked, 0))]
        views = editor, viewer, restricted
        for handle in views:
            check(handle > 0 and call("editor_attach", handle, 640, 400) == 0, "attach PDF view")

        text = call("session_open", sdk.runtime, b"md", b"# Plain", 0)
        check(text > 0, "non-PDF session")
        check(call("editor_resize", viewer, 319, 400) == -2, "accepted invalid PDF width")
        for width in (320, 375, 480, 481, 639):
            check(call("editor_resize", viewer, width, 400) == 0 and render(viewer, width), "narrow PDF")
            check(call("editor_pointer", viewer, doc, 0, 44, 20, 0) == 0, "next page")
            before = read("editor_selection", viewer)
            check(json.loads(before)["pageIndex"] == 1, "narrow viewer page")
            check(call("editor_set_session", viewer, text) == -2 and read("editor_selection", viewer) == before,
                  "incompatible switch changed session or page")
            check(call("editor_pointer", viewer, doc, 0, 43, 20, 0) == 0
                  and json.loads(read("editor_selection", viewer))["pageIndex"] == 0, "previous page")
        check(call("editor_resize", viewer, 640, 400) == 0 and call("editor_set_session", viewer, text) == 0
              and call("editor_resize", viewer, 639, 400) == -2 and call("editor_set_session", viewer, doc) == 0
              and call("session_close", text, 0) == 0, "restore full width before switching")
        for width, english, tools_end in ((640, 0, 400), (1280, 1, 558)):
            for handle in views:
                check(call("editor_resize", handle, width, 400) == 0 and
                      call("editor_configure", handle, 0, english, 0) == 0, "change PDF view")
            writable = render(editor, width)
            protected = render(viewer, width)
            check(protected == render(restricted, width), "viewer and read-only frames differ")
            check(protected[40*width*4:] == writable[40*width*4:], "page or thumbnails changed")
            for y in range(39):
                start = y*width*4
                edge = start+tools_end*4
                end = start+width*4
                check(protected[start:edge] == writable[:4]*tools_end, "editing control in PDF viewer")
                check(protected[edge:end] == writable[edge:end], "search or navigation changed")
            check(protected != writable, "writable PDF controls missing")
            check(call("session_readonly", doc, 1) == 0 and render(editor, width) == protected,
                  "permission change did not update existing view")
            check(call("editor_dispatch", editor, doc, 0, rotate) == READ_ONLY, "locked editor wrote")
            check(call("session_readonly", doc, 0) == 0 and render(editor, width) == writable
                  and render(viewer, width) == protected, "restored access changed viewer rights")

        transitions = check_navigation(sdk, doc, locked, editor, viewer, restricted, render)
        check(call("editor_dispatch", viewer, doc, 0, rotate) == READ_ONLY and
              call("editor_dispatch", restricted, locked, 0, rotate) == READ_ONLY, "viewer accepted edit")
        check(read("session_export", locked, 0) == data and
              call("session_acknowledge_save", locked, 0) == READ_ONLY, "read-only export contract")
        check(call("editor_dispatch", editor, doc, 0, rotate) == 1, "restored editor rejected rotation")
        check(call("editor_pointer", viewer, doc, 0, 1046, 18, 0) == STALE,
              "old revision accepted after rotation")
        pages = inspect(read("session_export", doc, 1))
        check(pages == [(420, 90, ["Page 1"]), (421, 90, ["Page 2"]), (422, 180, ["Page 3"])],
              "rotation changed content or annotation ownership")
        for handle in views:
            check(call("editor_detach", handle) == 0 and call("editor_destroy", handle) == 0, "detach PDF view")
        for handle in (doc, locked):
            check(call("session_close", handle, 1) == 0, "close PDF session")
    finally:
        status = call("runtime_destroy", sdk.runtime)
        sdk.lib.k_exit()
    check(status == 0, "destroy SDK runtime")
    return dict(ok=True, widths=[640, 1280], navigationWidths=[640, 899, 900, 1280], pageChanges=transitions,
                pageReview=page_review,
                viewer=True, readonly=True, writableRestored=True, sourceRetry=True, saveRetries=len(labels), saveLabels=labels)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", type=Path, default=SDK)
    print(json.dumps(run(parser.parse_args().sdk.resolve())))
