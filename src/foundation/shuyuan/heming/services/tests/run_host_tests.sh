#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build

g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    tests/collab_table_test.cpp \
    -o build/collab_table_test

./build/collab_table_test