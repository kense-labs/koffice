// KGPUI host backend for Linux and Windows.
//
// The desktop renderer owns the pixels and input model in K. This bridge
// uses Xlib or Win32 on a display-capable host and retains a deterministic
// in-memory session for CI or shell environments without a display.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#if defined(__linux__)
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/keysym.h>
#endif
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#endif

typedef struct { uint8_t *data; int64_t len; } kgpui_bytes;
typedef struct { int64_t *data; int64_t len; } kgpui_i64s;

enum {
    KGPUI_EVT_MOUSE_MOVE = 1,
    KGPUI_EVT_MOUSE_DOWN = 2,
    KGPUI_EVT_MOUSE_UP = 3,
    KGPUI_EVT_WHEEL = 4,
    KGPUI_EVT_KEY_DOWN = 5,
    KGPUI_EVT_TEXT_INPUT = 6,
    KGPUI_EVT_IME_PREEDIT = 7,
    KGPUI_EVT_IME_COMMIT = 8,
    KGPUI_EVT_IME_CANCEL = 9,
    KGPUI_EVT_RESIZE = 10,
    KGPUI_EVT_RIGHT_CLICK = 12,
};
#define KGPUI_EVENT_QUEUE_CAP 64
#define KGPUI_CLIPBOARD_CAP 65536

typedef struct {
    int64_t kind, x, y, delta_y, mods;
    char key[32];
    int64_t key_len;
    char text[256];
    int64_t text_len;
} kgpui_queued_event;

typedef struct {
    int64_t w, h;
    uint8_t open, reduced_motion;
    uint8_t *pixels;
    int64_t pixel_len;
    kgpui_queued_event queue[KGPUI_EVENT_QUEUE_CAP];
    int64_t qhead, qtail, qcount;
#if defined(__linux__)
    Display *display;
    Window native_window;
    GC gc;
    XImage *image;
    Atom wm_delete;
    int visual_depth;
#endif
#if defined(_WIN32)
    HWND native_window;
    HDC dc;
    BITMAPINFO bitmap_info;
#endif
} kgpui_portable_window;

static uint8_t kgpui_clipboard[KGPUI_CLIPBOARD_CAP];
static int64_t kgpui_clipboard_len;

static void kgpui_enqueue(kgpui_portable_window *win, kgpui_queued_event event) {
    if (!win) return;
    if (win->qcount == KGPUI_EVENT_QUEUE_CAP) {
        win->qhead = (win->qhead + 1) % KGPUI_EVENT_QUEUE_CAP;
        win->qcount--;
    }
    win->queue[win->qtail] = event;
    win->qtail = (win->qtail + 1) % KGPUI_EVENT_QUEUE_CAP;
    win->qcount++;
}

static void kgpui_queue_resize(kgpui_portable_window *win) {
    kgpui_queued_event event;
    memset(&event, 0, sizeof(event));
    event.kind = KGPUI_EVT_RESIZE;
    event.x = win ? win->w : 0;
    event.y = win ? win->h : 0;
    kgpui_enqueue(win, event);
}

#if defined(__linux__)
static void kgpui_linux_destroy_image(kgpui_portable_window *win) {
    if (win && win->image) { XDestroyImage(win->image); win->image = NULL; }
}

static int kgpui_linux_create_window(kgpui_portable_window *win, kgpui_bytes title) {
    if (!win || getenv("KOFFICE_FORCE_PORTABLE") || !getenv("DISPLAY")) return 0;
    Display *display = XOpenDisplay(NULL);
    if (!display) return 0;
    int screen = DefaultScreen(display);
    Window native = XCreateSimpleWindow(display, RootWindow(display, screen), 120, 120,
                                        (unsigned)win->w, (unsigned)win->h, 1,
                                        BlackPixel(display, screen), WhitePixel(display, screen));
    if (!native) { XCloseDisplay(display); return 0; }
    XSelectInput(display, native, ExposureMask | StructureNotifyMask | KeyPressMask |
                 ButtonPressMask | ButtonReleaseMask | PointerMotionMask);
    Atom wm_delete = XInternAtom(display, "WM_DELETE_WINDOW", False);
    XSetWMProtocols(display, native, &wm_delete, 1);
    char name[256] = "KOffice";
    if (title.data && title.len > 0) {
        size_t n = (size_t)title.len < sizeof(name)-1 ? (size_t)title.len : sizeof(name)-1;
        memcpy(name, title.data, n); name[n] = 0;
    }
    XStoreName(display, native, name); XMapRaised(display, native); XFlush(display);
    GC gc = XCreateGC(display, native, 0, NULL);
    if (!gc) {
        XDestroyWindow(display, native);
        XCloseDisplay(display);
        return 0;
    }
    win->display = display; win->native_window = native;
    win->gc = gc; win->wm_delete = wm_delete;
    win->visual_depth = DefaultDepth(display, screen);
    return win->gc != NULL;
}

