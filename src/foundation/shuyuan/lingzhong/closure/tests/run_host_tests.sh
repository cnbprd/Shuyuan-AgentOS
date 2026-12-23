#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build

g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    -I../../interfaces/innerkits/include \
    src/shuyuan_task_closure.cpp \
    src/shuyuan_resource_ledger.cpp \
    tests/task_closure_test.cpp \
    -o build/task_closure_test

./build/task_closure_test

# CR-025：令终入参上界（纯函数，不依赖账本实现）。
g++ -std=c++17 -Wall -Wextra -Werror \
    -I../services/include \
    tests/input_policy_test.cpp \
    -o build/input_policy_test

./build/input_policy_test

# CR-010 补洞：特权写属主判定（灵台 NOT_FOUND 时回查令终本地属主，IPC 错误 fail-closed）。
g++ -std=c++17 -Wall -Wextra -Werror \
    -I../services/include \
    tests/write_ownership_policy_test.cpp \
    -o build/write_ownership_policy_test

./build/write_ownership_policy_test

# CR-026：资源租约的单位数、条数与溢出上界（纯函数 + 账本）。
g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    -I../../interfaces/innerkits/include \
    src/shuyuan_resource_ledger.cpp \
    tests/resource_policy_test.cpp \
    -o build/resource_policy_test

./build/resource_policy_test

# 故障注入层只用于主机测试，不链接进生产库。
gcc -std=c11 -Wall -Wextra -Werror -fPIC -shared \
    tests/wal_fault_inject.c \
    -o build/libwal_fault.so

g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    -I../../interfaces/innerkits/include \
    src/shuyuan_task_closure.cpp \
    src/shuyuan_resource_ledger.cpp \
    tests/wal_fault_test.cpp \
    -o build/wal_fault_test

for mode in \
    task_append_partial task_append_fsync task_attach_compact_crash \
    task_attach_retry_fsync_after_one \
    task_compact_fsync task_compact_rename task_parent_fsync \
    task_archive task_archive_rotation task_archive_copy task_archive_restore task_archive_restore_file \
    resource_append_partial resource_append_fsync \
    resource_compact_fsync resource_compact_rename resource_parent_fsync \
    resource_releaseall_partial resource_releaseall_fsync
do
    echo "[wal-fault] ${mode}"
    SHUYUAN_FAULT_MODE="${mode}" \
        LD_PRELOAD="./build/libwal_fault.so" \
        ./build/wal_fault_test "${mode}"
done
