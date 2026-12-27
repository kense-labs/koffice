/* External test consumer. Link only to the installed header and shared library. */
#include "koffice.h"
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "%s:%d %s\n", __FILE__, __LINE__, #x); exit(1); } } while (0)
#define EMPTY ((ko_bytes){NULL,0})
#define BYTES(s) ((ko_bytes){(uint8_t *)(s),(int64_t)strlen(s)})

static ko_bytes buffer(int64_t n) {
    CHECK(n >= 0 && n < 67108865);
    ko_bytes b = {calloc((size_t)n + 1, 1), n};
    CHECK(b.data);
    return b;
}

static ko_bytes load(const char *name) {
    FILE *f = fopen(name, "rb");
    CHECK(f && !fseek(f,0,SEEK_END));
    ko_bytes b = buffer(ftell(f));
    rewind(f);
    CHECK(fread(b.data,1,(size_t)b.len,f) == (size_t)b.len && !fclose(f));
    return b;
}

static void equal(int64_t id, int64_t revision, ko_bytes expected) {
    ko_bytes b = buffer(ko_v1_session_export(id,revision,EMPTY));
    CHECK(b.len == expected.len && ko_v1_session_export(id,revision,b) == b.len);
    CHECK(!memcmp(b.data, expected.data, (size_t)b.len));
    free(b.data);
}

static int64_t step(int64_t doc, ko_bytes command, ko_bytes batch, ko_bytes actor, int test_ai) {
    if (!test_ai) return ko_v1_session_execute(doc,0,command);
    int64_t p = ko_v1_ai_propose(doc,0,actor,batch,60000);
    CHECK(p > 0 && ko_v1_ai_apply(doc,p) == KO_NEED_APPROVAL);
    CHECK(ko_v1_ai_decide(doc,p,0) == KO_OK && ko_v1_ai_apply(doc,p) == KO_STALE);
    p = ko_v1_ai_propose(doc,0,actor,batch,60000);
    CHECK(p > 0 && ko_v1_ai_decide(doc,p,1) == KO_OK);
    CHECK(ko_v1_session_readonly(doc,1) == KO_OK && ko_v1_ai_apply(doc,p) == KO_READ_ONLY);
    CHECK(ko_v1_session_readonly(doc,0) == KO_OK && ko_v1_ai_apply(doc,p) == KO_STALE);
    p = ko_v1_ai_propose(doc,0,actor,batch,60000);
    ko_bytes preview = buffer(ko_v1_ai_preview(doc,p,EMPTY));
    CHECK(ko_v1_ai_preview(doc,p,preview) == preview.len);
    CHECK(strstr((char *)preview.data,(char *)batch.data));
    free(preview.data);
    ko_bytes proposed = buffer(ko_v1_ai_preview_bytes(doc,p,EMPTY));
    CHECK(ko_v1_ai_preview_bytes(doc,p,proposed) == proposed.len);
    CHECK(ko_v1_session_revision(doc) == 0 && ko_v1_ai_decide(doc,p,1) == 0);
    int64_t status = ko_v1_ai_apply(doc,p);
    CHECK(ko_v1_ai_apply(doc,p) == KO_STALE);
    equal(doc,status,proposed);
    free(proposed.data);
    return status;
}

