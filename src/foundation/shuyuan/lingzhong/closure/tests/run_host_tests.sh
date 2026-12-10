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
