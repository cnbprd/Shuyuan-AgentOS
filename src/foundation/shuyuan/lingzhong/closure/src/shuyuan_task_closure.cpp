/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 */
#include "shuyuan_task_closure.h"

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <fcntl.h>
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

constexpr const char* WAL_MAGIC = "SHUY1";
constexpr size_t WAL_FIELD_COUNT = 15;
// WAL 超过 4 MiB 后按当前任务记录重写，避免历史版本无限增长。
constexpr int64_t WAL_COMPACT_THRESHOLD_BYTES = 4 * 1024 * 1024;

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

bool ParseUint64(const std::string& text, uint64_t& value)
{
    if (text.empty() || text[0] == '-') {
        return false;
    }
    errno = 0;
    char* end = nullptr;
    const unsigned long long parsed = std::strtoull(text.c_str(), &end, 10);
    if (errno != 0 || end == nullptr || *end != '\0') {
        return false;
    }
    value = static_cast<uint64_t>(parsed);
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

std::string SerializePayload(const TaskRecord& record)
{
    std::string payload = WAL_MAGIC;
    payload += '\t';
    payload += HexEncode(record.taskId);
    payload += '\t';
    payload += HexEncode(record.owner);
    payload += '\t';
    payload += std::to_string(static_cast<int32_t>(record.state));
    payload += '\t';
    payload += std::to_string(record.version);
    payload += '\t';
    payload += std::to_string(record.updatedAtEpoch);
    payload += '\t';
    payload += std::to_string(record.deadlineEpoch);
    payload += '\t';
    payload += HexEncode(record.evidence.resultDigest);
    payload += '\t';
    payload += HexEncode(record.evidence.resultSummary);
    payload += '\t';
    payload += record.evidence.hasResult ? "1" : "0";
    payload += '\t';
    payload += HexEncode(record.evidence.errorCode);
    payload += '\t';
    payload += HexEncode(record.evidence.resourceReceipt);
    payload += '\t';
    payload += std::to_string(record.evidence.auditSeq);
    payload += '\t';
    payload += std::to_string(record.evidence.reconcileDeadlineEpoch);
    payload += '\t';
    payload += HexEncode(record.reason);
    return payload;
}

std::string SerializeLine(const TaskRecord& record)
{
    const std::string payload = SerializePayload(record);
    char checksum[17] = {0};
    std::snprintf(checksum, sizeof(checksum), "%016llx",
        static_cast<unsigned long long>(Fnv1a(payload)));
    std::string line = payload;
    line += '\t';
    line += checksum;
    line += '\n';
    return line;
}

bool ParsePayload(const std::string& payload, TaskRecord& record)
{
    const std::vector<std::string> fields = Split(payload, '\t');
    if (fields.size() != WAL_FIELD_COUNT || fields[0] != WAL_MAGIC) {
        return false;
    }
    int64_t state = 0;
    uint64_t version = 0;
    uint64_t auditSeq = 0;
    int64_t updatedAt = 0;
    int64_t deadline = 0;
    int64_t reconcileDeadline = 0;
    if (!ParseInt64(fields[3], state) || !ParseUint64(fields[4], version) ||
        !ParseInt64(fields[5], updatedAt) || !ParseInt64(fields[6], deadline) ||
        !ParseUint64(fields[12], auditSeq) || !ParseInt64(fields[13], reconcileDeadline)) {
        return false;
    }
    if (state < static_cast<int64_t>(TaskState::CREATED) ||
        state > static_cast<int64_t>(TaskState::UNKNOWN) || version == 0) {
        return false;
    }
    // hasResult 只接受规范布尔编码 "0"/"1"；旧实现只判 == "1"，
    // 空串、yes、2 等损坏值会被静默当作 false，违反“损坏记录让 OpenWal 返回 IO”。
    if (fields[9] != "0" && fields[9] != "1") {
        return false;
    }
    record.state = static_cast<TaskState>(state);
    record.version = version;
    record.updatedAtEpoch = updatedAt;
    record.deadlineEpoch = deadline;
    record.evidence.hasResult = fields[9] == "1";
    record.evidence.auditSeq = auditSeq;
    record.evidence.reconcileDeadlineEpoch = reconcileDeadline;
    if (!HexDecode(fields[1], record.taskId) ||
        !HexDecode(fields[2], record.owner) ||
        !HexDecode(fields[7], record.evidence.resultDigest) ||
        !HexDecode(fields[8], record.evidence.resultSummary) ||
        !HexDecode(fields[10], record.evidence.errorCode) ||
        !HexDecode(fields[11], record.evidence.resourceReceipt) ||
        !HexDecode(fields[14], record.reason)) {
        return false;
    }
    // Create/Attach 都拒绝空 taskId；空键只可能来自损坏或伪造记录。
    return !record.taskId.empty();
}

int32_t ReadFdContents(int fd, std::string& content)
{
    if (lseek(fd, 0, SEEK_SET) < 0) {
        return SHUYUAN_ERR_IO;
    }
    content.clear();
    char buffer[4096];
    while (true) {
        const ssize_t n = read(fd, buffer, sizeof(buffer));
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
    return SHUYUAN_OK;
}

int32_t ParseWalContent(const std::string& content, std::unordered_map<std::string, TaskRecord>& loaded)
{
    loaded.clear();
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
        TaskRecord record;
        if (!ParsePayload(payload, record)) {
            return SHUYUAN_ERR_IO;
        }
        // 同一任务的 WAL 行必须单调衔接：正常写入的每条记录版本恰好 +1，
        // 状态要么不变（SetDeadline），要么是状态机允许的转移。
        // 旧实现直接覆盖 loaded[taskId]，重放顺序被打乱或伪造的旧版本/跳态记录会被静默接受。
        const auto existing = loaded.find(record.taskId);
        if (existing != loaded.end()) {
            const TaskRecord& previous = existing->second;
            if (record.version != previous.version + 1) {
                return SHUYUAN_ERR_IO;
            }
            if (record.state != previous.state &&
                !IsTransitionAllowed(previous.state, record.state)) {
                return SHUYUAN_ERR_IO;
            }
        }
        loaded[record.taskId] = std::move(record);
    }
    return SHUYUAN_OK;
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

bool CopyFileContents(const std::string& from, const std::string& to)
{
    const int inFd = open(from.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (inFd < 0) {
        return false;
    }
    if (!FdIsTrustedWalFile(inFd)) {
        close(inFd);
        return false;
    }
    const int outFd = open(to.c_str(), O_CREAT | O_TRUNC | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (outFd < 0) {
        close(inFd);
        return false;
    }
    // 抢建到同名路径的符号链接被 O_NOFOLLOW 挡在 open 之前；属主不符的普通文件
    // 在 fstat 被拒后不 unlink（不是自己的 inode），只让本次复制/归档失败。
    if (!FdIsTrustedWalFile(outFd)) {
        close(outFd);
        close(inFd);
        return false;
    }
    bool ok = true;
    char buffer[4096];
    while (ok) {
        const ssize_t n = read(inFd, buffer, sizeof(buffer));
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            ok = false;
            break;
        }
        if (n == 0) {
            break;
        }
        ok = WriteAll(outFd, std::string(buffer, static_cast<size_t>(n)));
    }
    if (ok && fsync(outFd) != 0) {
        ok = false;
    }
    close(outFd);
    close(inFd);
    if (!ok) {
        unlink(to.c_str());
    }
    return ok;
}

} // namespace

const char* ToString(TaskState state)
{
    switch (state) {
        case TaskState::CREATED: return "CREATED";
        case TaskState::ADMITTED: return "ADMITTED";
        case TaskState::PLANNING: return "PLANNING";
        case TaskState::AWAITING_APPROVAL: return "AWAITING_APPROVAL";
        case TaskState::EXECUTING: return "EXECUTING";
        case TaskState::VERIFYING: return "VERIFYING";
        case TaskState::SUCCEEDED: return "SUCCEEDED";
        case TaskState::FAILED: return "FAILED";
        case TaskState::REJECTED: return "REJECTED";
        case TaskState::CANCELLED: return "CANCELLED";
        case TaskState::EXPIRED: return "EXPIRED";
        case TaskState::DEAD_LETTERED: return "DEAD_LETTERED";
        case TaskState::UNKNOWN: return "UNKNOWN";
        default: return "INVALID";
    }
}

bool IsTerminal(TaskState state)
{
    switch (state) {
        case TaskState::SUCCEEDED:
        case TaskState::FAILED:
        case TaskState::REJECTED:
        case TaskState::CANCELLED:
        case TaskState::EXPIRED:
        case TaskState::DEAD_LETTERED:
            return true;
        default:
            return false;
    }
}

bool IsTransitionAllowed(TaskState from, TaskState to)
{
    if (IsTerminal(from) || from == to) {
        return false;
    }
    switch (from) {
        case TaskState::CREATED:
            return to == TaskState::ADMITTED || to == TaskState::REJECTED ||
                to == TaskState::CANCELLED || to == TaskState::EXPIRED ||
                to == TaskState::UNKNOWN;
        case TaskState::ADMITTED:
            return to == TaskState::PLANNING || to == TaskState::FAILED ||
                to == TaskState::REJECTED || to == TaskState::CANCELLED ||
                to == TaskState::EXPIRED || to == TaskState::UNKNOWN;
        case TaskState::PLANNING:
            return to == TaskState::AWAITING_APPROVAL || to == TaskState::EXECUTING ||
                to == TaskState::FAILED || to == TaskState::CANCELLED ||
                to == TaskState::EXPIRED || to == TaskState::UNKNOWN;
        case TaskState::AWAITING_APPROVAL:
            return to == TaskState::EXECUTING || to == TaskState::REJECTED ||
                to == TaskState::FAILED || to == TaskState::CANCELLED ||
                to == TaskState::EXPIRED || to == TaskState::UNKNOWN;
        case TaskState::EXECUTING:
            return to == TaskState::VERIFYING || to == TaskState::FAILED ||
                to == TaskState::CANCELLED || to == TaskState::EXPIRED ||
                to == TaskState::DEAD_LETTERED || to == TaskState::UNKNOWN;
        case TaskState::VERIFYING:
            return to == TaskState::SUCCEEDED || to == TaskState::FAILED ||
                to == TaskState::CANCELLED || to == TaskState::EXPIRED ||
                to == TaskState::UNKNOWN;
        case TaskState::UNKNOWN:
            return IsTerminal(to) || to == TaskState::EXECUTING;
        default:
            return false;
    }
}

bool TaskEvidence::HasAny() const
{
    return !resultDigest.empty() || !resultSummary.empty() || hasResult ||
        !errorCode.empty() || !resourceReceipt.empty() ||
        auditSeq != 0 || reconcileDeadlineEpoch != 0;
}

bool TaskEvidence::Matches(const TaskEvidence& other) const
{
    return resultDigest == other.resultDigest && resultSummary == other.resultSummary &&
        hasResult == other.hasResult && errorCode == other.errorCode &&
        resourceReceipt == other.resourceReceipt && auditSeq == other.auditSeq &&
        reconcileDeadlineEpoch == other.reconcileDeadlineEpoch;
}

TaskLedger::TaskLedger(const std::string& walPath)
{
    if (!walPath.empty()) {
        (void)OpenWal(walPath);
    }
}

TaskLedger::~TaskLedger()
{
    CloseWal();
}

int32_t TaskLedger::OpenWal(const std::string& walPath)
{
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (walFd_ >= 0) {
            close(walFd_);
            walFd_ = -1;
        }
        // 重开/降级到纯内存前先清空旧账本，避免打开失败或空路径时残留上一个 WAL 的状态。
        walPath_.clear();
        records_.clear();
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
        records_.clear();
        return ret;
    }
    return SHUYUAN_OK;
}

void TaskLedger::CloseWal()
{
    std::lock_guard<std::mutex> lock(mutex_);
    if (walFd_ >= 0) {
        close(walFd_);
        walFd_ = -1;
    }
}

bool TaskLedger::IsWalOpen() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return walFd_ >= 0;
}

