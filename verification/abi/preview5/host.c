#include "koffice.h"

int main(int argc, char **argv) {
    ko_bytes empty = {0};
    k_init(argc, argv);
    int64_t rt = ko_v1_runtime_create();
    if (rt <= 0 || ko_v1_runtime_capabilities(rt, empty) <= 0) return 1;
    if (ko_v1_room_prepare(0, 0, empty, empty, empty) != KO_INVALID_HANDLE ||
        ko_v1_room_resume(0, empty) != KO_INVALID_HANDLE ||
        ko_v1_room_draft_copy(0, empty, empty) != KO_INVALID_HANDLE) return 2;
    if (ko_v1_runtime_destroy(rt) != KO_OK) return 3;
    k_exit();
    return 0;
}
