/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "shuyuan_resource_ledger.h"
#include "shuyuan_resource_policy.h"

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fcntl.h>
#include <limits>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>
#include <vector>

#ifndef O_CLOEXEC
#define O_CLOEXEC 0
#endif
#ifndef O_NOFOLLOW
#define O_NOFOLLOW 0
#endif

namespace OHOS {
namespace Shuyuan {
namespace Closure {

namespace {

constexpr const char* WAL_MAGIC = "SHUYR1";
constexpr size_t WAL_FIELD_COUNT = 6;
// WAL 超过 4 MiB 后按当前租约重写，避免只有追加、没有回收。
constexpr int64_t WAL_COMPACT_THRESHOLD_BYTES = 4 * 1024 * 1024;

int64_t NowOr(int64_t nowEpoch)
{
    return nowEpoch > 0 ? nowEpoch : static_cast<int64_t>(std::time(nullptr));
}

uint64_t Fnv1a(const std::string& data)
{
    uint64_t hash = 1469598103934665603ULL;
    for (unsigned char c : data) {
        hash ^= static_cast<uint64_t>(c);
        hash *= 1099511628211ULL;
    }
    return hash;
}

std::string HexEncode(const std::string& input)
{
    static const char* digits = "0123456789abcdef";
    std::string out;
    out.reserve(input.size() * 2);
    for (unsigned char c : input) {
        out.push_back(digits[c >> 4]);
        out.push_back(digits[c & 0x0F]);
    }
    return out;
}

bool HexDecode(const std::string& input, std::string& output)
{
    if (input.size() % 2 != 0) {
        return false;
    }
    output.clear();
    output.reserve(input.size() / 2);
    auto value = [](char c) -> int {
        if (c >= '0' && c <= '9') {
            return c - '0';
        }
        if (c >= 'a' && c <= 'f') {
            return c - 'a' + 10;
        }
        if (c >= 'A' && c <= 'F') {
            return c - 'A' + 10;
        }
        return -1;
    };
    for (size_t i = 0; i < input.size(); i += 2) {
        const int high = value(input[i]);
        const int low = value(input[i + 1]);
        if (high < 0 || low < 0) {
            return false;
        }
        output.push_back(static_cast<char>((high << 4) | low));
    }
    return true;
}

std::vector<std::string> Split(const std::string& input, char delimiter)
{
    std::vector<std::string> parts;
    size_t start = 0;
    while (true) {
        const size_t pos = input.find(delimiter, start);
        if (pos == std::string::npos) {
            parts.push_back(input.substr(start));
            return parts;
        }
        parts.push_back(input.substr(start, pos - start));
        start = pos + 1;
    }
}

bool ParseInt64(const std::string& text, int64_t& value)
{
    if (text.empty()) {
        return false;
    }
    errno = 0;
    char* end = nullptr;
    const long long parsed = std::strtoll(text.c_str(), &end, 10);
    if (errno != 0 || end == nullptr || *end != '\0') {
        return false;
    }
    value = static_cast<int64_t>(parsed);
    return true;
}

bool ParseHexUint64(const std::string& text, uint64_t& value)
{
    if (text.empty()) {
        return false;
    }
    errno = 0;
    char* end = nullptr;
    const unsigned long long parsed = std::strtoull(text.c_str(), &end, 16);
    if (errno != 0 || end == nullptr || *end != '\0') {
        return false;
    }
    value = static_cast<uint64_t>(parsed);
    return true;
}

// D1072 / CR-045：lingzhong_service 以 root 运行，而首选 WAL 目录 /data/shuyuan 是
// 0775 system:system（system(1000) 可写）。按路径 open() 若跟随对方预置的符号链接：
//   - LoadLocked 对尾行缺换行的半行 ftruncate、CompactLocked / CopyFileContents 的
//     O_TRUNC 会截断或覆盖任意 root 文件；
//   - 对方预置的普通文件 WAL 也会被 root 当账本回放。
// 所以 WAL 及其派生文件的每次打开都带 O_NOFOLLOW，并在打开后用 fstat 再校验：
// 普通文件、属主 == 当前 euid、组/其他不可写、没有额外硬链接。任一不满足 fail-closed。
bool FdIsTrustedWalFile(int fd)
{
    struct stat info {};
    if (fstat(fd, &info) != 0) {
        return false;
    }
    return S_ISREG(info.st_mode) && info.st_uid == ::geteuid() &&
        (info.st_mode & (S_IWGRP | S_IWOTH)) == 0 && info.st_nlink == 1;
}

int32_t EnsureParentDirs(const std::string& path)
{
    const size_t slash = path.find_last_of('/');
    if (slash == std::string::npos) {
        return SHUYUAN_OK;
    }
    const std::string dir = path.substr(0, slash);
    if (dir.empty()) {
        return SHUYUAN_OK;
    }
    std::string current;
    size_t pos = 0;
    while (pos <= dir.size()) {
        const size_t next = dir.find('/', pos);
        const std::string part = dir.substr(pos, next == std::string::npos ? std::string::npos :
            next - pos);
        if (!part.empty()) {
            current += "/";
            current += part;
            if (mkdir(current.c_str(), 0755) != 0 && errno != EEXIST) {
                return SHUYUAN_ERR_IO;
            }
        }
        if (next == std::string::npos) {
            break;
        }
        pos = next + 1;
    }
    return SHUYUAN_OK;
}

bool FsyncParentDir(const std::string& path)
{
    const size_t slash = path.find_last_of('/');
    const std::string dir = slash == std::string::npos ? "." :
        (slash == 0 ? "/" : path.substr(0, slash));
    const int dirFd = open(dir.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dirFd < 0) {
        return false;
    }
    const bool ok = fsync(dirFd) == 0;
    close(dirFd);
    return ok;
}

bool WriteAll(int fd, const std::string& data)
{
    size_t written = 0;
    while (written < data.size()) {
        const ssize_t n = write(fd, data.data() + written, data.size() - written);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return false;
        }
        if (n == 0) {
            return false;
        }
        written += static_cast<size_t>(n);
    }
    return true;
}

std::string SerializePayload(char op, const std::string& taskId, const std::string& resourceId,
    int64_t units, int64_t nowEpoch)
{
    std::string payload = WAL_MAGIC;
    payload += '\t';
    payload += op;
    payload += '\t';
    payload += HexEncode(taskId);
    payload += '\t';
    payload += HexEncode(resourceId);
    payload += '\t';
    payload += std::to_string(units);
    payload += '\t';
    payload += std::to_string(nowEpoch);
    return payload;
}

std::string SerializeLine(char op, const std::string& taskId, const std::string& resourceId,
    int64_t units, int64_t nowEpoch)
{
    const std::string payload = SerializePayload(op, taskId, resourceId, units, nowEpoch);
    char checksum[17] = {0};
    std::snprintf(checksum, sizeof(checksum), "%016llx",
        static_cast<unsigned long long>(Fnv1a(payload)));
    std::string line = payload;
    line += '\t';
    line += checksum;
    line += '\n';
    return line;
}

} // namespace

ResourceLedger::ResourceLedger(const std::string& walPath)
{
    if (!walPath.empty()) {
        (void)OpenWal(walPath);
    }
}

ResourceLedger::~ResourceLedger()
{
    CloseWal();
}

int32_t ResourceLedger::OpenWal(const std::string& walPath)
{
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (walFd_ >= 0) {
            close(walFd_);
            walFd_ = -1;
        }
        // 重开/降级到纯内存前先清空旧租约，避免打开失败或空路径时残留上一个 WAL 的状态。
        walPath_.clear();
        leases_.clear();
    }
    if (walPath.empty()) {
        return SHUYUAN_OK;
    }
    if (EnsureParentDirs(walPath) != SHUYUAN_OK) {
        return SHUYUAN_ERR_IO;
    }
    // O_NOFOLLOW：末级是符号链接时直接 ELOOP；打开后 fstat 再校验属主/类型/链接数。
    const int fd = open(walPath.c_str(), O_CREAT | O_RDWR | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) {
        return SHUYUAN_ERR_IO;
    }
    if (!FdIsTrustedWalFile(fd)) {
        close(fd);
        return SHUYUAN_ERR_IO;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    walFd_ = fd;
    walPath_ = walPath;
    const int32_t ret = LoadLocked();
    if (ret != SHUYUAN_OK) {
        close(walFd_);
        walFd_ = -1;
        walPath_.clear();
        leases_.clear();
        return ret;
    }
    return SHUYUAN_OK;
}

void ResourceLedger::CloseWal()
{
    std::lock_guard<std::mutex> lock(mutex_);
    if (walFd_ >= 0) {
        close(walFd_);
        walFd_ = -1;
    }
}

bool ResourceLedger::IsWalOpen() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return walFd_ >= 0;
}

std::string ResourceLedger::WalPath() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return walPath_;
}

