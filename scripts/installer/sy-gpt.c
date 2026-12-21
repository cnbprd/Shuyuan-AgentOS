/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * sy-gpt.c - 枢元 OS 安装器自带的最小 GPT 写入工具（freestanding，无 libc 依赖）
 *
 * 用法: sy-gpt <块设备或镜像文件> <布局文件>
 * 布局文件每行: <分区名> <类型码 EF00|8300|8305> <大小MiB，0 表示剩余全部>
 *
 * 设计约束:
 *  - 不链接 libc（交叉 GCC 的 glibc sysroot 在构建机上是空的），只用 LoongArch64 Linux 系统调用。
 *  - 分区起点/终点/类型全部由布局文件与设备容量推导，不在代码里写死设备名。
 *  - 同时写主/备份 GPT 头与分区表，写后读回校验 CRC32，并通知内核重读分区表。
 */
typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long u64;
typedef long s64;

#define SYS_OPENAT 56
#define SYS_CLOSE 57
#define SYS_LSEEK 62
#define SYS_READ 63
#define SYS_WRITE 64
#define SYS_PREAD64 67
#define SYS_PWRITE64 68
#define SYS_FSYNC 82
#define SYS_EXIT_GROUP 94
#define SYS_IOCTL 29

#define AT_FDCWD (-100)
#define O_RDWR 2
#define SEEK_END 2
#define BLKRRPART 0x125f
#define SY_EINTR (-4)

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

static long sys_close(long fd) { return sys6(SYS_CLOSE, fd, 0, 0, 0, 0, 0); }
static long sys_fsync(long fd) { return sys6(SYS_FSYNC, fd, 0, 0, 0, 0, 0); }
static long sys_lseek_end(long fd) { return sys6(SYS_LSEEK, fd, 0, SEEK_END, 0, 0, 0); }

