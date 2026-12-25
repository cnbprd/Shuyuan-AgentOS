/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
/**
 * shuyuan_status 探针族的「按句柄读写」小工具（D1070 / CR-043）。
 *
 * 探针在验收镜像里以 root 身份读写 /data、/data/local/tmp 下的日志与标记，
 * 这两个目录分别对 system(1000) / shell(2000) 可写：按路径 std::fopen("a"/"w")
 * 会跟随对方预置的符号链接，把 root 的写入引到任意文件。这里统一改成：
 *   - open(..., O_NOFOLLOW | O_CLOEXEC)：末级是符号链接 → ELOOP，不跟随；
 *   - fstat 复核：必须是普通文件、属主 == 当前 euid、硬链接数 == 1；
 *   - 截断（truncate）放在复核通过之后 ftruncate，避免先截断再发现是别人的文件；
 *   - 读侧同样 O_NOFOLLOW + 只认普通文件 + 有界（≤64 KiB、≤64 行），不会按路径
 *     阻塞在设备/链接上。
 *
 * 只被 root/uid 相同时的本地探针使用：非 root 调用时「属主 == euid」同样成立
 * （自己写的文件自己读），所以同一套函数对 system 侧写申请单也适用。
 */
#ifndef SHUYUAN_TOOLS_SHUYUAN_SAFE_FILE_H
#define SHUYUAN_TOOLS_SHUYUAN_SAFE_FILE_H

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cerrno>
#include <cstdio>
#include <string>
#include <vector>

namespace OHOS {
namespace Shuyuan {

// 读侧上限：申请单/任务表/标记文件都只有几百字节，64 KiB 足够且能挡住设备文件。
inline constexpr off_t kSafeReadMaxBytes = 64 * 1024;
inline constexpr size_t kSafeReadMaxLines = 64;

// 打开一个「自己的」普通文件用于追加（truncate=false）或截断重写（truncate=true）。
// 失败返回 nullptr 并保留/设置 errno：ELOOP=末级是符号链接；EPERM=属主不是 euid、
// 硬链接数不为 1 或对象不是普通文件。
inline FILE* OpenOwnedRegularFile(const std::string& path, bool truncate)
{
    // O_NONBLOCK：对方把路径换成 FIFO 时 open 不会阻塞（普通文件上无效果）。
    const int flags = O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK |
        (truncate ? 0 : O_APPEND);
    const int fd = ::open(path.c_str(), flags, 0644);
    if (fd < 0) {
        return nullptr;
    }
    struct stat st {};
    if (::fstat(fd, &st) != 0) {
        const int saved = errno;
        ::close(fd);
        errno = saved;
        return nullptr;
    }
    if (!S_ISREG(st.st_mode) || st.st_uid != geteuid() || st.st_nlink != 1) {
        ::close(fd);
        errno = EPERM;
        return nullptr;
    }
    // 复核通过后再去掉 O_NONBLOCK（保留 O_APPEND 等其余标志）。
    const int cur = ::fcntl(fd, F_GETFL);
    if (cur >= 0) {
        ::fcntl(fd, F_SETFL, cur & ~O_NONBLOCK);
    }
    if (truncate && ::ftruncate(fd, 0) != 0) {
        const int saved = errno;
        ::close(fd);
        errno = saved;
        return nullptr;
    }
    FILE* fp = ::fdopen(fd, truncate ? "w" : "a");
    if (fp == nullptr) {
        const int saved = errno;
        ::close(fd);
        errno = saved;
        return nullptr;
    }
    return fp;
}

// 有界按行读：O_NOFOLLOW 打开；非普通文件 / 超过 64 KiB 返回空；最多 64 行、每行 512 B
// 缓冲（与旧 ReadLines 相同的截行语义）。
inline std::vector<std::string> ReadOwnedLines(const std::string& path)
{
    std::vector<std::string> lines;
    // O_NONBLOCK：FIFO/设备不会把 root 卡在 open 上；非普通文件随后被 fstat 拒掉。
    const int fd = ::open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) {
        return lines;
    }
    struct stat st {};
    if (::fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 0 ||
        st.st_size > kSafeReadMaxBytes) {
        ::close(fd);
        return lines;
    }
    const int cur = ::fcntl(fd, F_GETFL);
    if (cur >= 0) {
        ::fcntl(fd, F_SETFL, cur & ~O_NONBLOCK);
    }
    FILE* file = ::fdopen(fd, "r");
    if (file == nullptr) {
        ::close(fd);
        return lines;
    }
    char buffer[512] = {0};
    while (lines.size() < kSafeReadMaxLines && std::fgets(buffer, sizeof(buffer), file) != nullptr) {
        std::string line(buffer);
        while (!line.empty() && (line.back() == '\n' || line.back() == '\r')) {
            line.pop_back();
        }
        lines.push_back(line);
    }
    std::fclose(file);
    return lines;
}

} // namespace Shuyuan
} // namespace OHOS

#endif // SHUYUAN_TOOLS_SHUYUAN_SAFE_FILE_H
