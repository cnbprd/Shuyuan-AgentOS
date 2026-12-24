/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * sy-reboot.c - 营室完成页「立即重启」用极小工具（freestanding）
 * 底座 ramdisk 的 toybox 只带了 poweroff 符号链接，没有可用的 reboot；
 * 这里直接调用 LoongArch Linux reboot(2) 系统调用（asm-generic 编号 142）。
 * 仅由 init.sh 在用户点击完成页按钮后调用，图形前端不持有该权限。
 */
typedef unsigned long u64;
typedef unsigned int u32;

#define SYS_reboot 142
#define LINUX_REBOOT_MAGIC1 0xfee1deadUL
#define LINUX_REBOOT_MAGIC2 672274793UL /* 0x28121969 */
#define LINUX_REBOOT_CMD_RESTART 0x1234567UL
#define LINUX_REBOOT_CMD_POWER_OFF 0x4321fedcUL

static long sys_reboot_call(u64 magic1, u64 magic2, u64 cmd, void *arg)
{
    register long a0 __asm__("$a0") = (long)magic1;
    register long a1 __asm__("$a1") = (long)magic2;
    register long a2 __asm__("$a2") = (long)cmd;
    register long a3 __asm__("$a3") = (long)arg;
    register long a7 __asm__("$a7") = SYS_reboot;
    __asm__ volatile("syscall 0"
                     : "+r"(a0)
                     : "r"(a1), "r"(a2), "r"(a3), "r"(a7)
                     : "$t0", "$t1", "$t2", "$t3", "$t4", "$t5", "$t6", "$t7", "$t8", "memory");
    return a0;
}

void _start(void)
{
    /* 默认重启；第一个参数严格为 "poweroff" 时关机。 */
    const char *arg = 0;
    /* LoongArch Linux 进程初始栈：argc at 0, argv[0] at 1. */
    long *sp;
    __asm__ volatile("move %0, $sp" : "=r"(sp));
    if (sp && sp[0] >= 1 && sp[1]) arg = (const char *)sp[1];
    if (arg && arg[0] == 'p' && arg[1] == 'o' && arg[2] == 'w') {
        sys_reboot_call(LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2, LINUX_REBOOT_CMD_POWER_OFF, 0);
    } else {
        sys_reboot_call(LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2, LINUX_REBOOT_CMD_RESTART, 0);
    }
    /* 失败则返回退出码 1，由 init.sh 兜底 poweroff。 */
    register long a0 __asm__("$a0") = 1; /* exit_group(status=1) */
    register long a7 __asm__("$a7") = 94;
    __asm__ volatile("syscall 0" : "+r"(a0) : "r"(a7) : "memory");
    for (;;) {}
}