int32_t ResourceLedger::AcquireLocked(const std::string& taskId, const std::string& resourceId,
    int64_t units, ResourceLease& out, int64_t nowEpoch)
{
    // CR-026：先判决，再插入节点。旧实现先 leases_[taskId][resourceId] 再判溢出，
    // 失败申请也会留下空节点，既涨内存又占配额。
    const auto taskIt = leases_.find(taskId);
    const bool taskHasLease = taskIt != leases_.end() &&
        taskIt->second.find(resourceId) != taskIt->second.end();
    const std::size_t taskLeaseCount = taskIt == leases_.end() ? 0 : taskIt->second.size();
    std::size_t globalLeaseCount = 0;
    for (const auto& entry : leases_) {
        globalLeaseCount += entry.second.size();
    }
    const int64_t heldUnits = taskHasLease ? taskIt->second.at(resourceId).units : 0;
    const LingzhongResource::AcquireDecision decision = LingzhongResource::EvaluateAcquire(
        units, heldUnits, taskLeaseCount, globalLeaseCount, taskHasLease);
    if (decision != LingzhongResource::AcquireDecision::ALLOW) {
        return LingzhongResource::ErrorCode(decision);
    }

    ResourceLease& lease = leases_[taskId][resourceId];
    if (lease.units == 0) {
        lease.taskId = taskId;
        lease.resourceId = resourceId;
        lease.acquiredAtEpoch = NowOr(nowEpoch);
    }
    lease.units += units;
    out = lease;
    return SHUYUAN_OK;
}

