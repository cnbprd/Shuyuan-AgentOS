/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * 资源/任务 WAL 故障注入测试。每个 mode 由 run_host_tests.sh 在独立进程里
 * 通过 LD_PRELOAD 注入一次 syscall 故障，避免测试间互相污染。
 */
#include "shuyuan_resource_ledger.h"
#include "shuyuan_task_closure.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

using namespace OHOS::Shuyuan;
using namespace OHOS::Shuyuan::Closure;

namespace {

int g_total = 0;
int g_failed = 0;

void Expect(bool condition, const std::string& name, const std::string& detail = "")
{
    ++g_total;
    if (condition) {
        std::printf("[wal-fault-test] %s=ok\n", name.c_str());
        return;
    }
    ++g_failed;
    std::printf("[wal-fault-test] %s=FAIL", name.c_str());
    if (!detail.empty()) {
        std::printf(" (%s)", detail.c_str());
    }
    std::printf("\n");
}

std::string TempDir()
{
    char tmpl[] = "/tmp/shuyuan-wal-fault-XXXXXX";
    char* dir = mkdtemp(tmpl);
    if (dir == nullptr) {
        std::printf("[wal-fault-test] mkdtemp failed\n");
        std::exit(2);
    }
    return std::string(dir);
}

long FileSize(const std::string& path)
{
    struct stat info {};
    if (stat(path.c_str(), &info) != 0) {
        return -1;
    }
    return static_cast<long>(info.st_size);
}

bool FileExists(const std::string& path)
{
    return access(path.c_str(), F_OK) == 0;
}

void SetFault(const std::string& mode, const std::string& path)
{
    setenv("SHUYUAN_FAULT_MODE", mode.c_str(), 1);
    setenv("SHUYUAN_FAULT_PATH", path.c_str(), 1);
}

void Cleanup(const std::string& dir)
{
    std::remove((dir + "/closure.wal").c_str());
    std::remove((dir + "/closure.wal.compact").c_str());
    std::remove((dir + "/resource.wal").c_str());
    std::remove((dir + "/resource.wal.compact").c_str());
    rmdir(dir.c_str());
}

void TestTaskAppendPartial(const std::string& path)
{
    TaskLedger ledger(path);
    TaskRecord out;
    const int32_t ret = ledger.Create("T-FAULT", "tester", out);
    Expect(ret == SHUYUAN_ERR_IO, "task_append_partial_rc", std::to_string(ret));
    Expect(ledger.Size() == 0, "task_append_partial_memory");
    Expect(FileSize(path) == 0, "task_append_partial_file");
    ledger.CloseWal();

    TaskLedger reopened(path);
    Expect(reopened.Size() == 0, "task_append_partial_reopen");
}

void TestTaskAppendFsync(const std::string& path)
{
    TaskLedger ledger(path);
    TaskRecord out;
    const int32_t ret = ledger.Create("T-FAULT", "tester", out);
    Expect(ret == SHUYUAN_ERR_IO, "task_append_fsync_rc", std::to_string(ret));
    Expect(ledger.Size() == 0, "task_append_fsync_memory");
    Expect(FileSize(path) == 0, "task_append_fsync_file");
    ledger.CloseWal();

    TaskLedger reopened(path);
    Expect(reopened.Size() == 0, "task_append_fsync_reopen");
}

void TestTaskCompactFsync(const std::string& path)
{
    TaskLedger ledger(path);
    TaskRecord out;
    Expect(ledger.Create("T-COMPACT", "tester", out) == SHUYUAN_OK, "task_compact_fsync_seed");
    const long before = FileSize(path);
    const int32_t ret = ledger.Compact();
    Expect(ret == SHUYUAN_ERR_IO, "task_compact_fsync_rc", std::to_string(ret));
    Expect(FileSize(path) == before, "task_compact_fsync_old_wal");
    Expect(!FileExists(path + ".compact"), "task_compact_fsync_tmp_removed");
    ledger.CloseWal();

    TaskLedger reopened(path);
    TaskRecord loaded;
    Expect(reopened.Get("T-COMPACT", loaded) == SHUYUAN_OK, "task_compact_fsync_reopen");
}

void TestTaskCompactRename(const std::string& path)
{
    TaskLedger ledger(path);
    TaskRecord out;
    Expect(ledger.Create("T-COMPACT", "tester", out) == SHUYUAN_OK, "task_compact_rename_seed");
    const long before = FileSize(path);
    const int32_t ret = ledger.Compact();
    Expect(ret == SHUYUAN_ERR_IO, "task_compact_rename_rc", std::to_string(ret));
    Expect(FileSize(path) == before, "task_compact_rename_old_wal");
    Expect(!FileExists(path + ".compact"), "task_compact_rename_tmp_removed");
    ledger.CloseWal();

    TaskLedger reopened(path);
    TaskRecord loaded;
    Expect(reopened.Get("T-COMPACT", loaded) == SHUYUAN_OK, "task_compact_rename_reopen");
}

void TestTaskParentFsync(const std::string& path)
{
    TaskLedger ledger(path);
    TaskRecord out;
    Expect(ledger.Create("T-COMPACT", "tester", out) == SHUYUAN_OK, "task_parent_fsync_seed");
    const int32_t ret = ledger.Compact();
    Expect(ret == SHUYUAN_ERR_IO, "task_parent_fsync_rc", std::to_string(ret));
    Expect(!FileExists(path + ".compact"), "task_parent_fsync_tmp_removed");
    Expect(FileSize(path) > 0, "task_parent_fsync_new_wal_visible");
    TaskRecord after;
    Expect(ledger.Create("T-AFTER", "tester", after) == SHUYUAN_OK,
        "task_parent_fsync_after_append");
    ledger.CloseWal();

    TaskLedger reopened(path);
    TaskRecord loaded;
    Expect(reopened.Get("T-COMPACT", loaded) == SHUYUAN_OK, "task_parent_fsync_reopen");
    Expect(reopened.Get("T-AFTER", loaded) == SHUYUAN_OK, "task_parent_fsync_after_reopen");
}

void TestResourceAppendPartial(const std::string& path)
{
    ResourceLedger ledger(path);
    ResourceLease out;
    const int32_t ret = ledger.Acquire("T-FAULT", "gpu-mem", 3, out);
    Expect(ret == SHUYUAN_ERR_IO, "resource_append_partial_rc", std::to_string(ret));
    Expect(ledger.Size() == 0, "resource_append_partial_memory");
    Expect(FileSize(path) == 0, "resource_append_partial_file");
    ledger.CloseWal();

    ResourceLedger reopened(path);
    Expect(reopened.Size() == 0, "resource_append_partial_reopen");
}

void TestResourceAppendFsync(const std::string& path)
{
    ResourceLedger ledger(path);
    ResourceLease out;
    const int32_t ret = ledger.Acquire("T-FAULT", "gpu-mem", 3, out);
    Expect(ret == SHUYUAN_ERR_IO, "resource_append_fsync_rc", std::to_string(ret));
    Expect(ledger.Size() == 0, "resource_append_fsync_memory");
    Expect(FileSize(path) == 0, "resource_append_fsync_file");
    ledger.CloseWal();

    ResourceLedger reopened(path);
    Expect(reopened.Size() == 0, "resource_append_fsync_reopen");
}

void TestResourceCompactFsync(const std::string& path)
{
    ResourceLedger ledger(path);
    ResourceLease out;
    Expect(ledger.Acquire("T-R", "gpu-mem", 3, out) == SHUYUAN_OK,
        "resource_compact_fsync_seed");
    const long before = FileSize(path);
    const int32_t ret = ledger.Compact();
    Expect(ret == SHUYUAN_ERR_IO, "resource_compact_fsync_rc", std::to_string(ret));
    Expect(FileSize(path) == before, "resource_compact_fsync_old_wal");
    Expect(!FileExists(path + ".compact"), "resource_compact_fsync_tmp_removed");
    ledger.CloseWal();

    ResourceLedger reopened(path);
    ResourceLease loaded;
    Expect(reopened.Get("T-R", "gpu-mem", loaded) && loaded.units == 3,
        "resource_compact_fsync_reopen");
}

void TestResourceCompactRename(const std::string& path)
{
    ResourceLedger ledger(path);
    ResourceLease out;
    Expect(ledger.Acquire("T-R", "gpu-mem", 3, out) == SHUYUAN_OK,
        "resource_compact_rename_seed");
    const long before = FileSize(path);
    const int32_t ret = ledger.Compact();
    Expect(ret == SHUYUAN_ERR_IO, "resource_compact_rename_rc", std::to_string(ret));
    Expect(FileSize(path) == before, "resource_compact_rename_old_wal");
    Expect(!FileExists(path + ".compact"), "resource_compact_rename_tmp_removed");
    ledger.CloseWal();

    ResourceLedger reopened(path);
    ResourceLease loaded;
    Expect(reopened.Get("T-R", "gpu-mem", loaded) && loaded.units == 3,
        "resource_compact_rename_reopen");
}

void TestResourceParentFsync(const std::string& path)
{
    ResourceLedger ledger(path);
    ResourceLease out;
    Expect(ledger.Acquire("T-R", "gpu-mem", 3, out) == SHUYUAN_OK,
        "resource_parent_fsync_seed");
    const int32_t ret = ledger.Compact();
    Expect(ret == SHUYUAN_ERR_IO, "resource_parent_fsync_rc", std::to_string(ret));
    Expect(!FileExists(path + ".compact"), "resource_parent_fsync_tmp_removed");
    Expect(FileSize(path) > 0, "resource_parent_fsync_new_wal_visible");
    ResourceLease after;
    Expect(ledger.Acquire("T-AFTER", "cpu-core", 2, after) == SHUYUAN_OK,
        "resource_parent_fsync_after_append");
    ledger.CloseWal();

    ResourceLedger reopened(path);
    ResourceLease loaded;
    Expect(reopened.Get("T-R", "gpu-mem", loaded) && loaded.units == 3,
        "resource_parent_fsync_reopen");
    Expect(reopened.Get("T-AFTER", "cpu-core", loaded) && loaded.units == 2,
        "resource_parent_fsync_after_reopen");
}

void TestResourceReleaseAllPersistFailure(const std::string& path, const std::string& fault,
    const std::string& prefix)
{
    ResourceLedger ledger(path);
    ResourceLease out;
    Expect(ledger.Acquire("T-REL", "gpu-mem", 3, out) == SHUYUAN_OK, prefix + "_seed_gpu");
    Expect(ledger.Acquire("T-REL", "cpu-core", 2, out) == SHUYUAN_OK, prefix + "_seed_cpu");
    Expect(ledger.OutstandingUnits("T-REL") == 5, prefix + "_before");

    SetFault(fault, path);
    std::string receipt;
    const int64_t ret = ledger.ReleaseAll("T-REL", receipt);
    Expect(ret == SHUYUAN_ERR_IO, prefix + "_rc", std::to_string(ret));
    Expect(receipt.empty(), prefix + "_receipt_empty");
    Expect(ledger.OutstandingUnits("T-REL") == 5, prefix + "_memory_rollback");
    ledger.CloseWal();

    ResourceLedger reopened(path);
    ResourceLease loaded;
    Expect(reopened.OutstandingUnits("T-REL") == 5, prefix + "_reopen_outstanding");
    Expect(reopened.Get("T-REL", "gpu-mem", loaded) && loaded.units == 3,
        prefix + "_reopen_gpu");
    Expect(reopened.Get("T-REL", "cpu-core", loaded) && loaded.units == 2,
        prefix + "_reopen_cpu");
}

void TestResourceReleaseAllPartial(const std::string& path)
{
    TestResourceReleaseAllPersistFailure(path, "append_partial", "resource_releaseall_partial");
}

void TestResourceReleaseAllFsync(const std::string& path)
{
    TestResourceReleaseAllPersistFailure(path, "append_fsync", "resource_releaseall_fsync");
}

int Run(const std::string& mode)
{
    const std::string dir = TempDir();
    const bool taskMode = mode.rfind("task_", 0) == 0;
    const std::string path = dir + (taskMode ? "/closure.wal" : "/resource.wal");
    SetFault(mode, path);

    if (mode == "task_append_partial") {
        TestTaskAppendPartial(path);
    } else if (mode == "task_append_fsync") {
        TestTaskAppendFsync(path);
    } else if (mode == "task_compact_fsync") {
        TestTaskCompactFsync(path);
    } else if (mode == "task_compact_rename") {
        TestTaskCompactRename(path);
    } else if (mode == "task_parent_fsync") {
        TestTaskParentFsync(path);
    } else if (mode == "resource_append_partial") {
        TestResourceAppendPartial(path);
    } else if (mode == "resource_append_fsync") {
        TestResourceAppendFsync(path);
    } else if (mode == "resource_compact_fsync") {
        TestResourceCompactFsync(path);
    } else if (mode == "resource_compact_rename") {
        TestResourceCompactRename(path);
    } else if (mode == "resource_parent_fsync") {
        TestResourceParentFsync(path);
    } else if (mode == "resource_releaseall_partial") {
        TestResourceReleaseAllPartial(path);
    } else if (mode == "resource_releaseall_fsync") {
        TestResourceReleaseAllFsync(path);
    } else {
        std::printf("[wal-fault-test] unknown mode: %s\n", mode.c_str());
        Cleanup(dir);
        return 2;
    }

    Cleanup(dir);
    std::printf("[wal-fault-test] mode=%s result=%s checks=%d failed=%d\n",
        mode.c_str(), g_failed == 0 ? "PASS" : "FAIL", g_total, g_failed);
    return g_failed == 0 ? 0 : 1;
}

} // namespace

int main(int argc, char** argv)
{
    if (argc != 2) {
        std::printf("usage: %s <mode>\n", argv[0]);
        return 2;
    }
    return Run(argv[1]);
}