static void kgpui_linux_key(kgpui_portable_window *win, XKeyEvent *key) {
    char text[64] = {0}; KeySym sym = NoSymbol;
    int n = XLookupString(key, text, (int)sizeof(text), &sym, NULL);
    const char *name = NULL;
    switch (sym) {
        case XK_Escape: name = "Escape"; break; case XK_Return: name = "Enter"; break;
        case XK_BackSpace: name = "Backspace"; break; case XK_Delete: name = "Delete"; break;
        case XK_Left: name = "ArrowLeft"; break; case XK_Right: name = "ArrowRight"; break;
        case XK_Up: name = "ArrowUp"; break; case XK_Down: name = "ArrowDown"; break;
        case XK_Tab: name = "Tab"; break; default: break;
    }
    kgpui_queued_event event; memset(&event, 0, sizeof(event));
    event.kind = name ? KGPUI_EVT_KEY_DOWN : KGPUI_EVT_TEXT_INPUT;
    if (name) { event.key_len = (int64_t)strlen(name); memcpy(event.key, name, (size_t)event.key_len); }
    else if (n > 0) { event.text_len = n < (int)sizeof(event.text) ? n : (int)sizeof(event.text); memcpy(event.text, text, (size_t)event.text_len); }
    kgpui_enqueue(win, event);
}

static void kgpui_linux_pump(kgpui_portable_window *win) {
    if (!win || !win->display) return;
    while (XPending(win->display) > 0) {
        XEvent raw; XNextEvent(win->display, &raw);
        kgpui_queued_event event; memset(&event, 0, sizeof(event));
        if (raw.type == ClientMessage && (Atom)raw.xclient.data.l[0] == win->wm_delete) win->open = 0;
        else if (raw.type == DestroyNotify) win->open = 0;
        else if (raw.type == ConfigureNotify) {
            if (raw.xconfigure.width != win->w || raw.xconfigure.height != win->h) {
                win->w = raw.xconfigure.width; win->h = raw.xconfigure.height; kgpui_queue_resize(win);
            }
        } else if (raw.type == MotionNotify) {
            event.kind = KGPUI_EVT_MOUSE_MOVE; event.x = raw.xmotion.x; event.y = raw.xmotion.y; kgpui_enqueue(win, event);
        } else if (raw.type == ButtonPress) {
            event.kind = (raw.xbutton.button == Button4 || raw.xbutton.button == Button5) ? KGPUI_EVT_WHEEL
                : (raw.xbutton.button == Button3 ? KGPUI_EVT_RIGHT_CLICK : KGPUI_EVT_MOUSE_DOWN);
            event.delta_y = raw.xbutton.button == Button4 ? 1 : (raw.xbutton.button == Button5 ? -1 : 0);
            event.x = raw.xbutton.x; event.y = raw.xbutton.y; kgpui_enqueue(win, event);
        } else if (raw.type == ButtonRelease) {
            event.kind = KGPUI_EVT_MOUSE_UP; event.x = raw.xbutton.x; event.y = raw.xbutton.y; kgpui_enqueue(win, event);
        } else if (raw.type == KeyPress) kgpui_linux_key(win, &raw.xkey);
    }
}