std::string TaskLedger::WalPath() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return walPath_;
}

std::string TaskLedger::ArchivePathLocked(int generation) const
{
    return walPath_ + ".archive." + std::to_string(generation);
}

size_t TaskLedger::ListArchives(std::vector<std::string>& out) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    out.clear();
    if (walPath_.empty()) {
        return 0;
    }
    for (int generation = 1; generation <= kMaxWalArchives; ++generation) {
        const std::string path = ArchivePathLocked(generation);
        if (access(path.c_str(), F_OK) == 0) {
            out.push_back(path);
        }
    }
    return out.size();
}

int32_t TaskLedger::ValidateWalFile(const std::string& path, std::vector<TaskRecord>& out)
{
    out.clear();
    if (path.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    const int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) {
        return errno == ENOENT ? SHUYUAN_ERR_NOT_FOUND : SHUYUAN_ERR_IO;
    }
    if (!FdIsTrustedWalFile(fd)) {
        close(fd);
        return SHUYUAN_ERR_IO;
    }
    std::string content;
    const int32_t readRet = ReadFdContents(fd, content);
    close(fd);
    if (readRet != SHUYUAN_OK) {
        return readRet;
    }
    std::unordered_map<std::string, TaskRecord> loaded;
    const int32_t parseRet = ParseWalContent(content, loaded);
    if (parseRet != SHUYUAN_OK) {
        return parseRet;
    }
    out.reserve(loaded.size());
    for (const auto& item : loaded) {
        out.push_back(item.second);
    }
    std::sort(out.begin(), out.end(),
        [](const TaskRecord& left, const TaskRecord& right) {
            return left.taskId < right.taskId;
        });
    return SHUYUAN_OK;
}

