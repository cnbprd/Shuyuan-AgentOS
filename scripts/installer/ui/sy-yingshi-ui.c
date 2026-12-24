/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * sy-yingshi-ui.c - 营室轻量 2D 图形前端（freestanding，无 libc 依赖）
 *
 * 目标：在 3A6000/7A2000 尚未具备 GPU 加速前，用 EFI framebuffer + evdev
 * 键鼠完成「营室启卷 -> 疆界勘定 -> 铸基 -> 大政归位」四幕中文安装界面。
 * 本程序只负责画界面、收键鼠并收发状态文件，不持有分区/写盘/写引导权限：
 *   - 读 /run/sy-ui.state（init.sh 原子替换，key=value 行协议）
 *   - 写 /run/sy-ui.event（单行事件，如 select=0 / install / confirm / reboot）
 *   - 读 /tmp/sy-install.log 仅用于"查看详情"折叠日志
 * 权限边界：灵枢只是向导，真正的高危动作由 init.sh 在收到物理点击事件后执行。
 */
typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long u64;
typedef long s64;

#define SYS_OPENAT 56
#define SYS_CLOSE 57
#define SYS_READ 63
#define SYS_WRITE 64
#define SYS_IOCTL 29
#define SYS_NANOSLEEP 101
#define SYS_CLOCK_GETTIME 113
#define SYS_MMAP 222
/* LoongArch 未启用 __ARCH_WANT_RENAMEAT：旧号 38 返回 -ENOSYS（实测），必须走 renameat2(276)。 */
#define SYS_RENAMEAT2 276
#define SYS_UNLINKAT 35
#define SYS_EXIT_GROUP 94

#define AT_FDCWD (-100)
#define O_RDONLY 0
#define O_WRONLY 1
#define O_RDWR 2
#define O_CREAT 0x40
#define O_TRUNC 0x200
#define O_NONBLOCK 0x800
#define PROT_READ 1
#define PROT_WRITE 2
#define MAP_SHARED 1
#define EINTR (-4)

#define FBIOGET_VSCREENINFO 0x4600
#define FBIOGET_FSCREENINFO 0x4602

#define EV_SYN 0
#define EV_KEY 1
#define EV_REL 2
#define EV_ABS 3
#define SYN_REPORT 0
#define REL_X 0
#define REL_Y 1
#define ABS_X 0
#define ABS_Y 1
#define KEY_ESC 1
#define KEY_TAB 15
#define KEY_ENTER 28
#define KEY_LEFT 105
#define KEY_RIGHT 106
#define KEY_UP 103
#define KEY_DOWN 108
#define BTN_LEFT 0x110
#define BTN_TOUCH 0x14a

#define STATE_PATH "/run/sy-ui.state"
#define EVENT_PATH "/run/sy-ui.event"
#define LOG_PATH "/tmp/sy-install.log"

#define UI_MAX_DISKS 5
#define UI_MAX_BTNS 10
#define UI_MAX_OPTIONS 4
#define UI_BUF 12288

static long sys6(long n, long a, long b, long c, long d, long e, long f)
{
    register long r0 __asm__("$a0") = a;
    register long r1 __asm__("$a1") = b;
    register long r2 __asm__("$a2") = c;
    register long r3 __asm__("$a3") = d;
    register long r4 __asm__("$a4") = e;
    register long r5 __asm__("$a5") = f;
    register long r7 __asm__("$a7") = n;
    __asm__ volatile("syscall 0"
                     : "+r"(r0)
                     : "r"(r1), "r"(r2), "r"(r3), "r"(r4), "r"(r5), "r"(r7)
                     : "$t0", "$t1", "$t2", "$t3", "$t4", "$t5", "$t6", "$t7", "$t8", "memory");
    return r0;
}

static long sys_read(long fd, void *buf, u64 n) { return sys6(SYS_READ, fd, (long)buf, (long)n, 0, 0, 0); }
static long sys_write(long fd, const void *buf, u64 n) { return sys6(SYS_WRITE, fd, (long)buf, (long)n, 0, 0, 0); }
static long sys_close(long fd) { return sys6(SYS_CLOSE, fd, 0, 0, 0, 0, 0); }
static long sys_openat(const char *p, long flags, long mode)
{
    return sys6(SYS_OPENAT, AT_FDCWD, (long)p, flags, mode, 0, 0);
}
static long sys_ioctl(long fd, unsigned long req, void *arg)
{
    return sys6(SYS_IOCTL, fd, (long)req, (long)arg, 0, 0, 0);
}
static long sys_nanosleep(long sec, long nsec)
{
    long ts[2];
    ts[0] = sec;
    ts[1] = nsec;
    return sys6(SYS_NANOSLEEP, (long)ts, 0, 0, 0, 0, 0);
}
static long sys_clock_ms(void)
{
    long ts[2];
    if (sys6(SYS_CLOCK_GETTIME, 1, (long)ts, 0, 0, 0, 0) != 0) return 0;
    return ts[0] * 1000L + ts[1] / 1000000L;
}
static long sys_mmap(long len, long fd)
{
    return sys6(SYS_MMAP, 0, len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
}
static long sys_renameat(const char *o, const char *n)
{
    /* flags=0 时 renameat2 与 renameat 语义一致；返回 0 成功，负值为 -errno。 */
    return sys6(SYS_RENAMEAT2, AT_FDCWD, (long)o, AT_FDCWD, (long)n, 0, 0);
}
static long sys_unlinkat(const char *p)
{
    return sys6(SYS_UNLINKAT, AT_FDCWD, (long)p, 0, 0, 0, 0);
}

void *memset(void *d, int c, u64 n)
{
    u8 *p = (u8 *)d;
    while (n--) *p++ = (u8)c;
    return d;
}
void *memcpy(void *d, const void *s, u64 n)
{
    u8 *a = (u8 *)d;
    const u8 *b = (const u8 *)s;
    while (n--) *a++ = *b++;
    return d;
}

static u64 slen(const char *s)
{
    u64 n = 0;
    while (s[n]) n++;
    return n;
}
static int seq(const char *a, const char *b)
{
    while (*a && *b) {
        if (*a != *b) return 0;
        a++;
        b++;
    }
    return *a == *b;
}
static void scopy(char *dst, const char *src, u64 cap)
{
    u64 i = 0;
    if (cap == 0) return;
    while (i + 1 < cap && src[i]) {
        dst[i] = src[i];
        i++;
    }
    dst[i] = 0;
}
static void wstr(const char *s) { sys_write(1, s, slen(s)); }
static void wu64(u64 v)
{
    char buf[24];
    int i = 0;
    if (v == 0) buf[i++] = '0';
    else {
        char tmp[24];
        int j = 0;
        while (v) { tmp[j++] = (char)('0' + (v % 10)); v /= 10; }
        while (j) buf[i++] = tmp[--j];
    }
    buf[i] = 0;
    wstr(buf);
}
static void log_kv(const char *tag, const char *a, u64 v)
{
    wstr(tag);
    if (a) wstr(a);
    if (v != (u64)-1) wu64(v);
    wstr("\n");
}

static u32 rd32(const u8 *p) { return (u32)p[0] | ((u32)p[1] << 8) | ((u32)p[2] << 16) | ((u32)p[3] << 24); }
static u64 rd64(const u8 *p) { return (u64)rd32(p) | ((u64)rd32(p + 4) << 32); }
static int isqrt_simple(int v);
static int atoi_simple(const char *s);
static int imw_calc(int avail, int n);
static int g_hover_id;
static int g_show_details, g_show_log;

/* ---------------- framebuffer ---------------- */
static u8 *g_fb;
static u32 g_w, g_h, g_bpp, g_stride;
static u32 g_roff, g_rlen, g_goff, g_glen, g_boff, g_blen;
static int g_fb_ok;
static int g_fast32;
static int g_frame_logs;

static int fb_init(void)
{
    u8 vbuf[256];
    u8 fbuf[128];
    long fd, p, len;
    memset(vbuf, 0, sizeof(vbuf));
    memset(fbuf, 0, sizeof(fbuf));
    fd = sys_openat("/dev/fb0", O_RDWR, 0);
    if (fd < 0) return -1;
    if (sys_ioctl(fd, FBIOGET_VSCREENINFO, vbuf) != 0) { sys_close(fd); return -1; }
    if (sys_ioctl(fd, FBIOGET_FSCREENINFO, fbuf) != 0) { sys_close(fd); return -1; }
    g_w = rd32(vbuf + 0);
    g_h = rd32(vbuf + 4);
    g_bpp = rd32(vbuf + 24);
    g_roff = rd32(vbuf + 32); g_rlen = rd32(vbuf + 36);
    g_goff = rd32(vbuf + 44); g_glen = rd32(vbuf + 48);
    g_boff = rd32(vbuf + 56); g_blen = rd32(vbuf + 60);
    g_stride = rd32(fbuf + 48);
    len = (long)rd32(fbuf + 24);
    if (g_w < 320 || g_h < 240 || g_w > 4096 || g_h > 4096) { sys_close(fd); return -1; }
    if (g_bpp != 32 && g_bpp != 24 && g_bpp != 16) { sys_close(fd); return -1; }
    if (g_stride < g_w * (g_bpp / 8)) g_stride = g_w * (g_bpp / 8);
    if (len <= 0) len = (long)(g_stride * g_h);
    p = sys_mmap(len, fd);
    sys_close(fd);
    if (p < 0 && p > -4096) return -1;
    g_fb = (u8 *)p;
    g_fb_ok = 1;
    g_fast32 = (g_bpp == 32 && g_roff == 16 && g_rlen == 8 && g_goff == 8 && g_glen == 8 && g_boff == 0 && g_blen == 8);
    wstr("SY_UI_READY fb="); wu64(g_w); wstr("x"); wu64(g_h);
    wstr(" bpp="); wu64(g_bpp); wstr(" stride="); wu64(g_stride);
    wstr(" rgb="); wu64(g_roff); wstr(","); wu64(g_rlen);
    wstr(" "); wu64(g_goff); wstr(","); wu64(g_glen);
    wstr(" "); wu64(g_boff); wstr(","); wu64(g_blen); wstr("\n");
    return 0;
}

static u32 pack_px(u32 rgb)
{
    u32 r = (rgb >> 16) & 255, g = (rgb >> 8) & 255, b = rgb & 255;
    if (g_bpp == 32) {
        u32 v = 0;
        v |= (g_rlen >= 8 ? ((r >> (g_rlen - 8)) & ((1u << g_rlen) - 1)) : (r >> (8 - g_rlen))) << g_roff;
        v |= (g_glen >= 8 ? ((g >> (g_glen - 8)) & ((1u << g_glen) - 1)) : (g >> (8 - g_glen))) << g_goff;
        v |= (g_blen >= 8 ? ((b >> (g_blen - 8)) & ((1u << g_blen) - 1)) : (b >> (8 - g_blen))) << g_boff;
        return v;
    }
    if (g_bpp == 24) return ((r >> 0) << 16) | ((g >> 0) << 8) | b;
    return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3);
}