static int kgpui_linux_present(kgpui_portable_window *win, int64_t w, int64_t h, const uint8_t *rgba) {
    if (!win || !win->display || !win->gc || !rgba) return 0;
    if (!win->image || win->image->width != w || win->image->height != h) {
        kgpui_linux_destroy_image(win);
        char *data = (char *)calloc(1, (size_t)w * (size_t)h * 4); if (!data) return 0;
        int screen = DefaultScreen(win->display);
        win->image = XCreateImage(win->display, DefaultVisual(win->display, screen),
                                  (unsigned)win->visual_depth, ZPixmap, 0, data,
                                  (unsigned)w, (unsigned)h, 32, 0);
        if (!win->image) { free(data); return 0; }
    }
    uint32_t *dst = (uint32_t *)win->image->data;
    for (int64_t i = 0; i < w*h; i++) dst[i] = (uint32_t)rgba[i*4] | ((uint32_t)rgba[i*4+1] << 8) | ((uint32_t)rgba[i*4+2] << 16);
    XPutImage(win->display, win->native_window, win->gc, win->image, 0, 0, 0, 0, (unsigned)w, (unsigned)h);
    XFlush(win->display); return 1;
}

static void kgpui_linux_close(kgpui_portable_window *win) {
    if (!win || !win->display) return;
    kgpui_linux_destroy_image(win); if (win->gc) XFreeGC(win->display, win->gc);
    if (win->native_window) XDestroyWindow(win->display, win->native_window);
    XCloseDisplay(win->display); win->display = NULL;
}
#endif

#if defined(_WIN32)
static const char *KGPUI_WIN_CLASS = "KOfficeKgpuiWindow";
static LRESULT CALLBACK kgpui_win_proc(HWND, UINT, WPARAM, LPARAM);
static int kgpui_win_create_window(kgpui_portable_window *win, kgpui_bytes title) {
    WNDCLASSA klass; memset(&klass, 0, sizeof(klass)); klass.lpfnWndProc = kgpui_win_proc;
    klass.hInstance = GetModuleHandleA(NULL); klass.lpszClassName = KGPUI_WIN_CLASS; klass.hCursor = LoadCursorA(NULL, IDC_ARROW);
    static ATOM atom; if (!atom) atom = RegisterClassA(&klass); if (!atom) return 0;
    char name[256] = "KOffice"; if (title.data && title.len > 0) { size_t n = (size_t)title.len < sizeof(name)-1 ? (size_t)title.len : sizeof(name)-1; memcpy(name,title.data,n); name[n]=0; }
    HWND hwnd = CreateWindowExA(0, KGPUI_WIN_CLASS, name, WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT, (int)win->w, (int)win->h, NULL, NULL, GetModuleHandleA(NULL), NULL);
    if (!hwnd) return 0; win->native_window = hwnd; SetWindowLongPtrA(hwnd, GWLP_USERDATA, (LONG_PTR)win); ShowWindow(hwnd, SW_SHOW); UpdateWindow(hwnd); return 1;
}
static int kgpui_win_present(kgpui_portable_window *win, int64_t w, int64_t h, const uint8_t *rgba) {
    if (!win || !win->native_window || !rgba) return 0; HDC dc = GetDC(win->native_window); if (!dc) return 0;
    memset(&win->bitmap_info, 0, sizeof(win->bitmap_info)); win->bitmap_info.bmiHeader.biSize=sizeof(BITMAPINFOHEADER); win->bitmap_info.bmiHeader.biWidth=(LONG)w; win->bitmap_info.bmiHeader.biHeight=-(LONG)h; win->bitmap_info.bmiHeader.biPlanes=1; win->bitmap_info.bmiHeader.biBitCount=32; win->bitmap_info.bmiHeader.biCompression=BI_RGB;
    int ok = SetDIBitsToDevice(dc,0,0,(DWORD)w,(DWORD)h,0,0,0,(UINT)h,rgba,&win->bitmap_info,DIB_RGB_COLORS) != 0; ReleaseDC(win->native_window,dc); return ok;
}
static void kgpui_win_pump(void) { MSG msg; while (PeekMessageA(&msg,NULL,0,0,PM_REMOVE)) { TranslateMessage(&msg); DispatchMessageA(&msg); } }
static void kgpui_win_close(kgpui_portable_window *win) { if (win && win->native_window) { DestroyWindow(win->native_window); win->native_window=NULL; } }
static LRESULT CALLBACK kgpui_win_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    kgpui_portable_window *win=(kgpui_portable_window *)(uintptr_t)GetWindowLongPtrA(hwnd,GWLP_USERDATA); if (!win) return DefWindowProcA(hwnd,msg,wp,lp);
    kgpui_queued_event event; memset(&event,0,sizeof(event));
    if (msg==WM_CLOSE) { win->open=0; DestroyWindow(hwnd); return 0; } if (msg==WM_DESTROY) { win->open=0; return 0; }
    if (msg==WM_SIZE) { win->w=LOWORD(lp); win->h=HIWORD(lp); kgpui_queue_resize(win); return 0; }
    if (msg==WM_MOUSEMOVE) event.kind=KGPUI_EVT_MOUSE_MOVE;
    else if (msg==WM_LBUTTONDOWN) event.kind=KGPUI_EVT_MOUSE_DOWN;
    else if (msg==WM_RBUTTONDOWN) event.kind=KGPUI_EVT_RIGHT_CLICK;
    else if (msg==WM_LBUTTONUP) event.kind=KGPUI_EVT_MOUSE_UP;
    else if (msg==WM_MOUSEWHEEL) { event.kind=KGPUI_EVT_WHEEL; event.delta_y=GET_WHEEL_DELTA_WPARAM(wp)/WHEEL_DELTA; }
    else if (msg==WM_IME_STARTCOMPOSITION) { event.kind=KGPUI_EVT_IME_PREEDIT; kgpui_enqueue(win,event); return DefWindowProcA(hwnd,msg,wp,lp); }
    else if (msg==WM_IME_ENDCOMPOSITION) { event.kind=KGPUI_EVT_IME_CANCEL; kgpui_enqueue(win,event); return DefWindowProcA(hwnd,msg,wp,lp); }
    else if (msg==WM_CHAR) { event.kind=KGPUI_EVT_TEXT_INPUT; event.text_len=1; event.text[0]=(char)wp; }
    else if (msg==WM_KEYDOWN) { event.kind=KGPUI_EVT_KEY_DOWN; const char *name = wp==VK_ESCAPE?"Escape":wp==VK_RETURN?"Enter":wp==VK_BACK?"Backspace":wp==VK_DELETE?"Delete":wp==VK_LEFT?"ArrowLeft":wp==VK_RIGHT?"ArrowRight":wp==VK_UP?"ArrowUp":wp==VK_DOWN?"ArrowDown":wp==VK_TAB?"Tab":NULL; if (name) { event.key_len=(int64_t)strlen(name); memcpy(event.key,name,(size_t)event.key_len); } else return 0; }
    else return DefWindowProcA(hwnd,msg,wp,lp);
    event.x=((int16_t)LOWORD(lp)); event.y=((int16_t)HIWORD(lp)); kgpui_enqueue(win,event); return 0;
}
#endif