int32_t TaskLedger::ReadArchive(int generation, std::vector<TaskRecord>& out) const
{
    std::lock_guard<std::mutex> lock(mutex_);
    out.clear();
    if (walPath_.empty() || generation < 1 || generation > kMaxWalArchives) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    return ValidateWalFile(ArchivePathLocked(generation), out);
}

int32_t TaskLedger::RestoreWalFile(const std::string& walPath, int generation,
    std::string& backupPath, size_t& restoredCount)
{
    backupPath.clear();
    restoredCount = 0;
    if (walPath.empty() || generation < 1 || generation > kMaxWalArchives) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }

    const std::string archive = walPath + ".archive." + std::to_string(generation);
    std::vector<TaskRecord> records;
    int32_t ret = ValidateWalFile(archive, records);
    if (ret != SHUYUAN_OK) {
        return ret;
    }
    if (records.empty()) {
        return SHUYUAN_ERR_IO;
    }

    const std::string temp = walPath + ".restore." +
        std::to_string(static_cast<long long>(::getpid())) + ".tmp";
    (void)unlink(temp.c_str());
    if (!CopyFileContents(archive, temp)) {
        return SHUYUAN_ERR_IO;
    }
    std::vector<TaskRecord> copied;
    ret = ValidateWalFile(temp, copied);
    if (ret != SHUYUAN_OK || copied.size() != records.size()) {
        (void)unlink(temp.c_str());
        return SHUYUAN_ERR_IO;
    }

    const bool hadMain = access(walPath.c_str(), F_OK) == 0;
    std::string backup;
    if (hadMain) {
        const std::string prefix = walPath + ".corrupt." +
            std::to_string(static_cast<long long>(std::time(nullptr))) + "." +
            std::to_string(static_cast<long long>(::getpid()));
        backup = prefix;
        for (int suffix = 1; access(backup.c_str(), F_OK) == 0 && suffix < 1000; ++suffix) {
            backup = prefix + "." + std::to_string(suffix);
        }
        if (access(backup.c_str(), F_OK) == 0 || link(walPath.c_str(), backup.c_str()) != 0) {
            (void)unlink(temp.c_str());
            return SHUYUAN_ERR_IO;
        }
    }

    if (rename(temp.c_str(), walPath.c_str()) != 0) {
        if (hadMain) {
            (void)unlink(backup.c_str());
        }
        (void)unlink(temp.c_str());
        return SHUYUAN_ERR_IO;
    }

    const size_t count = records.size();
    if (!FsyncParentDir(walPath)) {
        backupPath = backup;
        restoredCount = count;
        return SHUYUAN_ERR_IO;
    }
    backupPath = backup;
    restoredCount = count;
    return SHUYUAN_OK;
}

