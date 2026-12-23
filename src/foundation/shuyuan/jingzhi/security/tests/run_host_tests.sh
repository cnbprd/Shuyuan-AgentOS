#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

cd "$(dirname "$0")/.."
mkdir -p build

g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    src/shuyuan_security.cpp \
    src/shuyuan_security_bridge.cpp \
    tests/security_core_test.cpp \
    -o build/security_core_test

./build/security_core_test

g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    tests/admin_plane_policy_test.cpp \
    -o build/admin_plane_policy_test

./build/admin_plane_policy_test

g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    tests/system_guard_policy_test.cpp \
    -o build/system_guard_policy_test

./build/system_guard_policy_test

g++ -std=c++17 -Wall -Wextra -Werror \
    -Iinclude \
    -I../../skill_gateway/include \
    tests/pep_contract_test.cpp \
    -o build/pep_contract_test

./build/pep_contract_test

bash scripts/pep_policy_store_skeleton.sh self-test
