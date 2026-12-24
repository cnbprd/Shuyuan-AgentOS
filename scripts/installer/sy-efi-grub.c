/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * sy-efi-grub.c - 把目标盘 p1 内 efi.img 的 grub.cfg 设备名改写为所选目标盘。
 *
 * 为什么需要：release 里的 efi.img 内嵌 grub.cfg 写死了
 *   ohos.required_mount.system=/dev/block/nvme0n1p2@...
 * 多盘机器上用户在营室里选了第二块 NVMe（nvme1n1）时，安装后的系统仍会
 * 去挂 nvme0n1p2/3/7——轻则无法启动，重则挂到另一块盘的数据分区。
 * 本工具在 p1 写完 efi.img 并读回校验之后，按字节扫描该分区（只扫 efi.img
 * 范围），把 "nvme0n1p<digit>" 中的盘名替换为目标盘（等长，如 nvme1n1），
 * 再复扫确认新名字下 p2/p3/p7 均存在、旧名字残留为 0。
 *
 * 只做等长原地替换；旧/新盘名长度不同直接失败（fail-closed），绝不改 FAT 结构。
 *
 * 构建：默认按 freestanding LoongArch64（与 sy-reboot.c 同一套裸系统调用）；
 * 定义 -DSY_EFI_GRUB_HOST 时用宿主机 libc 编译，仅供主机侧算法单测。
 */
typedef unsigned long u64;
typedef unsigned int u32;
typedef unsigned char u8;

#ifdef SY_EFI_GRUB_HOST
#include <fcntl.h>
#include <string.h>
#include <unistd.h>
static long x_openat(const char *p) { return open(p, O_RDWR); }
static long x_lseek(long fd, long long off) { return (long)lseek((int)fd, (off_t)off, SEEK_SET); }
static long x_read(long fd, void *b, long n) { return (long)read((int)fd, b, (size_t)n); }
static long x_write(long fd, const void *b, long n) { return (long)write((int)fd, b, (size_t)n); }
static long x_pwrite(long fd, const void *b, long n, long long off)
{
    return (long)pwrite((int)fd, b, (size_t)n, (off_t)off);
}
static long x_close(long fd) { return (long)close((int)fd); }
static long x_fsync(long fd) { return (long)fsync((int)fd); }
static void x_exit(int rc) { _exit(rc); }
#else
#define AT_FDCWD (-100)
#define O_RDWR 2
#define SYS_LSEEK 62
#define SYS_READ 63
#define SYS_WRITE 64
#define SYS_CLOSE 57
#define SYS_OPENAT 56
#define SYS_PWRITE64 68
#define SYS_FSYNC 82
#define SYS_EXIT_GROUP 94

static long sc6(long n, long a0, long a1, long a2, long a3, long a4, long a5)
{
    register long r0 __asm__("$a0") = a0;
    register long r1 __asm__("$a1") = a1;
    register long r2 __asm__("$a2") = a2;
    register long r3 __asm__("$a3") = a3;
    register long r4 __asm__("$a4") = a4;
    register long r5 __asm__("$a5") = a5;
    register long r7 __asm__("$a7") = n;
    __asm__ volatile("syscall 0"
                     : "+r"(r0)
                     : "r"(r1), "r"(r2), "r"(r3), "r"(r4), "r"(r5), "r"(r7)
                     : "$t0", "$t1", "$t2", "$t3", "$t4", "$t5", "$t6", "$t7", "$t8", "memory");
    return r0;
}
static long x_openat(const char *p) { return sc6(SYS_OPENAT, AT_FDCWD, (long)p, O_RDWR, 0, 0, 0); }
static long x_lseek(long fd, long long off) { return sc6(SYS_LSEEK, fd, (long)off, 0, 0, 0, 0); }
static long x_read(long fd, void *b, long n) { return sc6(SYS_READ, fd, (long)b, n, 0, 0, 0); }
static long x_write(long fd, const void *b, long n) { return sc6(SYS_WRITE, fd, (long)b, n, 0, 0, 0); }
static long x_pwrite(long fd, const void *b, long n, long long off)
{
    return sc6(SYS_PWRITE64, fd, (long)b, n, (long)off, 0, 0);
}
static long x_close(long fd) { return sc6(SYS_CLOSE, fd, 0, 0, 0, 0, 0); }
static long x_fsync(long fd) { return sc6(SYS_FSYNC, fd, 0, 0, 0, 0, 0); }
static void x_exit(int rc)
{
    sc6(SYS_EXIT_GROUP, rc, 0, 0, 0, 0, 0);
    for (;;) {}
}
#endif