int64_t kgpui_host_probe_gpu(int64_t w, int64_t h, kgpui_bytes out_name) {
    if (w < 1 || h < 1 || w > 4096 || h > 4096) return 0;
#if defined(__linux__)
    const char *name = getenv("KOFFICE_FORCE_PORTABLE") ? "portable-compositor"
        : (getenv("WAYLAND_DISPLAY") ? "wayland-compositor"
        : (getenv("DISPLAY") ? "x11-compositor" : "portable-compositor"));
#elif defined(_WIN32)
    const char *name = "win32-compositor";
#else
    const char *name = "portable-compositor";
#endif
    int64_t n = (int64_t)strlen(name);
    if (out_name.data && out_name.len > 0) {
        int64_t c = n < out_name.len ? n : out_name.len;
        memcpy(out_name.data, name, (size_t)c);
        return c;
    }
    return n;
}

int64_t kgpui_host_read_clipboard(kgpui_bytes out_buf) {
    if (!out_buf.data || out_buf.len <= 0) return 0;
#if defined(_WIN32)
    if (!getenv("KOFFICE_FORCE_PORTABLE") && OpenClipboard(NULL)) {
        HANDLE h = GetClipboardData(CF_UNICODETEXT);
        int64_t written = 0;
        if (h) {
            const WCHAR *ws = (const WCHAR *)GlobalLock(h);
            if (ws) {
                int need = WideCharToMultiByte(CP_UTF8, 0, ws, -1, NULL, 0, NULL, NULL);
                if (need > 1) {
                    int cap = (int)(out_buf.len < KGPUI_CLIPBOARD_CAP ? out_buf.len : KGPUI_CLIPBOARD_CAP);
                    int got = WideCharToMultiByte(CP_UTF8, 0, ws, -1, (char *)out_buf.data, cap, NULL, NULL);
                    if (got > 0) written = (int64_t)(got - 1);
                }
                GlobalUnlock(h);
            }
        }
        CloseClipboard();
        if (written > 0) return written;
    }
#endif
    if (kgpui_clipboard_len <= 0) return 0;
    int64_t n = kgpui_clipboard_len < out_buf.len ? kgpui_clipboard_len : out_buf.len;
    memcpy(out_buf.data, kgpui_clipboard, (size_t)n);
    return n;
}

