/* A headless host. All allocations and the decision to approve belong to it. */
#include "koffice.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static ko_bytes text(const char *s) {
    return (ko_bytes){(uint8_t *)s, (int64_t)strlen(s)};
}

static int demo(void) {
    const int64_t rt = ko_v1_runtime_create();
    const int64_t doc = ko_v1_session_open(rt, text("md"), text("# Notes\n"), 0);
    if (rt < 1 || doc < 1) return 1;
    const ko_bytes batch = text("[{\"action\":\"type_text\",\"text\":\"Reviewed\"}]");
    const int64_t proposal = ko_v1_ai_propose(doc, 0, text("local-assistant"), batch, 60000);
    uint8_t preview[2048];
    int64_t n = ko_v1_ai_preview(doc, proposal, (ko_bytes){preview, sizeof preview});
    if (n <= 0 || n > (int64_t)sizeof preview) return 2;
    fwrite(preview, 1, (size_t)n, stdout);
    puts("\nApprove this change? [y/N]");
    fflush(stdout);
    int approved = getchar() == 'y';
    if (ko_v1_ai_decide(doc, proposal, approved) != KO_OK) return 3;
    if (approved) {
        const int64_t version = ko_v1_ai_apply(doc, proposal);
        if (version < 1) return 4;
        n = ko_v1_session_export(doc, version, (ko_bytes){0});
        if (n <= 0) return 5;
        uint8_t *data = malloc((size_t)n);
        if (!data || ko_v1_session_export(doc, version, (ko_bytes){data, n}) != n) {
            free(data);
            return 6;
        }
        fwrite(data, 1, (size_t)n, stdout);
        free(data);
    }
    /* This demo prints a copy and deliberately discards the in-memory draft. */
    if (ko_v1_session_close(doc, approved) != KO_OK) return 7;
    return ko_v1_runtime_destroy(rt) == KO_OK ? 0 : 8;
}

int main(int argc, char **argv) {
    k_init(argc, argv);
    int result = demo();
    k_exit();
    return result;
}
