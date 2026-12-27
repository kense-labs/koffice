#include "koffice.h"

int main(int argc, char **argv) {
    k_init(argc, argv);
    ko_bytes empty = {0};
    ko_bytes kind = {(uint8_t *)"md", 2};
    int64_t rt = ko_v1_runtime_create();
    if (rt <= 0 || ko_v1_runtime_capabilities(rt, empty) <= 0) return 1;
    int64_t doc = ko_v1_session_create(rt, kind);
    if (doc <= 0 || ko_v1_session_revision(doc) != 0) return 2;
    if (ko_v1_session_close(doc, 1) != KO_OK || ko_v1_room_pull(0) != KO_INVALID_HANDLE) return 3;
    if (ko_v1_runtime_destroy(rt) != KO_OK) return 4;
    k_exit();
    return 0;
}
