#!/usr/bin/env bash
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 用 linux-6.6 源码自带的 loongson3_defconfig，生成龙芯 3 系列板级 defconfig。
#
# 背景：6.6 的板级 HDF 补丁与 6.6 源码上下文一致；5.10 的补丁/配置已漂移。
# 6.6 config 仓缺 arch/loongarch/configs 目录，但内核源码自带 loongson3_defconfig
# （通用龙芯 3 系列配置，含 PCIe/NVMe/DRM 等真实硬件驱动）。
#
# 这不是占位：loongson3_defconfig 是龙芯内核自带的真实板级配置；但 3A6000
# 的 7A2000 外设是否全部覆盖，仍需真机或 HCS 静态核对。
#
# 用法：bash scripts/loongarch/make-6.6-board-defconfig.sh [OHOS_ROOT] [BOARD]
#   BOARD 默认 ls3a5000；生成 7a2000 时传 7a2000。
#   注意：7a2000 只是“机械候选”，公开仓库没有独立的 7a2000 内核配置；
#   它是否覆盖 7A2000 的显示/GPU/音频，必须用真机事实再裁。

set -euo pipefail

usage() {
    echo "用法：bash scripts/loongarch/make-6.6-board-defconfig.sh [OHOS_ROOT] [BOARD]" >&2
}

if [ "$#" -gt 2 ]; then
    usage
    echo "错误：参数过多（只接受 OHOS_ROOT 和 BOARD）。" >&2
    exit 2
fi
if [ "$#" -ge 1 ] && [ -z "$1" ]; then
    usage
    echo "错误：OHOS_ROOT 不能为空；不要依赖空参数回退默认路径。" >&2
    exit 2
fi
if [ "$#" -ge 2 ] && [ -z "$2" ]; then
    usage
    echo "错误：BOARD 不能为空；不要依赖空参数回退默认板型。" >&2
    exit 2
fi

ROOT="${1:-/root/oh}"
BOARD="${2:-ls3a5000}"