#ifndef SY_EFI_GRUB_HOST
void *memcpy(void *d, const void *s, u64 n)
{
    u8 *a = (u8 *)d;
    const u8 *b = (const u8 *)s;
    while (n--) *a++ = *b++;
    return d;
}
void *memset(void *d, int c, u64 n)
{
    u8 *a = (u8 *)d;
    while (n--) *a++ = (u8)c;
    return d;
}
int memcmp(const void *a, const void *b, u64 n)
{
    const u8 *x = (const u8 *)a, *y = (const u8 *)b;
    while (n--) {
        if (*x != *y) return (int)*x - (int)*y;
        x++; y++;
    }
    return 0;
}
#endif
static int memeq(const u8 *a, const u8 *b, int n)
{
    int i;
    for (i = 0; i < n; i++) if (a[i] != b[i]) return 0;
    return 1;
}
static int slen(const char *s) { int n = 0; while (s[n]) n++; return n; }

static void wstr(const char *s) { x_write(1, s, slen(s)); }
static void wdec(long v)
{
    char b[24];
    int i = 0, j = 0;
    char t[24];
    if (v < 0) { x_write(1, "-", 1); v = -v; }
    if (v == 0) { x_write(1, "0", 1); return; }
    while (v) { t[i++] = (char)('0' + v % 10); v /= 10; }
    while (i) b[j++] = t[--i];
    x_write(1, b, j);
}

#define CHUNK (1 << 20)
#define LOOK 32
static u8 g_buf[CHUNK + LOOK];

struct scan_res {
    long total;      /* 全部匹配次数 */
    long p2, p3, p7; /* 后缀分区号为 2/3/7 的匹配次数 */
    int ioerr;
};

/* 扫描 fd 的 [0, scan_bytes)，匹配 old (len olen) + 'p' + 数字；do_patch 时把
 * old 等长替换为 new。窗口 1MiB + 32 字节前瞻，匹配起点落在窗口前半即处理，
 * 不会重复也不会跨边界漏判。 */
static void scan_pass(long fd, const char *old, const char *new, int do_patch,
                      long long scan_bytes, struct scan_res *r)
{
    int olen = slen(old);
    long long base = 0;
    memset(r, 0, sizeof(*r));
    while (base < scan_bytes) {
        long long rem = scan_bytes - base;
        long want = CHUNK + LOOK;
        if (rem < want) want = (long)rem;
        if (x_lseek(fd, base) < 0) { r->ioerr = 1; return; }
        long got = x_read(fd, g_buf, want);
        if (got < 0) { r->ioerr = 1; return; }
        if (got == 0) break;
        /* 只处理起点落在本窗口主区 [0, min(CHUNK, got)) 的匹配 */
        long limit = got < CHUNK ? got : CHUNK;
        long i = 0;
        while (i < limit) {
            if (i + olen + 1 < got && g_buf[i] == (u8)old[0] && memeq(g_buf + i, (const u8 *)old, olen) &&
                g_buf[i + olen] == 'p' && g_buf[i + olen + 1] >= '0' && g_buf[i + olen + 1] <= '9') {
                char d = (char)g_buf[i + olen + 1];
                r->total++;
                if (d == '2') r->p2++;
                else if (d == '3') r->p3++;
                else if (d == '7') r->p7++;
                if (do_patch) {
                    long w = x_pwrite(fd, new, olen, base + i);
                    if (w != olen) { r->ioerr = 1; return; }
                    memcpy(g_buf + i, new, (u64)olen);
                }
                i += olen; /* 跳过盘名，避免把替换后的重叠字节再次匹配 */
                continue;
            }
            i++;
        }
        base += limit;
        if (got < want && base < scan_bytes) {
            /* 短读：文件/设备提前结束，剩余部分按不存在处理 */
            break;
        }
    }
}