static u32 unpack_px(u32 v)
{
    u32 r, g, b;
    if (g_bpp == 32) {
        r = (v >> g_roff) & ((1u << g_rlen) - 1);
        g = (v >> g_goff) & ((1u << g_glen) - 1);
        b = (v >> g_boff) & ((1u << g_blen) - 1);
        if (g_rlen < 8) r = r << (8 - g_rlen); else if (g_rlen > 8) r = r >> (g_rlen - 8);
        if (g_glen < 8) g = g << (8 - g_glen); else if (g_glen > 8) g = g >> (g_glen - 8);
        if (g_blen < 8) b = b << (8 - g_blen); else if (g_blen > 8) b = b >> (g_blen - 8);
        return (r << 16) | (g << 8) | b;
    }
    if (g_bpp == 24) return v & 0xFFFFFF;
    r = (v >> 11) & 31; g = (v >> 5) & 63; b = v & 31;
    return ((r << 3) | (r >> 2)) << 16 | ((g << 2) | (g >> 4)) << 8 | ((b << 3) | (b >> 2));
}

static u32 get_px(int x, int y)
{
    if (!g_fb_ok || x < 0 || y < 0 || (u32)x >= g_w || (u32)y >= g_h) return 0;
    u8 *p = g_fb + (u64)y * g_stride + (u64)x * (g_bpp / 8);
    if (g_bpp == 32) return unpack_px(*(u32 *)p);
    if (g_bpp == 24) return unpack_px((u32)p[0] | ((u32)p[1] << 8) | ((u32)p[2] << 16));
    return unpack_px(*(u16 *)p);
}

static void put_px_raw(int x, int y, u32 rgb)
{
    if (!g_fb_ok || x < 0 || y < 0 || (u32)x >= g_w || (u32)y >= g_h) return;
    u8 *p = g_fb + (u64)y * g_stride + (u64)x * (g_bpp / 8);
    if (g_fast32) { *(u32 *)p = rgb; return; }
    if (g_bpp == 32) *(u32 *)p = pack_px(rgb);
    else if (g_bpp == 24) {
        u32 v = pack_px(rgb);
        p[0] = (u8)v; p[1] = (u8)(v >> 8); p[2] = (u8)(v >> 16);
    } else {
        *(u16 *)p = (u16)pack_px(rgb);
    }
}

static u32 blend(u32 dst, u32 src, int a)
{
    if (a <= 0) return dst;
    if (a >= 255) return src;
    u32 dr = (dst >> 16) & 255, dg = (dst >> 8) & 255, db = dst & 255;
    u32 sr = (src >> 16) & 255, sg = (src >> 8) & 255, sb = src & 255;
    u32 r = (sr * (u32)a + dr * (u32)(255 - a)) / 255;
    u32 g = (sg * (u32)a + dg * (u32)(255 - a)) / 255;
    u32 b = (sb * (u32)a + db * (u32)(255 - a)) / 255;
    return (r << 16) | (g << 8) | b;
}

static void fill_px(int x, int y, u32 rgb, int a)
{
    if (g_fast32) {
        if (x < 0 || y < 0 || (u32)x >= g_w || (u32)y >= g_h) return;
        u32 *p = (u32 *)(g_fb + (u64)y * g_stride) + x;
        if (a >= 255) { *p = rgb; return; }
        if (a <= 0) return;
        u32 d = *p;
        u32 ia = (u32)(255 - a);
        u32 r = (((rgb >> 16) & 255) * (u32)a + ((d >> 16) & 255) * ia) / 255;
        u32 g = (((rgb >> 8) & 255) * (u32)a + ((d >> 8) & 255) * ia) / 255;
        u32 b = ((rgb & 255) * (u32)a + (d & 255) * ia) / 255;
        *p = (r << 16) | (g << 8) | b;
        return;
    }
    if (a >= 255) put_px_raw(x, y, rgb);
    else if (a > 0) put_px_raw(x, y, blend(get_px(x, y), rgb, a));
}

static void fill_span(int y, int x0, int x1, u32 rgb, int a)
{
    int x;
    if (y < 0 || (u32)y >= g_h) return;
    if (x0 < 0) x0 = 0;
    if (x1 > (int)g_w) x1 = (int)g_w;
    if (x0 >= x1) return;
    u8 *row = g_fb + (u64)y * g_stride;
    if (g_fast32) {
        u32 *p = (u32 *)row + x0;
        u32 *end = (u32 *)row + x1;
        if (a >= 255) {
            while (p < end) *p++ = rgb;
            return;
        }
        if (a <= 0) return;
        u32 sr = (rgb >> 16) & 255, sg = (rgb >> 8) & 255, sb = rgb & 255;
        u32 ia = (u32)(255 - a);
        while (p < end) {
            u32 d = *p;
            u32 r = (sr * (u32)a + ((d >> 16) & 255) * ia) / 255;
            u32 g = (sg * (u32)a + ((d >> 8) & 255) * ia) / 255;
            u32 b = (sb * (u32)a + (d & 255) * ia) / 255;
            *p++ = (r << 16) | (g << 8) | b;
        }
        return;
    }
    if (a >= 255 && g_bpp == 32) {
        u32 v = pack_px(rgb);
        u32 *p = (u32 *)row + x0;
        for (x = x0; x < x1; x++) *p++ = v;
        return;
    }
    if (a >= 255 && g_bpp == 24) {
        u32 v = pack_px(rgb);
        for (x = x0; x < x1; x++) {
            u8 *p = row + x * 3;
            p[0] = (u8)v; p[1] = (u8)(v >> 8); p[2] = (u8)(v >> 16);
        }
        return;
    }
    for (x = x0; x < x1; x++) fill_px(x, y, rgb, a);
}

static void fill_rect(int x0, int y0, int x1, int y1, u32 rgb, int a)
{
    int y;
    for (y = y0; y < y1; y++) fill_span(y, x0, x1, rgb, a);
}

static int iabs(int v) { return v < 0 ? -v : v; }
static int imin(int a, int b) { return a < b ? a : b; }
static int imax(int a, int b) { return a > b ? a : b; }

static void fill_rrect(int x0, int y0, int x1, int y1, int r, u32 rgb, int a)
{
    int y;
    if (x1 <= x0 || y1 <= y0) return;
    if (r > (x1 - x0) / 2) r = (x1 - x0) / 2;
    if (r > (y1 - y0) / 2) r = (y1 - y0) / 2;
    for (y = y0; y < y1; y++) {
        int inset = 0;
        if (y < y0 + r) {
            int dy = y0 + r - y;
            inset = r - isqrt_simple(r * r - dy * dy);
        } else if (y >= y1 - r) {
            int dy = y - (y1 - r - 1);
            inset = r - isqrt_simple(r * r - dy * dy);
        }
        fill_span(y, x0 + inset, x1 - inset, rgb, a);
    }
}

/* integer sqrt for small radii */
static int isqrt_simple(int v)
{
    long x = 0, y = v;
    if (v <= 0) return 0;
    while (x < y) {
        x++;
        y = v / x;
        if (x > y) break;
    }
    return (int)x;
}

static void rrect_border(int x0, int y0, int x1, int y1, int r, u32 rgb, int a, int t)
{
    int i;
    for (i = 0; i < t; i++) {
        int xa = x0 + i, ya = y0 + i, xb = x1 - i, yb = y1 - i;
        int rr = r > i ? r - i : 0;
        int y;
        for (y = ya; y < yb; y++) {
            int inset = 0;
            if (y < ya + rr) {
                int dy = ya + rr - y;
                inset = rr - isqrt_simple(rr * rr - dy * dy);
            } else if (y >= yb - rr) {
                int dy = y - (yb - rr - 1);
                inset = rr - isqrt_simple(rr * rr - dy * dy);
            }
            if (y == ya || y == yb - 1) {
                fill_span(y, xa + inset, xb - inset, rgb, a);
            } else {
                fill_span(y, xa + inset, xa + inset + 1, rgb, a);
                fill_span(y, xb - inset - 1, xb - inset, rgb, a);
            }
        }
    }
}

static void fill_disc(int cx, int cy, int r, u32 rgb, int a)
{
    int y;
    for (y = -r; y <= r; y++) {
        int span = isqrt_simple(r * r - y * y);
        fill_span(cy + y, cx - span, cx + span + 1, rgb, a);
    }
}

static void ring(int cx, int cy, int r, int t, u32 rgb, int a)
{
    int y, ri = r - t;
    for (y = -r; y <= r; y++) {
        int so = isqrt_simple(r * r - y * y);
        int si = (iabs(y) < ri) ? isqrt_simple(ri * ri - y * y) : -1;
        if (si >= 0) {
            fill_span(cy + y, cx - so, cx - si + 1, rgb, a);
            fill_span(cy + y, cx + si, cx + so + 1, rgb, a);
        } else {
            fill_span(cy + y, cx - so, cx + so + 1, rgb, a);
        }
    }
}

/* ---------------- font ---------------- */
#include "sy-yingshi-font.h"

#define SMALL_LINE 46
#define LARGE_LINE 82

static u32 utf8_next(const char **pp)
{
    const u8 *p = (const u8 *)*pp;
    u32 cp;
    if (p[0] < 0x80) { cp = p[0]; *pp += 1; return cp; }
    if ((p[0] & 0xE0) == 0xC0 && p[1]) {
        cp = ((u32)(p[0] & 0x1F) << 6) | (p[1] & 0x3F);
        *pp += 2; return cp;
    }
    if ((p[0] & 0xF0) == 0xE0 && p[1] && p[2]) {
        cp = ((u32)(p[0] & 0x0F) << 12) | ((u32)(p[1] & 0x3F) << 6) | (p[2] & 0x3F);
        *pp += 3; return cp;
    }
    if ((p[0] & 0xF8) == 0xF0 && p[1] && p[2] && p[3]) {
        cp = ((u32)(p[0] & 0x07) << 18) | ((u32)(p[1] & 0x3F) << 12) |
             ((u32)(p[2] & 0x3F) << 6) | (p[3] & 0x3F);
        *pp += 4; return cp;
    }
    *pp += 1;
    return '?';
}

static const sy_glyph_t *glyph_find(int large, u32 cp)
{
    const sy_glyph_t *tab = large ? sy_large_glyphs : sy_small_glyphs;
    u32 n = large ? SY_LARGE_GLYPH_COUNT : SY_SMALL_GLYPH_COUNT;
    u32 lo = 0, hi = n;
    while (lo < hi) {
        u32 mid = (lo + hi) / 2;
        if (tab[mid].cp == cp) return &tab[mid];
        if (tab[mid].cp < cp) lo = mid + 1; else hi = mid;
    }
    return 0;
}

static int text_width_px(const char *s, int px)
{
    int large = px >= 38;
    int line = large ? LARGE_LINE : SMALL_LINE;
    int w = 0;
    while (*s) {
        const char *before = s;
        u32 cp = utf8_next(&s);
        if (cp == '\n') break;
        if (cp == '\r') continue;
        const sy_glyph_t *g = glyph_find(large, cp);
        if (!g) g = glyph_find(large, '?');
        if (g) w += (int)g->adv * px / line;
        else w += (int)(s - before) * px / 2;
    }
    return w;
}

