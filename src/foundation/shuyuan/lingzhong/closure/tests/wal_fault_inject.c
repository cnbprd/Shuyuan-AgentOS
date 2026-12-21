/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * 仅测试用的 syscall 故障注入层：通过 LD_PRELOAD 让真实 WAL 代码遇到
 * 部分写、fsync 失败、rename 失败和父目录 fsync 失败，不在生产代码里
 * 增加可被环境变量触发的旁路。
 */
#define _GNU_SOURCE
#include <errno.h>
#include <limits.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

static const char* FaultMode(void)
{
    return getenv("SHUYUAN_FAULT_MODE");
}

static const char* FaultPath(void)
{
    return getenv("SHUYUAN_FAULT_PATH");
}

static int FdPath(int fd, char* out, size_t outSize)
{
    char link[64];
    const int len = snprintf(link, sizeof(link), "/proc/self/fd/%d", fd);
    if (len <= 0 || (size_t)len >= sizeof(link)) {
        return 0;
    }
    const ssize_t got = readlink(link, out, outSize - 1);
    if (got <= 0 || (size_t)got >= outSize) {
        return 0;
    }
    out[got] = '\0';
    return 1;
}

static int IsTargetFd(int fd)
{
    const char* target = FaultPath();
    char path[PATH_MAX];
    return target != NULL && FdPath(fd, path, sizeof(path)) != 0 && strcmp(path, target) == 0;
}

static int IsCompactFd(int fd)
{
    char path[PATH_MAX];
    if (FdPath(fd, path, sizeof(path)) == 0) {
        return 0;
    }
    const size_t len = strlen(path);
    static const char suffix[] = ".compact";
    return len >= sizeof(suffix) - 1 && strcmp(path + len - (sizeof(suffix) - 1), suffix) == 0;
}

static int IsArchiveFd(int fd)
{
    char path[PATH_MAX];
    return FdPath(fd, path, sizeof(path)) != 0 && strstr(path, ".archive.") != NULL;
}

static int IsParentDirFd(int fd)
{
    const char* target = FaultPath();
    char path[PATH_MAX];
    if (target == NULL || FdPath(fd, path, sizeof(path)) == 0) {
        return 0;
    }
    const char* slash = strrchr(target, '/');
    if (slash == NULL) {
        return strcmp(path, ".") == 0;
    }
    if (slash == target) {
        return strcmp(path, "/") == 0;
    }
    const size_t len = (size_t)(slash - target);
    return strlen(path) == len && strncmp(path, target, len) == 0;
}

static int HasMode(const char* needle)
{
    const char* mode = FaultMode();
    return mode != NULL && strstr(mode, needle) != NULL;
}

ssize_t write(int fd, const void* buf, size_t count)
{
    if (HasMode("archive_copy") && IsArchiveFd(fd)) {
        errno = EIO;
        return -1;
    }
    if (HasMode("append_partial") && IsTargetFd(fd)) {
        const size_t half = count > 1 ? count / 2 : 0;
        if (half > 0) {
            (void)syscall(SYS_write, fd, buf, half);
        }
        errno = EIO;
        return -1;
    }
    return (ssize_t)syscall(SYS_write, fd, buf, count);
}

int fsync(int fd)
{
    if (HasMode("fsync_after_one") && IsTargetFd(fd)) {
        static int targetFsyncs = 0;
        if (targetFsyncs++ >= 1) {
            errno = EIO;
            return -1;
        }
    }
    if (HasMode("append_fsync") && IsTargetFd(fd)) {
        errno = EIO;
        return -1;
    }
    if (HasMode("compact_fsync") && IsCompactFd(fd)) {
        errno = EIO;
        return -1;
    }
    if (HasMode("parent_fsync") && IsParentDirFd(fd)) {
        errno = EIO;
        return -1;
    }
    return (int)syscall(SYS_fsync, fd);
}

int rename(const char* oldPath, const char* newPath)
{
    const char* target = FaultPath();
    if (HasMode("compact_rename") && target != NULL && strcmp(newPath, target) == 0 &&
        strstr(oldPath, ".compact") != NULL) {
        errno = EIO;
        return -1;
    }
    return (int)syscall(SYS_rename, oldPath, newPath);
}