static int valid_name(const char *s)
{
    int i, n = slen(s);
    if (n < 4 || n > 15) return 0;
    for (i = 0; i < n; i++) {
        char c = s[i];
        if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))) return 0;
    }
    return 1;
}

static long long parse_u64(const char *s)
{
    long long v = 0;
    int i = 0;
    if (!s || !s[0]) return -1;
    while (s[i]) {
        if (s[i] < '0' || s[i] > '9') return -1;
        if (v > 9000000000LL) return -1;
        v = v * 10 + (s[i] - '0');
        i++;
    }
    return v;
}

int sy_efi_grub_main(int argc, char **argv)
{
    if (argc != 5) {
        wstr("usage: sy-efi-grub <partdev> <old_disk> <new_disk> <scan_bytes>\n");
        return 2;
    }
    const char *dev = argv[1], *old = argv[2], *new = argv[3];
    long long scan_bytes = parse_u64(argv[4]);
    if (!valid_name(old) || !valid_name(new) || slen(old) != slen(new)) {
        wstr("sy-efi-grub: invalid or unequal-length disk names\n");
        return 2;
    }
    if (scan_bytes <= 0) {
        wstr("sy-efi-grub: invalid scan_bytes\n");
        return 2;
    }
    long fd = x_openat(dev);
    if (fd < 0) {
        wstr("sy-efi-grub: open failed rc=");
        wdec(fd);
        wstr("\n");
        return 1;
    }
    struct scan_res pre, post, oldleft;
    scan_pass(fd, old, new, 0, scan_bytes, &pre);
    if (pre.ioerr) { wstr("sy-efi-grub: pre-scan io error\n"); x_close(fd); return 1; }
    if (pre.p2 < 1 || pre.p3 < 1 || pre.p7 < 1) {
        wstr("sy-efi-grub: grub.cfg refs incomplete p2/p3/p7 before patch\n");
        x_close(fd); return 1;
    }
    int changed = 0;
    if (memcmp(old, new, (u64)slen(old)) != 0) {
        scan_pass(fd, old, new, 1, scan_bytes, &pre);
        if (pre.ioerr) { wstr("sy-efi-grub: patch io error\n"); x_close(fd); return 1; }
        changed = 1;
        if (x_fsync(fd) != 0) { wstr("sy-efi-grub: fsync failed\n"); x_close(fd); return 1; }
    }
    scan_pass(fd, new, new, 0, scan_bytes, &post);
    if (post.ioerr) { wstr("sy-efi-grub: verify io error\n"); x_close(fd); return 1; }
    if (changed) {
        scan_pass(fd, old, new, 0, scan_bytes, &oldleft);
        if (oldleft.ioerr || oldleft.total != 0) {
            wstr("sy-efi-grub: old disk name still present after patch\n");
            x_close(fd); return 1;
        }
    }
    x_close(fd);
    wstr("sy-efi-grub: ");
    wstr(changed ? "patched=" : "unchanged=");
    wdec(changed ? post.total : pre.total);
    wstr(" p2="); wdec(post.p2);
    wstr(" p3="); wdec(post.p3);
    wstr(" p7="); wdec(post.p7);
    if (post.p2 < 1 || post.p3 < 1 || post.p7 < 1) {
        wstr(" verify=FAIL\n");
        return 1;
    }
    wstr(" verify=ok\n");
    return 0;
}

#ifdef SY_EFI_GRUB_HOST
int main(int argc, char **argv) { return sy_efi_grub_main(argc, argv); }
#else
void _start(void)
{
    long *sp;
    __asm__ volatile("move %0, $sp" : "=r"(sp));
    long argc = sp ? sp[0] : 0;
    char **argv = (char **)(sp + 1);
    int rc;
    if (!sp || argc < 0 || argc > 16) {
        rc = 2;
    } else {
        rc = sy_efi_grub_main((int)argc, argv);
    }
    x_exit(rc);
}
#endif