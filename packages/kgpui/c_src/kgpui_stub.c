#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint8_t *data;
    int64_t len;
} kgpui_bytes;

typedef struct {
    int64_t *data;
    int64_t len;
} kgpui_i64s;

typedef struct {
    int64_t w;
    int64_t h;
    uint8_t open;
} kgpui_stub_win;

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

uint8_t kgpui_host_write_clipboard(kgpui_bytes data) {
    (void)data;
    return 1;
}

int64_t kgpui_host_window_create(kgpui_bytes title, int64_t w, int64_t h) {
    (void)title;
    if (w < 320 || h < 240 || w > 4096 || h > 4096) return 0;
    kgpui_stub_win *sw = (kgpui_stub_win *)calloc(1, sizeof(kgpui_stub_win));
    if (!sw) return 0;
    sw->w = w;
    sw->h = h;
    sw->open = 1;
    return (int64_t)(uintptr_t)sw;
}

uint8_t kgpui_host_window_is_open(int64_t handle) {
    if (handle == 0) return 0;
    kgpui_stub_win *sw = (kgpui_stub_win *)(uintptr_t)handle;
    return sw->open;
}

uint8_t kgpui_host_window_present(int64_t handle, int64_t w, int64_t h, kgpui_bytes rgba) {
    if (handle == 0 || !rgba.data || rgba.len < w * h * 4) return 0;
    kgpui_stub_win *sw = (kgpui_stub_win *)(uintptr_t)handle;
    if (!sw->open) return 0;
    sw->w = w;
    sw->h = h;
    return 1;
}

int64_t kgpui_host_window_poll_event(int64_t handle, kgpui_i64s out_meta, kgpui_bytes out_key, kgpui_bytes out_text) {
    (void)out_meta; (void)out_key; (void)out_text;
    if (handle == 0) return -1;
    kgpui_stub_win *sw = (kgpui_stub_win *)(uintptr_t)handle;
    return sw->open ? 0 : -1;
}

uint8_t kgpui_host_window_close(int64_t handle) {
    if (handle == 0) return 0;
    kgpui_stub_win *sw = (kgpui_stub_win *)(uintptr_t)handle;
    sw->open = 0;
    free(sw);
    return 1;
}

uint8_t kgpui_host_open_window(kgpui_bytes title, int64_t w, int64_t h, kgpui_bytes rgba, int64_t max_frames) {
    (void)title; (void)w; (void)h; (void)rgba; (void)max_frames;
    return 1;
}

int64_t kgpui_host_open_file_dialog(kgpui_bytes out_path) {
    (void)out_path;
    return 0;
}

int64_t kgpui_host_save_file_dialog(kgpui_bytes suggested, kgpui_bytes out_path) {
    (void)suggested; (void)out_path;
    return 0;
}
