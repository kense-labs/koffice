#include <stdint.h>
#include <string.h>

typedef struct {
    uint8_t *data;
    int64_t len;
} kgpui_bytes;

int64_t kgpui_host_probe_gpu(int64_t w, int64_t h, kgpui_bytes out_name) {
    if (w < 1 || h < 1) return 0;
    const char *name = "software-headless";
    int64_t n = (int64_t)strlen(name);
    if (out_name.data && out_name.len > 0) {
        int64_t c = n < out_name.len ? n : out_name.len;
        memcpy(out_name.data, name, (size_t)c);
        return c;
    }
    return n;
}

int64_t kgpui_host_read_clipboard(kgpui_bytes out_buf) {
    (void)out_buf;
    return 0;
}

uint8_t kgpui_host_open_window(kgpui_bytes title, int64_t w, int64_t h, kgpui_bytes rgba, int64_t max_frames) {
    (void)title; (void)w; (void)h; (void)rgba; (void)max_frames;
    return 1;
}
