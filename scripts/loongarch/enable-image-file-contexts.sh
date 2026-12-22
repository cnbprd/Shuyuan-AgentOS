#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 给 QEMU 镜像配置补 --file_context，让构建期就把 security.selinux 标签写进镜像。
#
# 根因：device/qemu/<board>/linux/images/{system,vendor}_image_conf.txt 只传了
#       --fs_type 与 --dac_config，没有 --file_context；mkextimage.py 仅在收到该参数
#       时才给 e2fsdroid 加 -S，于是镜像里系统文件全是 unlabeled。
#       同目录的 updater_image_conf.txt 本来就带这一行，可直接对照。
#
# 用法：bash enable-image-file-contexts.sh [OHOS_ROOT]
#       默认改 device/qemu/loongarch64_virt/linux/images 下的 system / vendor 两份配置
set -euo pipefail

ROOT="${1:-/root/oh}"
CONF_DIR="$ROOT/device/qemu/loongarch64_virt/linux/images"
LINE='--file_context obj/base/security/selinux_adapter/file_contexts.bin'
LINE_RE='^[[:space:]]*--file_context[[:space:]]+obj/base/security/selinux_adapter/file_contexts\.bin([[:space:]]|$)'

if [ ! -d "$CONF_DIR" ]; then
  echo "error: 找不到镜像配置目录 $CONF_DIR" >&2
  exit 1
fi

# 两份配置缺任一份时 check-image-selinux.sh 必然失败，先预检，避免改了一份再 skip 另一份还报成功。
for name in system vendor; do
  conf="$CONF_DIR/${name}_image_conf.txt"
  if [ ! -f "$conf" ]; then
    echo "error: 缺少镜像配置 $conf；未修改任何文件" >&2
    exit 1
  fi
done

changed=0
for name in system vendor; do
  conf="$CONF_DIR/${name}_image_conf.txt"
  if grep -Eq "$LINE_RE" "$conf"; then
    echo "ok: ${name}_image_conf.txt 已带正确的 --file_context"
    continue
  fi
  backup="$conf.before-filctx"
  if [ ! -e "$backup" ]; then
    cp -a "$conf" "$backup"
  fi
  # 配置文件末尾没有换行时先补换行，避免新参数粘在上一条参数尾部变成无效行。
  if [ -s "$conf" ] && [ "$(tail -c 1 "$conf" | wc -l)" -eq 0 ]; then
    printf '\n' >> "$conf"
  fi
  printf '%s\n' "$LINE" >> "$conf"
  echo "patched: ${name}_image_conf.txt（备份 $backup）"
  changed=$((changed + 1))
done

echo "changed=$changed"
echo "校验（只读）：bash scripts/loongarch/check-image-selinux.sh $ROOT"
echo "下一步：只重建镜像即可验证 ——"
echo "  ./build.sh --product-name <product> --no-prebuilt-sdk --load-test-config false \\"
echo "    --build-target build/ohos/images:system_image \\"
echo "    --build-target build/ohos/images:vendor_image \\"
echo "    --gn-args linux_kernel_version=\"linux-5.10\" [--gn-args selinux_adapter_enforce=true]"
