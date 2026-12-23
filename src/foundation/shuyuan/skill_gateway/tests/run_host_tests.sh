#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build

g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    tests/skill_gateway_policy_test.cpp \
    -o build/skill_gateway_policy_test

./build/skill_gateway_policy_test