uint8_t kgpui_host_write_clipboard(kgpui_bytes data) {
    if (data.len < 0 || data.len > KGPUI_CLIPBOARD_CAP) return 0;
    if (data.len > 0 && !data.data) return 0;
    if (data.len > 0) memcpy(kgpui_clipboard, data.data, (size_t)data.len);
    kgpui_clipboard_len = data.len;
#if defined(_WIN32)
    if (!getenv("KOFFICE_FORCE_PORTABLE") && OpenClipboard(NULL)) {
        EmptyClipboard();
        if (data.len > 0) {
            int wlen = MultiByteToWideChar(CP_UTF8, 0, (const char *)data.data, (int)data.len, NULL, 0);
            if (wlen > 0) {
                HGLOBAL mem = GlobalAlloc(GMEM_MOVEABLE, (size_t)(wlen + 1) * sizeof(WCHAR));
                if (mem) {
                    WCHAR *dst = (WCHAR *)GlobalLock(mem);
                    if (dst) {
                        MultiByteToWideChar(CP_UTF8, 0, (const char *)data.data, (int)data.len, dst, wlen);
                        dst[wlen] = 0;
                        GlobalUnlock(mem);
                        if (!SetClipboardData(CF_UNICODETEXT, mem)) GlobalFree(mem);
                    } else {
                        GlobalFree(mem);
                    }
                }
            }
        }
        CloseClipboard();
    }
#endif
    return 1;
}

int64_t kgpui_host_window_create(kgpui_bytes title, int64_t w, int64_t h) {
#if !defined(__linux__) && !defined(_WIN32)
    (void)title;
#endif
    if (w < 320 || h < 240 || w > 4096 || h > 4096) return 0;
    kgpui_portable_window *win = (kgpui_portable_window *)calloc(1, sizeof(*win));
    if (!win) return 0;
    win->w = w;
    win->h = h;
    win->open = 1;
    win->reduced_motion = 1;
#if defined(__linux__)
    if (!kgpui_linux_create_window(win, title)) { win->display = NULL; }
#elif defined(_WIN32)
    if (!kgpui_win_create_window(win, title)) { win->native_window = NULL; }
#endif
    kgpui_queue_resize(win);
    return (int64_t)(uintptr_t)win;
}

uint8_t kgpui_host_window_is_open(int64_t handle) {
    if (handle == 0) return 0;
    kgpui_portable_window *win = (kgpui_portable_window *)(uintptr_t)handle;
    return win->open;
}

uint8_t kgpui_host_window_present(int64_t handle, int64_t w, int64_t h, kgpui_bytes rgba) {
    if (handle == 0 || w < 1 || h < 1 || w > 4096 || h > 4096 ||
        !rgba.data || rgba.len != w * h * 4) return 0;
    kgpui_portable_window *win = (kgpui_portable_window *)(uintptr_t)handle;
    if (!win->open) return 0;
    uint8_t *pixels = (uint8_t *)realloc(win->pixels, (size_t)rgba.len);
    if (!pixels) return 0;
    memcpy(pixels, rgba.data, (size_t)rgba.len);
    if (win->w != w || win->h != h) {
        win->w = w;
        win->h = h;
        kgpui_queue_resize(win);
    }
    win->pixels = pixels;
    win->pixel_len = rgba.len;
#if defined(__linux__)
    if (win->display) return kgpui_linux_present(win, w, h, rgba.data);
#elif defined(_WIN32)
    if (win->native_window) return kgpui_win_present(win, w, h, rgba.data);
#endif
    return 1;
}