int32_t ResourceLedger::ReleaseLocked(const std::string& taskId, const std::string& resourceId,
    int64_t units, std::string& receipt, int64_t nowEpoch)
{
    auto taskIt = leases_.find(taskId);
    if (taskIt == leases_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    auto leaseIt = taskIt->second.find(resourceId);
    if (leaseIt == taskIt->second.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    if (units > leaseIt->second.units) {
        return SHUYUAN_ERR_CONFLICT;
    }
    leaseIt->second.units -= units;
    if (leaseIt->second.units == 0) {
        taskIt->second.erase(leaseIt);
    }
    if (taskIt->second.empty()) {
        leases_.erase(taskIt);
    }
    receipt = "released:" + taskId + ":" + resourceId + ":" + std::to_string(units) + "@" +
        std::to_string(NowOr(nowEpoch));
    return SHUYUAN_OK;
}

int64_t ResourceLedger::ReleaseAllLocked(const std::string& taskId, std::string& receipt,
    int64_t nowEpoch)
{
    auto taskIt = leases_.find(taskId);
    if (taskIt == leases_.end()) {
        receipt.clear();
        return 0;
    }
    int64_t total = 0;
    for (const auto& entry : taskIt->second) {
        if (entry.second.units > std::numeric_limits<int64_t>::max() - total) {
            receipt.clear();
            return SHUYUAN_ERR_CONFLICT;
        }
        total += entry.second.units;
    }
    leases_.erase(taskIt);
    receipt = "released-all:" + taskId + ":" + std::to_string(total) + "@" +
        std::to_string(NowOr(nowEpoch));
    return total;
}

int32_t ResourceLedger::AppendLocked(char op, const std::string& taskId,
    const std::string& resourceId, int64_t units, int64_t nowEpoch)
{
    if (walFd_ < 0) {
        return SHUYUAN_OK;
    }
    const off_t appendOffset = lseek(walFd_, 0, SEEK_END);
    if (appendOffset < 0) {
        return SHUYUAN_ERR_IO;
    }
    const std::string line = SerializeLine(op, taskId, resourceId, units, nowEpoch);
    if (!WriteAll(walFd_, line) || fsync(walFd_) != 0) {
        // 写入/落盘失败时把文件截回追加前的位置，避免半行污染后续重放。
        (void)ftruncate(walFd_, appendOffset);
        (void)fsync(walFd_);
        return SHUYUAN_ERR_IO;
    }
    const int64_t endOffset = static_cast<int64_t>(appendOffset) +
        static_cast<int64_t>(line.size());
    if (endOffset >= WAL_COMPACT_THRESHOLD_BYTES) {
        // 压缩失败不能回滚本次业务写入；临时写/fsync/rename 失败时旧 WAL 仍完整，
        // 但 rename 后的父目录 fsync 失败已经替换旧 WAL，只能保留新快照。
        (void)CompactLocked();
    }
    return SHUYUAN_OK;
}

int32_t ResourceLedger::CompactLocked()
{
    if (walFd_ < 0 || walPath_.empty()) {
        return SHUYUAN_OK;
    }
    const std::string tmpPath = walPath_ + ".compact";
    // .compact 落在同一目录：对方抢建符号链接/属主不同的普通文件时拒绝压缩，且不 unlink
    // 对方文件（只表现为压缩失败、WAL 继续增长，不碰任何不属于自己的 inode）。
    const int tmpFd = open(tmpPath.c_str(), O_CREAT | O_TRUNC | O_RDWR | O_APPEND | O_CLOEXEC |
        O_NOFOLLOW, 0600);
    if (tmpFd < 0) {
        return SHUYUAN_ERR_IO;
    }
    if (!FdIsTrustedWalFile(tmpFd)) {
        close(tmpFd);
        return SHUYUAN_ERR_IO;
    }
    int32_t ret = SHUYUAN_OK;
    for (const auto& task : leases_) {
        for (const auto& resource : task.second) {
            const std::string line = SerializeLine('A', task.first, resource.first,
                resource.second.units, resource.second.acquiredAtEpoch);
            if (!WriteAll(tmpFd, line)) {
                ret = SHUYUAN_ERR_IO;
                break;
            }
        }
        if (ret != SHUYUAN_OK) {
            break;
        }
    }
    if (ret == SHUYUAN_OK && fsync(tmpFd) != 0) {
        ret = SHUYUAN_ERR_IO;
    }
    if (ret == SHUYUAN_OK && rename(tmpPath.c_str(), walPath_.c_str()) != 0) {
        ret = SHUYUAN_ERR_IO;
    }
    if (ret != SHUYUAN_OK) {
        close(tmpFd);
        unlink(tmpPath.c_str());
        return ret;
    }
    // rename 后 tmpFd 已指向正式路径；先换 fd，再关闭旧 inode，避免留下不可写句柄。
    const int oldFd = walFd_;
    walFd_ = tmpFd;
    if (oldFd >= 0) {
        close(oldFd);
    }
    // rename 可见性还需要父目录 fsync 才能跨掉电保持；失败时新快照已在
    // 正式路径上，不能回退到旧 inode，只能把 IO 错误报给显式调用方。
    if (!FsyncParentDir(walPath_)) {
        return SHUYUAN_ERR_IO;
    }
    return SHUYUAN_OK;
}

int32_t ResourceLedger::LoadLocked()
{
    if (lseek(walFd_, 0, SEEK_SET) < 0) {
        return SHUYUAN_ERR_IO;
    }
    std::string content;
    char buffer[4096];
    while (true) {
        const ssize_t n = read(walFd_, buffer, sizeof(buffer));
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return SHUYUAN_ERR_IO;
        }
        if (n == 0) {
            break;
        }
        content.append(buffer, static_cast<size_t>(n));
    }

    if (!content.empty() && content.back() != '\n') {
        // 崩溃可能留下没有换行的半行；先截掉，保证后续追加从记录边界开始。
        const size_t lastNewline = content.find_last_of('\n');
        const size_t validBytes = (lastNewline == std::string::npos) ? 0 : lastNewline + 1;
        if (ftruncate(walFd_, static_cast<off_t>(validBytes)) != 0 || fsync(walFd_) != 0) {
            return SHUYUAN_ERR_IO;
        }
        content.resize(validBytes);
    }

    std::map<std::string, std::map<std::string, ResourceLease>> loaded;
    size_t globalLeaseCount = 0;
    size_t start = 0;
    while (true) {
        const size_t newline = content.find('\n', start);
        if (newline == std::string::npos) {
            // 崩溃留下的半行：忽略；下一条完整记录仍然有效。
            break;
        }
        const std::string line = content.substr(start, newline - start);
        start = newline + 1;
        if (line.empty()) {
            continue;
        }
        const size_t split = line.find_last_of('\t');
        if (split == std::string::npos) {
            return SHUYUAN_ERR_IO;
        }
        const std::string payload = line.substr(0, split);
        const std::string checksumText = line.substr(split + 1);
        uint64_t checksum = 0;
        if (!ParseHexUint64(checksumText, checksum) || checksum != Fnv1a(payload)) {
            return SHUYUAN_ERR_IO;
        }
        const std::vector<std::string> fields = Split(payload, '\t');
        if (fields.size() != WAL_FIELD_COUNT || fields[0] != WAL_MAGIC ||
            fields[1].size() != 1) {
            return SHUYUAN_ERR_IO;
        }
        const char op = fields[1][0];
        std::string taskId;
        std::string resourceId;
        int64_t units = 0;
        int64_t epoch = 0;
        if (!HexDecode(fields[2], taskId) || !HexDecode(fields[3], resourceId) ||
            !ParseInt64(fields[4], units) || !ParseInt64(fields[5], epoch) ||
            taskId.empty() || epoch < 0) {
            return SHUYUAN_ERR_IO;
        }
        if (op == 'A') {
            if (resourceId.empty() || units <= 0) {
                return SHUYUAN_ERR_IO;
            }
            const auto existingTask = loaded.find(taskId);
            const bool hasLease = existingTask != loaded.end() &&
                existingTask->second.find(resourceId) != existingTask->second.end();
            if (!hasLease) {
                // 回放同样受 CR-026 配额约束：旧版本或伪造 WAL 不能把超限租约表带回内存。
                const size_t taskLeaseCount = existingTask == loaded.end() ? 0 :
                    existingTask->second.size();
                if (taskLeaseCount >= LingzhongResource::kMaxLeasesPerTask ||
                    globalLeaseCount >= LingzhongResource::kMaxLeasesGlobal) {
                    return SHUYUAN_ERR_IO;
                }
            }
            ResourceLease& lease = loaded[taskId][resourceId];
            if (lease.units == 0) {
                lease.taskId = taskId;
                lease.resourceId = resourceId;
                lease.acquiredAtEpoch = epoch;
            }
            if (lease.units > LingzhongResource::kMaxUnitsPerLease - units) {
                return SHUYUAN_ERR_IO;
            }
            if (lease.units == 0) {
                ++globalLeaseCount;
            }
            lease.units += units;
        } else if (op == 'R') {
            if (resourceId.empty() || units <= 0) {
                return SHUYUAN_ERR_IO;
            }
            auto taskIt = loaded.find(taskId);
            if (taskIt == loaded.end()) {
                return SHUYUAN_ERR_IO;
            }
            auto leaseIt = taskIt->second.find(resourceId);
            if (leaseIt == taskIt->second.end() || units > leaseIt->second.units) {
                return SHUYUAN_ERR_IO;
            }
            leaseIt->second.units -= units;
            if (leaseIt->second.units == 0) {
                taskIt->second.erase(leaseIt);
                --globalLeaseCount;
            }
            if (taskIt->second.empty()) {
                loaded.erase(taskIt);
            }
        } else if (op == 'X') {
            // X 是“整任务释放”：必须精确等于该任务当前所有租约的 units 总和。
            // 旧实现忽略 units，伪造 X(0) 或错总和就能把任意任务租约从回放状态抹掉，
            // 从而少算 globalLeaseCount、绕过 4096 条全局配额。这里按严格语义回放。
            if (!resourceId.empty() || units <= 0) {
                return SHUYUAN_ERR_IO;
            }
            const auto taskIt = loaded.find(taskId);
            if (taskIt == loaded.end()) {
                return SHUYUAN_ERR_IO;
            }
            int64_t taskUnits = 0;
            for (const auto& entry : taskIt->second) {
                if (entry.second.units <= 0 ||
                    taskUnits > std::numeric_limits<int64_t>::max() - entry.second.units) {
                    return SHUYUAN_ERR_IO;
                }
                taskUnits += entry.second.units;
            }
            if (taskUnits != units) {
                return SHUYUAN_ERR_IO;
            }
            globalLeaseCount -= taskIt->second.size();
            loaded.erase(taskIt);
        } else {
            return SHUYUAN_ERR_IO;
        }
    }
    leases_.swap(loaded);
    return SHUYUAN_OK;
}

int32_t ResourceLedger::TruncateLocked()
{
    if (walFd_ < 0) {
        return SHUYUAN_OK;
    }
    if (ftruncate(walFd_, 0) != 0 || lseek(walFd_, 0, SEEK_SET) < 0) {
        return SHUYUAN_ERR_IO;
    }
    if (fsync(walFd_) != 0) {
        return SHUYUAN_ERR_IO;
    }
    return SHUYUAN_OK;
}

int32_t ResourceLedger::Acquire(const std::string& taskId, const std::string& resourceId,
    int64_t units, ResourceLease& out, int64_t nowEpoch)
{
    if (taskId.empty() || resourceId.empty() || units <= 0) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const bool persist = walFd_ >= 0;
    std::map<std::string, std::map<std::string, ResourceLease>> before;
    if (persist) {
        before = leases_;
    }
    ResourceLease next;
    int32_t ret = AcquireLocked(taskId, resourceId, units, next, nowEpoch);
    if (ret == SHUYUAN_OK && persist) {
        ret = AppendLocked('A', taskId, resourceId, units, next.acquiredAtEpoch);
    }
    if (ret != SHUYUAN_OK) {
        if (persist) {
            leases_ = std::move(before);
        }
        return ret;
    }
    out = next;
    return SHUYUAN_OK;
}

int32_t ResourceLedger::Release(const std::string& taskId, const std::string& resourceId,
    int64_t units, std::string& receipt, int64_t nowEpoch)
{
    if (taskId.empty() || resourceId.empty() || units <= 0) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const bool persist = walFd_ >= 0;
    std::map<std::string, std::map<std::string, ResourceLease>> before;
    if (persist) {
        before = leases_;
    }
    std::string nextReceipt;
    int32_t ret = ReleaseLocked(taskId, resourceId, units, nextReceipt, nowEpoch);
    if (ret == SHUYUAN_OK && persist) {
        ret = AppendLocked('R', taskId, resourceId, units, NowOr(nowEpoch));
    }
    if (ret != SHUYUAN_OK) {
        if (persist) {
            leases_ = std::move(before);
        }
        receipt.clear();
        return ret;
    }
    receipt = nextReceipt;
    return SHUYUAN_OK;
}

int64_t ResourceLedger::ReleaseAll(const std::string& taskId, std::string& receipt,
    int64_t nowEpoch)
{
    if (taskId.empty()) {
        receipt.clear();
        return 0;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const bool persist = walFd_ >= 0;
    std::map<std::string, std::map<std::string, ResourceLease>> before;
    if (persist) {
        before = leases_;
    }
    std::string nextReceipt;
    const int64_t total = ReleaseAllLocked(taskId, nextReceipt, nowEpoch);
    if (total < 0) {
        if (persist) {
            leases_ = std::move(before);
        }
        receipt.clear();
        return total;
    }
    if (total == 0) {
        receipt.clear();
        return 0;
    }
    int32_t ret = SHUYUAN_OK;
    if (persist) {
        ret = AppendLocked('X', taskId, "", total, NowOr(nowEpoch));
    }
    if (ret != SHUYUAN_OK) {
        if (persist) {
            leases_ = std::move(before);
        }
        receipt.clear();
        return ret;
    }
    receipt = nextReceipt;
    return total;
}

int64_t ResourceLedger::OutstandingUnits(const std::string& taskId) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    const auto taskIt = leases_.find(taskId);
    if (taskIt == leases_.end()) {
        return 0;
    }
    int64_t total = 0;
    for (const auto& entry : taskIt->second) {
        total += entry.second.units;
    }
    return total;
}

bool ResourceLedger::Get(const std::string& taskId, const std::string& resourceId,
    ResourceLease& out) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    const auto taskIt = leases_.find(taskId);
    if (taskIt == leases_.end()) {
        return false;
    }
    const auto leaseIt = taskIt->second.find(resourceId);
    if (leaseIt == taskIt->second.end()) {
        return false;
    }
    out = leaseIt->second;
    return true;
}

size_t ResourceLedger::ListTaskIds(std::vector<std::string>& taskIds) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    taskIds.clear();
    taskIds.reserve(leases_.size());
    for (const auto& task : leases_) {
        taskIds.push_back(task.first);
    }
    return taskIds.size();
}

int32_t ResourceLedger::Compact()
{
    std::lock_guard<std::mutex> lock(mutex_);
    return CompactLocked();
}

size_t ResourceLedger::Size() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    size_t count = 0;
    for (const auto& task : leases_) {
        count += task.second.size();
    }
    return count;
}

void ResourceLedger::Reset()
{
    std::lock_guard<std::mutex> lock(mutex_);
    leases_.clear();
    (void)TruncateLocked();
}

} // namespace Closure
} // namespace Shuyuan
} // namespace OHOS