static void draw_text(int x, int y, int px, u32 rgb, int alpha, const char *s)
{
    int large = px >= 38;
    int line = large ? LARGE_LINE : SMALL_LINE;
    const u8 *bm = large ? sy_large_bitmap : sy_small_bitmap;
    int pen = x;
    if (px < 8) px = 8;
    while (*s) {
        u32 cp = utf8_next(&s);
        if (cp == '\n') break;
        if (cp == '\r') continue;
        const sy_glyph_t *g = glyph_find(large, cp);
        if (!g) g = glyph_find(large, '?');
        if (!g) continue;
        int adv = (int)g->adv * px / line;
        if (adv < 1 && cp != ' ') adv = px / 3;
        if (g->w && g->h) {
            int dw = (int)g->w * px / line;
            int dh = (int)g->h * px / line;
            int dx = pen + (int)g->xoff * px / line;
            int dy = y + (int)g->yoff * px / line;
            int j, i;
            if (dw < 1) dw = 1;
            if (dh < 1) dh = 1;
            /* 缩小绘制用面积平均（box filter）而不是最近邻：位图字库只有 30px/54px
             * 两档，15–26px 的小字直接跳采样会把笔画采丢（截图中表现为糊字）。
             * 放大/等大仍用最近邻。dw/dh 与 g->w/g->h 的关系逐字确定。 */
            int down = (dw < (int)g->w || dh < (int)g->h);
            for (j = 0; j < dh; j++) {
                for (i = 0; i < dw; i++) {
                    u32 cov;
                    if (!down) {
                        int sy = j * (int)g->h / dh;
                        int sx = i * (int)g->w / dw;
                        cov = bm[g->off + (u32)sy * g->w + (u32)sx];
                    } else {
                        int sy0 = j * (int)g->h / dh, sy1 = (j + 1) * (int)g->h / dh;
                        int sx0 = i * (int)g->w / dw, sx1 = (i + 1) * (int)g->w / dw;
                        int yy, xx;
                        u32 sum = 0, cnt = 0;
                        if (sy1 <= sy0) sy1 = sy0 + 1;
                        if (sx1 <= sx0) sx1 = sx0 + 1;
                        if (sy1 > (int)g->h) sy1 = (int)g->h;
                        if (sx1 > (int)g->w) sx1 = (int)g->w;
                        for (yy = sy0; yy < sy1; yy++)
                            for (xx = sx0; xx < sx1; xx++) {
                                sum += bm[g->off + (u32)yy * g->w + (u32)xx];
                                cnt++;
                            }
                        cov = cnt ? sum / cnt : 0;
                    }
                    if (cov) fill_px(dx + i, dy + j, rgb, alpha * (int)cov / 255);
                }
            }
        }
        pen += adv;
    }
}

static void draw_text_center(int cx, int y, int px, u32 rgb, int alpha, const char *s)
{
    draw_text(cx - text_width_px(s, px) / 2, y, px, rgb, alpha, s);
}

static int draw_text_wrap(int x, int y, int maxw, int px, int linegap, u32 rgb, int alpha,
                          const char *s, int max_lines)
{
    int lines = 0;
    const char *p = s;
    while (*p && lines < max_lines) {
        const char *start = p;
        const char *last_break = 0;
        int w = 0;
        while (*p) {
            const char *before = p;
            u32 cp = utf8_next(&p);
            if (cp == '\n') break;
            if (cp == '\r') continue;
            if (cp == ' ' || cp == '\t') last_break = p;
            char one[8];
            int plen = (int)(p - before);
            if (plen > 7) plen = 7;
            memcpy(one, before, (u64)plen);
            one[plen] = 0;
            int gw = text_width_px(one, px);
            if (w + gw > maxw && p > start) {
                p = last_break && last_break > start ? last_break : before;
                break;
            }
            w += gw;
        }
        char buf[256];
        u64 n = (u64)(p - start);
        if (n >= sizeof(buf)) n = sizeof(buf) - 1;
        memcpy(buf, start, n);
        buf[n] = 0;
        /* trim trailing newline/spaces for display */
        while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r' || buf[n - 1] == ' ')) buf[--n] = 0;
        if (n > 0) draw_text(x, y + lines * (px + linegap), px, rgb, alpha, buf);
        lines++;
        if (*p == '\n') p++;
        if (p == start) break;
        if (*p == ' ' && lines < max_lines) p++;
    }
    return lines;
}

/* 日志浮层用：把一段定长 UTF-8 文本按像素宽度折行（不按字符数硬截断）。
 * 返回下一行的 y；若下一段放不下（y + px > y_limit）返回 -1。 */
static int draw_log_segment_wrap(int x, int y, int maxw, int px, int lh, int y_limit,
                                 const char *s, int len)
{
    int i = 0;
    if (len < 0) len = 0;
    while (i < len) {
        int seg = i, w = 0;
        while (i < len) {
            const char *before = s + i;
            const char *p = before;
            u32 cp = utf8_next(&p);
            int clen = (int)(p - before);
            if (clen < 1) clen = 1;
            if (i + clen > len) clen = len - i;
            if (cp == '\r' || cp == '\n') { i += clen; if (i == seg) seg = i; continue; }
            char one[8];
            if (clen > 7) clen = 7;
            memcpy(one, before, (u64)clen);
            one[clen] = 0;
            int gw = text_width_px(one, px);
            if (w + gw > maxw && i > seg) break;
            w += gw;
            i += clen;
        }
        char out[512];
        int n = i - seg;
        if (n > (int)sizeof(out) - 1) n = (int)sizeof(out) - 1;
        memcpy(out, s + seg, (u64)n);
        out[n] = 0;
        while (n > 0 && (out[n - 1] == '\r' || out[n - 1] == '\n')) out[--n] = 0;
        if (n > 0) {
            if (y + px > y_limit) return -1;
            draw_text(x, y, px, 0xB9C8C2, 225, out);
            y += lh;
        }
        if (i == seg) break; /* 防死循环：本段没有推进 */
    }
    return y;
}

/* ---------------- state ---------------- */
struct udisk {
    char model[56];
    char size[24];
    int locked;
};
struct ustate {
    char scene[16];
    char title[80];
    char subtitle[160];
    char lingshu[224];
    char reason[224];
    char code[24];
    char options[80];
    char target_label[80];
    char logpath[64];
    char status[96];
    int target;
    int progress;
    int phase;
    int retry;
    struct udisk disks[UI_MAX_DISKS];
    int ndisks;
};
static struct ustate g_st;
static char g_raw[UI_BUF];
static int g_raw_len;
static int g_state_loaded;

static void st_defaults(void)
{
    memset(&g_st, 0, sizeof(g_st));
    scopy(g_st.scene, "boot", sizeof(g_st.scene));
    scopy(g_st.lingshu, "主君，营室已备。", sizeof(g_st.lingshu));
    g_st.target = -1;
    scopy(g_st.logpath, LOG_PATH, sizeof(g_st.logpath));
}

static void kv_assign(char *dst, u64 cap, const char *val) { scopy(dst, val, cap); }

static void parse_disks(const char *val)
{
    g_st.ndisks = 0;
    while (*val && g_st.ndisks < UI_MAX_DISKS) {
        char seg[160];
        u64 n = 0;
        while (*val && *val != ';' && n + 1 < sizeof(seg)) seg[n++] = *val++;
        seg[n] = 0;
        if (*val == ';') val++;
        if (!seg[0]) continue;
        char *a = seg, *b = 0, *c = 0, *d = 0;
        b = seg;
        while (*b && *b != '|') b++;
        if (!*b) continue;
        *b++ = 0;
        c = b;
        while (*c && *c != '|') c++;
        if (!*c) continue;
        *c++ = 0;
        d = c;
        while (*d && *d != '|') d++;
        if (*d) *d++ = 0;
        struct udisk *dk = &g_st.disks[g_st.ndisks++];
        memset(dk, 0, sizeof(*dk));
        /* state format: model|size_text|kind  (kind: builtin|locked) */
        kv_assign(dk->model, sizeof(dk->model), a);
        kv_assign(dk->size, sizeof(dk->size), b);
        dk->locked = (c && seq(c, "locked")) ? 1 : 0;
        (void)d;
    }
}

static void parse_state(const char *buf)
{
    const char *p = buf;
    st_defaults();
    while (*p) {
        char key[32], val[512];
        u64 kn = 0, vn = 0;
        while (*p && *p != '=' && *p != '\n' && *p != '\r' && kn + 1 < sizeof(key)) key[kn++] = *p++;
        key[kn] = 0;
        if (*p == '=') {
            p++;
            while (*p && *p != '\n' && *p != '\r' && vn + 1 < sizeof(val)) val[vn++] = *p++;
        } else {
            val[0] = 0;
        }
        val[vn] = 0;
        while (*p && *p != '\n') p++;
        if (*p == '\n') p++;
        if (!key[0]) continue;
        if (seq(key, "scene")) kv_assign(g_st.scene, sizeof(g_st.scene), val);
        else if (seq(key, "title")) kv_assign(g_st.title, sizeof(g_st.title), val);
        else if (seq(key, "subtitle")) kv_assign(g_st.subtitle, sizeof(g_st.subtitle), val);
        else if (seq(key, "lingshu")) kv_assign(g_st.lingshu, sizeof(g_st.lingshu), val);
        else if (seq(key, "reason")) kv_assign(g_st.reason, sizeof(g_st.reason), val);
        else if (seq(key, "code")) kv_assign(g_st.code, sizeof(g_st.code), val);
        else if (seq(key, "options")) kv_assign(g_st.options, sizeof(g_st.options), val);
        else if (seq(key, "target_label")) kv_assign(g_st.target_label, sizeof(g_st.target_label), val);
        else if (seq(key, "status")) kv_assign(g_st.status, sizeof(g_st.status), val);
        else if (seq(key, "log")) kv_assign(g_st.logpath, sizeof(g_st.logpath), val);
        else if (seq(key, "disks")) parse_disks(val);
        else if (seq(key, "target")) g_st.target = atoi_simple(val);
        else if (seq(key, "progress")) g_st.progress = atoi_simple(val);
        else if (seq(key, "phase")) g_st.phase = atoi_simple(val);
        else if (seq(key, "retry")) g_st.retry = atoi_simple(val);
    }
    if (g_st.target < -1 || g_st.target >= g_st.ndisks) g_st.target = -1;
    if (g_st.progress < 0) g_st.progress = 0;
    if (g_st.progress > 100) g_st.progress = 100;
    if (g_st.phase < 0) g_st.phase = 0;
    if (g_st.phase > 3) g_st.phase = 3;
}

static int atoi_simple(const char *s)
{
    int sign = 1, v = 0;
    while (*s == ' ' || *s == '\t') s++;
    if (*s == '-') { sign = -1; s++; }
    while (*s >= '0' && *s <= '9') { v = v * 10 + (*s - '0'); s++; }
    return sign * v;
}