int64_t kgpui_host_window_poll_event(int64_t handle, kgpui_i64s out_meta,
                                     kgpui_bytes out_key, kgpui_bytes out_text) {
    if (handle == 0) return -1;
    kgpui_portable_window *win = (kgpui_portable_window *)(uintptr_t)handle;
    if (!win->open) return -1;
#if defined(__linux__)
    if (win->display) { kgpui_linux_pump(win); if (!win->open) return -1; }
#elif defined(_WIN32)
    if (win->native_window) { kgpui_win_pump(); if (!win->open) return -1; }
#endif
    if (out_meta.data && out_meta.len > 0) memset(out_meta.data, 0, (size_t)out_meta.len * sizeof(int64_t));
    if (out_key.data && out_key.len > 0) memset(out_key.data, 0, (size_t)out_key.len);
    if (out_text.data && out_text.len > 0) memset(out_text.data, 0, (size_t)out_text.len);
    if (win->qcount == 0) {
        if (out_meta.data && out_meta.len > 7) out_meta.data[7] = win->reduced_motion;
        return 0;
    }
    kgpui_queued_event event = win->queue[win->qhead];
    win->qhead = (win->qhead + 1) % KGPUI_EVENT_QUEUE_CAP;
    win->qcount--;
    if (out_meta.data && out_meta.len > 0) {
        if (out_meta.len > 0) out_meta.data[0] = event.kind;
        if (out_meta.len > 1) out_meta.data[1] = event.x;
        if (out_meta.len > 2) out_meta.data[2] = event.y;
        if (out_meta.len > 3) out_meta.data[3] = event.delta_y;
        if (out_meta.len > 4) out_meta.data[4] = event.mods;
        if (out_meta.len > 5) out_meta.data[5] = event.key_len;
        if (out_meta.len > 6) out_meta.data[6] = event.text_len;
        if (out_meta.len > 7) out_meta.data[7] = win->reduced_motion;
    }
    if (out_key.data && out_key.len > 0 && event.key_len > 0) {
        int64_t n = event.key_len < out_key.len ? event.key_len : out_key.len;
        memcpy(out_key.data, event.key, (size_t)n);
    }
    if (out_text.data && out_text.len > 0 && event.text_len > 0) {
        int64_t n = event.text_len < out_text.len ? event.text_len : out_text.len;
        memcpy(out_text.data, event.text, (size_t)n);
    }
    return 1;
}

uint8_t kgpui_host_window_close(int64_t handle) {
    if (handle == 0) return 0;
    kgpui_portable_window *win = (kgpui_portable_window *)(uintptr_t)handle;
    win->open = 0;
    free(win->pixels);
    win->pixels = NULL;
    win->pixel_len = 0;
#if defined(__linux__)
    if (win->display) kgpui_linux_close(win);
#elif defined(_WIN32)
    if (win->native_window) kgpui_win_close(win);
#endif
    free(win);
    return 1;
}

uint8_t kgpui_host_open_window(kgpui_bytes title, int64_t w, int64_t h,
                               kgpui_bytes rgba, int64_t max_frames) {
    int64_t handle = kgpui_host_window_create(title, w, h);
    if (!handle) return 0;
    if (!kgpui_host_window_present(handle, w, h, rgba)) {
        kgpui_host_window_close(handle);
        return 0;
    }
    if (max_frames < 1) max_frames = 1;
    for (int64_t frame = 0; frame < max_frames && kgpui_host_window_is_open(handle); frame++) {
        int64_t meta[8] = {0};
        uint8_t key[32] = {0};
        uint8_t text[256] = {0};
        kgpui_host_window_poll_event(handle, (kgpui_i64s){meta, 8},
                                     (kgpui_bytes){key, 32}, (kgpui_bytes){text, 256});
    }
    return kgpui_host_window_close(handle);
}

static int64_t kgpui_dialog_value(const char *env_name, kgpui_bytes out_path) {
    const char *path = getenv(env_name);
    if (!path || !path[0] || !out_path.data || out_path.len <= 0) return 0;
    int64_t n = (int64_t)strlen(path);
    if (n > out_path.len) n = out_path.len;
    memcpy(out_path.data, path, (size_t)n);
    return n;
}

int64_t kgpui_host_open_file_dialog(kgpui_bytes out_path) {
    return kgpui_dialog_value("KOFFICE_OPEN_FILE", out_path);
}

int64_t kgpui_host_save_file_dialog(kgpui_bytes suggested, kgpui_bytes out_path) {
    (void)suggested;
    return kgpui_dialog_value("KOFFICE_SAVE_FILE", out_path);
}
