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
#include <fstream>
#include <iterator>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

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

bool ReadFile(const std::string& path, std::string& content)
{
    std::ifstream input(path, std::ios::binary);
    if (!input.is_open()) {
        return false;
    }
    content.assign(std::istreambuf_iterator<char>(input), std::istreambuf_iterator<char>());
    return true;
}

bool CopyFile(const std::string& from, const std::string& to)
{
    std::string content;
    if (!ReadFile(from, content)) {
        return false;
    }
    std::ofstream output(to, std::ios::binary | std::ios::trunc);
    if (!output.is_open()) {
        return false;
    }
    output.write(content.data(), static_cast<std::streamsize>(content.size()));
    return output.good();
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
    std::remove((dir + "/closure.wal.archive.1").c_str());
    std::remove((dir + "/closure.wal.archive.2").c_str());
    std::remove((dir + "/closure.wal.recovered").c_str());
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

void TestTaskAttachCompactCrash(const std::string& path)
{
    // 回归：Attach 的 CREATED 追加恰好触发 4 MiB 自动压缩，随后 ADMITTED 追加失败。
    // 压缩快照必须已经包含新任务，否则重启后任务消失（Create 早已先入内存，Attach 曾漏掉）。
    const long kThreshold = 4L * 1024 * 1024;
    TaskLedger ledger(path);
    TaskRecord out;
    TaskEvidence seedEv;
    seedEv.resultSummary = std::string(100000, 'm');
    Expect(ledger.Create("T-MEASURE", "tester", out) == SHUYUAN_OK,
        "task_attach_compact_measure_create");
    const long afterMeasureCreate = FileSize(path);
    Expect(ledger.Transition("T-MEASURE", 1, TaskState::ADMITTED, seedEv, "seed", out) ==
        SHUYUAN_OK, "task_attach_compact_measure_transition");
    const long afterMeasureTransition = FileSize(path);
    const long transitionLine = afterMeasureTransition - afterMeasureCreate;
    const long overheadMeasure = transitionLine -
        2L * static_cast<long>(seedEv.resultSummary.size());
    Expect(overheadMeasure > 0, "task_attach_compact_measure_overhead");

    Expect(ledger.Create("T-FILL", "tester", out) == SHUYUAN_OK,
        "task_attach_compact_fill_create");
    const long afterFillCreate = FileSize(path);
    // T-MEASURE(9 字节) → T-FILL(6 字节)，taskId 十六进制编码少 6 字节。
    const long overheadFill = overheadMeasure - 2L * (9 - 6);
    long targetPre = kThreshold - 60;
    if (((targetPre - afterFillCreate - overheadFill) % 2) != 0) {
        --targetPre;
    }
    const long fillSummaryBytes = (targetPre - afterFillCreate - overheadFill) / 2;
    Expect(fillSummaryBytes > 0, "task_attach_compact_fill_space");
    TaskEvidence fillEv;
    fillEv.resultSummary = std::string(static_cast<size_t>(fillSummaryBytes), 'f');
    Expect(ledger.Transition("T-FILL", 1, TaskState::ADMITTED, fillEv, "seed", out) ==
        SHUYUAN_OK, "task_attach_compact_fill_transition");
    const long preAttach = FileSize(path);
    Expect(preAttach == targetPre && preAttach < kThreshold &&
        preAttach >= kThreshold - 100, "task_attach_compact_pre_threshold",
        "pre=" + std::to_string(preAttach));

    // 只在 Attach 期间开启故障：第 1 次目标 WAL fsync（CREATED）放行并触发压缩，
    // 第 2 次（ADMITTED）失败，模拟状态转换提交中断。
    SetFault("fsync_after_one", path);
    const int32_t ret = ledger.Attach("T-ATTACH-CRASH", "tester", out);
    SetFault("disabled", path);
    Expect(ret == SHUYUAN_ERR_IO, "task_attach_compact_rc", std::to_string(ret));
    // CREATED 记录已经成功 fsync，内存必须保留它，否则内存与 WAL 分叉；
    // 此时重试 Attach 会再追加一条 CREATED v1，重放时因版本不单调而整库损坏。
    TaskRecord live;
    const int32_t liveRet = ledger.Get("T-ATTACH-CRASH", live);
    Expect(liveRet == SHUYUAN_OK && live.state == TaskState::CREATED && live.version == 1,
        "task_attach_compact_created_kept_live", "ret=" + std::to_string(liveRet));
    const int32_t retryRet = ledger.Attach("T-ATTACH-CRASH", "tester", out);
    Expect(retryRet == SHUYUAN_OK && out.state == TaskState::ADMITTED && out.version == 2,
        "task_attach_compact_retry_admitted", "ret=" + std::to_string(retryRet));
    ledger.CloseWal();

    TaskLedger reopened(path);
    TaskRecord loaded;
    const int32_t getRet = reopened.Get("T-ATTACH-CRASH", loaded);
    Expect(getRet == SHUYUAN_OK, "task_attach_compact_created_preserved",
        "ret=" + std::to_string(getRet));
    Expect(loaded.state == TaskState::ADMITTED && loaded.version == 2,
        "task_attach_compact_created_state");
}

void TestTaskAttachRetry(const std::string& path)
{
    // 非压缩路径：CREATED 已成功 fsync、ADMITTED 第二次 fsync 失败后，
    // 重试 Attach 必须从内存里的 CREATED 继续，不能再次追加 CREATED v1。
    TaskLedger ledger(path);
    TaskRecord out;
    const int32_t ret = ledger.Attach("T-ATTACH-RETRY", "tester", out);
    SetFault("disabled", path);
    Expect(ret == SHUYUAN_ERR_IO, "task_attach_retry_commit_rc", std::to_string(ret));
    TaskRecord live;
    Expect(ledger.Get("T-ATTACH-RETRY", live) == SHUYUAN_OK &&
        live.state == TaskState::CREATED && live.version == 1,
        "task_attach_retry_created_kept_live");
    const int32_t retry = ledger.Attach("T-ATTACH-RETRY", "tester", out);
    Expect(retry == SHUYUAN_OK && out.state == TaskState::ADMITTED && out.version == 2,
        "task_attach_retry_admitted", "ret=" + std::to_string(retry));
    ledger.CloseWal();

    TaskLedger reopened(path);
    TaskRecord loaded;
    const int32_t getRet = reopened.Get("T-ATTACH-RETRY", loaded);
    Expect(getRet == SHUYUAN_OK && loaded.state == TaskState::ADMITTED &&
        loaded.version == 2, "task_attach_retry_wal_replay", "ret=" + std::to_string(getRet));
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
    Expect(ledger.Transition("T-COMPACT", 1, TaskState::ADMITTED, TaskEvidence{}, "", out) ==
        SHUYUAN_OK, "task_parent_fsync_transition");
    std::string beforeContent;
    Expect(ReadFile(path, beforeContent), "task_parent_fsync_before_content");
    const int32_t ret = ledger.Compact();
    Expect(ret == SHUYUAN_ERR_IO, "task_parent_fsync_rc", std::to_string(ret));
    Expect(!FileExists(path + ".compact"), "task_parent_fsync_tmp_removed");
    Expect(FileSize(path) > 0, "task_parent_fsync_new_wal_visible");
    std::string afterContent;
    Expect(ReadFile(path, afterContent) && afterContent != beforeContent,
        "task_parent_fsync_new_snapshot");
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

void TestTaskArchive(const std::string& path)
{
    TaskLedger ledger(path);
    TaskRecord out;
    Expect(ledger.Create("T-A", "tester", out) == SHUYUAN_OK, "task_archive_seed");
    Expect(ledger.Transition("T-A", 1, TaskState::ADMITTED, TaskEvidence{}, "", out) ==
        SHUYUAN_OK, "task_archive_transition");
    const long before = FileSize(path);
    std::string beforeContent;
    Expect(ReadFile(path, beforeContent), "task_archive_before_content");
    Expect(ledger.Compact() == SHUYUAN_OK, "task_archive_compact");

    std::vector<std::string> archives;
    Expect(ledger.ListArchives(archives) == 1, "task_archive_count");
    Expect(!archives.empty() && archives[0] == path + ".archive.1", "task_archive_path");
    Expect(FileSize(archives[0]) == before, "task_archive_size");
    std::string archive;
    Expect(ReadFile(archives[0], archive), "task_archive_read");
    Expect(archive == beforeContent, "task_archive_exact_copy");
    Expect(FileSize(path) < before, "task_archive_main_shrunk");
    ledger.CloseWal();

    TaskLedger reopened(path);
    Expect(reopened.Get("T-A", out) == SHUYUAN_OK && out.state == TaskState::ADMITTED,
        "task_archive_reopen");
}

void TestTaskArchiveRotation(const std::string& path)
{
    TaskLedger ledger(path);
    TaskRecord out;
    Expect(ledger.Create("T-R", "tester", out) == SHUYUAN_OK, "task_archive_rotation_seed");
    Expect(ledger.Compact() == SHUYUAN_OK, "task_archive_rotation_first");

    Expect(ledger.Transition("T-R", 1, TaskState::ADMITTED, TaskEvidence{}, "", out) ==
        SHUYUAN_OK, "task_archive_rotation_v2");
    Expect(ledger.Compact() == SHUYUAN_OK, "task_archive_rotation_second");

    std::vector<std::string> archives;
    Expect(ledger.ListArchives(archives) == 2, "task_archive_rotation_two");
    std::string secondArchive;
    Expect(!archives.empty() && ReadFile(archives[0], secondArchive),
        "task_archive_rotation_read_second");

    Expect(ledger.Transition("T-R", 2, TaskState::PLANNING, TaskEvidence{}, "", out) ==
        SHUYUAN_OK, "task_archive_rotation_v3");
    Expect(ledger.Compact() == SHUYUAN_OK, "task_archive_rotation_third");
    Expect(ledger.ListArchives(archives) == 2, "task_archive_rotation_bounded");
    Expect(!FileExists(path + ".archive.3"), "task_archive_rotation_no_third");
    std::string oldest;
    Expect(archives.size() == 2 && ReadFile(archives[1], oldest),
        "task_archive_rotation_read_oldest");
    Expect(oldest == secondArchive, "task_archive_rotation_shifted");

    ledger.CloseWal();
    TaskLedger reopened(path);
    Expect(reopened.Get("T-R", out) == SHUYUAN_OK && out.state == TaskState::PLANNING,
        "task_archive_rotation_reopen");
}

void TestTaskArchiveCopyFault(const std::string& path)
{
    TaskLedger ledger(path);
    TaskRecord out;
    Expect(ledger.Create("T-A", "tester", out) == SHUYUAN_OK, "task_archive_copy_seed");
    Expect(ledger.Transition("T-A", 1, TaskState::ADMITTED, TaskEvidence{}, "", out) ==
        SHUYUAN_OK, "task_archive_copy_transition");
    const long before = FileSize(path);
    const int32_t ret = ledger.Compact();
    Expect(ret == SHUYUAN_ERR_IO, "task_archive_copy_rc", std::to_string(ret));
    Expect(FileSize(path) == before, "task_archive_copy_old_wal");
    Expect(!FileExists(path + ".archive.1"), "task_archive_copy_no_archive");
    Expect(!FileExists(path + ".compact"), "task_archive_copy_no_tmp");
    ledger.CloseWal();

    TaskLedger reopened(path);
    Expect(reopened.Get("T-A", out) == SHUYUAN_OK && out.state == TaskState::ADMITTED,
        "task_archive_copy_reopen");
}

void TestTaskArchiveRestore(const std::string& path)
{
    TaskLedger ledger(path);
    TaskRecord out;
    Expect(ledger.Create("T-A", "tester", out) == SHUYUAN_OK, "task_archive_restore_seed_a");
    Expect(ledger.Transition("T-A", 1, TaskState::ADMITTED, TaskEvidence{}, "", out) ==
        SHUYUAN_OK, "task_archive_restore_transition_a");
    Expect(ledger.Create("T-B", "tester", out) == SHUYUAN_OK, "task_archive_restore_seed_b");
    Expect(ledger.Compact() == SHUYUAN_OK, "task_archive_restore_compact");

    std::vector<TaskRecord> archived;
    Expect(ledger.ReadArchive(1, archived) == SHUYUAN_OK, "task_archive_restore_read");
    Expect(archived.size() == 2, "task_archive_restore_count");
    const TaskRecord* restoredA = nullptr;
    const TaskRecord* restoredB = nullptr;
    for (const auto& record : archived) {
        if (record.taskId == "T-A") {
            restoredA = &record;
        } else if (record.taskId == "T-B") {
            restoredB = &record;
        }
    }
    Expect(restoredA != nullptr && restoredA->state == TaskState::ADMITTED &&
        restoredA->version == 2, "task_archive_restore_a");
    Expect(restoredB != nullptr && restoredB->state == TaskState::CREATED &&
        restoredB->version == 1, "task_archive_restore_b");
    Expect(ledger.ReadArchive(2, archived) == SHUYUAN_ERR_NOT_FOUND,
        "task_archive_restore_missing");
    Expect(ledger.ReadArchive(3, archived) == SHUYUAN_ERR_INVALID_PARAM,
        "task_archive_restore_bad_generation");

    const std::string recovery = path + ".recovered";
    Expect(CopyFile(path + ".archive.1", recovery), "task_archive_restore_copy");
    TaskLedger recovered(recovery);
    Expect(recovered.Size() == 2, "task_archive_restore_reopen_count");
    Expect(recovered.Get("T-A", out) == SHUYUAN_OK && out.state == TaskState::ADMITTED &&
        out.version == 2, "task_archive_restore_reopen_a");
    Expect(recovered.Get("T-B", out) == SHUYUAN_OK && out.state == TaskState::CREATED &&
        out.version == 1, "task_archive_restore_reopen_b");

    {
        std::ofstream corrupt(path + ".archive.1", std::ios::app);
        corrupt << "BAD\n";
        Expect(corrupt.good(), "task_archive_restore_corrupt_write");
    }
    Expect(ledger.ReadArchive(1, archived) == SHUYUAN_ERR_IO,
        "task_archive_restore_corrupt_rejected");
}

void TestTaskArchiveRestoreFile(const std::string& path)
{
    TaskLedger ledger(path);
    TaskRecord out;
    Expect(ledger.Create("T-A", "tester", out) == SHUYUAN_OK,
        "task_archive_restore_file_seed_a");
    Expect(ledger.Transition("T-A", 1, TaskState::ADMITTED, TaskEvidence{}, "", out) ==
        SHUYUAN_OK, "task_archive_restore_file_transition_a");
    Expect(ledger.Create("T-B", "tester", out) == SHUYUAN_OK,
        "task_archive_restore_file_seed_b");
    Expect(ledger.Compact() == SHUYUAN_OK, "task_archive_restore_file_compact");
    ledger.CloseWal();

    {
        std::ofstream corrupt(path, std::ios::binary | std::ios::trunc);
        corrupt << "BAD\n";
        Expect(corrupt.good(), "task_archive_restore_file_corrupt_main_write");
    }
    std::string backup;
    size_t restored = 0;
    Expect(TaskLedger::RestoreWalFile(path, 1, backup, restored) == SHUYUAN_OK,
        "task_archive_restore_file_apply");
    Expect(!backup.empty() && FileExists(backup), "task_archive_restore_file_backup");
    Expect(restored == 2, "task_archive_restore_file_count");
    Expect(FileSize(path) == FileSize(path + ".archive.1"),
        "task_archive_restore_file_size");
    std::string backupContent;
    Expect(ReadFile(backup, backupContent) && backupContent == "BAD\n",
        "task_archive_restore_file_backup_content");
    const std::string goodBackup = backup;

    TaskLedger recovered(path);
    Expect(recovered.Size() == 2, "task_archive_restore_file_reopen_count");
    Expect(recovered.Get("T-A", out) == SHUYUAN_OK && out.state == TaskState::ADMITTED &&
        out.version == 2, "task_archive_restore_file_reopen_a");
    Expect(recovered.Get("T-B", out) == SHUYUAN_OK && out.state == TaskState::CREATED &&
        out.version == 1, "task_archive_restore_file_reopen_b");
    recovered.CloseWal();

    const long before = FileSize(path);
    std::string noBackup;
    size_t noCount = 0;
    Expect(TaskLedger::RestoreWalFile(path, 2, noBackup, noCount) ==
        SHUYUAN_ERR_NOT_FOUND, "task_archive_restore_file_missing");
    Expect(FileSize(path) == before && noBackup.empty() && noCount == 0,
        "task_archive_restore_file_missing_unchanged");

    std::remove(path.c_str());
    std::string missingBackup;
    size_t missingCount = 0;
    Expect(TaskLedger::RestoreWalFile(path, 1, missingBackup, missingCount) == SHUYUAN_OK,
        "task_archive_restore_file_missing_main");
    Expect(missingBackup.empty() && missingCount == 2,
        "task_archive_restore_file_missing_main_meta");

    {
        std::ofstream corrupt(path + ".archive.1", std::ios::app);
        corrupt << "BAD\n";
        Expect(corrupt.good(), "task_archive_restore_file_corrupt_archive_write");
    }
    const long beforeBad = FileSize(path);
    Expect(TaskLedger::RestoreWalFile(path, 1, backup, restored) == SHUYUAN_ERR_IO,
        "task_archive_restore_file_bad_archive");
    Expect(FileSize(path) == beforeBad && backup.empty() && restored == 0,
        "task_archive_restore_file_bad_archive_unchanged");

    std::remove(goodBackup.c_str());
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
    } else if (mode == "task_attach_compact_crash") {
        TestTaskAttachCompactCrash(path);
    } else if (mode == "task_attach_retry_fsync_after_one") {
        TestTaskAttachRetry(path);
    } else if (mode == "task_compact_fsync") {
        TestTaskCompactFsync(path);
    } else if (mode == "task_compact_rename") {
        TestTaskCompactRename(path);
    } else if (mode == "task_parent_fsync") {
        TestTaskParentFsync(path);
    } else if (mode == "task_archive") {
        TestTaskArchive(path);
    } else if (mode == "task_archive_rotation") {
        TestTaskArchiveRotation(path);
    } else if (mode == "task_archive_copy") {
        TestTaskArchiveCopyFault(path);
    } else if (mode == "task_archive_restore") {
        TestTaskArchiveRestore(path);
    } else if (mode == "task_archive_restore_file") {
        TestTaskArchiveRestoreFile(path);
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