static long read_file_buf(const char *path, char *buf, long cap)
{
    long fd = sys_openat(path, O_RDONLY, 0), n, total = 0;
    if (fd < 0) return -1;
    while (total + 1 < cap) {
        n = sys_read(fd, buf + total, (u64)(cap - 1 - total));
        if (n == EINTR) continue;
        if (n <= 0) break;
        total += n;
    }
    sys_close(fd);
    buf[total] = 0;
    return total;
}

static int reload_state(void)
{
    char tmp[UI_BUF];
    long n = read_file_buf(STATE_PATH, tmp, sizeof(tmp));
    if (n < 0) return 0;
    if (g_state_loaded && n == g_raw_len) {
        int same = 1, i;
        for (i = 0; i < n; i++) if (tmp[i] != g_raw[i]) { same = 0; break; }
        if (same) return 0;
    }
    memcpy(g_raw, tmp, (u64)n);
    g_raw_len = (int)n;
    g_state_loaded = 1;
    char old_scene[16];
    int old_prog = g_st.progress, old_phase = g_st.phase;
    scopy(old_scene, g_st.scene, sizeof(old_scene));
    parse_state(g_raw);
    /* 自动重试安装时进度只允许前进：同一 install 场景内不允许回退。 */
    if (seq(old_scene, "install") && seq(g_st.scene, "install")) {
        if (g_st.progress < old_prog) g_st.progress = old_prog;
        if (g_st.phase < old_phase) g_st.phase = old_phase;
    }
    wstr("SY_UI_STATE scene="); wstr(g_st.scene);
    wstr(" target="); wu64((u64)(g_st.target + 1));
    wstr(" progress="); wu64((u64)g_st.progress);
    wstr(" disks="); wu64((u64)g_st.ndisks);
    wstr("\n");
    return 1;
}