int32_t TaskLedger::ArchiveCurrentWalLocked()
{
    if (walFd_ < 0 || walPath_.empty()) {
        return SHUYUAN_OK;
    }
    struct stat info {};
    if (fstat(walFd_, &info) != 0) {
        return SHUYUAN_ERR_IO;
    }
    if (info.st_size == 0) {
        return SHUYUAN_OK;
    }

    // 先淘汰最旧一代，再逐代顺移；归档是独立副本，不能与主 WAL 共用 inode。
    const std::string oldest = ArchivePathLocked(kMaxWalArchives);
    if (unlink(oldest.c_str()) != 0 && errno != ENOENT) {
        return SHUYUAN_ERR_IO;
    }
    for (int generation = kMaxWalArchives - 1; generation >= 1; --generation) {
        const std::string from = ArchivePathLocked(generation);
        const std::string to = ArchivePathLocked(generation + 1);
        if (rename(from.c_str(), to.c_str()) != 0 && errno != ENOENT) {
            return SHUYUAN_ERR_IO;
        }
    }

    const std::string first = ArchivePathLocked(1);
    if (!CopyFileContents(walPath_, first)) {
        return SHUYUAN_ERR_IO;
    }
    // 归档副本内容已 fsync；目录项由 CompactLocked 替换主 WAL 后的父目录 fsync 覆盖。
    return SHUYUAN_OK;
}