/* 原始 pwrite64 可能短写或被信号打断；逐段推进直到全部写完。 */
static int pwrite_all(long fd, const void *buf, u64 len, u64 off)
{
    const u8 *p = (const u8 *)buf;
    u64 done = 0;
    while (done < len) {
        long n = sys6(SYS_PWRITE64, fd, (long)(p + done), (long)(len - done),
            (long)(off + done), 0, 0);
        if (n == SY_EINTR) continue;
        if (n <= 0 || (u64)n > len - done) return -1;
        done += (u64)n;
    }
    return 0;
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

static void wstr(const char *s) { sys6(SYS_WRITE, 1, (long)s, (long)slen(s), 0, 0, 0); }

static void wu64(u64 v)
{
    char buf[24];
    int i = 0;
    if (v == 0) {
        buf[i++] = '0';
    } else {
        char tmp[24];
        int j = 0;
        while (v) {
            tmp[j++] = (char)('0' + (v % 10));
            v /= 10;
        }
        while (j) buf[i++] = tmp[--j];
    }
    buf[i] = 0;
    wstr(buf);
}

static void put32(u8 *p, u32 v)
{
    p[0] = (u8)(v & 0xff);
    p[1] = (u8)((v >> 8) & 0xff);
    p[2] = (u8)((v >> 16) & 0xff);
    p[3] = (u8)((v >> 24) & 0xff);
}

static void put64(u8 *p, u64 v)
{
    put32(p, (u32)(v & 0xffffffffUL));
    put32(p + 4, (u32)(v >> 32));
}

static u32 crc32(const u8 *p, u64 n)
{
    u32 c = 0xffffffffu;
    u64 i;
    int k;
    for (i = 0; i < n; i++) {
        c ^= p[i];
        for (k = 0; k < 8; k++)
            c = (c >> 1) ^ (0xEDB88320u & (u32)(-(c & 1u)));
    }
    return ~c;
}

/* 混合端序 GUID 的磁盘字节形式 */
static const u8 GUID_ESP[16] = {
    0x28,0x73,0x2A,0xC1,0x1F,0xF8,0xD2,0x11,0xBA,0x4B,0x00,0xA0,0xC9,0x3E,0xC9,0x3B
};
static const u8 GUID_LINUX_FS[16] = {
    0xAF,0x3D,0xC6,0x0F,0x83,0x84,0x72,0x47,0x8E,0x79,0x3D,0x69,0xD8,0x47,0x7D,0xE4
};
/* fdisk 8305 = Linux ARM64 root (/)，GUID B921B045-1DF0-41C3-AF44-4C6F280D3FAE */
static const u8 GUID_8305[16] = {
    0x45,0xB0,0x21,0xB9,0xF0,0x1D,0xC3,0x41,0xAF,0x44,0x4C,0x6F,0x28,0x0D,0x3F,0xAE
};
static const u8 DISK_GUID[16] = {
    0x53,0x48,0x55,0x59,0x55,0x41,0x4E,0x4F,0x53,0x44,0x49,0x53,0x4B,0x30,0x30,0x31
};

struct part {
    char name[16];
    char type[8];
    u64 size_mib;
    u64 first;
    u64 last;
};

static struct part parts[8];
static int nparts;

static int hexval(char c)
{
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static int parse_dec(const char *s, u64 *out)
{
    u64 v = 0;
    int digits = 0;
    while (*s) {
        u64 d;
        if (*s < '0' || *s > '9') return -1;
        d = (u64)(*s - '0');
        if (v > (0xffffffffffffffffUL - d) / 10) return -1;
        v = v * 10 + d;
        digits++;
        s++;
    }
    if (digits == 0) return -1;
    *out = v;
    return 0;
}

static int token(const char *buf, u64 len, u64 *pos, char *out, int max)
{
    u64 p = *pos;
    int n = 0;
    while (p < len && (buf[p] == ' ' || buf[p] == '\t' || buf[p] == '\r' || buf[p] == '\n')) p++;
    if (p >= len) { *pos = p; return 0; }
    while (p < len && buf[p] != ' ' && buf[p] != '\t' && buf[p] != '\r' && buf[p] != '\n') {
        if (n < max - 1) out[n++] = buf[p];
        p++;
    }
    out[n] = 0;
    *pos = p;
    return n;
}

static int parse_layout(const char *path)
{
    static char buf[4096];
    long fd;
    long n = 0;
    long r;
    u64 pos = 0;
    int i;
    fd = sys6(SYS_OPENAT, AT_FDCWD, (long)path, 0, 0, 0, 0);
    if (fd < 0) {
        wstr("sy-gpt: open layout failed\n");
        return -1;
    }
    /* 单次 read 可能被信号打断或短读；循环读到 EOF，写满缓冲区仍未 EOF 视为布局过大。 */
    for (;;) {
        if (n >= (long)sizeof(buf) - 1) {
            sys_close(fd);
            wstr("sy-gpt: layout too large\n");
            return -1;
        }
        r = sys6(SYS_READ, fd, (long)(buf + n), (long)(sizeof(buf) - 1 - (u64)n),
            0, 0, 0);
        if (r == SY_EINTR) continue;
        if (r < 0) {
            sys_close(fd);
            wstr("sy-gpt: read layout failed\n");
            return -1;
        }
        if (r == 0) break;
        n += r;
    }
    sys_close(fd);
    if (n <= 0) {
        wstr("sy-gpt: read layout failed\n");
        return -1;
    }
    buf[n] = 0;
    nparts = 0;
    while (pos < (u64)n) {
        char t1[32], t2[32], t3[32];
        /* skip blank / comment lines */
        while (pos < (u64)n && (buf[pos] == ' ' || buf[pos] == '\t' || buf[pos] == '\r' || buf[pos] == '\n')) pos++;
        if (pos >= (u64)n) break;
        if (buf[pos] == '#') {
            while (pos < (u64)n && buf[pos] != '\n') pos++;
            continue;
        }
        if (!token(buf, (u64)n, &pos, t1, sizeof(t1))) break;
        if (!token(buf, (u64)n, &pos, t2, sizeof(t2))) {
            wstr("sy-gpt: bad layout line\n");
            return -1;
        }
        if (!token(buf, (u64)n, &pos, t3, sizeof(t3))) {
            wstr("sy-gpt: bad layout line (size)\n");
            return -1;
        }
        if (nparts >= 8) {
            wstr("sy-gpt: too many partitions\n");
            return -1;
        }
        for (i = 0; i < 15 && t1[i]; i++) parts[nparts].name[i] = t1[i];
        parts[nparts].name[i] = 0;
        for (i = 0; i < 7 && t2[i]; i++) parts[nparts].type[i] = t2[i];
        parts[nparts].type[i] = 0;
        /* 旧实现把 "100abc"/"-1"/空 解析为 0（=剩余全部）：坏布局会悄悄吃掉整块盘。 */
        if (parse_dec(t3, &parts[nparts].size_mib) != 0) {
            wstr("sy-gpt: bad partition size: ");
            wstr(t3);
            wstr("\n");
            return -1;
        }
        if (!seq(parts[nparts].type, "EF00") && !seq(parts[nparts].type, "8300") && !seq(parts[nparts].type, "8305")) {
            wstr("sy-gpt: unsupported type code: ");
            wstr(parts[nparts].type);
            wstr("\n");
            return -1;
        }
        nparts++;
    }
    if (nparts == 0) {
        wstr("sy-gpt: empty layout\n");
        return -1;
    }
    return 0;
}

static void fill_header(u8 *h, u64 cur, u64 backup, u64 first_usable, u64 last_usable,
                        u64 entry_lba, u32 entries_crc)
{
    u32 c;
    /* GPT 头固定 512 字节，保留区 92..511 必须清零；只清 92 字节会让栈垃圾进盘。 */
    memset(h, 0, 512);
    h[0]='E'; h[1]='F'; h[2]='I'; h[3]=' '; h[4]='P'; h[5]='A'; h[6]='R'; h[7]='T';
    put32(h + 8, 0x00010000u);
    put32(h + 12, 92);
    put32(h + 16, 0);
    put32(h + 20, 0);
    put64(h + 24, cur);
    put64(h + 32, backup);
    put64(h + 40, first_usable);
    put64(h + 48, last_usable);
    memcpy(h + 56, DISK_GUID, 16);
    put64(h + 72, entry_lba);
    put32(h + 80, 128);
    put32(h + 84, 128);
    put32(h + 88, entries_crc);
    c = crc32(h, 92);
    put32(h + 16, c);
}

static int main(int argc, char **argv)
{
    static u8 entries[128 * 128];
    static u8 vbuf[16384];
    u8 mbr[512];
    u8 hdr[512];
    u8 bhdr[512];
    const char *dev;
    const char *layout;
    long fd;
    long total_bytes;
    u64 total_sec, first_usable, last_usable, cur;
    u64 primary_entries_lba = 2, backup_entries_lba;
    u32 entries_crc;
    int i, rc = 0;

    if (argc < 3) {
        wstr("usage: sy-gpt <device> <layout>\n");
        return 2;
    }
    dev = argv[1];
    layout = argv[2];
    if (parse_layout(layout) != 0) return 2;

    fd = sys6(SYS_OPENAT, AT_FDCWD, (long)dev, O_RDWR, 0, 0, 0);
    if (fd < 0) {
        wstr("sy-gpt: cannot open device: ");
        wstr(dev);
        wstr("\n");
        return 1;
    }
    total_bytes = sys_lseek_end(fd);
    if (total_bytes < 0) {
        wstr("sy-gpt: cannot get device size\n");
        sys_close(fd);
        return 1;
    }
    total_sec = (u64)total_bytes >> 9;
    if (total_sec < 4096) {
        wstr("sy-gpt: device too small\n");
        sys_close(fd);
        return 1;
    }
    first_usable = 34;
    last_usable = total_sec - 34;
    cur = 2048;

    for (i = 0; i < nparts; i++) {
        if (cur > last_usable) {
            wstr("sy-gpt: no space before partition ");
            wstr(parts[i].name);
            wstr("\n");
            sys_close(fd);
            return 1;
        }
        parts[i].first = cur;
        if (parts[i].size_mib == 0) {
            parts[i].last = last_usable;
        } else {
            /* 先按剩余扇区做上界判断，避免 size_mib*2048 溢出后绕过“too large”。 */
            if (parts[i].size_mib > (last_usable - cur + 1) / 2048UL) {
                wstr("sy-gpt: partition too large: ");
                wstr(parts[i].name);
                wstr("\n");
                sys_close(fd);
                return 1;
            }
            parts[i].last = cur + parts[i].size_mib * 2048UL - 1;
        }
        cur = parts[i].last + 1;
    }

    backup_entries_lba = total_sec - 33;

    wstr("sy-gpt: device=");
    wstr(dev);
    wstr(" bytes=");
    wu64((u64)total_bytes);
    wstr(" sectors=");
    wu64(total_sec);
    wstr(" first_usable=");
    wu64(first_usable);
    wstr(" last_usable=");
    wu64(last_usable);
    wstr("\n");
    for (i = 0; i < nparts; i++) {
        wstr("sy-gpt: p");
        wu64((u64)(i + 1));
        wstr(" name=");
        wstr(parts[i].name);
        wstr(" type=");
        wstr(parts[i].type);
        wstr(" first=");
        wu64(parts[i].first);
        wstr(" last=");
        wu64(parts[i].last);
        wstr(" mib=");
        wu64(((parts[i].last - parts[i].first + 1) >> 1) / 1024UL);
        wstr("\n");
    }

    /* protective MBR */
    memset(mbr, 0, sizeof(mbr));
    mbr[446] = 0x00;
    mbr[447] = 0x00; mbr[448] = 0x02; mbr[449] = 0x00;
    mbr[450] = 0xEE;
    mbr[451] = 0xFF; mbr[452] = 0xFF; mbr[453] = 0xFF;
    put32(mbr + 454, 1);
    put32(mbr + 458, (total_sec - 1 > 0xFFFFFFFFUL) ? 0xFFFFFFFFu : (u32)(total_sec - 1));
    mbr[510] = 0x55; mbr[511] = 0xAA;

    /* GPT partition entries */
    memset(entries, 0, sizeof(entries));
    for (i = 0; i < nparts; i++) {
        u8 *e = entries + (u64)i * 128;
        const u8 *tg;
        int k;
        if (seq(parts[i].type, "EF00")) tg = GUID_ESP;
        else if (seq(parts[i].type, "8305")) tg = GUID_8305;
        else tg = GUID_LINUX_FS;
        memcpy(e, tg, 16);
        /* 稳定的“唯一”GUID：末尾按分区号变化，足够本机唯一且可复现 */
        memcpy(e + 16, DISK_GUID, 16);
        e[16 + 15] = (u8)(0x10 + i);
        put64(e + 32, parts[i].first);
        put64(e + 40, parts[i].last);
        put64(e + 48, 0);
        for (k = 0; k < 35 && parts[i].name[k]; k++) {
            e[56 + k * 2] = (u8)parts[i].name[k];
            e[56 + k * 2 + 1] = 0;
        }
    }
    entries_crc = crc32(entries, sizeof(entries));

    fill_header(hdr, 1, total_sec - 1, first_usable, last_usable, primary_entries_lba, entries_crc);
    fill_header(bhdr, total_sec - 1, 1, first_usable, last_usable, backup_entries_lba, entries_crc);

    if (pwrite_all(fd, mbr, 512, 0) != 0) {
        wstr("sy-gpt: write MBR failed\n");
        rc = 1;
    }
    if (!rc && pwrite_all(fd, entries, sizeof(entries), primary_entries_lba * 512UL) != 0) {
        wstr("sy-gpt: write primary entries failed\n");
        rc = 1;
    }
    if (!rc && pwrite_all(fd, entries, sizeof(entries), backup_entries_lba * 512UL) != 0) {
        wstr("sy-gpt: write backup entries failed\n");
        rc = 1;
    }
    if (!rc && pwrite_all(fd, hdr, 512, 512) != 0) {
        wstr("sy-gpt: write primary header failed\n");
        rc = 1;
    }
    if (!rc && pwrite_all(fd, bhdr, 512, (total_sec - 1) * 512UL) != 0) {
        wstr("sy-gpt: write backup header failed\n");
        rc = 1;
    }
    if (!rc && sys_fsync(fd) != 0) {
        wstr("sy-gpt: fsync after write failed\n");
        rc = 1;
    }
    if (rc) {
        sys_close(fd);
        return 1;
    }

    /* 读回校验主/备份头与主分区表 */
    if (sys6(SYS_PREAD64, fd, (long)vbuf, 512, 512, 0, 0) != 512 ||
        vbuf[0] != 'E' || vbuf[1] != 'F' || vbuf[2] != 'I' || vbuf[3] != ' ') {
        wstr("sy-gpt: primary header readback failed\n");
        rc = 1;
    }
    if (!rc) {
        u32 saved = (u32)vbuf[16] | ((u32)vbuf[17] << 8) | ((u32)vbuf[18] << 16) | ((u32)vbuf[19] << 24);
        memset(vbuf + 16, 0, 4);
        if (crc32(vbuf, 92) != saved) {
            wstr("sy-gpt: primary header crc mismatch\n");
            rc = 1;
        }
    }
    if (!rc && sys6(SYS_PREAD64, fd, (long)vbuf, sizeof(vbuf), (long)(primary_entries_lba * 512UL), 0, 0) != (long)sizeof(vbuf)) {
        wstr("sy-gpt: entries readback failed\n");
        rc = 1;
    }
    if (!rc && crc32(vbuf, sizeof(vbuf)) != entries_crc) {
        wstr("sy-gpt: entries crc mismatch\n");
        rc = 1;
    }
    if (!rc && sys6(SYS_PREAD64, fd, (long)vbuf, 512, (long)((total_sec - 1) * 512UL), 0, 0) != 512) {
        wstr("sy-gpt: backup header readback failed\n");
        rc = 1;
    }
    if (!rc) {
        u32 saved = (u32)vbuf[16] | ((u32)vbuf[17] << 8) | ((u32)vbuf[18] << 16) | ((u32)vbuf[19] << 24);
        memset(vbuf + 16, 0, 4);
        if (vbuf[0] != 'E' || vbuf[1] != 'F' || vbuf[2] != 'I' || vbuf[3] != ' ' ||
            crc32(vbuf, 92) != saved) {
            wstr("sy-gpt: backup header verify failed\n");
            rc = 1;
        }
    }
    if (!rc && sys6(SYS_PREAD64, fd, (long)vbuf, sizeof(vbuf), (long)(backup_entries_lba * 512UL), 0, 0) != (long)sizeof(vbuf)) {
        wstr("sy-gpt: backup entries readback failed\n");
        rc = 1;
    }
    if (!rc && crc32(vbuf, sizeof(vbuf)) != entries_crc) {
        wstr("sy-gpt: backup entries crc mismatch\n");
        rc = 1;
    }
    if (!rc) {
        if (sys_fsync(fd) != 0) {
            wstr("sy-gpt: verify fsync failed\n");
            rc = 1;
        }
    }
    if (!rc) {
        long rr;
        rr = sys6(SYS_IOCTL, fd, BLKRRPART, 0, 0, 0, 0);
        wstr("sy-gpt: verify=ok rereadpt=");
        if (rr == 0) {
            wstr("ok\n");
        } else {
            wstr("err:");
            wu64((u64)(-rr));
            wstr("\n");
            wstr("sy-gpt: partition table reread failed; refusing to continue with stale partition nodes\n");
            rc = 1;
        }
    }
    sys_close(fd);
    return rc;
}

void start_c(u64 *sp)
{
    int argc = (int)sp[0];
    char **argv = (char **)(sp + 1);
    int rc = main(argc, argv);
    sys6(SYS_EXIT_GROUP, rc, 0, 0, 0, 0, 0);
    for (;;) {}
}

__asm__(
".section .text\n"
".globl _start\n"
".type _start, @function\n"
"_start:\n"
"  move $a0, $sp\n"
"  bl start_c\n"
"1:\n"
"  b 1b\n"
".size _start, .-_start\n"
);