/* ---------------- events ---------------- */
static long g_last_event_ms;
static void send_event(const char *ev)
{
    char path[64], tmp[64];
    long fd;
    scopy(path, EVENT_PATH, sizeof(path));
    scopy(tmp, EVENT_PATH, sizeof(tmp));
    u64 l = slen(tmp);
    scopy(tmp + l, ".tmp", sizeof(tmp) - l);
    fd = sys_openat(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    long rn = -1;
    if (fd >= 0) {
        sys_write(fd, ev, slen(ev));
        sys_write(fd, "\n", 1);
        sys_close(fd);
        rn = sys_renameat(tmp, path);
    }
    wstr("SY_UI_EVENT "); wstr(ev);
    if (fd < 0 || rn != 0) {
        wstr(" write_err fd="); wu64((u64)fd); wstr(" rename_rc="); wu64((u64)rn);
    }
    wstr("\n");
    g_last_event_ms = sys_clock_ms();
}

/* ---------------- layout ---------------- */
enum {
    B_NONE = 0, B_REFRESH, B_DETAIL, B_INSTALL, B_STOP, B_CONFIRM, B_LOGDETAIL, B_LOGCLOSE,
    B_REDETECT, B_RETRY, B_REPLACE_USB, B_EXIT, B_REBOOT, B_STAY
};
struct ubtn {
    int id;
    int x0, y0, x1, y1;
    char label[64];
    int style;      /* 0 secondary, 1 primary, 2 danger */
    int enabled;
    int mouse_only;
};
struct ulayout {
    int nbtn;
    struct ubtn btn[UI_MAX_BTNS];
    int focus;
    int card_y0[UI_MAX_DISKS], card_y1[UI_MAX_DISKS];
    int detail_x0, detail_y0, detail_x1, detail_y1;
};
static struct ulayout g_lo;

static void add_btn(struct ubtn *b, int id, const char *label, int style, int enabled, int mouse_only)
{
    b->id = id;
    scopy(b->label, label, sizeof(b->label));
    b->style = style;
    b->enabled = enabled;
    b->mouse_only = mouse_only;
}

static void layout_reset(void)
{
    memset(&g_lo, 0, sizeof(g_lo));
    g_lo.focus = 0;
}

static struct ubtn *layout_add(int id, const char *label, int style, int enabled, int mouse_only)
{
    if (g_lo.nbtn >= UI_MAX_BTNS) return 0;
    struct ubtn *b = &g_lo.btn[g_lo.nbtn++];
    add_btn(b, id, label, style, enabled, mouse_only);
    return b;
}

static int scene_is(const char *s) { return seq(g_st.scene, s); }

static int button_px(void) { return imax(18, imin(28, (int)g_h / 30)); }
static int title_px(void) { return imax(36, imin(76, (int)g_h / 10)); }
static int sub_px(void) { return imax(18, imin(30, (int)g_h / 28)); }
static int body_px(void) { return imax(18, imin(28, (int)g_h / 30)); }
static int small_px(void) { return imax(13, imin(21, (int)g_h / 44)); }
static int hero_px(void) { return imax(44, imin(104, (int)g_h / 8)); }

static void layout_buttons_row(int ids[], const char *labels[], int n, int styles[],
                               int y, int align_right, int enabled)
{
    int m = (int)g_w / 16;
    int gap = (int)g_w / 80;
    int i, widths[UI_MAX_BTNS], total = 0;
    int px = button_px();
    for (i = 0; i < n; i++) {
        widths[i] = text_width_px(labels[i], px) + (int)g_w / 14;
        if (widths[i] < (int)g_w / 9) widths[i] = (int)g_w / 9;
        total += widths[i];
        if (i) total += gap;
    }
    if (total > (int)g_w - 2 * m) {
        /* shrink padding to fit */
        int over = total - ((int)g_w - 2 * m);
        int each = over / n + 1;
        for (i = 0; i < n; i++) {
            widths[i] -= each;
            if (widths[i] < text_width_px(labels[i], px) + 16) widths[i] = text_width_px(labels[i], px) + 16;
        }
        total = 0;
        for (i = 0; i < n; i++) { total += widths[i]; if (i) total += gap; }
    }
    int x = align_right ? (int)g_w - m - total : m;
    int bh = px + (int)g_h / 24;
    if (bh < 38) bh = 38;
    for (i = 0; i < n; i++) {
        struct ubtn *b = layout_add(ids[i], labels[i], styles[i], enabled, 0);
        if (!b) break;
        b->x0 = x; b->y0 = y; b->x1 = x + widths[i]; b->y1 = y + bh;
        x += widths[i] + gap;
    }
}

static void layout_build(void)
{
    int M = (int)g_w / 16;
    int ybtn = (int)g_h - (int)g_h / 6;
    /* 键盘焦点必须跨帧保留：每帧 render 前都会重建按钮命中表，
     * 旧实现 layout_reset() 把 focus 清零，Tab 永远停在第一个按钮。 */
    int keep_focus = g_lo.focus;
    layout_reset();
    g_lo.focus = keep_focus;
    if (scene_is("disks")) {
        int ids[2] = {B_REFRESH, B_INSTALL};
        const char *labels[2] = {"刷新", "一键立国"};
        int styles[2] = {0, 1};
        layout_buttons_row(ids, labels, 2, styles, ybtn, 1, 1);
        g_lo.btn[1].enabled = (g_st.target >= 0 && g_st.target < g_st.ndisks);
        int py1 = (int)g_h * 74 / 100;
        int px0 = M, pad = (int)g_h / 32, bottom_reserve = (int)g_h / 16;
        int px = small_px();
        struct ubtn *det = layout_add(B_DETAIL, g_show_details ? "收起疆界" : "细看疆界", 0, 1, 0);
        if (det) {
            det->x0 = px0 + pad;
            det->y0 = py1 - bottom_reserve + (bottom_reserve - (px + 12)) / 2;
            det->x1 = det->x0 + text_width_px(det->label, px) + 18;
            det->y1 = det->y0 + px + 12;
        }
        g_lo.detail_x0 = det ? det->x0 : 0; g_lo.detail_y0 = det ? det->y0 : 0;
        g_lo.detail_x1 = det ? det->x1 : 0; g_lo.detail_y1 = det ? det->y1 : 0;
    } else if (scene_is("confirm")) {
        int mw = imin((int)g_w * 7 / 10, 980);
        int mx0 = ((int)g_w - mw) / 2, my1 = (int)g_h * 82 / 100;
        int gap = (int)g_w / 40;
        int bw = imw_calc(mw - gap * 3, 2);
        int bh = body_px() + (int)g_h / 22;
        int by = my1 - bh - (int)g_h / 18;
        struct ubtn *b1 = layout_add(B_STOP, "止 / 返回", 1, 1, 0);
        if (b1) { b1->x0 = mx0 + gap; b1->y0 = by; b1->x1 = b1->x0 + bw; b1->y1 = by + bh; }
        struct ubtn *b2 = layout_add(B_CONFIRM, "准 / 继续", 2, 1, 1);
        if (b2) { b2->x0 = mx0 + mw - gap - bw; b2->y0 = by; b2->x1 = mx0 + mw - gap; b2->y1 = by + bh; }
    } else if (scene_is("install")) {
        int px = small_px();
        int lw = text_width_px("查看详情", px) + 20;
        struct ubtn *b = layout_add(B_LOGDETAIL, "查看详情", 0, 1, 0);
        if (b) {
            b->x0 = ((int)g_w - lw) / 2; b->y0 = (int)g_h * 86 / 100;
            b->x1 = b->x0 + lw; b->y1 = b->y0 + px + 10;
        }
        /* 详情浮层的【收起】按钮也登记进命中表，否则鼠标点不到关闭。 */
        int opx = ((int)g_w - imin((int)g_w * 72 / 100, 900)) / 2;
        (void)opx;
        int lpx0 = (int)g_w * 14 / 100, lpx1 = (int)g_w * 86 / 100;
        int lpy1 = (int)g_h * 86 / 100;
        int lpad = (int)g_w / 40;
        int lbx1 = lpx1 - lpad;
        int lbx0 = lbx1 - text_width_px("收起", body_px()) - (int)g_w / 16;
        int lby1 = lpy1 - lpad / 2;
        int lby0 = lby1 - (body_px() + (int)g_h / 24);
        struct ubtn *lc = layout_add(B_LOGCLOSE, "收起", 1, 1, 0);
        if (lc) { lc->x0 = lbx0; lc->y0 = lby0; lc->x1 = lbx1; lc->y1 = lby1; }
    } else if (scene_is("done")) {
        int ids[2] = {B_STAY, B_REBOOT};
        const char *labels[2] = {"暂不重启", "立即重启"};
        int styles[2] = {0, 1};
        layout_buttons_row(ids, labels, 2, styles, ybtn, 1, 1);
    } else if (scene_is("fail")) {
        int ids[UI_MAX_OPTIONS], styles[UI_MAX_OPTIONS];
        const char *labels[UI_MAX_OPTIONS];
        int n = 0;
        const char *p = g_st.options;
        while (*p && n < UI_MAX_OPTIONS) {
            char opt[24];
            u64 k = 0;
            while (*p && *p != ',' && k + 1 < sizeof(opt)) opt[k++] = *p++;
            opt[k] = 0;
            if (*p == ',') p++;
            if (!opt[0]) continue;
            if (seq(opt, "redetect")) { ids[n] = B_REDETECT; labels[n] = "重新检测"; styles[n] = 0; }
            else if (seq(opt, "retry")) { ids[n] = B_RETRY; labels[n] = "再试一次"; styles[n] = 0; }
            else if (seq(opt, "replace_usb")) { ids[n] = B_REPLACE_USB; labels[n] = "换个 U 盘重做安装盘"; styles[n] = 0; }
            else { ids[n] = B_EXIT; labels[n] = "安全退出"; styles[n] = (n == 0 ? 1 : 0); }
            n++;
        }
        if (n == 0) { ids[0] = B_EXIT; labels[0] = "安全退出"; styles[0] = 1; n = 1; }
        layout_buttons_row(ids, labels, n, styles, ybtn, 1, 1);
    } else if (scene_is("stay")) {
        /* no buttons: shell powers off shortly */
    }
    /* 布局变化（按钮禁用/列表缩短）后把焦点夹回可用按钮，避免停在禁用项上。 */
    if (g_lo.focus < 0 || g_lo.focus >= g_lo.nbtn) g_lo.focus = 0;
    if (g_lo.nbtn > 0) {
        int i, start = g_lo.focus, ok = 0;
        for (i = 0; i < g_lo.nbtn; i++) {
            int k = (start + i) % g_lo.nbtn;
            if (g_lo.btn[k].enabled && !g_lo.btn[k].mouse_only) { g_lo.focus = k; ok = 1; break; }
        }
        if (!ok) g_lo.focus = 0;
    }
}

/* forward declaration for layout helper */
static int imw_calc(int avail, int n) { return (avail - (n - 1) * 12) / n; }

/* ---------------- drawing helpers ---------------- */
static u32 lerp_rgb(u32 a, u32 b, int t)
{
    if (t < 0) t = 0;
    if (t > 255) t = 255;
    u32 ar = (a >> 16) & 255, ag = (a >> 8) & 255, ab = a & 255;
    u32 br = (b >> 16) & 255, bg = (b >> 8) & 255, bb = b & 255;
    return (((ar * (255 - t) + br * t) / 255) << 16) |
           (((ag * (255 - t) + bg * t) / 255) << 8) |
           ((ab * (255 - t) + bb * t) / 255);
}

static void fill_ellipse(int cx, int cy, int rx, int ry, u32 rgb, int a)
{
    int y;
    if (rx <= 0 || ry <= 0) return;
    long long rx2 = (long long)rx * rx, ry2 = (long long)ry * ry;
    for (y = -ry; y <= ry; y++) {
        long long v = rx2 - rx2 * y * y / ry2;
        int span = isqrt_simple((int)(v > 0 ? v : 0));
        fill_span(cy + y, cx - span, cx + span + 1, rgb, a);
    }
}

static const int SIN_TAB[91] = {
    0, 71, 143, 214, 286, 357, 428, 499, 570, 641, 711, 782, 852, 921, 991, 1060,
    1129, 1198, 1266, 1334, 1401, 1468, 1534, 1600, 1666, 1731, 1796, 1860, 1923, 1986, 2048, 2110,
    2171, 2231, 2290, 2349, 2408, 2465, 2522, 2578, 2633, 2687, 2741, 2793, 2845, 2896, 2946, 2996,
    3044, 3091, 3138, 3183, 3228, 3271, 3314, 3355, 3396, 3435, 3474, 3511, 3547, 3582, 3617, 3650,
    3681, 3712, 3742, 3770, 3798, 3824, 3849, 3873, 3896, 3917, 3937, 3956, 3974, 3991, 4006, 4021,
    4034, 4046, 4056, 4065, 4074, 4080, 4086, 4090, 4094, 4095, 4096
};
static int isin(int deg)
{
    deg %= 360; if (deg < 0) deg += 360;
    if (deg <= 90) return SIN_TAB[deg];
    if (deg <= 180) return SIN_TAB[180 - deg];
    if (deg <= 270) return -SIN_TAB[deg - 180];
    return -SIN_TAB[360 - deg];
}
static int icos(int deg) { return isin(deg + 90); }

static void draw_taiji(int cx, int cy, int r, int rot, u32 col_a, u32 col_b)
{
    int y, x, r2 = r * r, half2 = (r / 2) * (r / 2), dot2 = (r / 6) * (r / 6);
    int s = isin(rot), c = icos(rot);
    for (y = -r; y <= r; y++) {
        int span = isqrt_simple(r2 - y * y);
        for (x = -span; x <= span; x++) {
            int xr = (x * c + y * s) / 4096;
            int yr = (-x * s + y * c) / 4096;
            int dark = (yr < 0);
            /* top small circle flips to dark; bottom small circle flips to light */
            if (xr * xr + (yr + r / 2) * (yr + r / 2) <= half2) dark = 1;
            if (xr * xr + (yr - r / 2) * (yr - r / 2) <= half2) dark = 0;
            if (xr * xr + (yr + r / 2) * (yr + r / 2) <= dot2) dark = 0;
            if (xr * xr + (yr - r / 2) * (yr - r / 2) <= dot2) dark = 1;
            put_px_raw(cx + x, cy + y, dark ? col_b : col_a);
        }
    }
    ring(cx, cy, r + 2, imax(2, r / 36), 0xD8B56A, 220);
}

static void draw_check(int cx, int cy, int r, u32 color)
{
    fill_disc(cx, cy, r, color, 235);
    int i;
    for (i = 0; i < r / 2; i++) {
        put_px_raw(cx - r / 3 + i, cy + i / 2, 0x102426);
        put_px_raw(cx - r / 3 + i, cy + i / 2 + 1, 0x102426);
        put_px_raw(cx + i / 2, cy + r / 5 - i, 0x102426);
        put_px_raw(cx + i / 2, cy + r / 5 - i + 1, 0x102426);
    }
}

static void draw_lock(int x, int y, int s, u32 color)
{
    fill_rrect(x, y + s / 3, x + s, y + s + s / 4, s / 8, color, 220);
    ring(x + s / 2, y + s / 3, s * 2 / 5, imax(2, s / 9), color, 220);
    fill_rect(x + s / 2 - s / 16, y + s * 2 / 3, x + s / 2 + s / 16, y + s * 5 / 6, 0x102426, 255);
}

static void draw_hairpin(int cx, int cy, int s, u32 color)
{
    fill_disc(cx, cy, s, color, 80);
    ring(cx, cy, s, imax(1, s / 8), color, 220);
    fill_rect(cx - s / 5, cy - s * 3 / 2, cx - s / 5 + imax(2, s / 7), cy + s / 2, color, 220);
    ring(cx + s / 5, cy, s / 3, imax(1, s / 10), color, 200);
}

static void draw_backdrop(void)
{
    int W = (int)g_w, H = (int)g_h;
    int y, x;
    for (y = 0; y < H; y++) {
        u32 c = lerp_rgb(0x051317, 0x0C282B, y * 255 / H);
        fill_span(y, 0, W, c, 255);
    }
    /* ink-wash blobs */
    fill_ellipse(W / 8, H / 5, W / 5, H / 6, 0x1D4A4B, 38);
    fill_ellipse(W * 7 / 8, H * 4 / 5, W / 4, H / 5, 0x143B3D, 46);
    fill_ellipse(W / 2, H * 9 / 10, W / 2, H / 9, 0x020B0E, 90);
    /* gold frame lines */
    int m = W / 40;
    fill_rect(m, m, W - m, m + 1, 0xD8B56A, 90);
    fill_rect(m, H - m - 1, W - m, H - m, 0xD8B56A, 90);
    fill_rect(m, m, m + 1, H - m, 0xD8B56A, 90);
    fill_rect(W - m - 1, m, W - m, H - m, 0xD8B56A, 90);
    /* subtle wave line */
    for (x = m + W / 12; x < W - m - W / 12; x++) {
        int yy = H * 27 / 100 + (isin((x % W) * 360 / W) * H / 900);
        fill_px(x, yy, 0xD8B56A, 35);
    }
    (void)y;
}

static void draw_header(const char *step_highlight)
{
    int W = (int)g_w, H = (int)g_h;
    int M = W / 16;
    int sm = small_px();
    int seal = sm + 16;
    /* red seal with 枢元 */
    fill_rrect(M, M * 3 / 4, M + seal, M * 3 / 4 + seal, seal / 6, 0xA43A2C, 235);
    rrect_border(M, M * 3 / 4, M + seal, M * 3 / 4 + seal, seal / 6, 0xF0D79A, 180, 1);
    draw_text_center(M + seal / 2, M * 3 / 4 + seal / 6, sm - 2, 0xF6E7C8, 240, "枢元");
    draw_text(M + seal + sm / 2, M * 3 / 4 + seal / 6, sm, 0xD8B56A, 230, "营室 · 安装向导");
    /* step markers top-right */
    const char *steps[4] = {"启卷", "勘定", "铸基", "归位"};
    int sw = text_width_px("归位", sm) + sm;
    int sx = W - M - sw * 4;
    int i;
    for (i = 0; i < 4; i++) {
        int active = step_highlight && seq(step_highlight, steps[i]);
        int cx = sx + i * sw + sw / 2;
        int cy = M * 3 / 4 + seal / 2;
        fill_disc(cx - sw / 2 + sm / 4, cy, imax(3, sm / 4), active ? 0xD8B56A : 0x536463, active ? 235 : 150);
        draw_text(sx + i * sw + sm / 2 + sm / 6, cy - sm / 2, sm - 3, active ? 0xF3E7CC : 0x7F9491, active ? 240 : 190, steps[i]);
    }
    (void)H;
}

static void draw_title_block(const char *title, const char *sub, const char *ling)
{
    int W = (int)g_w, H = (int)g_h;
    int M = W / 16;
    int tp = title_px();
    int sp = sub_px();
    int bp = body_px();
    int ty = H * 11 / 100;
    int sy = ty + tp + H / 80;
    draw_text(M, ty, tp, 0xF3E7CC, 250, title);
    draw_text(M, sy, sp, 0xB9C8C2, 235, sub ? sub : "");
    /* Lingshu guidance band：排在副标题下方，不能与副标题/下方卷轴面板重叠。 */
    int ly = sy + sp + H / 45;
    int hs = bp;
    draw_hairpin(M + hs, ly + hs / 2, hs, 0xD8B56A);
    draw_text(M + hs * 2 + bp / 2, ly, bp, 0xE7D9BA, 240, ling ? ling : "");
}

static void draw_scroll_panel(int x0, int y0, int x1, int y1)
{
    int r = (int)g_h / 42;
    fill_rrect(x0 + 4, y0 + 5, x1 + 4, y1 + 5, r, 0x010607, 120);
    fill_rrect(x0, y0, x1, y1, r, 0x0E2729, 242);
    rrect_border(x0, y0, x1, y1, r, 0xD8B56A, 170, imax(1, (int)g_h / 500));
    /* scroll rods */
    fill_rrect(x0 - 8, y0 + r / 2, x0, y1 - r / 2, 3, 0xB58F4E, 220);
    fill_rrect(x1, y0 + r / 2, x1 + 8, y1 - r / 2, 3, 0xB58F4E, 220);
    fill_disc(x0 - 4, y0 + r / 2, 5, 0xE5C682, 230);
    fill_disc(x0 - 4, y1 - r / 2, 5, 0xE5C682, 230);
    fill_disc(x1 + 4, y0 + r / 2, 5, 0xE5C682, 230);
    fill_disc(x1 + 4, y1 - r / 2, 5, 0xE5C682, 230);
}

static void draw_button(struct ubtn *b, int focused, int hover)
{
    int r = (int)g_h / 55;
    u32 fill, border, text;
    int alpha = 245;
    if (!b->enabled) {
        fill = 0x263436; border = 0x4E5E5D; text = 0x7A8B88; alpha = 190;
    } else if (b->style == 1) {
        fill = hover ? 0xF0D28E : 0xD8B56A; border = 0xF8E4B2; text = 0x142426;
    } else if (b->style == 2) {
        fill = hover ? 0xC64C38 : 0xA63A2C; border = 0xE88C76; text = 0xF8EBD8;
    } else {
        fill = hover ? 0x1B3E3F : 0x123133; border = 0xD8B56A; text = 0xF0E2C6;
    }
    if (focused && b->enabled) {
        int pad = imax(3, (int)g_h / 220);
        fill_rrect(b->x0 - pad, b->y0 - pad, b->x1 + pad, b->y1 + pad, r + pad, 0xF6DFA3, 70);
        rrect_border(b->x0 - pad, b->y0 - pad, b->x1 + pad, b->y1 + pad, r + pad, 0xF6DFA3, 235, 2);
    }
    fill_rrect(b->x0, b->y0, b->x1, b->y1, r, fill, alpha);
    rrect_border(b->x0, b->y0, b->x1, b->y1, r, border, b->enabled ? 235 : 150, imax(1, (int)g_h / 420));
    int px = button_px();
    int tw = text_width_px(b->label, px);
    draw_text((b->x0 + b->x1 - tw) / 2, (b->y0 + b->y1 - px) / 2 - px / 12, px, text,
              b->enabled ? 250 : 190, b->label);
}

static void draw_buttons(int hover_id)
{
    int i;
    for (i = 0; i < g_lo.nbtn; i++) {
        struct ubtn *b = &g_lo.btn[i];
        if (!b->id) continue;
        draw_button(b, i == g_lo.focus, b->id == hover_id);
    }
}

static void draw_footer(void)
{
    int W = (int)g_w, H = (int)g_h;
    int sp = small_px();
    draw_text(W / 16, H - H / 28, sp, 0x708582, 190, "古典叙事 · 现代工程");
}

/* ---------------- scenes ---------------- */
static void draw_scene_boot(int now)
{
    int W = (int)g_w, H = (int)g_h;
    draw_backdrop();
    draw_header("启卷");
    int r = (int)H / 6;
    int cx = W / 2, cy = H * 53 / 100;
    draw_taiji(cx, cy, r, (now / 40) % 360, 0xF2E4C8, 0x0E2729);
    draw_text_center(cx, H * 76 / 100, title_px() * 7 / 10, 0xF3E7CC, 245, "营室启卷");
    draw_text_center(cx, H * 86 / 100, body_px(), 0xD8B56A, 230, "正在准备营室");
    draw_text_center(cx, H * 91 / 100, small_px(), 0x9BAEAA, 200, "主君，营室已备。");
    draw_footer();
}

static void draw_disk_card(int idx, int y0, int y1, int x0, int x1, int compact)
{
    struct udisk *d = &g_st.disks[idx];
    int selected = (idx == g_st.target) && !d->locked;
    int bp = compact ? body_px() * 3 / 4 : body_px();
    int sp = compact ? small_px() * 3 / 4 : small_px();
    int r = (int)g_h / 52;
    int text_block = bp + sp / 2 + sp;
    if (text_block < 8) text_block = 8;
    u32 fill = d->locked ? 0x1A2628 : (selected ? 0x1C4543 : 0x123133);
    u32 border = d->locked ? 0x667674 : (selected ? 0xF0D28E : 0x6E8B86);
    if (selected) {
        fill_rrect(x0 - 3, y0 - 3, x1 + 3, y1 + 3, r + 3, 0xF0D28E, 60);
    }
    fill_rrect(x0, y0, x1, y1, r, fill, 242);
    rrect_border(x0, y0, x1, y1, r, border, d->locked ? 170 : 230, selected ? imax(2, (int)g_h / 300) : 1);
    int tx = x0 + (compact ? bp : bp);
    int ty = y0 + (y1 - y0 - text_block) / 2;
    draw_text(tx, ty, bp, d->locked ? 0x879592 : 0xF3E7CC, 245, d->model[0] ? d->model : "内置硬盘");
    draw_text(tx, ty + bp + sp / 2, sp, d->locked ? 0x71807E : 0xB9C8C2, 220, d->size);
    if (d->locked) {
        int ls = bp;
        int mid = y0 + (y1 - y0) / 2;
        int tw = text_width_px("已锁定", sp);
        draw_lock(x1 - bp - ls, mid - ls / 2, ls, 0x9BAEAA);
        draw_text(x1 - bp - ls - sp / 2 - tw, mid - sp / 2, sp, 0x9BAEAA, 220, "已锁定");
    } else if (selected) {
        int cs = bp + 4;
        int mid = y0 + (y1 - y0) / 2;
        int tw = text_width_px("已选择", sp);
        draw_check(x1 - bp - cs, mid, cs / 2, 0xD8B56A);
        draw_text(x1 - bp - cs - cs / 2 - sp / 2 - tw, mid - sp / 2, sp, 0xE7D9BA, 230, "已选择");
    } else {
        int mid = y0 + (y1 - y0) / 2;
        draw_text(x1 - bp - text_width_px("内置硬盘", sp), mid - sp / 2, sp, 0x8FA5A0, 210, "内置硬盘");
    }
    g_lo.card_y0[idx] = y0;
    g_lo.card_y1[idx] = y1;
}

static void draw_details_overlay(int px0, int py0, int px1, int py1)
{
    int W = (int)g_w, H = (int)g_h;
    int r = (int)H / 42;
    fill_rrect(px0, py0, px1, py1, r, 0x0B2224, 250);
    rrect_border(px0, py0, px1, py1, r, 0xD8B56A, 230, 2);
    int M = W / 16;
    int tp = title_px() * 6 / 10;
    int bp = body_px(), sp = small_px();
    int x = px0 + M / 2;
    int y = py0 + H / 30;
    draw_text(x, y, tp, 0xF3E7CC, 240, "细看疆界");
    y += tp + H / 60;
    draw_text(x, y, sp, 0xB9C8C2, 230, "维岳是系统区，太仓是数据与算力区；普通安装无需调整。");
    y += sp + H / 35;
    int bar_w = (px1 - px0) - M;
    int bw = bar_w * 32 / 100;
    fill_rrect(x, y, x + bw, y + H / 18, 8, 0x1E4B49, 250);
    rrect_border(x, y, x + bw, y + H / 18, 8, 0xD8B56A, 220, 1);
    draw_text_center(x + bw / 2, y + (H / 18 - sp) / 2, sp, 0xF3E7CC, 240, "维岳 · 系统区");
    fill_rrect(x + bw + 8, y, x + bar_w, y + H / 18, 8, 0x2B3E3A, 250);
    rrect_border(x + bw + 8, y, x + bar_w, y + H / 18, 8, 0xB58F4E, 220, 1);
    draw_text_center((x + bw + 8 + x + bar_w) / 2, y + (H / 18 - sp) / 2, sp, 0xF3E7CC, 240, "太仓 · 数据与算力区");
    y += H / 18 + H / 35;
    draw_text(x, y, bp, 0xE7D9BA, 235, "维岳 · 系统区：存放枢元 OS 系统文件");
    y += bp + H / 70;
    draw_text(x, y, bp, 0xE7D9BA, 235, "太仓 · 数据与算力区：存放您的资料与本地算力数据");
    (void)W;
}

static void draw_scene_disks(int hover_id)
{
    int W = (int)g_w, H = (int)g_h;
    int M = W / 16;
    draw_backdrop();
    draw_header("勘定");
    draw_title_block(g_st.title[0] ? g_st.title : "选择要安装的硬盘",
                    g_st.subtitle[0] ? g_st.subtitle : "请选择要将枢元 OS 安装到的硬盘",
                    g_st.lingshu);
    int px0 = M, py0 = H * 33 / 100, px1 = W - M, py1 = H * 76 / 100;
    draw_scroll_panel(px0, py0, px1, py1);
    int n = g_st.ndisks;
    if (n > UI_MAX_DISKS) n = UI_MAX_DISKS;
    int pad = H / 32;
    int nshow = n;
    int compact = (nshow >= 5);
    int bottom_reserve = compact ? H / 20 : H / 16;
    int gap = compact ? H / 120 : H / 80;
    if (nshow > 0) {
        int avail = (py1 - py0) - pad * 2 - bottom_reserve - gap * (nshow - 1);
        int ch = avail / nshow;
        if (ch > H / 7) ch = H / 7;
        if (ch < H / 13) ch = H / 13;
        int total = ch * nshow + gap * (nshow - 1);
        int y = py0 + (py1 - py0 - bottom_reserve - total) / 2 + 2;
        int i;
        for (i = 0; i < nshow; i++) {
            draw_disk_card(i, y, y + ch, px0 + pad, px1 - pad, compact);
            y += ch + gap;
        }
    } else {
        draw_text_center(W / 2, (py0 + py1) / 2 - body_px(), body_px(), 0xB9C8C2, 230, "未发现可用的内置硬盘");
    }
    /* detail toggle is the third button added by layout_build() */
    draw_buttons(hover_id);
    if (g_show_details) {
        draw_details_overlay(px0, py0, px1, py1);
        int i;
        for (i = 0; i < g_lo.nbtn; i++) {
            if (g_lo.btn[i].id == B_DETAIL) draw_button(&g_lo.btn[i], i == g_lo.focus, hover_id == B_DETAIL);
        }
    }
    draw_footer();
}

static void draw_scene_confirm(int hover_id)
{
    int W = (int)g_w, H = (int)g_h;
    int M = W / 16;
    draw_backdrop();
    draw_header("勘定");
    draw_title_block("疆界勘定", "请确认是否清空所选硬盘", g_st.lingshu);
    /* dim veil */
    fill_rect(0, 0, W, H, 0x020708, 130);
    int mw = imin(W * 7 / 10, 980);
    int mx0 = (W - mw) / 2, mx1 = mx0 + mw;
    int my0 = H * 2 / 10, my1 = H * 82 / 100;
    int r = H / 42;
    fill_rrect(mx0 + 5, my0 + 6, mx1 + 5, my1 + 6, r, 0x000000, 150);
    fill_rrect(mx0, my0, mx1, my1, r, 0x1B1615, 252);
    rrect_border(mx0, my0, mx1, my1, r, 0xC14A36, 245, imax(2, H / 300));
    int pad = W / 26;
    int tp = title_px() * 7 / 10;
    int bp = body_px();
    int sp = small_px();
    int y = my0 + pad / 2;
    draw_text(mx0 + pad, y, tp, 0xF4D8C4, 248, "将清空该硬盘所有数据");
    y += tp + H / 40;
    fill_rect(mx0 + pad, y, mx1 - pad, y + 1, 0xC14A36, 170);
    y += H / 32;
    draw_text(mx0 + pad, y, bp, 0xF3E7CC, 245, "所选硬盘：");
    draw_text(mx0 + pad + text_width_px("所选硬盘：", bp), y, bp, 0xF0D28E, 250,
              g_st.target_label[0] ? g_st.target_label : "内置硬盘");
    y += bp + H / 36;
    draw_text(mx0 + pad, y, bp, 0xE7D9BA, 235, "此操作不可撤销，请确认是否继续。");
    y += bp + H / 36;
    draw_text(mx0 + pad, y, sp, 0xB9C8C2, 220, "默认选中【止】。如确要继续，请用鼠标点击【准】。");
    draw_buttons(hover_id);
    (void)M;
}

static void draw_log_overlay(void)
{
    int W = (int)g_w, H = (int)g_h;
    int px0 = W * 14 / 100, px1 = W * 86 / 100, py0 = H * 12 / 100, py1 = H * 86 / 100;
    int r = H / 45;
    fill_rect(0, 0, W, H, 0x020708, 150);
    fill_rrect(px0, py0, px1, py1, r, 0x081A1C, 250);
    rrect_border(px0, py0, px1, py1, r, 0xD8B56A, 200, 1);
    int pad = W / 40;
    int tp = body_px() + 4;
    int sp = small_px() - 1;
    if (sp < 11) sp = 11;
    draw_text(px0 + pad, py0 + pad / 2, tp, 0xF3E7CC, 240, "安装详情");
    char buf[4096];
    long n = read_file_buf(g_st.logpath, buf, sizeof(buf));
    int lines = 0, i = 0;
    const int max_lines = 18;
    char *line_start[64];
    int line_len[64];
    if (n > 0) {
        int start = 0;
        for (i = 0; i <= n; i++) {
            if (i == n || buf[i] == '\n') {
                if (i > start && buf[i - 1] == '\r') buf[i - 1] = 0;
                if (lines < 64) { line_start[lines] = buf + start; line_len[lines] = i - start; lines++; }
                start = i + 1;
            }
        }
    }
    int y = py0 + pad / 2 + tp + pad / 2;
    int lh = sp + 6;
    int bx1 = px1 - pad, bx0 = bx1 - text_width_px("收起", body_px()) - W / 16;
    int by1 = py1 - pad / 2, by0 = by1 - (body_px() + H / 24);
    int first = lines > max_lines ? lines - max_lines : 0;
    if (lines == 0) draw_text(px0 + pad, y, sp, 0x9BAEAA, 220, "暂无详情");
    for (i = first; i < lines; i++) {
        y = draw_log_segment_wrap(px0 + pad, y, px1 - px0 - pad * 2, sp, lh, by0 - sp, line_start[i], line_len[i]);
        if (y < 0) break;
    }
    struct ubtn b;
    add_btn(&b, B_LOGCLOSE, "收起", 1, 1, 0);
    b.x0 = bx0; b.y0 = by0; b.x1 = bx1; b.y1 = by1;
    draw_button(&b, 0, g_hover_id == B_LOGCLOSE);
}

static void draw_scene_install(int now, int hover_id)
{
    int W = (int)g_w, H = (int)g_h;
    draw_backdrop();
    draw_header("铸基");
    int r = H / 6;
    int cx = W / 2, cy = H * 42 / 100;
    draw_taiji(cx, cy, r, (now / 45) % 360, 0xF2E4C8, 0x0E2729);
    /* four phase nodes around taiji */
    int ph;
    for (ph = 0; ph < 4; ph++) {
        int ang = -90 + ph * 90;
        int rr = r + H / 22;
        int nx = cx + rr * icos(ang) / 4096;
        int ny = cy + rr * isin(ang) / 4096;
        u32 col = ph < g_st.phase ? 0xB58F4E : (ph == g_st.phase ? 0xF6DFA3 : 0x536463);
        fill_disc(nx, ny, imax(5, H / 90), col, ph <= g_st.phase ? 235 : 150);
        if (ph == g_st.phase) ring(nx, ny, imax(7, H / 64), 2, 0xF6DFA3, 160);
    }
    int sp = sub_px();
    draw_text_center(W / 2, H * 62 / 100, sp, 0xF3E7CC, 248, "正在安装枢元 OS，请稍候");
    /* progress bar */
    int bw = W * 52 / 100, bh = imax(12, H / 52);
    int bx = (W - bw) / 2, by = H * 70 / 100;
    fill_rrect(bx, by, bx + bw, by + bh, bh / 2, 0x1C3435, 250);
    rrect_border(bx, by, bx + bw, by + bh, bh / 2, 0xB58F4E, 210, 1);
    int prog = g_st.progress;
    int fw = bw * prog / 100;
    if (fw > bh) fill_rrect(bx, by, bx + fw, by + bh, bh / 2, 0xD8B56A, 250);
    else if (fw > 0) fill_rrect(bx, by, bx + bh, by + bh, bh / 2, 0xD8B56A, 250);
    char pct[16];
    int v = prog, k = 0;
    if (v == 0) pct[k++] = '0';
    else { char t[8]; int j = 0; while (v) { t[j++] = (char)('0' + v % 10); v /= 10; } while (j) pct[k++] = t[--j]; }
    pct[k++] = '%'; pct[k] = 0;
    draw_text(bx + bw + W / 60, by - (small_px() - bh) / 2, small_px(), 0xF0D28E, 230, pct);
    /* phase captions (ambient only) */
    const char *phases[4] = {"勘定疆界", "铺设维岳", "造梁定枢", "验印归位"};
    int sm = small_px();
    int slot = bw / 4;
    for (ph = 0; ph < 4; ph++) {
        int col = ph == g_st.phase ? 0xF6DFA3 : (ph < g_st.phase ? 0xC9A45E : 0xA7B9B4);
        draw_text_center(bx + slot * ph + slot / 2, by + bh + H / 40, sm, col, ph <= g_st.phase ? 245 : 220, phases[ph]);
    }
    draw_text_center(W / 2, H * 79 / 100, body_px(), 0xF4D8C4, 240, "请勿关机或拔出 U 盘");
    int i;
    for (i = 0; i < g_lo.nbtn; i++) {
        if (g_lo.btn[i].id == B_LOGDETAIL) draw_button(&g_lo.btn[i], 0, hover_id == B_LOGDETAIL);
    }
    draw_footer();
    if (g_show_log) draw_log_overlay();
}

static void draw_scene_done(int stay, int hover_id)
{
    int W = (int)g_w, H = (int)g_h;
    draw_backdrop();
    draw_header("归位");
    int seal = imin(H / 4, 210);
    int sx = (W - seal) / 2, sy = H * 22 / 100;
    fill_rrect(sx, sy, sx + seal, sy + seal, seal / 8, stay ? 0x8C3126 : 0xA43A2C, 245);
    rrect_border(sx, sy, sx + seal, sy + seal, seal / 8, 0xF0D79A, 235, imax(2, H / 300));
    int hp = hero_px() * 2 / 3;
    draw_text_center(W / 2, sy + (seal - hp) / 2, hp, 0xF8ECD5, 250, "准");
    draw_text_center(W / 2, H * 56 / 100, title_px() * 8 / 10, 0xF3E7CC, 250, "安装完成");
    draw_text_center(W / 2, H * 67 / 100, sub_px(), 0xE7D9BA, 240,
                     stay ? "正在安全关机，请拔出 U 盘后再断电。" : "请拔出安装 U 盘，然后重启。");
    int ly = H * 76 / 100;
    int bp = body_px();
    /* 玉簪图标半径 = bp，必须留出 bp/2 间隙，否则压住“主君…”首字。 */
    draw_hairpin(W / 2 - text_width_px(g_st.lingshu, bp) / 2 - bp * 3 / 2, ly + bp / 2, bp, 0xD8B56A);
    draw_text_center(W / 2, ly, bp, 0xD8B56A, 235, g_st.lingshu);
    if (!stay) draw_buttons(hover_id);
    draw_footer();
}

static void draw_scene_fail(int hover_id)
{
    int W = (int)g_w, H = (int)g_h;
    int M = W / 16;
    draw_backdrop();
    draw_header("勘定");
    draw_title_block(g_st.title[0] ? g_st.title : "安装未完成",
                    "请按下方选项处理", g_st.lingshu);
    int px0 = M, py0 = H * 33 / 100, px1 = W - M, py1 = H * 76 / 100;
    draw_scroll_panel(px0, py0, px1, py1);
    int pad = W / 22;
    int bp = body_px() + 2;
    int sp = small_px();
    const char *reason = g_st.reason[0] ? g_st.reason : "暂时无法完成安装，请重新检测或安全退出。";
    int used = draw_text_wrap(px0 + pad, py0 + pad, (px1 - px0) - pad * 2, bp, H / 60, 0xF3E7CC, 245, reason, 4);
    int cy = py1 - pad - sp - 4;
    if (used > 0 && py0 + pad + used * (bp + H / 60) + sp > cy) cy = py0 + pad + used * (bp + H / 60);
    draw_text(px0 + pad, cy, sp, 0xC14A36, 235, "诊断码：");
    draw_text(px0 + pad + text_width_px("诊断码：", sp), cy, sp, 0xF0D28E, 240, g_st.code[0] ? g_st.code : "E-UNKNOWN");
    draw_text(px1 - pad - text_width_px("可将诊断码交客服查看", sp), cy, sp, 0x8FA5A0, 210, "可将诊断码交客服查看");
    draw_buttons(hover_id);
    draw_footer();
}

static void render(int now, int hover_id)
{
    if (scene_is("disks")) draw_scene_disks(hover_id);
    else if (scene_is("confirm")) draw_scene_confirm(hover_id);
    else if (scene_is("install")) draw_scene_install(now, hover_id);
    else if (scene_is("done")) draw_scene_done(0, hover_id);
    else if (scene_is("stay")) draw_scene_done(1, hover_id);
    else if (scene_is("fail")) draw_scene_fail(hover_id);
    else draw_scene_boot(now);
}

static void draw_cursor(int x, int y)
{
    int i;
    for (i = 0; i < 15; i++) {
        fill_span(y + i, x, x + i * 2 / 3 + 2, 0x08191B, 230);
        fill_span(y + i, x + 1, x + i * 2 / 3 + 1, 0xF6DFA3, 255);
    }
    fill_span(y + 13, x + 4, x + 9, 0xF6DFA3, 255);
}

/* ---------------- input ---------------- */
#define MAX_INPUTS 12
struct uinput {
    long fd;
    int has_abs;
    int minx, maxx, miny, maxy;
    int curx, cury, has_x, has_y;
};
static struct uinput g_in[MAX_INPUTS];
static int g_nin;
static int g_mx, g_my;
static int g_mdown, g_press_id, g_press_x, g_press_y;
static int g_dirty;
static char g_prev_scene[16];

static long ev_ioctl_abs(long fd, int axis, int *minv, int *maxv)
{
    int buf[6];
    unsigned long req = 0x80184540UL | (unsigned long)(0x40 + axis);
    long r = sys_ioctl(fd, req, buf);
    if (r == 0) { *minv = buf[1]; *maxv = buf[2]; }
    return r;
}

static int input_init(void)
{
    int i;
    g_nin = 0;
    for (i = 0; i < MAX_INPUTS; i++) {
        char path[32];
        if (i < 10) {
            scopy(path, "/dev/input/event0", sizeof(path));
            path[16] = (char)('0' + i);
        } else {
            scopy(path, "/dev/input/event10", sizeof(path));
            path[16] = '1';
            path[17] = (char)('0' + (i - 10));
        }
        long fd = sys_openat(path, O_RDONLY | O_NONBLOCK, 0);
        if (fd < 0) continue;
        struct uinput *in = &g_in[g_nin++];
        memset(in, 0, sizeof(*in));
        in->fd = fd;
        in->minx = 0; in->maxx = 32767; in->miny = 0; in->maxy = 32767;
        if (ev_ioctl_abs(fd, ABS_X, &in->minx, &in->maxx) == 0) in->has_abs = 1;
        ev_ioctl_abs(fd, ABS_Y, &in->miny, &in->maxy);
    }
    return g_nin;
}

static int hit_button(int x, int y)
{
    int i;
    for (i = 0; i < g_lo.nbtn; i++) {
        struct ubtn *b = &g_lo.btn[i];
        if (x >= b->x0 && x < b->x1 && y >= b->y0 && y < b->y1) return b->id;
    }
    return B_NONE;
}

static int button_index(int id)
{
    int i;
    for (i = 0; i < g_lo.nbtn; i++) if (g_lo.btn[i].id == id) return i;
    return -1;
}

static void trigger_button(int id)
{
    if (id == B_NONE) return;
    int idx = button_index(id);
    if (idx >= 0 && !g_lo.btn[idx].enabled) return;
    if (id == B_DETAIL) { g_show_details = !g_show_details; g_dirty = 1; return; }
    if (id == B_LOGDETAIL) { g_show_log = !g_show_log; g_dirty = 1; return; }
    if (id == B_LOGCLOSE) { g_show_log = 0; g_dirty = 1; return; }
    if (id == B_REFRESH) send_event("refresh");
    else if (id == B_INSTALL) send_event("install");
    else if (id == B_STOP) send_event("stop");
    else if (id == B_CONFIRM) send_event("confirm");
    else if (id == B_REDETECT) send_event("option=redetect");
    else if (id == B_RETRY) send_event("option=retry");
    else if (id == B_REPLACE_USB) send_event("option=replace_usb");
    else if (id == B_EXIT) send_event("option=exit");
    else if (id == B_REBOOT) send_event("reboot");
    else if (id == B_STAY) send_event("stay");
    g_dirty = 1;
}

static void pointer_press(int x, int y)
{
    if (g_show_log) {
        int hit = hit_button(x, y);
        if (hit == B_LOGCLOSE) { g_show_log = 0; g_dirty = 1; }
        return;
    }
    int hit = hit_button(x, y);
    if (hit != B_NONE) {
        g_press_id = hit;
        g_press_x = x; g_press_y = y;
        return;
    }
    g_press_id = B_NONE;
    if (scene_is("disks") && !g_show_details) {
        int i;
        for (i = 0; i < g_st.ndisks && i < UI_MAX_DISKS; i++) {
            if (!g_st.disks[i].locked && y >= g_lo.card_y0[i] && y < g_lo.card_y1[i] &&
                x >= (int)g_w / 16 && x < (int)g_w - (int)g_w / 16) {
                char ev[24];
                scopy(ev, "select=0", sizeof(ev));
                ev[7] = (char)('0' + i);
                send_event(ev);
                break;
            }
        }
    } else if (scene_is("disks") && g_show_details) {
        /* clicking outside details sheet closes it; handled simply by detail button */
    }
}

static void pointer_release(int x, int y)
{
    if (g_press_id != B_NONE) {
        int hit = hit_button(x, y);
        if (hit == g_press_id) trigger_button(hit);
        g_press_id = B_NONE;
    }
}

static void keyboard_key(int code)
{
    if (g_show_log) {
        if (code == KEY_ESC || code == KEY_ENTER) { g_show_log = 0; g_dirty = 1; }
        return;
    }
    if (code == KEY_TAB || code == KEY_RIGHT || code == KEY_DOWN || code == KEY_LEFT || code == KEY_UP) {
        if (g_lo.nbtn == 0) return;
        int dir = (code == KEY_LEFT || code == KEY_UP) ? -1 : 1;
        int i, n = g_lo.nbtn, cur = g_lo.focus;
        for (i = 0; i < n; i++) {
            cur = (cur + dir + n) % n;
            if (g_lo.btn[cur].enabled && !g_lo.btn[cur].mouse_only) break;
        }
        g_lo.focus = cur;
        g_dirty = 1;
    } else if (code == KEY_ENTER) {
        if (g_lo.focus >= 0 && g_lo.focus < g_lo.nbtn) {
            struct ubtn *b = &g_lo.btn[g_lo.focus];
            /* High-risk confirmation never accepts keyboard Enter on 准. */
            if (!b->mouse_only) trigger_button(b->id);
        }
    } else if (code == KEY_ESC) {
        if (scene_is("confirm")) trigger_button(B_STOP);
        else if (scene_is("fail")) trigger_button(B_EXIT);
    }
}

static void handle_ev(struct uinput *in, u16 type, u16 code, int val)
{
    if (type == EV_REL) {
        if (code == REL_X) {
            g_mx += val * (int)(g_w / 1024 + 1);
            if (g_mx < 0) g_mx = 0;
            if (g_mx >= (int)g_w) g_mx = (int)g_w - 1;
            g_dirty = 1;
        } else if (code == REL_Y) {
            g_my += val * (int)(g_h / 768 + 1);
            if (g_my < 0) g_my = 0;
            if (g_my >= (int)g_h) g_my = (int)g_h - 1;
            g_dirty = 1;
        }
    } else if (type == EV_ABS) {
        if (code == ABS_X) {
            int range = in->maxx - in->minx;
            if (range > 0) g_mx = (int)((long long)(val - in->minx) * ((int)g_w - 1) / range);
            if (g_mx < 0) g_mx = 0;
            if (g_mx >= (int)g_w) g_mx = (int)g_w - 1;
            g_dirty = 1;
        } else if (code == ABS_Y) {
            int range = in->maxy - in->miny;
            if (range > 0) g_my = (int)((long long)(val - in->miny) * ((int)g_h - 1) / range);
            if (g_my < 0) g_my = 0;
            if (g_my >= (int)g_h) g_my = (int)g_h - 1;
            g_dirty = 1;
        }
    } else if (type == EV_KEY) {
        if (code == BTN_LEFT) {
            if (val == 1 && !g_mdown) {
                g_mdown = 1;
                pointer_press(g_mx, g_my);
                g_dirty = 1;
            } else if (val == 0 && g_mdown) {
                g_mdown = 0;
                pointer_release(g_mx, g_my);
                g_dirty = 1;
            }
        } else if (val == 1) {
            keyboard_key(code);
        }
    }
}

static void poll_inputs(long now)
{
    int i;
    (void)now;
    for (i = 0; i < g_nin; i++) {
        struct uinput *in = &g_in[i];
        for (;;) {
            u8 buf[24 * 16];
            long n = sys_read(in->fd, buf, sizeof(buf));
            if (n == EINTR) continue;
            if (n <= 0) break;
            long off = 0;
            while (off + 24 <= n) {
                u8 *e = buf + off;
                u64 sec = rd64(e), usec = rd64(e + 8);
                u16 type = (u16)(e[16] | (e[17] << 8));
                u16 code = (u16)(e[18] | (e[19] << 8));
                int val = (int)rd32(e + 20);
                (void)sec; (void)usec;
                handle_ev(in, type, code, val);
                off += 24;
            }
            if (n < (long)sizeof(buf)) break;
        }
    }
    int hover = hit_button(g_mx, g_my);
    if (hover != g_hover_id) { g_hover_id = hover; g_dirty = 1; }
}

static void sleep_ms(long ms)
{
    sys_nanosleep(ms / 1000, (ms % 1000) * 1000000L);
}

void _start(void)
{
    st_defaults();
    memset(&g_lo, 0, sizeof(g_lo));
    if (fb_init() != 0) {
        wstr("SY_UI_ERR no_framebuffer\n");
        sys6(SYS_EXIT_GROUP, 2, 0, 0, 0, 0, 0);
    }
    if (input_init() == 0) {
        wstr("SY_UI_ERR no_input\n");
        sys6(SYS_EXIT_GROUP, 3, 0, 0, 0, 0, 0);
    }
    g_mx = (int)g_w / 2;
    g_my = (int)g_h / 2;
    /* Try to hide console printk noise while the UI owns the framebuffer. */
    reload_state();
    scopy(g_prev_scene, g_st.scene, sizeof(g_prev_scene));
    g_dirty = 1;
    long last_state = 0, last_anim = 0, last_pointer = 0;
    while (1) {
        long now = sys_clock_ms();
        if (now - last_state >= 100) {
            if (reload_state()) {
                if (!seq(g_prev_scene, g_st.scene)) {
                    scopy(g_prev_scene, g_st.scene, sizeof(g_prev_scene));
                    g_show_details = 0;
                    g_show_log = 0;
                    g_lo.focus = 0;
                }
                g_dirty = 1;
                last_anim = 0;
            }
            last_state = now;
        }
        poll_inputs(now);
        /* 日志浮层打开时暂停太极动画：阅读详情时画面保持静止，整屏直写下不易被抓到半帧。 */
        int animated = (scene_is("boot") || scene_is("install")) && !g_show_log;
        if (animated && now - last_anim >= 110) {
            g_dirty = 1;
            last_anim = now;
        }
        if (now - last_pointer >= 300) {
            if (g_mdown) g_dirty = 1;
            last_pointer = now;
        }
        if (g_dirty) {
            layout_build();
            long rt0 = sys_clock_ms();
            render((int)now, g_hover_id);
            draw_cursor(g_mx, g_my);
            if (g_frame_logs < 6) {
                long rt1 = sys_clock_ms();
                g_frame_logs++;
                wstr("SY_UI_FRAME ms="); wu64((u64)(rt1 - rt0));
                wstr(" scene="); wstr(g_st.scene); wstr("\n");
            }
            g_dirty = 0;
        }
        sleep_ms(16);
    }
}