int32_t TaskLedger::LoadLocked()
{
    std::string content;
    const int32_t readRet = ReadFdContents(walFd_, content);
    if (readRet != SHUYUAN_OK) {
        return readRet;
    }
    if (!content.empty() && content.back() != '\n') {
        // 崩溃可能留下没有换行的半行；先截掉，保证后续追加从记录边界开始。
        // 旧实现只在解析时忽略尾行，下一次 Append 却直接接在半行后面，导致整段 WAL 不可重放。
        const size_t lastNewline = content.find_last_of('\n');
        const size_t validBytes = (lastNewline == std::string::npos) ? 0 : lastNewline + 1;
        if (ftruncate(walFd_, static_cast<off_t>(validBytes)) != 0 || fsync(walFd_) != 0) {
            return SHUYUAN_ERR_IO;
        }
        content.resize(validBytes);
    }
    std::unordered_map<std::string, TaskRecord> loaded;
    const int32_t parseRet = ParseWalContent(content, loaded);
    if (parseRet != SHUYUAN_OK) {
        return parseRet;
    }
    records_.swap(loaded);
    return SHUYUAN_OK;
}

int32_t TaskLedger::AppendLocked(const TaskRecord& record)
{
    if (walFd_ < 0) {
        return SHUYUAN_OK;
    }
    const off_t appendOffset = lseek(walFd_, 0, SEEK_END);
    if (appendOffset < 0) {
        return SHUYUAN_ERR_IO;
    }
    const std::string line = SerializeLine(record);
    if (!WriteAll(walFd_, line) || fsync(walFd_) != 0) {
        // 写入/落盘失败时截回追加前位置，避免半行污染后续重放。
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

int32_t TaskLedger::CompactLocked()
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
    std::vector<const TaskRecord*> ordered;
    ordered.reserve(records_.size());
    for (const auto& item : records_) {
        ordered.push_back(&item.second);
    }
    // 排序只为快照可复现，不改变账本语义。
    std::sort(ordered.begin(), ordered.end(),
        [](const TaskRecord* left, const TaskRecord* right) {
            return left->taskId < right->taskId;
        });
    int32_t ret = SHUYUAN_OK;
    for (const TaskRecord* record : ordered) {
        if (!WriteAll(tmpFd, SerializeLine(*record))) {
            ret = SHUYUAN_ERR_IO;
            break;
        }
    }
    if (ret == SHUYUAN_OK && fsync(tmpFd) != 0) {
        ret = SHUYUAN_ERR_IO;
    }
    // 归档必须在替换主 WAL 前落盘；失败时旧主 WAL 仍完整。
    if (ret == SHUYUAN_OK && ArchiveCurrentWalLocked() != SHUYUAN_OK) {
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
    // rename 后 tmpFd 已指向正式路径；先换 fd，再关闭旧 inode。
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

int32_t TaskLedger::CommitLocked(TaskRecord& record, const TaskRecord& before)
{
    const int32_t ret = AppendLocked(record);
    if (ret != SHUYUAN_OK) {
        record = before;
    }
    return ret;
}

int32_t TaskLedger::TruncateLocked()
{
    if (walFd_ < 0) {
        return SHUYUAN_OK;
    }
    if (ftruncate(walFd_, 0) != 0 || lseek(walFd_, 0, SEEK_SET) < 0) {
        return SHUYUAN_ERR_IO;
    }
    return SHUYUAN_OK;
}

int32_t TaskLedger::Create(const std::string& taskId, const std::string& owner, TaskRecord& out,
    int64_t deadlineEpoch)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const auto it = records_.find(taskId);
    if (it != records_.end()) {
        if (!owner.empty() && !it->second.owner.empty() && owner != it->second.owner) {
            return SHUYUAN_ERR_CONFLICT;
        }
        out = it->second;
        return SHUYUAN_OK;
    }

    TaskRecord record;
    record.taskId = taskId;
    record.owner = owner;
    record.state = TaskState::CREATED;
    record.version = 1;
    record.updatedAtEpoch = static_cast<int64_t>(std::time(nullptr));
    record.deadlineEpoch = deadlineEpoch;
    // 先放入内存，保证追加触发压缩时快照包含这条新记录；写失败再回滚。
    records_.emplace(taskId, record);
    const int32_t ret = AppendLocked(record);
    if (ret != SHUYUAN_OK) {
        records_.erase(taskId);
        return ret;
    }
    out = record;
    return SHUYUAN_OK;
}

int32_t TaskLedger::Attach(const std::string& taskId, const std::string& owner, TaskRecord& out,
    int64_t deadlineEpoch)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = records_.find(taskId);
    if (it == records_.end()) {
        TaskRecord record;
        record.taskId = taskId;
        record.owner = owner;
        record.state = TaskState::CREATED;
        record.version = 1;
        record.updatedAtEpoch = static_cast<int64_t>(std::time(nullptr));
        record.deadlineEpoch = deadlineEpoch;
        // 与 Create 同序：先放入内存，保证这条 CREATED 追加触发 4 MiB 压缩时
        // 快照包含新任务；否则压缩后若在 ADMITTED 追加前崩溃，新任务会从主 WAL 消失。
        records_.emplace(taskId, record);
        const int32_t appendRet = AppendLocked(record);
        if (appendRet != SHUYUAN_OK) {
            records_.erase(taskId);
            return appendRet;
        }
        it = records_.find(taskId);
    }

    TaskRecord& record = it->second;
    if (record.state == TaskState::CREATED) {
        const TaskRecord before = record;
        const int32_t transitionRet = TransitionLocked(record, TaskState::ADMITTED, TaskEvidence(),
            "attached");
        if (transitionRet != SHUYUAN_OK) {
            return transitionRet;
        }
        const int32_t commitRet = CommitLocked(record, before);
        if (commitRet != SHUYUAN_OK) {
            // CREATED 已在上一步成功 fsync，不能因 ADMITTED 提交失败把内存记录删掉：
            // 否则调用方重试 Attach 会再次追加 CREATED v1，重放时因版本不单调而整库失败。
            return commitRet;
        }
    }
    out = record;
    return SHUYUAN_OK;
}

int32_t TaskLedger::CompleteLegacy(const std::string& taskId, const std::string& resultSummary,
    TaskRecord& out)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const auto it = records_.find(taskId);
    if (it == records_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    TaskRecord& record = it->second;

    TaskEvidence evidence;
    evidence.resultSummary = resultSummary;
    evidence.hasResult = true;

    if (record.state == TaskState::SUCCEEDED) {
        if (record.evidence.hasResult && record.evidence.resultSummary == resultSummary) {
            out = record;
            return SHUYUAN_OK;
        }
        return SHUYUAN_ERR_CONFLICT;
    }
    if (IsTerminal(record.state)) {
        return SHUYUAN_ERR_CONFLICT;
    }
    if (record.state == TaskState::AWAITING_APPROVAL || record.state == TaskState::UNKNOWN) {
        return SHUYUAN_ERR_STATE_INVALID;
    }
    if (record.state == TaskState::CREATED) {
        const TaskRecord before = record;
        const int32_t ret = TransitionLocked(record, TaskState::ADMITTED, TaskEvidence(),
            "legacy attach");
        if (ret != SHUYUAN_OK) {
            return ret;
        }
        const int32_t commitRet = CommitLocked(record, before);
        if (commitRet != SHUYUAN_OK) {
            return commitRet;
        }
    }

    const TaskState path[] = {
        TaskState::PLANNING, TaskState::EXECUTING, TaskState::VERIFYING, TaskState::SUCCEEDED,
    };
    for (TaskState target : path) {
        // 只向前补状态：从 EXECUTING 调旧 FinishTask 时不能倒回 PLANNING。
        if (static_cast<int32_t>(target) <= static_cast<int32_t>(record.state)) {
            continue;
        }
        if (!IsTransitionAllowed(record.state, target)) {
            return SHUYUAN_ERR_STATE_INVALID;
        }
        const TaskRecord before = record;
        const int32_t ret = TransitionLocked(record, target,
            target == TaskState::SUCCEEDED ? evidence : TaskEvidence(), "legacy finish");
        if (ret != SHUYUAN_OK) {
            return ret;
        }
        const int32_t commitRet = CommitLocked(record, before);
        if (commitRet != SHUYUAN_OK) {
            return commitRet;
        }
    }

    out = record;
    return SHUYUAN_OK;
}

int32_t TaskLedger::TransitionLocked(TaskRecord& record, TaskState to,
    const TaskEvidence& evidence, const std::string& reason)
{
    if (!IsTransitionAllowed(record.state, to)) {
        return SHUYUAN_ERR_STATE_INVALID;
    }

    if (to == TaskState::UNKNOWN) {
        if (evidence.reconcileDeadlineEpoch <= static_cast<int64_t>(std::time(nullptr))) {
            return SHUYUAN_ERR_INVALID_PARAM;
        }
    } else if (IsTerminal(to)) {
        if (!evidence.HasAny()) {
            return SHUYUAN_ERR_INVALID_PARAM;
        }
        if (to == TaskState::SUCCEEDED && evidence.resultDigest.empty() &&
            !evidence.hasResult) {
            return SHUYUAN_ERR_INVALID_PARAM;
        }
        if ((to == TaskState::FAILED || to == TaskState::REJECTED ||
            to == TaskState::EXPIRED || to == TaskState::DEAD_LETTERED) &&
            evidence.errorCode.empty()) {
            return SHUYUAN_ERR_INVALID_PARAM;
        }
        if (to == TaskState::CANCELLED && evidence.resourceReceipt.empty()) {
            return SHUYUAN_ERR_INVALID_PARAM;
        }
    }

    record.state = to;
    record.version++;
    record.evidence = evidence;
    record.reason = reason;
    record.updatedAtEpoch = static_cast<int64_t>(std::time(nullptr));
    return SHUYUAN_OK;
}

int32_t TaskLedger::Transition(const std::string& taskId, uint64_t expectedVersion, TaskState to,
    const TaskEvidence& evidence, const std::string& reason, TaskRecord& out)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const auto it = records_.find(taskId);
    if (it == records_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    TaskRecord& record = it->second;

    // 重复写同一终态：证据一致则幂等成功，证据不同则是冲突，不能悄悄覆盖。
    if (record.state == to && IsTerminal(to)) {
        out = record;
        return evidence.Matches(record.evidence) ? SHUYUAN_OK : SHUYUAN_ERR_CONFLICT;
    }

    if (expectedVersion != record.version) {
        return SHUYUAN_ERR_CONFLICT;
    }
    if (IsTerminal(record.state)) {
        return SHUYUAN_ERR_CONFLICT;
    }

    const TaskRecord before = record;
    const int32_t ret = TransitionLocked(record, to, evidence, reason);
    if (ret != SHUYUAN_OK) {
        return ret;
    }
    const int32_t commitRet = CommitLocked(record, before);
    if (commitRet == SHUYUAN_OK) {
        out = record;
    }
    return commitRet;
}

int32_t TaskLedger::Get(const std::string& taskId, TaskRecord& out) const
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const auto it = records_.find(taskId);
    if (it == records_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    out = it->second;
    return SHUYUAN_OK;
}

size_t TaskLedger::Size() const
{
    std::lock_guard<std::mutex> lock(mutex_);
    return records_.size();
}

int32_t TaskLedger::Compact()
{
    std::lock_guard<std::mutex> lock(mutex_);
    return CompactLocked();
}

void TaskLedger::Reset()
{
    std::lock_guard<std::mutex> lock(mutex_);
    records_.clear();
    (void)TruncateLocked();
}

int32_t TaskLedger::SetDeadline(const std::string& taskId, int64_t deadlineEpoch,
    TaskRecord& out)
{
    if (taskId.empty()) {
        return SHUYUAN_ERR_INVALID_PARAM;
    }
    std::lock_guard<std::mutex> lock(mutex_);
    const auto it = records_.find(taskId);
    if (it == records_.end()) {
        return SHUYUAN_ERR_NOT_FOUND;
    }
    TaskRecord& record = it->second;
    if (IsTerminal(record.state)) {
        return SHUYUAN_ERR_CONFLICT;
    }
    const TaskRecord before = record;
    record.deadlineEpoch = deadlineEpoch > 0 ? deadlineEpoch : 0;
    record.version++;
    record.updatedAtEpoch = static_cast<int64_t>(std::time(nullptr));
    const int32_t ret = CommitLocked(record, before);
    if (ret == SHUYUAN_OK) {
        out = record;
    }
    return ret;
}

size_t TaskLedger::ExpireOverdue(int64_t nowEpoch, std::vector<TaskRecord>& expired)
{
    expired.clear();
    std::lock_guard<std::mutex> lock(mutex_);
    for (auto& entry : records_) {
        TaskRecord& record = entry.second;
        if (IsTerminal(record.state) || record.deadlineEpoch <= 0 ||
            nowEpoch < record.deadlineEpoch) {
            continue;
        }
        TaskEvidence evidence;
        evidence.errorCode = "TTL_EXPIRED";
        evidence.auditSeq = static_cast<uint64_t>(nowEpoch);
        const TaskRecord before = record;
        if (TransitionLocked(record, TaskState::EXPIRED, evidence, "ttl expired") != SHUYUAN_OK) {
            continue;
        }
        if (CommitLocked(record, before) != SHUYUAN_OK) {
            continue;
        }
        expired.push_back(record);
    }
    return expired.size();
}

size_t TaskLedger::ReconcileUnknown(int64_t nowEpoch, std::vector<TaskRecord>& reconciled)
{
    reconciled.clear();
    std::lock_guard<std::mutex> lock(mutex_);
    for (auto& entry : records_) {
        TaskRecord& record = entry.second;
        if (record.state != TaskState::UNKNOWN || record.evidence.reconcileDeadlineEpoch <= 0 ||
            nowEpoch < record.evidence.reconcileDeadlineEpoch) {
            continue;
        }
        TaskEvidence evidence;
        evidence.errorCode = "RECONCILE_TIMEOUT";
        evidence.auditSeq = static_cast<uint64_t>(nowEpoch);
        const TaskRecord before = record;
        if (TransitionLocked(record, TaskState::FAILED, evidence, "reconcile timeout") !=
            SHUYUAN_OK) {
            continue;
        }
        if (CommitLocked(record, before) != SHUYUAN_OK) {
            continue;
        }
        reconciled.push_back(record);
    }
    return reconciled.size();
}

size_t TaskLedger::ListDeadLetters(std::vector<TaskRecord>& out) const
{
    out.clear();
    std::lock_guard<std::mutex> lock(mutex_);
    for (const auto& entry : records_) {
        if (entry.second.state == TaskState::DEAD_LETTERED) {
            out.push_back(entry.second);
        }
    }
    return out.size();
}

} // namespace Closure
} // namespace Shuyuan
} // namespace OHOS
