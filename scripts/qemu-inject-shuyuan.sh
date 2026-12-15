#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 把本轮构建产物注入 QEMU system 镜像，产出可启动的验收镜像。
#
# 为什么要有这个脚本：`debugfs -R "write <src> <dst>"` 的源路径一旦含空格，
# 参数会在空格处被截断、**静默失败**（不报错、不写入），事后只能靠“设备上跑出
# 旧行为”才发现。本脚本一律先把产物复制到无空格临时目录，写完再用 `stat` 逐个
# 回读大小做断言，绝不相信“命令返回 0 就当写进去了”。
#
# 用法：scripts/qemu-inject-shuyuan.sh <base-system.img> <out-system.img> [build-dir]

set -euo pipefail

BASE_IMG="${1:?usage: qemu-inject-shuyuan.sh <base-system.img> <out-system.img> [build-dir]}"
OUT_IMG="${2:?usage: qemu-inject-shuyuan.sh <base-system.img> <out-system.img> [build-dir]}"
BUILD_DIR="${3:-/root/oh/out/qemu-x86_64-linux}"

STAGE_DIR="$(mktemp -d /tmp/sy_inject.XXXXXX)"   # 无空格，专治 debugfs 截断
trap 'rm -rf "${STAGE_DIR}"' EXIT

# 源文件 -> 镜像内路径 -> 八进制权限
ARTIFACTS=(
    "${BUILD_DIR}/shuyuan/lingtai/liblingtai_service.z.so|/system/lib64/liblingtai_service.z.so|0100644"
    "${BUILD_DIR}/shuyuan/lingtai/liblingtai_interfaces.z.so|/system/lib64/liblingtai_interfaces.z.so|0100755"
    "${BUILD_DIR}/shuyuan/heming/libheming_service.z.so|/system/lib64/libheming_service.z.so|0100644"
    "${BUILD_DIR}/shuyuan/heming/libheming_interfaces.z.so|/system/lib64/libheming_interfaces.z.so|0100755"
    "${BUILD_DIR}/shuyuan/jingzhi/libjingzhi_service.z.so|/system/lib64/libjingzhi_service.z.so|0100644"
    "${BUILD_DIR}/shuyuan/jingzhi/libjingzhi_interfaces.z.so|/system/lib64/libjingzhi_interfaces.z.so|0100755"
    # CR-025：令终库此前不在注入清单里，设备一直跑基版里的旧服务；
    # 只改源码不换库，任何入参上界都不会生效。服务与接口库必须一起进镜像。
    "${BUILD_DIR}/shuyuan/lingzhong/liblingzhong_service.z.so|/system/lib64/liblingzhong_service.z.so|0100644"
    "${BUILD_DIR}/shuyuan/lingzhong/liblingzhong_interfaces.z.so|/system/lib64/liblingzhong_interfaces.z.so|0100755"
    "${BUILD_DIR}/shuyuan/shuyuan_status/shuyuan_status|/system/bin/shuyuan_status|0100755"
    "${BUILD_DIR}/shuyuan/shuyuan_status/shuyuan_baigong|/system/bin/shuyuan_baigong|0100755"
    "${BUILD_DIR}/shuyuan/shuyuan_demo_client/shuyuan_closure_typed_client|/system/bin/shuyuan_closure_typed_client|0100755"
    # 旧闭环客户端：设备内由 shuyuan_closure_delay.sh 以 exec /system/bin/shuyuan_closure_client 起。
    # 之前漏了这一项，镜像里跑的一直是基版 2026-12-10 的旧二进制，源码改了也看不到效果。
    "${BUILD_DIR}/shuyuan/shuyuan_demo_client/shuyuan_closure_client|/system/bin/shuyuan_closure_client|0100755"
    # CR-023：demo 客户端也要进镜像。它是「受害者任务」的属主，guard 的等待与自报
    # 标记都来自它；此前只在基版里冻结了一份，源码改了设备看不到效果。
    "${BUILD_DIR}/shuyuan/shuyuan_demo_client/shuyuan_demo_client|/system/bin/shuyuan_demo_client|0100755"
    # CR-024：令终以 root 运行。uid 写在 init cfg 里，只换二进制不会改身份，
    # 必须把 cfg 一起注入；否则镜像里仍是 uid system，收口通知会被灵台新策略拒绝。
    "${BUILD_DIR}/obj/foundation/shuyuan/lingzhong/services/etc/init/lingzhong_service.cfg|/system/etc/init/lingzhong_service.cfg|0100644"
)

cp "${BASE_IMG}" "${OUT_IMG}"

idx=0
for item in "${ARTIFACTS[@]}"; do
    src="${item%%|*}"
    rest="${item#*|}"
    dst="${rest%%|*}"
    mode="${rest##*|}"
    idx=$((idx + 1))

    if [[ ! -f "${src}" ]]; then
        echo "FAIL: missing artifact ${src}" >&2
        exit 1
    fi
    staged="${STAGE_DIR}/a${idx}"
    cp "${src}" "${staged}"
    want_size="$(stat -c %s "${staged}")"

    debugfs -w -R "rm ${dst}" "${OUT_IMG}" >/dev/null 2>&1 || true
    if ! debugfs -w -R "write ${staged} ${dst}" "${OUT_IMG}" >/dev/null 2>&1; then
        echo "FAIL: debugfs write ${dst}" >&2
        exit 1
    fi
    debugfs -w -R "set_inode_field ${dst} mode ${mode}" "${OUT_IMG}" >/dev/null 2>&1 || true

    # 回读断言：把镜像里的文件 dump 出来逐字节比对，不信“命令返回 0 就算写进去了”。
    back="${STAGE_DIR}/back${idx}"
    if ! debugfs -R "dump ${dst} ${back}" "${OUT_IMG}" >/dev/null 2>&1; then
        echo "FAIL: debugfs dump ${dst}" >&2
        exit 1
    fi
    if ! cmp -s "${staged}" "${back}"; then
        echo "FAIL: content mismatch ${dst} (want ${want_size} B)" >&2
        exit 1
    fi
    echo "inject OK ${dst} ${want_size} B mode=${mode}"
done

e2fsck -fy "${OUT_IMG}" >/dev/null 2>&1 || true

echo "injected system image: ${OUT_IMG}"
ls -l "${OUT_IMG}"
sha256sum "${OUT_IMG}"