static void exercise(int argc, char **argv) {
    CHECK(argc == 8);
    const ko_bytes kind = BYTES(argv[1]), input = load(argv[2]), command = BYTES(argv[4]);
    int64_t rt = ko_v1_runtime_create();
    CHECK(rt > 0 && ko_v1_runtime_create() == KO_BUSY);
    CHECK(ko_v1_runtime_capabilities(rt,EMPTY) > 0);
    int64_t doc = ko_v1_session_open(rt,kind,input,0);
    if (!strcmp(argv[7],"invalid")) {
        CHECK(doc == KO_INVALID_FILE && ko_v1_runtime_destroy(rt) == 0);
        puts("{\"rejected\":true}");
        free(input.data);
        return;
    }
    CHECK(doc > 0 && ko_v1_session_revision(doc) == 0 && ko_v1_runtime_destroy(rt) == KO_BUSY);
    CHECK(ko_v1_session_open(rt,kind,input,2) == KO_INVALID_ARGUMENT);
    uint8_t guard = 77;
    CHECK(ko_v1_event_poll(rt,(ko_bytes){&guard,1}) > 1 && guard == 77);
    ko_bytes event = buffer(ko_v1_event_poll(rt,EMPTY));
    CHECK(ko_v1_event_poll(rt,event) == event.len && strstr((char *)event.data,"Opened"));
    free(event.data);
    CHECK(ko_v1_event_poll(rt,EMPTY) == 0);
    CHECK(ko_v1_session_export(doc,0,(ko_bytes){&guard,1}) == input.len && guard == 77);
    CHECK(ko_v1_session_acknowledge_save(doc,0) == KO_NO_EXPORT);
    char batch[4096], bad[4096];
    CHECK(command.len < 2048);
    snprintf(batch,sizeof batch,"[%s]",argv[4]);
    snprintf(bad,sizeof bad,"[%s,{\"action\":\"save\"}]",argv[4]);
    CHECK(ko_v1_session_apply_batch(doc,0,BYTES(bad)) == KO_REJECTED);
    equal(doc,0,input);
    int64_t editor = ko_v1_editor_create(doc,0);
    CHECK(editor > 0 && ko_v1_editor_attach(editor,960,640) == 0);
    CHECK(ko_v1_editor_resize(editor,800,600) == 0 && ko_v1_editor_resize(editor,0,600) == KO_INVALID_ARGUMENT);
    CHECK(ko_v1_editor_configure(editor,0,0,0) == 0 && ko_v1_editor_set_session(editor,doc) == 0);
    CHECK(ko_v1_session_close(doc,1) == KO_BUSY);
    int64_t other = ko_v1_session_open(rt,kind,input,0);
    CHECK(other > 0 && ko_v1_editor_set_session(editor,other) == 0);
    CHECK(ko_v1_editor_dispatch(editor,doc,0,command) == KO_STALE);
    CHECK(ko_v1_session_revision(other) == 0 && ko_v1_editor_set_session(editor,doc) == 0);
    CHECK(ko_v1_session_close(other,0) == 0);
    int ui = !strcmp(argv[7],"embed");
    if (ui) {
        CHECK(ko_v1_runtime_fonts(rt,BYTES(argv[6])) == 0);
        CHECK(ko_v1_editor_dispatch(editor,doc,0,command) == 1);
        ko_bytes frame = buffer(ko_v1_editor_render(editor,EMPTY));
        CHECK(frame.len == 800*600*4 && ko_v1_editor_render(editor,frame) == frame.len);
        int diverse = 0;
        for (int i=4;i<frame.len;i+=4) {
            if (frame.data[i+3] && memcmp(frame.data,frame.data+i,3)) diverse++;
        }
        CHECK(diverse > 10000);
        free(frame.data);
    } else {
        CHECK(step(doc,command,BYTES(batch),BYTES("assistant"),!strcmp(argv[7],"ai")) == 1);
    }
    CHECK(ko_v1_editor_detach(editor) == 0 && ko_v1_editor_destroy(editor) == 0);
    CHECK(ko_v1_editor_dispatch(editor,doc,1,command) == KO_INVALID_HANDLE);
    CHECK(ko_v1_session_close(doc,0) == KO_DIRTY && ko_v1_session_acknowledge_save(doc,0) == KO_STALE);
    CHECK(ko_v1_session_execute(doc,0,command) == KO_STALE);
    CHECK(ko_v1_session_undo(doc,1) == 2);
    equal(doc,2,input);
    CHECK(ko_v1_session_redo(doc,2) == 3 && ko_v1_session_acknowledge_save(doc,3) == KO_NO_EXPORT);
    ko_bytes saved = buffer(ko_v1_session_export(doc,3,EMPTY));
    CHECK(ko_v1_session_export(doc,3,saved) == saved.len);
    CHECK(input.len != saved.len || memcmp(input.data,saved.data,(size_t)input.len));
    FILE *out = fopen(argv[3],"wb");
    CHECK(out && fwrite(saved.data,1,(size_t)saved.len,out) == (size_t)saved.len && !fclose(out));
    CHECK(ko_v1_session_acknowledge_save(doc,3) == 0 && ko_v1_session_close(doc,0) == 0);
    ko_bytes disk = load(argv[3]);
    int64_t reopened = ko_v1_session_open(rt,kind,disk,1);
    CHECK(reopened > doc && ko_v1_session_revision(doc) == KO_INVALID_HANDLE);
    CHECK(ko_v1_session_execute(reopened,0,command) == KO_READ_ONLY);
    CHECK(ko_v1_session_revision(reopened) == 0);
    ko_bytes summary = buffer(ko_v1_session_inspect(reopened,EMPTY));
    CHECK(ko_v1_session_inspect(reopened,summary) == summary.len);
    ko_bytes query = buffer(ko_v1_session_query(reopened,BYTES(argv[5]),EMPTY));
    CHECK(ko_v1_session_query(reopened,BYTES(argv[5]),query) == query.len);
    ko_bytes status = buffer(ko_v1_session_snapshot(reopened,EMPTY));
    CHECK(ko_v1_session_snapshot(reopened,status) == status.len);
    printf("{\"inspect\":%s,\"query\":%s,\"snapshot\":%s,\"revision\":%lld,\"rendered\":%s}\n",
           summary.data,query.data,status.data,(long long)ko_v1_session_revision(reopened),ui?"true":"false");
    CHECK(ko_v1_session_close(reopened,0) == 0 && ko_v1_runtime_destroy(rt) == 0);
    free(input.data); free(saved.data); free(disk.data);
    free(query.data); free(summary.data); free(status.data);
}

int main(int argc, char **argv) {
    k_init(argc,argv);
    exercise(argc,argv);
    k_exit();
    k_init(argc,argv);
    int64_t rt = ko_v1_runtime_create();
    CHECK(rt > 0 && ko_v1_error_message(KO_STALE,EMPTY) > 0);
    int64_t doc = ko_v1_session_create(rt,BYTES("md"));
    CHECK(doc > 0 && ko_v1_session_close(doc,1) == KO_OK && ko_v1_runtime_destroy(rt) == KO_OK);
    k_exit();
    return 0;
}
