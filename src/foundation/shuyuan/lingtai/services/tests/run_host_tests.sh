#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build

g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    tests/task_capacity_test.cpp \
    -o build/task_capacity_test

g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    tests/status_policy_test.cpp \
    -o build/status_policy_test

g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    tests/read_policy_test.cpp \
    -o build/read_policy_test

./build/task_capacity_test
./build/status_policy_test
./build/read_policy_test