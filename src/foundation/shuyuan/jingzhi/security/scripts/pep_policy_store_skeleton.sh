#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 主机侧策略存储骨架：验证版本/generation/签名占位/只读目录。
# 边界说明：
# - 不是生产挂载器，不实现密码学签名链（P2 预留），不做 SELinux 域切换；
# - read-only 默认用 chmod a-w 主机模拟，只有 PEP_STORE_MOUNT=1 且 root 时才尝试 loopback bind mount；
# - 所有输出都明确标注 SIMULATED，禁止把它当成为真机强制点或已验证的信任根。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DEFAULT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)/build/pep_policy_store"
ROOT="${PEP_STORE_ROOT:-$DEFAULT_ROOT}"

die() {
    echo "[pep-store] FAIL: $*" >&2
    exit 1
}

require_arg() {
    local value="${1:-}"
    local name="$2"
    [ -n "$value" ] || die "missing $name"
}

sha256_of() {
    sha256sum "$1" | awk '{print $1}'
}

write_last_generation() {
    local generation="$1"
    local tmp="$ROOT/.last_generation.$$"
    printf '%s\n' "$generation" > "$tmp"
    mv "$tmp" "$ROOT/last_generation"
}

cmd_install() {
    local bundle=""
    local version=""
    local generation=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --bundle) bundle="${2:-}"; shift 2 ;;
            --version) version="${2:-}"; shift 2 ;;
            --generation) generation="${2:-}"; shift 2 ;;
            *) die "unknown install arg: $1" ;;
        esac
    done
    require_arg "$bundle" "--bundle"
    require_arg "$version" "--version"
    require_arg "$generation" "--generation"
    [ -d "$bundle" ] || die "bundle directory not found: $bundle"
    case "$generation" in
        ''|*[!0-9]*) die "generation must be a positive integer" ;;
    esac
    [ "$generation" -gt 0 ] || die "generation must be > 0"
    for file in manifest.json policy.bundle signature.bin; do
        [ -s "$bundle/$file" ] || die "missing or empty bundle file: $file"
    done

    mkdir -p "$ROOT/generations"
    local last=0
    if [ -f "$ROOT/last_generation" ]; then
        last="$(tr -d '[:space:]' < "$ROOT/last_generation")"
    fi
    if [ "$generation" -le "$last" ]; then
        die "generation rollback or duplicate rejected: requested=$generation last=$last"
    fi

    local dest="$ROOT/generations/$generation"
    [ ! -e "$dest" ] || die "generation directory already exists: $dest"
    local staging="$ROOT/.staging.$$"
    rm -rf "$staging"
    mkdir -p "$staging"
    cp "$bundle/manifest.json" "$staging/manifest.json"
    cp "$bundle/policy.bundle" "$staging/policy.bundle"
    cp "$bundle/signature.bin" "$staging/signature.bin"
    printf '%s  policy.bundle\n' "$(sha256_of "$staging/policy.bundle")" > "$staging/policy.bundle.sha256"
    printf 'version=%s\ngeneration=%s\nbundle_sha256=%s\nsignature_state=PENDING_P2_PLACEHOLDER\n' \
        "$version" "$generation" "$(sha256_of "$staging/policy.bundle")" > "$staging/metadata.txt"
    chmod a-w "$staging/manifest.json" "$staging/policy.bundle" "$staging/signature.bin" \
        "$staging/policy.bundle.sha256" "$staging/metadata.txt"
    chmod a-w "$staging"
    mv "$staging" "$dest"
    write_last_generation "$generation"

    local read_only="SIMULATED_CHMOD"
    if [ "${PEP_STORE_MOUNT:-0}" = "1" ]; then
        if [ "$(id -u)" != "0" ]; then
            die "PEP_STORE_MOUNT=1 requires root; refusing to claim a real read-only mount"
        fi
        mkdir -p "$ROOT/readonly_mount"
        mount --bind "$dest" "$ROOT/readonly_mount"
        mount -o remount,bind,ro "$ROOT/readonly_mount"
        read_only="ROOT_BIND_MOUNT_RO"
    fi
    echo "[pep-store] RESULT=PASS generation=$generation version=$version read_only=$read_only signature=PENDING_P2_PLACEHOLDER domain=SIMULATED_NOT_SELINUX"
}

cmd_verify() {
    [ -d "$ROOT/generations" ] || die "no generations directory under $ROOT"
    [ -f "$ROOT/last_generation" ] || die "missing last_generation"
    local last
    last="$(tr -d '[:space:]' < "$ROOT/last_generation")"
    local dest="$ROOT/generations/$last"
    [ -d "$dest" ] || die "last generation directory missing: $dest"
    local writable
    writable="$(find "$dest" -perm /222 -print -quit || true)"
    [ -z "$writable" ] || die "store is writable (read-only simulation broken): $writable"
    (cd "$dest" && sha256sum -c policy.bundle.sha256 >/dev/null) ||
        die "policy bundle digest mismatch in generation $last"
    [ -s "$dest/signature.bin" ] || die "signature placeholder missing"
    echo "[pep-store] RESULT=PASS verify generation=$last read_only=ok signature=PENDING_P2_PLACEHOLDER"
}

cmd_self_test() {
    local tmp
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/pep-store-selftest.XXXXXX")"
    trap "rm -rf '$tmp'" EXIT
    local bundle="$tmp/bundle"
    mkdir -p "$bundle"
    printf '{"version":"pep-v1","generation":1}\n' > "$bundle/manifest.json"
    printf 'policy-bundle-v1\n' > "$bundle/policy.bundle"
    printf 'placeholder-signature-pending-p2\n' > "$bundle/signature.bin"

    local env_root="$tmp/root"
    PEP_STORE_ROOT="$env_root" bash "$0" install --bundle "$bundle" --version pep-v1 --generation 1 >/dev/null
    PEP_STORE_ROOT="$env_root" bash "$0" verify >/dev/null
    if PEP_STORE_ROOT="$env_root" bash "$0" install --bundle "$bundle" --version pep-v1 --generation 1 >/dev/null 2>&1; then
        die "self-test: duplicate generation accepted"
    fi
    if PEP_STORE_ROOT="$env_root" bash "$0" install --bundle "$bundle" --version pep-v1 --generation 0 >/dev/null 2>&1; then
        die "self-test: generation 0 accepted"
    fi
    PEP_STORE_ROOT="$env_root" bash "$0" install --bundle "$bundle" --version pep-v2 --generation 2 >/dev/null
    if PEP_STORE_ROOT="$env_root" bash "$0" install --bundle "$bundle" --version pep-v1 --generation 1 >/dev/null 2>&1; then
        die "self-test: generation rollback accepted"
    fi
    PEP_STORE_ROOT="$env_root" bash "$0" verify >/dev/null
    # 非 root 时额外验证 chmod 只读确实拒绝写入；root 会绕过文件权限，跳过该断言。
    if [ "$(id -u)" != "0" ]; then
        if (echo x >> "$env_root/generations/2/policy.bundle") 2>/dev/null; then
            die "self-test: read-only bundle accepted a write"
        fi
    fi
    echo "[pep-store] SELFTEST=PASS generation_monotonic=ok read_only_simulation=ok signature=PENDING_P2_PLACEHOLDER"
}

main() {
    local cmd="${1:-}"
    shift || true
    case "$cmd" in
        install) cmd_install "$@" ;;
        verify) cmd_verify "$@" ;;
        self-test) cmd_self_test "$@" ;;
        *) die "usage: $0 {install --bundle DIR --version V --generation N|verify|self-test}" ;;
    esac
}

main "$@"