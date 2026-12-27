#ifndef KOFFICE_H
#define KOFFICE_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Preview ABI 1. Call on the k_init thread only, without reentry.
 * All buffers are caller-owned. Inputs are borrowed for the current call.
 * A zero-capacity output queries the required byte count. Short outputs
 * remain untouched. Text is UTF-8 without NUL termination. */
#pragma pack(push, 1)
typedef struct { uint8_t *data; int64_t len; } ko_bytes;
#pragma pack(pop)

enum ko_status {
    KO_OK = 0, KO_INVALID_HANDLE = -1, KO_INVALID_ARGUMENT = -2,
    KO_INVALID_FILE = -3, KO_READ_ONLY = -4, KO_STALE = -5,
    KO_DIRTY = -6, KO_LIMIT = -7, KO_REJECTED = -8, KO_NO_HISTORY = -9,
    KO_NO_EXPORT = -10, KO_BUSY = -11, KO_NEED_APPROVAL = -12,
    KO_EXPIRED = -13, KO_RENDER_FAILED = -14, KO_COMMIT_UNKNOWN = -15
};

void k_init(int argc, char **argv);
void k_exit(void);

int64_t ko_v1_runtime_create(void);
int64_t ko_v1_runtime_destroy(int64_t rt);
int64_t ko_v1_runtime_capabilities(int64_t rt, ko_bytes out);
int64_t ko_v1_runtime_fonts(int64_t rt, ko_bytes path);

int64_t ko_v1_error_message(int64_t status, ko_bytes out);

int64_t ko_v1_event_poll(int64_t rt, ko_bytes out);

int64_t ko_v1_session_open(int64_t rt, ko_bytes kind, ko_bytes data, int64_t readonly);
int64_t ko_v1_session_create(int64_t rt, ko_bytes kind);
int64_t ko_v1_session_close(int64_t id, int64_t discard);
int64_t ko_v1_session_readonly(int64_t id, int64_t readonly);
int64_t ko_v1_session_revision(int64_t id);
int64_t ko_v1_session_snapshot(int64_t id, ko_bytes out);
int64_t ko_v1_session_inspect(int64_t id, ko_bytes out);
int64_t ko_v1_session_query(int64_t id, ko_bytes term, ko_bytes out);
int64_t ko_v1_session_execute(int64_t id, int64_t expected, ko_bytes command);
int64_t ko_v1_session_apply_batch(int64_t id, int64_t expected, ko_bytes batch);
int64_t ko_v1_session_undo(int64_t id, int64_t expected);
int64_t ko_v1_session_redo(int64_t id, int64_t expected);
int64_t ko_v1_session_export(int64_t id, int64_t expected, ko_bytes out);
int64_t ko_v1_session_acknowledge_save(int64_t id, int64_t expected);

/* Bind an authenticated tenant/document and reviewer. Legacy ai_decide
 * cannot authorize a bound proposal. Pass the reviewDigest from ai_preview
 * only after authenticating the OA response and rechecking permissions. */
int64_t ko_v1_session_bind_review(int64_t id, ko_bytes tenant, ko_bytes document, ko_bytes reviewer);
int64_t ko_v1_ai_review_decide(int64_t id, int64_t proposal, ko_bytes reviewer, ko_bytes digest, int64_t approve);

int64_t ko_v1_ai_propose(int64_t id, int64_t expected, ko_bytes actor, ko_bytes batch, int64_t ttl_ms);
int64_t ko_v1_ai_preview(int64_t id, int64_t proposal, ko_bytes out);
int64_t ko_v1_ai_preview_bytes(int64_t id, int64_t proposal, ko_bytes out);
int64_t ko_v1_ai_decide(int64_t id, int64_t proposal, int64_t approve);
int64_t ko_v1_ai_apply(int64_t id, int64_t proposal);

/* Synchronous, one live room per runtime. The process credential must
 * belong to actor. Empty host + CA permit loopback only. room_open_review
 * returns a session for one proposal at expected, closed by session_close.
 * A successful room_apply returns the new authoritative room revision. */
int64_t ko_v1_room_connect(int64_t rt, ko_bytes kind, ko_bytes seed, int64_t port, ko_bytes actor, ko_bytes host, ko_bytes ca_file);
int64_t ko_v1_room_pull(int64_t handle);
int64_t ko_v1_room_submit(int64_t handle, int64_t expected, ko_bytes operation_id, ko_bytes command);
int64_t ko_v1_room_export(int64_t handle, int64_t expected, ko_bytes out);
int64_t ko_v1_room_open_review(int64_t handle, int64_t expected, ko_bytes tenant, ko_bytes reviewer);
int64_t ko_v1_room_apply(int64_t handle, int64_t session, int64_t proposal);
int64_t ko_v1_room_close(int64_t handle);

int64_t ko_v1_editor_create(int64_t session, int64_t viewer);
int64_t ko_v1_editor_attach(int64_t id, int64_t width, int64_t height);
int64_t ko_v1_editor_configure(int64_t id, int64_t dark, int64_t english, int64_t compact);
int64_t ko_v1_editor_set_session(int64_t id, int64_t session);
int64_t ko_v1_editor_dispatch(int64_t id, int64_t session, int64_t expected, ko_bytes command);
int64_t ko_v1_editor_resize(int64_t id, int64_t width, int64_t height);
int64_t ko_v1_editor_render(int64_t id, ko_bytes out);
int64_t ko_v1_editor_detach(int64_t id);
int64_t ko_v1_editor_destroy(int64_t id);

#ifdef __cplusplus
}
#endif
#endif
