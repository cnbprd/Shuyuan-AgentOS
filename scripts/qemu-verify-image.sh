#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 校验“最终镜像里跑的确实是本轮构建产物”。
#
# 为什么需要：`qemu-inject-shuyuan.sh` 的校验发生在写入时（写完 dump 回读比对），
# 它证明“脚本写进去的是这个文件”，不证明“最终交给 QEMU 的那份镜像里还是它”。
# 中间任何一次重复注入、覆盖、拿错 base，都会让写入时的校验失效。
# 本脚本只做一件事：把镜像里的产物 dump 出来，与构建目录逐字节比对。
#
# 用法：scripts/qemu-verify-image.sh <system.img> [build-dir]

set -euo pipefail

IMG="${1:?usage: qemu-verify-image.sh <system.img> [build-dir]}"
BUILD_DIR="${2:-/root/oh/out/qemu-x86_64-linux}"

TMP_DIR="$(mktemp -d /tmp/sy_verify.XXXXXX)"
trap 'rm -rf "${TMP_DIR}"' EXIT

fail=0
ok=0

check() {
    local image_path="$1"
    local built="$2"
    local name
    name="$(basename "${image_path}")"

    if [[ ! -f "${built}" ]]; then
        echo "MISSING ${image_path} build artifact ${built}" >&2
        fail=1
        return
    fi

    debugfs -R "dump ${image_path} ${TMP_DIR}/${name}" "${IMG}" >/dev/null 2>&1 || true
    if [[ ! -f "${TMP_DIR}/${name}" ]]; then
        echo "MISSING ${image_path} in image" >&2
        fail=1
        return
    fi

    local img_hash build_hash
    img_hash="$(sha256sum "${TMP_DIR}/${name}" | cut -d' ' -f1)"
    build_hash="$(sha256sum "${built}" | cut -d' ' -f1)"
    if [[ "${img_hash}" == "${build_hash}" ]]; then
        echo "match ${image_path} ${img_hash}"
        ok=$((ok + 1))
    else
        echo "MISMATCH ${image_path} image=${img_hash} build=${build_hash}" >&2
        fail=1
    fi
}

check /system/lib64/liblingtai_service.z.so     "${BUILD_DIR}/shuyuan/lingtai/liblingtai_service.z.so"
check /system/lib64/liblingtai_interfaces.z.so  "${BUILD_DIR}/shuyuan/lingtai/liblingtai_interfaces.z.so"
check /system/lib64/libheming_service.z.so      "${BUILD_DIR}/shuyuan/heming/libheming_service.z.so"
check /system/lib64/libheming_interfaces.z.so   "${BUILD_DIR}/shuyuan/heming/libheming_interfaces.z.so"
check /system/lib64/libjingzhi_service.z.so     "${BUILD_DIR}/shuyuan/jingzhi/libjingzhi_service.z.so"
check /system/lib64/libjingzhi_interfaces.z.so  "${BUILD_DIR}/shuyuan/jingzhi/libjingzhi_interfaces.z.so"
check /system/lib64/liblingzhong_service.z.so   "${BUILD_DIR}/shuyuan/lingzhong/liblingzhong_service.z.so"
check /system/lib64/liblingzhong_interfaces.z.so "${BUILD_DIR}/shuyuan/lingzhong/liblingzhong_interfaces.z.so"
check /system/bin/shuyuan_status                "${BUILD_DIR}/shuyuan/shuyuan_status/shuyuan_status"
check /system/bin/shuyuan_baigong               "${BUILD_DIR}/shuyuan/shuyuan_status/shuyuan_baigong"
check /system/bin/shuyuan_closure_typed_client  "${BUILD_DIR}/shuyuan/shuyuan_demo_client/shuyuan_closure_typed_client"
check /system/bin/shuyuan_closure_client        "${BUILD_DIR}/shuyuan/shuyuan_demo_client/shuyuan_closure_client"
check /system/bin/shuyuan_demo_client           "${BUILD_DIR}/shuyuan/shuyuan_demo_client/shuyuan_demo_client"
check /system/etc/init/lingzhong_service.cfg    "${BUILD_DIR}/obj/foundation/shuyuan/lingzhong/services/etc/init/lingzhong_service.cfg"

if [[ "${fail}" -ne 0 ]]; then
    echo "image verification FAILED" >&2
    exit 1
fi

total="$(grep -c '^check ' "$0")"
echo "image verification OK (${ok}/${total} match)"