if ! [[ "$BOARD" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    echo "错误：BOARD 只能包含字母、数字、点、下划线和连字符，且不能以点/连字符开头：$BOARD" >&2
    exit 2
fi

if ! command -v python3 >/dev/null 2>&1; then
    echo "错误：缺少 python3，无法安全生成并原子替换 defconfig。" >&2
    exit 1
fi

python3 - "$ROOT" "$BOARD" <<'PY'
import os
import shutil
import stat
import sys
import tempfile

root, board = sys.argv[1], sys.argv[2]
src = os.path.join(root, "kernel/linux/linux-6.6/arch/loongarch/configs/loongson3_defconfig")
dst_dir = os.path.join(root, "kernel/linux/config/linux-6.6/arch/loongarch/configs")
dst = os.path.join(dst_dir, f"{board}_standard_defconfig")
backup = f"{dst}.before-{board}"
SYMS = (
    "CONFIG_DRM_LOONGSON",
    "CONFIG_FB_EFI",
    "CONFIG_BLK_DEV_NVME",
    "CONFIG_SATA_AHCI",
    "CONFIG_R8169",
    "CONFIG_SND_HDA_INTEL",
    "CONFIG_USB_XHCI_HCD",
)


def err(msg):
    sys.stderr.write(f"错误：{msg}\n")
    return 1


def emit(out, text):
    if isinstance(text, str):
        text = text.encode("utf-8", "surrogateescape")
    out.extend(text)
    out.append(10)


def main():
    # 先校验全部输入与目标/备份形态，任何失败都在改盘前返回。
    if os.path.islink(src):
        return err(f"loongson3_defconfig 是符号链接，拒绝读取：{src}")
    if not os.path.isfile(src):
        return err(f"loongson3_defconfig 不存在：{src}")
    try:
        with open(src, "rb") as f:
            src_bytes = f.read()
    except OSError as e:
        return err(f"读取 loongson3_defconfig 失败：{src}：{e}")
    if len(src_bytes) == 0:
        return err(f"loongson3_defconfig 为空，拒绝生成空板级配置：{src}")

    dst_dir_existed = os.path.lexists(dst_dir)
    if dst_dir_existed:
        if os.path.islink(dst_dir):
            return err(f"目标配置目录是符号链接，拒绝写入：{dst_dir}")
        if not os.path.isdir(dst_dir):
            return err(f"目标配置目录不是目录：{dst_dir}")

    dst_exists = False
    old_bytes = None
    old_mode = None
    if dst_dir_existed and os.path.lexists(dst):
        if os.path.islink(dst):
            return err(f"目标 defconfig 是符号链接，拒绝写穿：{dst}")
        if not os.path.isfile(dst):
            return err(f"目标 defconfig 不是普通文件：{dst}")
        dst_exists = True
        try:
            with open(dst, "rb") as f:
                old_bytes = f.read()
            old_mode = stat.S_IMODE(os.stat(dst, follow_symlinks=False).st_mode)
        except OSError as e:
            return err(f"读取现有 defconfig 失败：{dst}：{e}")
        if old_bytes != src_bytes and os.path.lexists(backup):
            if os.path.islink(backup):
                return err(f"备份路径是符号链接，拒绝写穿：{backup}")
            if not os.path.isfile(backup):
                return err(f"备份路径不是普通文件（拒绝目录等）：{backup}")

    if not dst_dir_existed:
        try:
            os.makedirs(dst_dir, exist_ok=True)
        except OSError as e:
            return err(f"创建目标配置目录失败：{dst_dir}：{e}")

    src_mode = stat.S_IMODE(os.stat(src, follow_symlinks=False).st_mode)
    same = dst_exists and old_bytes == src_bytes

    out = bytearray()
    if same:
        emit(out, f"已存在且与 loongson3_defconfig 一致：{dst}")
    else:
        action_mode = old_mode if dst_exists else src_mode
        tmp = None
        try:
            fd, tmp = tempfile.mkstemp(prefix=".shuyuan-defconfig-", dir=dst_dir)
            with os.fdopen(fd, "wb") as f:
                f.write(src_bytes)
                f.flush()
                os.fsync(f.fileno())
            os.chmod(tmp, action_mode)

            if dst_exists:
                # 缺失才创建备份（已有备份保留最初原件）；备份也先 staging 再换入。
                if not os.path.lexists(backup):
                    bfd, btmp = tempfile.mkstemp(prefix=".shuyuan-defconfig-bak-", dir=dst_dir)
                    os.close(bfd)
                    try:
                        shutil.copy2(dst, btmp)
                        os.replace(btmp, backup)
                    except Exception:
                        if os.path.lexists(btmp):
                            os.unlink(btmp)
                        raise
                emit(out, f"已备份旧文件：{backup}")
            os.replace(tmp, dst)
            tmp = None
            emit(out, f"已生成 6.6 板级 defconfig：{dst}")
        except OSError as e:
            if tmp is not None and os.path.lexists(tmp):
                try:
                    os.unlink(tmp)
                except OSError:
                    pass
            return err(f"写入板级 defconfig 失败：{dst}：{e}")
        finally:
            if tmp is not None and os.path.lexists(tmp):
                try:
                    os.unlink(tmp)
                except OSError:
                    pass

    emit(out, f"来源：{src}（龙芯 3 系列通用配置）")
    emit(out, "下一步：用 --gn-args 'linux_kernel_version=\"linux-6.6\"' 重新编译。")

    # 关键项自检：缺这些就不是可启动的龙芯 3 系列配置
    for sym in SYMS:
        prefix = (sym + "=").encode("ascii")
        matches = [ln for ln in src_bytes.split(b"\n") if ln.startswith(prefix)]
        if matches:
            for ln in matches:
                out.extend(b"  " + ln + b"\n")
        else:
            emit(out, f"  WARN: {sym} 未显式设置（可能是 =m 或被依赖选中）")

    if board == "7a2000":
        out.append(10)
        emit(out, "注意：这是 7a2000 的机械候选，不是厂商 7a2000 BSP 配置。")
        emit(out, "它只证明内核配置入口可走通；HDF/fstab/init 的板级缺口仍未解决。")

    sys.stdout.buffer.write(out)
    return 0


try:
    sys.exit(main())
except Exception as e:
    sys.stderr.write(f"错误：{e}\n")
    sys.exit(1)
PY