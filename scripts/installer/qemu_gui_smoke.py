#!/usr/bin/env python3
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
"""QEMU LoongArch graphical installer (营室) end-to-end smoke driver.

Stage 1 boots the installer USB with a blank NVMe target disk, a bochs-display
framebuffer, a USB keyboard and a USB tablet.  It drives the four-act graphical
flow entirely through QMP injected input events (no serial typing):

  1. 营室启卷 (boot)  -> waits until init hands over to the disk-select scene
  2. 疆界勘定 (disks) -> Tab moves focus to 「一键立国」, Enter opens confirm;
                         on confirm Enter must NOT confirm (default focus is 止),
                         then a real pointer click on 「准 / 继续」 proceeds
  3. 铸基 (install)    -> progress monotic, install log overlay opens/closes
  4. 大政归位 (done)   -> Tab/Enter on 「立即重启」 requests reboot via sy-reboot

Stage 2 boots ONLY the NVMe target disk and verifies the target GRUB reaches
the second-stage init (p2/p3/p7 mounts).

All writes go to regular image files in the work directory; no host block
device is opened.  QEMU closed-loop evidence only: 3A6000 real-board USB boot
and installation remain unverified.

可选 --ui-kill-test disks,confirm,done：仅用于验证营室 init.sh 的“图形前端存活看门狗”
（GUI 进程崩溃/被杀后自动重启并重绘当前幕）。该开关只加断言，不修改镜像：
被引导的安装盘 grub.cfg 内核命令行需带同名参数 sy.ui-kill-test=<同样列表>，
init.sh 到达对应幕的等待点时自行 kill -9 图形前端（测试钩子，正常启动不出现）。
列表项可写 scene 或 scene:N（N=1..9，同一幕连杀 N 次；默认 1）；
disks 与 confirm 幕的重启会等 SY_UI_RESTARTED scene=<幕> 出现后再继续注入输入：
confirm 幕重启后由新前端按 /run/sy-ui.state 重绘确认页，Enter 仍必须返回（默认焦点【止】），
随后第二次 Tab+Enter 后鼠标点【准】才进入 install 幕。
看门狗重启预算按幕独立（每幕 UI_RESTART_MAX=2）：跨幕累计杀 3 次以上（旧全局预算 2 次
必进 ui_dead_fatal）仍应全部恢复并走完四幕——例如 --ui-kill-test disks,confirm,done 或
--ui-kill-test disks:2,done:1；额外断言每幕首次重启都是 attempt=1。

可选 --ui-kill-done-fatal：仅用于验证看门狗兜底 ui_dead_fatal 的 done 分支
（安装已写后校验通过：记 SY_INSTALL_OK_UI_DEAD、不写失败报告、不自动重启、安全关机）。
被引导的安装盘 grub.cfg 内核命令行需带 sy.ui-kill-test=done:3（done 幕连杀 3 次 →
重启用尽）。该模式下走完四幕到 done 后不再做 Tab/Enter 重启，也不跑 stage2。

可选 --small-disk-check / --4kn-check（图形负向冒烟，两者互斥，也不与 --ui-kill-* 同用）：
  接入一块预检必须拒绝的目标盘（4 GiB 小盘 / 10 GiB logical_block_size=4096 的 4Kn 盘），
  在 disks 幕 Tab+Enter 点「一键立国」；init.sh 的容量/LBA 预检必须在清盘确认之前失败并切到
  图形失败幕（E-DISK-SMALL / E-DISK-4KN）。断言：SY_UI_STATE scene=fail 状态行、
  SY_INSTALL_FAIL / SY_INSTALL_FAIL_UI code、SY_LOG_SAVED（失败报告写进 U 盘 ESP）、
  无 confirm 页 / partitioning / sy-gpt: / SY_INSTALL_OK、目标盘零写入、USB 报告 meta=result=fail。
  随后在失败幕按 Enter（默认焦点【重新检测】）验证 option=redetect → init.sh exec /init 重新检测
  回到 disks 幕并再次失败；再 Tab 到【安全退出】按 Enter 验证 option=exit → user chose safe exit
  → QEMU 掉电退出。该模式不安装、不跑 stage2。

可选 --multi-disk-check（图形多盘分支，与 --small-disk-check / --4kn-check / --ui-kill-* 互斥）：
  接入两枚等大的空白 NVMe：nvme0=诱饵（不会被选）→ /dev/nvme0n1，nvme1=目标 → /dev/nvme1n1
  （与 qemu_install_smoke.py --multi-disk 同盘序）。多盘不允许猜盘：disks 幕列出两张候选盘卡 + 锁定
  「安装 U 盘」行（SY_UI_STATE scene=disks target=0 progress=0 disks=3，无默认选中）。未选盘时按 Enter（默认焦点【刷新】）只触发
  refresh 重新探测（不产生选择）；Tab 跳过被禁用的【一键立国】落到【细看疆界】，Enter 只开详情浮层，
  不发 install。鼠标点第二张盘卡 → select=1 → selected target (ui click): /dev/nvme1n1、target=2；
  鼠标点【一键立国】→ 容量预检 → 确认幕（内置硬盘 2）→ 键盘 Enter（默认焦点【止 / 返回】）只取消，
  回到 disks 幕且选择被清空（target 回到 0）；再次点选第二张盘才可再进确认幕，鼠标点【准 / 继续】
  → 装到 /dev/nvme1n1（sy-efi-grub 把 grub.cfg 的 nvme0n1 等长改写成 nvme1n1）→ done → Tab+Enter
  立即重启 → SY_REBOOT_REQUESTED device=/dev/nvme1n1。宿主侧验 target 盘（inspect_target_image
  nvme1n1）、诱饵盘整盘全零未写，stage2 以同样双盘盘序启动并到达二阶段 init（nvme1n1p2/p3/p7）。

可选 --stay-check（图形「暂不重启」分支，与 --small-disk-check / --4kn-check / --multi-disk-check /
--ui-kill-* 互斥）：
  单盘四幕流程与默认正向分支完全相同（target.img 强制重建为空白盘），唯一区别在「大政归位」幕：
  不按 Tab，直接 Enter —— done 幕默认焦点是【暂不重启】(index 0) → SY_UI_EVENT stay →
  init.sh 记 user chose stay / safe power off → scene=stay → UI 重绘「正在安全关机，请拔出 U 盘后再断电。」
  → sleep 2 → 停前端 → 卸载 → sync → poweroff -f，QEMU 自行掉电退出（不得走 sy-reboot）。
  断言：SY_UI_STATE scene=stay target=1 progress=100 disks=2（只出现一次、在 done 状态行之后）、
  SY_UI_EVENT stay、user chose stay、QEMU 退出、无 SY_REBOOT_REQUESTED / SY_UI_EVENT reboot /
  user chose reboot / SY_UI_RESTART scene= / SY_UI_DEAD_FATAL / SY_INSTALL_FAIL / SY_LOG_SAVED；
  目标盘照常通过 inspect_target_image，随后 stage2 只从目标盘启动到二阶段 init。

可选 --fail-kill-check（图形失败幕看门狗分支，与 --small-disk-check / --4kn-check / --multi-disk-check /
--stay-check / --ui-kill-* 互斥）：
  4 GiB 小盘（同 --small-disk-check 的 E-DISK-SMALL 预检拒绝）+ 测试副本 U 盘（grub.cfg linux 行带
  sy.ui-kill-test=fail:1，仅测试钩子；正常安装盘不带）。Tab+Enter 落 fail 幕 → init.sh 的 fail 等待循环
  在 fail 幕 kill -9 图形前端一次 → 看门狗 SY_UI_RESTART scene=fail attempt=1 → SY_UI_RESTARTED
  scene=fail attempt=1 pid=… → 新前端读 /run/sy-ui.state 重绘失败页（第二条 SY_UI_STATE scene=fail
  target=1 progress=0 disks=2）。Enter（默认焦点【重新检测】）→ option=redetect → exec /init 重新检测
  （cmdline 重新解析，fail:1 再次布防）→ disks → Tab+Enter → 第二次 fail → 再杀一次 + 重启 attempt=1 +
  重绘 → Tab（【安全退出】）+ Enter → option=exit → 安全关机（QEMU 掉电退出）。断言：
  SY_UI_SELFTEST_KILL scene=fail ×2、SY_UI_RESTART / SY_UI_RESTARTED scene=fail attempt=1 ×2、
  SY_UI_STATE scene=fail … ×4、armed ×2、无 SY_UI_DEAD_FATAL / giving up、无 confirm 页 / install 幕 /
  SY_INSTALL_OK / partitioning / sy-gpt: / Type INSTALL、目标盘零写入、USB 失败报告（result=fail）。

可选 --no-disk-check（图形无目标盘负向分支，与 --small-disk-check / --4kn-check / --multi-disk-check /
--stay-check / --fail-kill-check / --ui-kill-* 互斥）：
  QEMU 只挂安装 U 盘，不接任何 NVMe 设备（宿主不创建、不触碰 target.img）。与 --small-disk-check /
  --4kn-check 的失败点不同：那两者先到 disks 幕、点【一键立国】后在清盘确认前被容量/LBA 预检拒绝；
  这里 gui_select_and_confirm 的第一次 probe_target_disks 就 COUNT=0 → init.sh fail "no target NVMe whole
  disk found" → 图形失败幕 E-NO-DISK（「未发现可安装的内置硬盘，请确认硬盘已连接后重新检测。」），
  disks 幕从未出现：SY_UI_STATE scene=fail target=0 progress=0 disks=1（disks=1 只有锁定的「安装 U 盘」行）、
  无 candidate target:、SY_INSTALL_FAIL / SY_INSTALL_FAIL_UI code=E-NO-DISK、SY_LOG_SAVED（失败报告写进 U 盘 ESP）。
  Enter（默认焦点【重新检测】）→ option=redetect → exec /init 再探测一次 → 第二次 fail → Tab（【安全退出】）+ Enter
  → option=exit → 安全关机（QEMU 掉电退出）。断言两次 fail 状态行/两次 GUI 启卷/两次探测/两份报告、
  从未有 disks/confirm/install/done/stay 幕、无 partitioning / sy-gpt: / SY_INSTALL_OK / 其它失败码、
  无看门狗重启；宿主工作目录不产生也不触碰 target.img；USB 报告 meta=result=fail、reason 匹配。
  该模式不安装、不跑 stage2。

可选 --install-fail-check（图形安装幕失败页分支，与 --small-disk-check / --4kn-check / --multi-disk-check /
--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --ui-kill-* 互斥）：
  单盘空白目标盘（强制重建 target.img；--target-gib 须 >= 8.0625 才过 8256 MiB 容量预检），以
  -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on 只读挂载 → 单盘默认选中（target=1，disks=2 =
  1 条内置硬盘 + 1 条锁定「安装 U 盘」行）→ Tab 到【一键立国】+ Enter → 容量预检过 → 确认幕（鼠标点【准 / 继续】）→
  铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读目标盘 → fail "sy-gpt failed rc=1"（子 shell
  IN_INSTALL=1：写 FAIL_FILE + 失败报告后退出）→ 父流程 install attempt failed → AUTO_RETRY_DONE=0 自动重试一次
  （auto retry once (graphical progress remains monotonic)）→ 第二次仍失败 → ui_install_fail_code "sy-gpt failed rc=1"
  = E-PART-PREP（「准备硬盘分区时出错，可能是硬盘写保护或连接不稳定。请再试一次。」）→ ui_show_fail "E-PART-PREP" …
  "retry,replace_usb,exit" → SY_UI_STATE scene=fail target=1 progress=8 disks=2（install 幕失败页：默认焦点
  index 0【再试一次】/ Tab index 1【换个 U 盘重做安装盘】/ 再 Tab index 2【安全退出】）。
  Enter（默认焦点【再试一次】）→ option=retry → user chose retry from failure page → 回 install 幕 progress=8 →
  第三次失败（AUTO_RETRY_DONE=1 不再自动重试）→ 第二次失败页 → Tab（【换个 U 盘重做安装盘】）+ Enter →
  option=replace_usb → user chose replace_usb; sync + safe shutdown → 安全关机（QEMU 掉电退出）。
  断言：三次 FAIL: sy-gpt failed rc=1 / 三次 partitioning / 三次失败报告 / 一次 auto retry / 两次 E-PART-PREP
  失败页状态行（scene=fail target=1 progress=8 disks=2）/ 两次 scene=install progress=8（重试回幕）/
  单次 boot / disks / confirm 幕 / 从未有 sy-gpt: verify=ok / SY_INSTALL_OK / done / stay / SY_REBOOT_REQUESTED /
  其它失败码 / 看门狗重启 / option=exit；只读目标盘运行前后 (size, mtime_ns) 不变；USB 报告 meta=result=fail、
  reason 匹配。只读挂载让 sy-gpt rc=1 是 QEMU 侧设计触发（未实跑验证；实跑以串口 FAIL 文案为准）；该模式不落盘、不跑 stage2。

可选 --install-fail-exit-check（图形安装幕失败页【安全退出】分支，与 --small-disk-check / --4kn-check /
--multi-disk-check / --stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check /
--ui-kill-* 互斥）：
  前半段与 --install-fail-check 完全相同：单盘只读 12 GiB 目标盘（--target-gib 须 >= 8.0625）→ disks 幕 Tab+Enter →
  确认幕鼠标点【准 / 继续】→ 铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读盘（rc=1）→
  fail "sy-gpt failed rc=1" → AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code → E-PART-PREP
  （「准备硬盘分区时出错，可能是硬盘写保护或连接不稳定。请再试一次。」）→ ui_show_fail "E-PART-PREP" …
  "retry,replace_usb,exit" → SY_UI_STATE scene=fail target=1 progress=8 disks=2（失败页三按钮：默认焦点 index 0
  【再试一次】/ index 1【换个 U 盘重做安装盘】/ index 2【安全退出】）。
  区别只在失败页按键：不按 Enter 选【再试一次】，而是 Tab（0 → 1）→ 再 Tab（1 → 2【安全退出】）→ Enter →
  SY_UI_EVENT option=exit → init.sh 记 user chose safe exit → ui_stop_process → ui_cleanup_mounts → sync →
  poweroff -f，QEMU 自行掉电退出（不得走 option=retry / option=replace_usb）。
  断言：两次 FAIL: sy-gpt failed rc=1 / 两次 partitioning / 两次失败报告 / 一次 auto retry / 单张 E-PART-PREP
  失败页状态行（scene=fail target=1 progress=8 disks=2）/ 单条 scene=install progress=8 / 单次 boot / disks /
  confirm 幕；SY_UI_EVENT option=exit 与 user chose safe exit；无 option=retry、无 option=replace_usb、无
  user chose retry from failure page、无 user chose replace_usb、无 sy-gpt: verify=ok / SY_INSTALL_OK / done /
  stay / SY_REBOOT_REQUESTED / 其它失败码 / 看门狗重启；只读目标盘运行前后 (size, mtime_ns) 不变；USB 报告
  meta=result=fail、reason 匹配。该模式不落盘、不跑 stage2。

可选 --confirm-esc-check（图形清盘确认幕 Esc【止 / 返回】+ 键盘禁入【准 / 继续】分支，与 --small-disk-check /
--4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / --no-disk-check / --too-many-check /
--install-fail-check / --install-fail-exit-check / --ui-kill-* 互斥）：
  单盘只读 12 GiB 目标盘（--target-gib 须 >= 8.0625，-drive if=none,id=nvme0,format=raw,file=<target>,readonly=on）
  → disks 幕 Tab+Enter → 确认幕 #1（清盘确认页两按钮：【止 / 返回】index 0 键盘可聚焦；【准 / 继续】index 1
  mouse_only=1，Tab 跳过、Enter 忽略）→ 按 Esc → SY_UI_EVENT stop → ui confirm event: [stop] →
  confirm: user chose 止/返回, returning to disk selection → 重新探测（single NVMe disk default-selected 再打一次，
  target 仍=1）→ 回 disks 幕（第二条 scene=disks 状态行）；再 Tab+Enter → 确认幕 #2 → 连按 3 次 Tab + Enter
  （焦点只能在【止 / 返回】，Tab 永远到不了【准 / 继续】）→ 仍走 stop 回 disks 幕，全程不得出现 SY_UI_EVENT confirm /
  confirm: received physical click event；第三次 Tab+Enter → 确认幕 #3 → 鼠标物理点击【准 / 继续】(859,581) →
  SY_UI_EVENT confirm → confirm: received physical click event → confirm: physical click verified; starting
  graphical install → install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读盘（rc=1）→ fail "sy-gpt failed rc=1" →
  AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code → E-PART-PREP → ui_show_fail "E-PART-PREP" …
  "retry,replace_usb,exit" → SY_UI_STATE scene=fail target=1 progress=8 disks=2 → Tab+Tab+Enter【安全退出】→
  SY_UI_EVENT option=exit → user chose safe exit → ui_stop_process → ui_cleanup_mounts → sync → poweroff -f，
  QEMU 自行掉电退出。
  断言：SY_UI_STATE scene=boot ×1 / scene=disks ×3 / scene=confirm ×3 / scene=fail ×1（progress=8）；
  confirm page shown ×3；SY_UI_EVENT install ×3；SY_UI_EVENT stop ×2 + ui confirm event: [stop] ×2 +
  confirm: user chose 止/返回 ×2；single NVMe disk default-selected ×3（首次 + 两次返回后重探测）；SY_UI_EVENT confirm /
  received physical click event / click verified 各恰 1 次（只在第三次确认幕鼠标点击后）；两次 FAIL: sy-gpt failed rc=1 /
  两次 partitioning / 两次失败报告 / 一次 auto retry / 单次 E-PART-PREP；无 option=retry / option=replace_usb /
  option=redetect、无 sy-gpt: verify=ok / SY_INSTALL_OK / done / stay / SY_REBOOT_REQUESTED / 其它失败码 /
  看门狗重启；只读目标盘运行前后 (size, mtime_ns) 不变；USB 报告 meta=result=fail、reason 匹配。
  该模式不落盘、不跑 stage2。

可选 --fail-esc-check（图形安装幕失败页 Esc【安全退出】分支，与 --small-disk-check / --4kn-check / --multi-disk-check /
--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / --install-fail-exit-check /
--confirm-esc-check / --ui-kill-* 互斥）：
  前半段与 --install-fail-exit-check 完全相同：单盘只读 12 GiB 目标盘（--target-gib 须 >= 8.0625，
  -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on）→ disks 幕 Tab+Enter → 确认幕鼠标点【准 / 继续】→
  铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读盘（rc=1）→ fail "sy-gpt failed rc=1" →
  AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code → E-PART-PREP →
  ui_show_fail "E-PART-PREP" … "retry,replace_usb,exit" → SY_UI_STATE scene=fail target=1 progress=8 disks=2
  （失败页三按钮：index 0【再试一次】= 默认焦点 / index 1【换个 U 盘重做安装盘】/ index 2【安全退出】）。
  区别只在失败页按键：一次 Tab 都不按、也不按 Enter，直接按 Esc → sy-yingshi-ui.c keyboard_key 的
  `else if (code == KEY_ESC) { … else if (scene_is("fail")) trigger_button(B_EXIT); }` → SY_UI_EVENT option=exit →
  init.sh 记 user chose safe exit → ui_stop_process → ui_cleanup_mounts → sync → poweroff -f，QEMU 自行掉电退出
  （Esc 无视焦点：默认焦点停在 index 0【再试一次】，也绝不会走 option=retry / option=replace_usb）。
  断言：两次 FAIL: sy-gpt failed rc=1 / 两次 partitioning / 两次失败报告 / 一次 auto retry / 单张 E-PART-PREP 失败页状态行
  （scene=fail target=1 progress=8 disks=2）/ 单条 scene=install progress=8 / 单次 boot / disks / confirm 幕；
  SY_UI_EVENT option=exit → ui_wait_event debug: got [option=exit] → user chose safe exit 各恰 1 次；Esc 之前不得出现
  option=exit；无 option=retry、无 option=replace_usb、无 option=redetect、无 user chose retry from failure page、
  无 user chose replace_usb、无 confirm: user chose 止/返回、无 sy-gpt: verify=ok / SY_INSTALL_OK / done / stay /
  SY_REBOOT_REQUESTED / 其它失败码 / 看门狗重启；只读目标盘运行前后 (size, mtime_ns) 不变；USB 报告 meta=result=fail、
  reason 匹配。该模式不落盘、不跑 stage2。

可选 --refresh-check（图形 disks 幕【刷新】双路径分支，与 --small-disk-check / --4kn-check / --multi-disk-check /
--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / --install-fail-exit-check /
--confirm-esc-check / --fail-esc-check / --ui-kill-* 互斥）：
  单盘只读 12 GiB 目标盘（--target-gib 须 >= 8.0625，-drive if=none,id=nvme0,format=raw,file=<target>,readonly=on）
  → 到 disks 幕（单盘默认选中 target=1，disks=2；默认焦点 index 0【刷新】，不是【一键立国】）。
  ① 不按 Tab，直接 Enter → keyboard_key 的 KEY_ENTER 臂（!b->mouse_only）→ trigger_button(B_REFRESH) →
  SY_UI_EVENT refresh → init.sh disks 事件循环 refresh) 臂 → log "refresh requested from ui" → _gsc_need_probe=1 →
  重新 probe_target_disks（candidate target 再打一次）→ single NVMe disk default-selected in UI: /dev/nvme0n1 →
  SY_UI_STATE scene=disks target=1 progress=0 disks=2（第二条）。
  ② 鼠标点击【刷新】按钮中心（disks_layout(1)["refresh"]）→ 同样的 refresh 事件 → 第二次重探测 → 第三条 disks 状态行。
  两次刷新期间绝不能出现 SY_UI_EVENT install / confirm / scene=confirm / scene=install / partitioning /
  selected target (ui click)（默认焦点 Enter 只刷新，不安装、不进确认幕）。
  之后按常规主干走完：Tab 移焦到【一键立国】→ Enter → 容量预检过 → 确认幕鼠标物理点击【准 / 继续】→ 铸基 install
  progress=5 → 8 → sy-gpt 打不开/写不进只读盘（rc=1）→ 自动重试一次 → 第二次仍失败 → E-PART-PREP 失败页 →
  0 次 Tab 直接 Esc【安全退出】→ option=exit → user chose safe exit → 安全关机（QEMU 掉电退出）。
  断言：SY_UI_STATE scene=boot ×1 / scene=disks ×3（首次 + 两次刷新后）/ scene=confirm ×1 / scene=fail ×1；
  SY_UI_EVENT refresh / ui_wait_event debug: got [refresh] / ui disks event: [refresh] / refresh requested from ui
  各恰 2 次；probing ×3、candidate target ×3、single NVMe disk default-selected ×3；SY_UI_EVENT install ×1；
  SY_UI_EVENT confirm / received physical click event / click verified 各恰 1 次；两次 FAIL: sy-gpt failed rc=1 /
  两次 partitioning / 两次失败报告 / 一次 auto retry / 单次 E-PART-PREP；无 option=retry / option=replace_usb /
  option=redetect、无 sy-gpt: verify=ok / SY_INSTALL_OK / done / stay / SY_REBOOT_REQUESTED / 其它失败码 / 看门狗重启；
  只读目标盘运行前后 (size, mtime_ns) 不变；USB 报告 meta=result=fail、reason 匹配。该模式不落盘、不跑 stage2。

可选 --confirm-cancel-click-check（图形清盘确认幕鼠标点【止 / 返回】取消分支，与 --small-disk-check / --4kn-check /
--multi-disk-check / --stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check /
--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / --ui-kill-* 互斥）：
  单盘只读 12 GiB 目标盘（--target-gib 须 >= 8.0625，-drive if=none,id=nvme0,format=raw,file=<target>,readonly=on）
  → disks 幕（单盘默认选中 target=1，disks=2，默认焦点 index 0【刷新】，不是【一键立国】）。
  ① Tab 移焦【一键立国】→ Enter → 容量预检过 → 确认幕 #1（SY_UI_STATE scene=confirm target=1 progress=0 disks=2；
  左键【止 / 返回】index 0 = 默认焦点，右键【准 / 继续】index 1 = mouse_only）。
  ② 鼠标点击确认幕左侧【止 / 返回】按钮中心（本脚本 confirm_cancel_center() = (421,581)，rect (224,550,618,612)）→
  sy-yingshi-ui.c pointer_press 记 g_press_id=B_STOP → pointer_release 同点命中 → trigger_button(B_STOP) →
  send_event("stop") → SY_UI_EVENT stop → init.sh confirm 阶段 stop) 臂 → log "confirm: user chose 止/返回,
  returning to disk selection" → _gsc_stage=disks / _gsc_need_probe=1 → 重新 probe_target_disks →
  single NVMe disk default-selected in UI: /dev/nvme0n1 → SY_UI_STATE scene=disks target=1 progress=0 disks=2（第二条）。
  此段绝不能出现 SY_UI_EVENT confirm / confirm: received physical click event / selected target (ui click) /
  SY_UI_STATE scene=install / partitioning。
  ③ 再 Tab 移焦【一键立国】→ Enter → 确认幕 #2（第二条 scene=confirm 状态行）→ 鼠标物理点击【准 / 继续】(859,581) →
  SY_UI_EVENT confirm → 铸基 install progress=5 → progress=8 → sy-gpt 打不开/写不进只读盘（rc=1）→ 自动重试一次 →
  第二次仍失败 → E-PART-PREP 失败页（retry,replace_usb,exit）→ 0 次 Tab 直接 Esc【安全退出】→ option=exit →
  user chose safe exit → 安全关机（QEMU 掉电退出）。
  断言：SY_UI_STATE scene=boot ×1 / scene=disks ×2（初始 + 取消后重探测）/ scene=confirm ×2 / scene=fail ×1；
  SY_UI_EVENT stop / ui confirm event: [stop] / confirm: user chose 止/返回, returning to disk selection 各恰 1 次；
  probing ×2、candidate target ×2、single NVMe disk default-selected ×2；SY_UI_EVENT install ×2；
  SY_UI_EVENT confirm / received physical click event / click verified 各恰 1 次；两次 FAIL: sy-gpt failed rc=1 /
  两次 partitioning / 两次失败报告 / 一次 auto retry / 单次 E-PART-PREP；无 option=retry / option=replace_usb /
  option=redetect、无 sy-gpt: verify=ok / SY_INSTALL_OK / done / stay / SY_REBOOT_REQUESTED / 其它失败码 /
  看门狗重启；只读目标盘运行前后 (size, mtime_ns) 不变；USB 报告 meta=result=fail、reason 匹配。
  该模式不落盘、不跑 stage2。

可选 --fail-exit-click-check（图形安装幕失败页鼠标点击【安全退出】分支，与 --small-disk-check / --4kn-check /
--multi-disk-check / --stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check /
--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check /
--ui-kill-* 互斥）：
  前半段与 --fail-esc-check 完全相同：单盘只读 12 GiB 目标盘（--target-gib 须 >= 8.0625，
  -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on）→ disks 幕 Tab+Enter → 确认幕鼠标点【准 / 继续】→
  铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读盘（rc=1）→ fail "sy-gpt failed rc=1" →
  AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code → E-PART-PREP →
  ui_show_fail "E-PART-PREP" … "retry,replace_usb,exit" → SY_UI_STATE scene=fail target=1 progress=8 disks=2
  （失败页三按钮右对齐：index 0【再试一次】= 默认焦点 / index 1【换个 U 盘重做安装盘】/ index 2【安全退出】）。
  区别只在失败页选法：0 次 Tab、0 次 Enter、0 次 Esc，用鼠标左键点击第三按钮【安全退出】中心
  （本脚本 fail_exit_center() = (1122,696)，rect (1045,667,1200,726)：fail_layout("retry,replace_usb,exit") 按
  layout_build() fail 臂 + layout_buttons_row() 镜像，text_width_px 逐字形步进——CJK 30*26/46=16px、
  空格 9*26/46=5px、'U' 22*26/46=12px → 三钮宽 155 / 241 / 155，total=583 <= 1280-160 不触发 shrink）→
  sy-yingshi-ui.c pointer_press 记 g_press_id=B_EXIT → pointer_release 同点命中 → trigger_button(B_EXIT) →
  send_event("option=exit") → SY_UI_EVENT option=exit → ui_wait_event debug: got [option=exit] →
  user chose safe exit → ui_stop_process → ui_cleanup_mounts → sync → poweroff -f，QEMU 自行掉电退出
  （点击坐标只在【安全退出】自身矩形内、不落在前两枚按钮矩形内，绝不会误触 option=retry / option=replace_usb）。
  断言：SY_UI_STATE scene=boot ×1 / scene=disks ×1 / scene=confirm ×1 / scene=fail ×1（progress=8）；
  失败页三按钮 id 序 B_RETRY / B_REPLACE_USB / B_EXIT、labels 再试一次 / 换个 U 盘重做安装盘 / 安全退出、
  rects (617,667,772,726) / (788,667,1029,726) / (1045,667,1200,726)、中心 (1122,696) 在自身矩形内且不在邻钮内；
  SY_UI_EVENT option=exit → ui_wait_event debug: got [option=exit] → user chose safe exit 各恰 1 次；
  点击之前不得出现 option=exit；无 option=retry、无 option=replace_usb、无 option=redetect、
  无 user chose retry from failure page、无 user chose replace_usb、无 confirm: user chose 止/返回、
  无 sy-gpt: verify=ok / SY_INSTALL_OK / done / stay / SY_REBOOT_REQUESTED / 其它失败码 / 看门狗重启；
  只读目标盘运行前后 (size, mtime_ns) 不变；USB 报告 meta=result=fail、reason 匹配。该模式不落盘、不跑 stage2。

可选 --fail-replace-click-check（图形安装幕失败页鼠标点击【换个 U 盘重做安装盘】分支，与 --small-disk-check /
--4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / --no-disk-check / --too-many-check /
--install-fail-check / --install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check /
--confirm-cancel-click-check / --fail-exit-click-check / --ui-kill-* 互斥）：
  前半段与 --fail-exit-click-check 完全相同：单盘只读 12 GiB 目标盘（--target-gib 须 >= 8.0625，
  -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on）→ disks 幕 Tab+Enter → 确认幕鼠标点【准 / 继续】→
  铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读盘（rc=1）→ fail "sy-gpt failed rc=1" →
  AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code → E-PART-PREP →
  ui_show_fail "E-PART-PREP" … "retry,replace_usb,exit" → SY_UI_STATE scene=fail target=1 progress=8 disks=2
  （失败页三按钮右对齐：index 0【再试一次】= 默认焦点 / index 1【换个 U 盘重做安装盘】/ index 2【安全退出】）。
  区别只在失败页选法：0 次 Tab、0 次 Enter、0 次 Esc，用鼠标左键点击第二按钮【换个 U 盘重做安装盘】中心
  （本脚本 fail_replace_center() = (908,696)，rect (788,667,1029,726)：fail_layout("retry,replace_usb,exit") 按
  layout_build() fail 臂 + layout_buttons_row() 镜像，text_width_px 逐字形步进——CJK 30*26/46=16px、
  空格 9*26/46=5px、'U' 22*26/46=12px → 三钮宽 155 / 241 / 155，total=583 <= 1280-160 不触发 shrink）→
  sy-yingshi-ui.c pointer_press 记 g_press_id=B_REPLACE_USB → pointer_release 同点命中 → trigger_button(B_REPLACE_USB) →
  send_event("option=replace_usb") → SY_UI_EVENT option=replace_usb → ui_wait_event debug: got [option=replace_usb] →
  user chose replace_usb; sync + safe shutdown → ui_stop_process → ui_cleanup_mounts → sync → poweroff -f，
  QEMU 自行掉电退出（点击坐标只在【换个 U 盘重做安装盘】自身矩形内、不落在【再试一次】/【安全退出】矩形内，
  绝不会误触 option=retry / option=exit）。
  断言：SY_UI_STATE scene=boot ×1 / scene=disks ×1 / scene=confirm ×1 / scene=fail ×1（progress=8）；
  失败页三按钮 id 序 B_RETRY / B_REPLACE_USB / B_EXIT、labels 再试一次 / 换个 U 盘重做安装盘 / 安全退出、
  rects (617,667,772,726) / (788,667,1029,726) / (1045,667,1200,726)、中心 (908,696) 在自身矩形内且不在邻钮内；
  SY_UI_EVENT option=replace_usb → ui_wait_event debug: got [option=replace_usb] →
  user chose replace_usb; sync + safe shutdown 各恰 1 次；点击之前不得出现 option=replace_usb；
  无 option=exit、无 option=retry、无 option=redetect、无 user chose safe exit、无 user chose retry from failure page、
  无 confirm: user chose 止/返回、无 sy-gpt: verify=ok / SY_INSTALL_OK / done / stay / SY_REBOOT_REQUESTED /
  其它失败码 / 看门狗重启；只读目标盘运行前后 (size, mtime_ns) 不变；USB 报告 meta=result=fail、reason 匹配。
  该模式不落盘、不跑 stage2。

可选 --fail-retry-click-check（图形安装幕失败页鼠标点击【再试一次】分支，与 --small-disk-check / --4kn-check /
--multi-disk-check / --stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check /
--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check /
--fail-exit-click-check / --fail-replace-click-check / --ui-kill-* 互斥）：
  前半段与 --fail-replace-click-check 完全相同：单盘只读 12 GiB 目标盘（--target-gib 须 >= 8.0625，
  -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on）→ disks 幕 Tab+Enter → 确认幕鼠标点【准 / 继续】→
  铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读盘（rc=1）→ fail "sy-gpt failed rc=1" →
  AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code → E-PART-PREP →
  ui_show_fail "E-PART-PREP" … "retry,replace_usb,exit" → SY_UI_STATE scene=fail target=1 progress=8 disks=2
  （失败页三按钮右对齐：index 0【再试一次】= 默认焦点 / index 1【换个 U 盘重做安装盘】/ index 2【安全退出】）。
  区别在失败页第一次选择：0 次 Tab、0 次 Enter、0 次 Esc，用鼠标左键点击第一按钮【再试一次】中心
  （本脚本 fail_retry_center() = (694,696)，rect (617,667,772,726)：fail_layout("retry,replace_usb,exit") 按
  layout_build() fail 臂 + layout_buttons_row() 镜像，text_width_px 逐字形步进——CJK 30*26/46=16px、
  空格 9*26/46=5px、'U' 22*26/46=12px → 三钮宽 155 / 241 / 155，total=583 <= 1280-160 不触发 shrink）→
  sy-yingshi-ui.c pointer_press 记 g_press_id=B_RETRY → pointer_release 同点命中 → trigger_button(B_RETRY) →
  send_event("option=retry") → SY_UI_EVENT option=retry → ui_wait_event debug: got [option=retry] →
  init.sh 失败页 option=retry) 臂 → log "user chose retry from failure page" → 回 install 幕 progress=8 →
  AUTO_RETRY_DONE=1 不再自动重试 → 第三次 sy-gpt 失败 → 第二次失败页（默认焦点仍为 index 0【再试一次】）→
  Tab（0 → 1【换个 U 盘重做安装盘】）+ Enter → option=replace_usb → user chose replace_usb; sync + safe shutdown →
  ui_stop_process → ui_cleanup_mounts → sync → poweroff -f，QEMU 自行掉电退出。
  断言：SY_UI_STATE scene=boot ×1 / scene=disks ×1 / scene=confirm ×1 / scene=fail ×2（progress=8，第一次 + 重试后第二次）；
  失败页三按钮 id 序 B_RETRY / B_REPLACE_USB / B_EXIT、labels 再试一次 / 换个 U 盘重做安装盘 / 安全退出、
  rects (617,667,772,726) / (788,667,1029,726) / (1045,667,1200,726)、中心 (694,696) 在自身矩形内且不在邻钮内；
  SY_UI_EVENT option=retry → ui_wait_event debug: got [option=retry] → user chose retry from failure page 各恰 1 次；
  点击之前不得出现 option=retry / option=replace_usb；三次 FAIL: sy-gpt failed rc=1 / 三次 partitioning /
  三次失败报告 / 一次 auto retry / 两次 E-PART-PREP 失败页状态行 / 两次 scene=install progress=8 /
  单次 scene=install progress=5 / 第二次失败页重试臂无 auto retry；
  SY_UI_EVENT option=replace_usb → user chose replace_usb; sync + safe shutdown 各恰 1 次；
  无 option=exit、无 user chose safe exit、无 option=redetect、无 confirm: user chose 止/返回、无 selected target (ui click)、
  无 sy-gpt: verify=ok / SY_INSTALL_OK / done / stay / SY_REBOOT_REQUESTED / 其它失败码 / 看门狗重启；
  只读目标盘运行前后 (size, mtime_ns) 不变；USB 报告 meta=result=fail、reason 匹配。
  该模式不落盘、不跑 stage2。

可选 --redetect-click-check（图形启动前预检失败页鼠标点击【重新检测】分支，与 --small-disk-check / --4kn-check /
--multi-disk-check / --stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check /
--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check /
--fail-exit-click-check / --fail-replace-click-check / --fail-retry-click-check / --ui-kill-* 互斥）：
  目标盘 4 GiB 小盘（同 --small-disk-check：NEGATIVE_MODES["small-disk"]["target_gib"]=4.0，忽略 --target-gib；
  宿主强制重建空白 target.img，不以 readonly=on 挂载，预检在写盘前拒绝，运行后宿主校验盘头 16 MiB + 盘尾 4K 全零）→
  单盘默认选中（target=1，disks=2）→ disks 幕 Tab（【刷新】→【一键立国】）+ Enter → init.sh 预检在清盘确认前拒绝
  "target too small: /dev/nvme0n1 has 4096 MiB, need at least 8256 MiB" → E-DISK-SMALL →
  失败页只两钮（layout_build() fail 臂按 g_st.options="redetect,exit" 逐 token 填：index 0【重新检测】=
  默认焦点（styles=0）/ index 1【安全退出】；fail_layout("redetect,exit") 镜像：两钮宽 155 / 155，
  total=326 <= 1280-160 不触发 shrink → 重新检测 (874,667,1029,726)、安全退出 (1045,667,1200,726)）→
  SY_UI_STATE scene=fail target=1 progress=0 disks=2。
  区别只在第一次失败页的选择：0 次 Tab、0 次 Enter、0 次 Esc，用鼠标左键点击第一按钮【重新检测】中心
  （本脚本 fail_redetect_center() = (951,696)，rect (874,667,1029,726)）→ sy-yingshi-ui.c pointer_press 记
  g_press_id=B_REDETECT → pointer_release 同点命中 → trigger_button(B_REDETECT) → send_event("option=redetect") →
  SY_UI_EVENT option=redetect → ui_wait_event debug: got [option=redetect] →
  init.sh fail() 的 option=redetect) 臂 → log "redetect: restarting installer detection (exec /init)" →
  第二次营室启卷（SY_UI_STATE scene=boot target=0 progress=0 disks=0、GUI mode enabled 第 2 次、ui pid 重新起）→
  再次探测到同一 4096 MiB 小盘 → 第二次 disks 幕 → Tab + Enter → 第二次 E-DISK-SMALL 失败页（仍是 redetect,exit 两钮）→
  Tab（index 0【重新检测】→ index 1【安全退出】）+ Enter → option=exit → user chose safe exit →
  ui_stop_process → ui_cleanup_mounts → sync → poweroff -f，QEMU 自行掉电退出。
  断言：SY_UI_STATE scene=boot ×2 / scene=disks ×2 / scene=fail ×2（均 target=1 progress=0 disks=2）、
  scene=confirm / scene=install / scene=done / scene=stay 从未出现；失败页两按钮 id 序 B_REDETECT / B_EXIT、
  labels 重新检测 / 安全退出、rects (874,667,1029,726) / (1045,667,1200,726)、中心 (951,696) 在自身矩形内且不在邻钮内；
  点击之前不得出现 option=redetect / option=exit；SY_UI_EVENT option=redetect → ui_wait_event debug: got
  [option=redetect] → redetect: restarting installer detection (exec /init) 各恰 1 次；SY_UI_EVENT option=exit →
  ui_wait_event debug: got [option=exit] → user chose safe exit 各恰 1 次；两次 FAIL: target too small / 两次
  candidate target / 两次单盘默认选中 / 两次 GUI mode enabled / 两次 SY_INSTALL_FAIL_UI code=E-DISK-SMALL /
  两次 SY_LOG_SAVED 失败报告；无 partitioning / sy-gpt: / sy-gpt: verify=ok / SY_INSTALL_OK / confirm page shown /
  其它失败码 / 看门狗重启 / SY_UI_DEAD_FATAL；目标盘宿主校验盘头 16 MiB + 盘尾 4K 全零；USB 报告
  meta=result=fail、reason 匹配。该模式不落盘、不跑 stage2。

可选 --redetect-exit-click-check（图形启动前预检失败页鼠标点击【安全退出】分支，与 --small-disk-check / --4kn-check /
--multi-disk-check / --stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check /
--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check /
--fail-exit-click-check / --fail-replace-click-check / --fail-retry-click-check / --redetect-click-check /
--ui-kill-* 互斥）：
  目标盘 4 GiB 小盘（同 --small-disk-check：NEGATIVE_MODES["small-disk"]["target_gib"]=4.0，忽略 --target-gib；
  宿主强制重建空白 target.img，不以 readonly=on 挂载，预检在写盘前拒绝，运行后宿主校验盘头 16 MiB + 盘尾 4K 全零）→
  单盘默认选中（target=1，disks=2）→ disks 幕 Tab（【刷新】→【一键立国】）+ Enter → init.sh 预检在清盘确认前拒绝
  "target too small: /dev/nvme0n1 has 4096 MiB, need at least 8256 MiB" → E-DISK-SMALL →
  失败页只两钮（g_st.options="redetect,exit"：index 0【重新检测】= 默认焦点 / index 1【安全退出】）→
  SY_UI_STATE scene=fail target=1 progress=0 disks=2。
  区别只在失败页的选择：0 次 Tab、0 次 Enter、0 次 Esc，用鼠标左键点击第二按钮【安全退出】中心
  （本脚本 fail_preflight_exit_center() = (1122,696)，rect (1045,667,1200,726)：fail_layout("redetect,exit")
  镜像两钮宽 155 / 155、total=326 <= 1280-160 不触发 shrink → 重新检测 (874,667,1029,726)、
  安全退出 (1045,667,1200,726)，与三钮页的【安全退出】同位但页型/选项串不同）→
  sy-yingshi-ui.c pointer_press 记 g_press_id=B_EXIT → pointer_release 同点命中 → trigger_button(B_EXIT) →
  send_event("option=exit") → SY_UI_EVENT option=exit → ui_wait_event debug: got [option=exit] →
  init.sh fail() 的 option=exit) 臂 → log "user chose safe exit" → ui_stop_process → ui_cleanup_mounts → sync →
  poweroff -f，QEMU 自行掉电退出。
  断言：SY_UI_STATE scene=boot ×1 / scene=disks ×1 / scene=fail ×1（target=1 progress=0 disks=2）、
  scene=confirm / scene=install / scene=done / scene=stay 从未出现；失败页两按钮 id 序 B_REDETECT / B_EXIT、
  labels 重新检测 / 安全退出、rects (874,667,1029,726) / (1045,667,1200,726)、安全退出中心 (1122,696) 在自身矩形内、
  不在邻钮内、不等于【重新检测】中心 (951,696) 且在其右侧；点击之前不得出现 option=exit / option=redetect；
  SY_UI_EVENT option=exit → ui_wait_event debug: got [option=exit] → user chose safe exit 各恰 1 次；
  单次 FAIL: target too small / 单次 candidate target / 单次单盘默认选中 / 单次 GUI mode enabled /
  单次 SY_INSTALL_FAIL_UI code=E-DISK-SMALL / 单次 SY_LOG_SAVED 失败报告；无 option=redetect /
  redetect: restarting installer detection (exec /init) / option=retry / option=replace_usb / partitioning /
  sy-gpt: / SY_INSTALL_OK / confirm page shown / 其它失败码 / 看门狗重启 / SY_UI_DEAD_FATAL；
  目标盘宿主校验盘头 16 MiB + 盘尾 4K 全零；USB 报告 meta=result=fail、reason 匹配。该模式不落盘、不跑 stage2。

可选 --too-many-check（图形过多目标盘负向分支，与 --small-disk-check / --4kn-check / --multi-disk-check /
--stay-check / --fail-kill-check / --no-disk-check / --ui-kill-* 互斥）：
  QEMU 挂安装 U 盘 + 5 块等大空白 NVMe（nvme0..nvme4，serial syos0000..syos0004，宿主新建 work/disk0.img..disk4.img，
  不创建、不触碰 target.img）。gui_select_and_confirm 的第一次 probe_target_disks 数到 COUNT=5，PAYLOAD_WHOLE=/dev/sda
  （安装 U 盘）存在 → _gsc_locked=1 → 上限 $((5 - 1)) = 4 → COUNT=5 > 4 → init.sh fail "too many target NVMe
  disks for installer UI: 5" → 图形失败幕 E-TOO-MANY（「检测到过多硬盘，请先移除不必要的硬盘后重新检测。」），
  disks 幕从未出现：SY_UI_STATE scene=fail target=0 progress=0 disks=5（target=-1 → 打印 0；状态文件里 disks 行有
  6 段 = 5 条内置硬盘 + 1 条锁定「安装 U 盘」，sy-yingshi-ui.c parse_disks 按 UI_MAX_DISKS=5 截断 → ndisks=5；
  失败幕不画盘卡，用户看不到截断）、5 条 candidate target: /dev/nvme0n1..nvme4n1（sectors/MiB 随 --target-gib）、
  SY_INSTALL_FAIL / SY_INSTALL_FAIL_UI code=E-TOO-MANY、SY_LOG_SAVED（失败报告写进 U 盘 ESP）。
  Enter（默认焦点【重新检测】）→ option=redetect → exec /init 再探测一次（仍 5 块盘）→ 第二次 fail →
  Tab（【安全退出】）+ Enter → option=exit → 安全关机（QEMU 掉电退出）。断言两次 fail 状态行/两次 GUI 启卷/两次探测/
  两次各 5 条 candidate/两份报告、从未有 disks/confirm/install/done/stay 幕、无 partitioning / sy-gpt: /
  SY_INSTALL_OK / 其它失败码、无看门狗重启；宿主不产生也不触碰 target.img、5 块空白盘运行前后 stat 不变；
  USB 报告 meta=result=fail、reason 匹配。该模式不安装、不跑 stage2。
"""
import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
import qemu_install_smoke as smoke  # noqa: E402

QEMU = os.environ.get("QEMU_BIN") or shutil.which("qemu-system-loongarch64") or "/usr/local/bin/qemu-system-loongarch64"
EFI_FW = os.environ.get("EFI_FW") or "/usr/share/edk2/loongarch64/QEMU_EFI.fd"

# 1280x800 layout constants mirrored from sy-yingshi-ui.c layout_build().
SCREEN_W = 1280
SCREEN_H = 800


class GuiSmokeError(Exception):
    pass


class _DoneFatalHandled(Exception):
    """Internal: the --ui-kill-done-fatal branch already collected its checks."""


class _StayHandled(Exception):
    """Internal: the --stay-check branch already collected its checks (skips the reboot-tail block)."""


def fail(msg):
    raise GuiSmokeError(msg)


def wait_restarts(sess, scene, count, timeout):
    """Wait until the serial shows `count` SY_UI_RESTARTED lines for `scene` (scene:N kills)."""
    needle = "SY_UI_RESTARTED scene=%s " % scene
    end = time.time() + timeout
    while time.time() < end:
        if sess.text().count(needle) >= count:
            return True
        time.sleep(0.25)
    return sess.text().count(needle) >= count


class QemuSession:
    """Run QEMU with a QMP socket, serial capture thread and helper waits."""

    def __init__(self, args, log_path, sock_path):
        self.log_path = log_path
        self.sock_path = sock_path
        if os.path.exists(sock_path):
            os.unlink(sock_path)
        self.p = subprocess.Popen([QEMU] + args, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  bufsize=0)
        self.chunks = []
        self.lock = threading.Lock()
        self.logf = open(log_path, "wb")
        self.reader = threading.Thread(target=self._read_loop, daemon=True)
        self.reader.start()
        self.qmp = None

    def _read_loop(self):
        while True:
            try:
                b = self.p.stdout.read(4096)
            except Exception:
                break
            if not b:
                break
            with self.lock:
                self.chunks.append(b)
            self.logf.write(b)
            self.logf.flush()

    def text(self):
        with self.lock:
            return b"".join(self.chunks).decode("utf-8", "replace")

    def mark(self):
        with self.lock:
            return len(self.chunks)

    def text_since(self, mark):
        with self.lock:
            return b"".join(self.chunks[mark:]).decode("utf-8", "replace")

    def wait_for(self, needle, timeout, mark=0):
        end = time.time() + timeout
        while time.time() < end:
            if needle in self.text_since(mark):
                return True
            if self.p.poll() is not None:
                return needle in self.text_since(mark)
            time.sleep(0.25)
        return False

    def wait_scene(self, scene, timeout, mark=0):
        return self.wait_for("SY_UI_STATE scene=%s " % scene, timeout, mark)

    def connect_qmp(self, timeout=15):
        end = time.time() + timeout
        while True:
            try:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.connect(self.sock_path)
                break
            except OSError:
                if time.time() > end:
                    raise
                time.sleep(0.2)
        self.qmp = Qmp(s)

    def screendump(self, path):
        if os.path.exists(path):
            os.unlink(path)
        r = self.qmp.cmd("screendump", {"filename": path})
        if "return" not in r:
            fail("screendump failed: %r" % (r,))
        return path

    def stop(self, timeout=10):
        if self.p.poll() is None:
            self.p.terminate()
            try:
                self.p.wait(timeout=timeout)
            except subprocess.TimeoutExpired:
                self.p.kill()
                self.p.wait()
        try:
            self.logf.close()
        except Exception:
            pass

    def serial_tail(self, n=40):
        lines = [ln for ln in self.text().splitlines() if ln.strip()]
        return "\n".join(lines[-n:])


class Qmp:
    def __init__(self, sock):
        self.s = sock
        self.f = sock.makefile("rwb")
        self._readline()
        self.cmd("qmp_capabilities")

    def _readline(self):
        line = self.f.readline()
        if not line:
            raise GuiSmokeError("QMP connection closed")
        return json.loads(line.decode())

    def cmd(self, execute, arguments=None):
        msg = {"execute": execute}
        if arguments is not None:
            msg["arguments"] = arguments
        self.f.write((json.dumps(msg) + "\n").encode())
        self.f.flush()
        while True:
            r = self._readline()
            if "return" in r or "error" in r:
                return r

    def events(self, events):
        r = self.cmd("input-send-event", {"events": events})
        if "return" not in r:
            fail("input-send-event failed: %r" % (r,))
        return r

    def key(self, qcode, hold=0.12):
        self.events([{"type": "key", "data": {"down": True, "key": {"type": "qcode", "data": qcode}}}])
        time.sleep(hold)
        self.events([{"type": "key", "data": {"down": False, "key": {"type": "qcode", "data": qcode}}}])

    def _abs(self, px, py):
        self.events([
            {"type": "abs", "data": {"axis": "x", "value": 0}},
            {"type": "abs", "data": {"axis": "y", "value": 0}},
        ])
        time.sleep(0.05)
        self.events([
            {"type": "abs", "data": {"axis": "x", "value": px}},
            {"type": "abs", "data": {"axis": "y", "value": py}},
        ])

    def move_mouse(self, x, y, w=SCREEN_W, h=SCREEN_H):
        px = max(1, min(32766, int(round((x - 0.5) * 32767.0 / (w - 1)))))
        py = max(1, min(32766, int(round((y - 0.5) * 32767.0 / (h - 1)))))
        self._abs(px, py)
        time.sleep(0.35)

    def click(self, x, y, w=SCREEN_W, h=SCREEN_H, settle=0.5):
        self.move_mouse(x, y, w, h)
        self.events([{"type": "btn", "data": {"down": True, "button": "left"}}])
        time.sleep(0.12)
        self.events([{"type": "btn", "data": {"down": False, "button": "left"}}])
        time.sleep(settle)


def convert_ppm(ppm, png):
    try:
        from PIL import Image
    except Exception:
        return False
    if not os.path.exists(ppm):
        return False
    Image.open(ppm).save(png)
    return True


def frame_bright_score(ppm_path):
    """Rank a screendump by how many near-white glyph pixels it contains.

    Animated scenes (rotating taiji) rewrite the whole framebuffer every ~110 ms,
    so two consecutive screendumps are never identical; the old "wait until two
    captures match" loop always timed out and could keep a torn half-frame
    (missing header/title/buttons). A torn frame is missing elements drawn later
    in the frame, so it has fewer bright pixels than a complete one."""
    with open(ppm_path, "rb") as f:
        data = f.read()
    if not data.startswith(b"P6"):
        return -1
    idx = 0
    for _ in range(3):
        nl = data.find(b"\n", idx)
        if nl < 0:
            return -1
        idx = nl + 1
    px = data[idx:]
    table = bytes(1 if v >= 0xC0 else 0 for v in range(256))
    return px[0::3].translate(table).count(1)


def snapshot(sess, out_dir, name, prefix, frames=5):
    ppm = os.path.join(out_dir, name + ".ppm")
    png = os.path.join(out_dir, name + ".png")
    # 连抓 5 帧，取亮像素最多（最完整）的一帧：对静态场景是幂等的，
    # 对动画场景可以避免直接落到半帧/撕裂帧上。
    # frames=1：只抓一帧（--stay-check 的 stay 幕只停留约 2 s 就安全关机，5 帧快照可能错过窗口）。
    best = None
    best_score = -1
    for _ in range(frames):
        sess.screendump(ppm)
        time.sleep(0.18)
        score = frame_bright_score(ppm)
        if score > best_score:
            with open(ppm, "rb") as f:
                best = f.read()
            best_score = score
    if best is not None:
        with open(ppm, "wb") as f:
            f.write(best)
    if not convert_ppm(ppm, png):
        png = ppm
    print("%s screenshot=%s size=%d score=%d" % (prefix, png, os.path.getsize(ppm), best_score), flush=True)
    return png


def confirm_button_center(w=SCREEN_W, h=SCREEN_H):
    """Mirror sy-yingshi-ui.c layout_build() confirm-scene button geometry."""
    mw = min(w * 7 // 10, 980)
    mx0 = (w - mw) // 2
    my1 = h * 82 // 100
    gap = w // 40
    bw = (mw - gap * 3 - 12) // 2
    bh = max(18, min(28, h // 30)) + h // 22
    by = my1 - bh - h // 18
    x0 = mx0 + mw - gap - bw
    return x0 + bw // 2, by + bh // 2, (x0, by, x0 + bw, by + bh)


def confirm_cancel_center(w=SCREEN_W, h=SCREEN_H):
    """Mirror sy-yingshi-ui.c layout_build() confirm-scene left button 「止 / 返回」 geometry."""
    mw = min(w * 7 // 10, 980)
    mx0 = (w - mw) // 2
    my1 = h * 82 // 100
    gap = w // 40
    bw = (mw - gap * 3 - 12) // 2
    bh = max(18, min(28, h // 30)) + h // 22
    by = my1 - bh - h // 18
    x0 = mx0 + gap
    return x0 + bw // 2, by + bh // 2, (x0, by, x0 + bw, by + bh)


def log_button_center(w=SCREEN_W, h=SCREEN_H):
    """「查看详情」 button under the install progress."""
    px = max(13, min(21, h // 44))
    text_w = 4 * (px + 2)  # approximate text width; click region is generous
    lw = text_w + 20
    x0 = (w - lw) // 2
    y0 = h * 86 // 100
    return x0 + lw // 2, y0 + (px + 10) // 2


# sy-yingshi-ui.c text_width_px(): per glyph adv * px / line (integer division).
# The atlas (sy-yingshi-font.h) stores full-width CJK advance 30 in the 30 px small table
# (SMALL_LINE=46) and 54 in the 54 px large table (LARGE_LINE=82); all UI labels mirrored
# below are pure CJK, so one advance value covers every glyph of the label.
UI_SMALL_LINE = 46
UI_LARGE_LINE = 82
UI_ADV_SMALL = 30
UI_ADV_LARGE = 54


def ui_text_width(label, px):
    """Mirror sy-yingshi-ui.c text_width_px() for the all-CJK labels used by the disks scene."""
    if px >= 38:
        return sum(UI_ADV_LARGE * px // UI_LARGE_LINE for _ in label)
    return sum(UI_ADV_SMALL * px // UI_SMALL_LINE for _ in label)


def disks_layout(n_disks, w=SCREEN_W, h=SCREEN_H):
    """Mirror sy-yingshi-ui.c draw_scene_disks() + layout_build() geometry for the disks scene.

    Returns {"cards": [(x0, y0, x1, y1), ...], "refresh": rect, "install": rect, "detail": rect}.
    Verified against D1091/D1092 1280x800 screenshots: 刷新 [887,1029], 一键立国 [1045,1200] at
    y 667..726, 细看疆界 [105,167] at y 552..582, single-disk card y 294..408."""
    M = w // 16
    px0, py0, px1, py1 = M, h * 33 // 100, w - M, h * 76 // 100
    pad = h // 32
    compact = n_disks >= 5
    bottom_reserve = h // 20 if compact else h // 16
    gap = h // 120 if compact else h // 80
    cards = []
    if n_disks > 0:
        avail = (py1 - py0) - pad * 2 - bottom_reserve - gap * (n_disks - 1)
        ch = avail // n_disks
        ch = min(ch, h // 7)
        ch = max(ch, h // 13)
        total = ch * n_disks + gap * (n_disks - 1)
        y = py0 + (py1 - py0 - bottom_reserve - total) // 2 + 2
        for _ in range(n_disks):
            cards.append((px0 + pad, y, px1 - pad, y + ch))
            y += ch + gap
    # layout_buttons_row(ids={刷新, 一键立国}, ybtn, align_right=1): widths from text + w/14, floor w/9.
    btn_px = max(18, min(28, h // 30))
    m = w // 16
    gapx = w // 80
    widths = []
    for label in ("刷新", "一键立国"):
        bw = ui_text_width(label, btn_px) + w // 14
        if bw < w // 9:
            bw = w // 9
        widths.append(bw)
    total = widths[0] + widths[1] + gapx
    x = w - m - total
    bh = max(38, btn_px + h // 24)
    ybtn = h - h // 6
    refresh = (x, ybtn, x + widths[0], ybtn + bh)
    install = (x + widths[0] + gapx, ybtn, x + total, ybtn + bh)
    spx = max(13, min(21, h // 44))
    d_y0 = h * 74 // 100 - bottom_reserve + (bottom_reserve - (spx + 12)) // 2
    d_x0 = px0 + pad
    detail = (d_x0, d_y0, d_x0 + ui_text_width("细看疆界", spx) + 18, d_y0 + spx + 12)
    return {"cards": cards, "refresh": refresh, "install": install, "detail": detail}


def rect_center(rect):
    return (rect[0] + rect[2]) // 2, (rect[1] + rect[3]) // 2


# sy-yingshi-font.h small-table advances (adv field) for the two non-CJK glyphs carried by
# the fail-page label 「换个 U 盘重做安装盘」: space 0x20U adv=9, 'U' 0x55U adv=22.
# Every CJK glyph in the atlas uses adv=30 (UI_ADV_SMALL) -- so 「换个 U 盘重做安装盘」 is
# 8 CJK glyphs + space + 'U' + space = 8 * 30 + 9 + 22 + 9 = 280 px on the 30 px line, i.e.
# 150 px at button_px()=26 (CJK 16, space 5, 'U' 12), not 11 * 16 = 176.
UI_SMALL_ASCII_ADV = {" ": 9, "U": 22}

# sy-yingshi-ui.c layout_build() fail branch: g_st.options token -> (button id, label).
FAIL_OPTION_BUTTONS = {
    "redetect": ("B_REDETECT", "重新检测"),
    "retry": ("B_RETRY", "再试一次"),
    "replace_usb": ("B_REPLACE_USB", "换个 U 盘重做安装盘"),
}


def ui_text_width_mixed(label, px):
    """Mirror sy-yingshi-ui.c text_width_px() for labels that mix CJK and ASCII glyphs.

    Small atlas only (px < 38, SMALL_LINE=46, button_px() is 18..28): CJK glyphs advance
    30, the ASCII glyphs keep their own atlas advance (space 9, 'U' 22)."""
    if px >= 38:
        raise GuiSmokeError("ui_text_width_mixed mirrors the small atlas only (px < 38); got px=%d" % px)
    w = 0
    for ch in label:
        w += UI_SMALL_ASCII_ADV.get(ch, UI_ADV_SMALL) * px // UI_SMALL_LINE
    return w


def fail_layout(options, w=SCREEN_W, h=SCREEN_H):
    """Mirror layout_build() fail-scene branch + layout_buttons_row() (right-aligned row).

    `options` is g_st.options ("retry,replace_usb,exit"): tokens redetect / retry /
    replace_usb map to their labels, anything else (including "exit") is B_EXIT「安全退出」.
    Returns [(button_id, label, (x0, y0, x1, y1)), ...].  At 1280x800 with
    retry,replace_usb,exit: widths 155 / 241 / 155, total 583 <= 1280 - 2*80 (no shrink)
    -> 再试一次 (617,667,772,726), 换个 U 盘重做安装盘 (788,667,1029,726),
    安全退出 (1045,667,1200,726)."""
    opts = [tok for tok in options.split(",") if tok][:4]  # UI_MAX_OPTIONS = 4
    if not opts:
        opts = ["exit"]
    items = [FAIL_OPTION_BUTTONS.get(tok, ("B_EXIT", "安全退出")) for tok in opts]
    px = max(18, min(28, h // 30))  # button_px()
    m = w // 16
    gap = w // 80
    widths = []
    for _bid, label in items:
        bw = ui_text_width_mixed(label, px) + w // 14
        if bw < w // 9:
            bw = w // 9
        widths.append(bw)
    total = sum(widths) + gap * (len(items) - 1)
    if total > w - 2 * m:
        over = total - (w - 2 * m)
        each = over // len(items) + 1
        widths = [max(bw - each, ui_text_width_mixed(label, px) + 16)
                  for bw, (_bid, label) in zip(widths, items)]
        total = sum(widths) + gap * (len(items) - 1)
    x = w - m - total
    bh = max(38, px + h // 24)
    y = h - h // 6
    out = []
    for (bid, label), bw in zip(items, widths):
        out.append((bid, label, (x, y, x + bw, y + bh)))
        x += bw + gap
    return out


def fail_exit_center(options="retry,replace_usb,exit", w=SCREEN_W, h=SCREEN_H):
    """Center + rect of the fail-scene B_EXIT「安全退出」button (the third button at 1280x800)."""
    exits = [rect for bid, _label, rect in fail_layout(options, w, h) if bid == "B_EXIT"]
    if len(exits) != 1:
        fail("fail layout expected exactly one B_EXIT button, got %d for options %r" % (len(exits), options))
    return rect_center(exits[0]) + (exits[0],)


def fail_replace_center(options="retry,replace_usb,exit", w=SCREEN_W, h=SCREEN_H):
    """Center + rect of the fail-scene B_REPLACE_USB「换个 U 盘重做安装盘」button (the second button at 1280x800)."""
    repls = [rect for bid, _label, rect in fail_layout(options, w, h) if bid == "B_REPLACE_USB"]
    if len(repls) != 1:
        fail("fail layout expected exactly one B_REPLACE_USB button, got %d for options %r" % (len(repls), options))
    return rect_center(repls[0]) + (repls[0],)


def fail_retry_center(options="retry,replace_usb,exit", w=SCREEN_W, h=SCREEN_H):
    """Center + rect of the fail-scene B_RETRY「再试一次」button (the first button at 1280x800)."""
    retries = [rect for bid, _label, rect in fail_layout(options, w, h) if bid == "B_RETRY"]
    if len(retries) != 1:
        fail("fail layout expected exactly one B_RETRY button, got %d for options %r" % (len(retries), options))
    return rect_center(retries[0]) + (retries[0],)


def fail_redetect_center(options="redetect,exit", w=SCREEN_W, h=SCREEN_H):
    """Center + rect of the fail-scene B_REDETECT「重新检测」button (the first button on the preflight fail page)."""
    redets = [rect for bid, _label, rect in fail_layout(options, w, h) if bid == "B_REDETECT"]
    if len(redets) != 1:
        fail("fail layout expected exactly one B_REDETECT button, got %d for options %r" % (len(redets), options))
    return rect_center(redets[0]) + (redets[0],)


def fail_preflight_exit_center(options="redetect,exit", w=SCREEN_W, h=SCREEN_H):
    """Center + rect of the fail-scene B_EXIT「安全退出」button on the preflight fail page (the second button)."""
    exits = [rect for bid, _label, rect in fail_layout(options, w, h) if bid == "B_EXIT"]
    if len(exits) != 1:
        fail("fail layout expected exactly one B_EXIT button, got %d for options %r" % (len(exits), options))
    return rect_center(exits[0]) + (exits[0],)


def file_all_zero(path, chunk=16 * 1024 * 1024):
    """True when the whole regular file reads back as NUL bytes (bytes.count runs in C)."""
    with open(path, "rb") as f:
        while True:
            b = f.read(chunk)
            if not b:
                return True
            if b.count(0) != len(b):
                return False


def build_stage1_args(usb, target, sock_path, fourkn=False, decoy=None, no_disk=False, many=None, readonly=False):
    args = [
        "-M", "virt", "-smp", "2", "-m", "1024", "-cpu", "la464-loongarch-cpu",
        "-bios", EFI_FW, "-display", "none", "-serial", "stdio", "-monitor", "none", "-no-reboot",
        "-qmp", "unix:%s,server=on,wait=off" % sock_path,
        "-device", "qemu-xhci,id=xhci",
        "-drive", "if=none,id=usbstick,format=raw,file=" + usb,
        "-device", "usb-storage,drive=usbstick,bus=xhci.0",
    ]
    if many:
        # 过多目标盘（--too-many-check）：nvme0..nvme4 依次挂 5 块空白 NVMe（serial syos0000..syos0004）
        # → 内核 /dev/nvme0n1..nvme4n1，probe_target_disks COUNT=5 > 5-1 → E-TOO-MANY 图形失败幕。
        for i, img in enumerate(many):
            args += [
                "-drive", "if=none,id=nvme%d,format=raw,file=%s" % (i, img),
                "-device", "nvme,drive=nvme%d,serial=syos%04d" % (i, i),
            ]
    elif decoy:
        # 多盘：nvme0=诱饵（不会选中）→ nvme0n1，nvme1=目标 → nvme1n1（同 qemu_install_smoke.py --multi-disk 盘序）
        args += [
            "-drive", "if=none,id=nvme0,format=raw,file=" + decoy,
            "-device", "nvme,drive=nvme0,serial=syos0000",
            "-drive", "if=none,id=nvme1,format=raw,file=" + target,
            "-device", "nvme,drive=nvme1,serial=syos0001",
        ]
    elif no_disk:
        # 无目标盘（--no-disk-check）：一块 NVMe 都不挂——/sys/class/block/nvme*n* 为空，
        # probe_target_disks 第一次探测 COUNT=0 → E-NO-DISK 图形失败幕。target 参数不使用。
        pass
    else:
        nvme = "nvme,drive=nvme0,serial=syos0001"
        if fourkn:
            # QEMU nvme 支持 logical_block_size=4096：让内核看到 4Kn 命名空间（同 qemu_install_smoke.py --4kn-check）。
            nvme += ",logical_block_size=4096,physical_block_size=4096"
        args += [
            # readonly=True（--install-fail-check）：目标盘只读挂载 → 铸基 sy-gpt 打不开/写不进（rc=1）→ E-PART-PREP。
            "-drive", "if=none,id=nvme0,format=raw,file=" + target + (",readonly=on" if readonly else ""),
            "-device", nvme,
        ]
    args += [
        "-device", "bochs-display",
        "-device", "usb-kbd,bus=xhci.0",
        "-device", "usb-tablet,bus=xhci.0",
    ]
    return args


def build_stage2_args(target, decoy=None):
    args = [
        "-M", "virt", "-smp", "3", "-m", "1024", "-cpu", "la464-loongarch-cpu",
        "-bios", EFI_FW, "-display", "none", "-serial", "stdio", "-monitor", "none", "-no-reboot",
    ]
    if decoy:
        # 盘序必须与 stage1 相同（nvme0=诱饵、nvme1=目标），目标盘才会枚举成 nvme1n1 与改写后的 grub.cfg 相符。
        args += [
            "-drive", "if=none,id=nvme0,format=raw,file=" + decoy,
            "-device", "nvme,drive=nvme0,serial=syos0000",
            "-drive", "if=none,id=nvme1,format=raw,file=" + target,
            "-device", "nvme,drive=nvme1,serial=syos0001",
        ]
        return args
    args += [
        "-drive", "if=none,id=nvme0,format=raw,file=" + target,
        "-device", "nvme,drive=nvme0,serial=syos0001",
    ]
    return args


def run_stage2(target, work_dir, timeout, diskname="nvme0n1", decoy=None):
    log_path = os.path.join(work_dir, "stage2.log")
    args = build_stage2_args(target, decoy=decoy)
    sess = QemuSession(args, log_path, os.path.join(work_dir, "stage2-unused.sock"))
    try:
        reached = sess.wait_for("Start init second stage", timeout)
    finally:
        sess.stop()
    text = sess.text()
    checks = {
        "kernel_6_6_76": "Linux version 6.6.76" in text,
        "target_grub_or_kernel_loaded": ("Loading Linux" in text) or ("Linux version 6.6.76" in text),
        "nvme_p2_usr_no_fail": (diskname + "p2" in text) and (
            "Mount device /dev/block/%sp2 to /usr failed" % diskname not in text),
        "nvme_p3_vendor_no_fail": (diskname + "p3" in text) and (
            "Mount device /dev/block/%sp3 to /vendor failed" % diskname not in text),
        "nvme_p7_data_no_fail": (diskname + "p7" in text) and (
            "Mount device /dev/block/%sp7 to /data failed" % diskname not in text),
        "second_stage_reached": reached,
    }
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        print("---- stage2 serial tail ----\n" + sess.serial_tail(60), flush=True)
    return all(checks.values())


NEGATIVE_MODES = {
    "small-disk": {
        "target_gib": 4.0,
        "code": "E-DISK-SMALL",
        "reason": "target too small: /dev/nvme0n1 has 4096 MiB, need at least 8256 MiB",
        "expect_reason": "target too small:",
        "candidate": "candidate target: /dev/nvme0n1 sectors=8388608 (4096MiB)",
        "fail_shot": "03-fail-small-disk",
        "fail_shot2": "05-fail-small-disk-second",
        "ok": "QEMU_GUI_SMALL_DISK_CHECK_OK (graphical preflight refusal E-DISK-SMALL: fail page + 重新检测 back to disks + 安全退出 poweroff; QEMU closed loop only; 3A6000 real-board unverified)",
    },
    "4kn": {
        "target_gib": 10.0,
        "code": "E-DISK-4KN",
        "reason": "target /dev/nvme0n1 logical_block_size=4096 unsupported: installer GPT writer needs 512-byte LBA (4Kn disks are not supported)",
        "expect_reason": "logical_block_size=4096",
        "candidate": "candidate target: /dev/nvme0n1 sectors=20971520 (10240MiB)",
        "fail_shot": "03-fail-4kn",
        "fail_shot2": "05-fail-4kn-second",
        "ok": "QEMU_GUI_4KN_CHECK_OK (graphical preflight refusal E-DISK-4KN: fail page + 重新检测 back to disks + 安全退出 poweroff; QEMU closed loop only; 3A6000 real-board unverified)",
    },
}


def run_gui_negative(args, usb, work, shots, target, target_bytes, kind):
    """图形负向冒烟：预检失败 → 图形失败幕 → 重新检测 → 再次失败 → 安全退出（掉电）。

    只读 U 盘镜像与目标盘（目标盘必须零写入）；失败报告由安装器自己写进 U 盘 ESP。"""
    spec = NEGATIVE_MODES[kind]
    print("GUI negative smoke: kind=%s usb=%s (%d bytes) target=%s (%.1f GiB)" % (
        kind, args.usb, usb, target, target_bytes / float(1024 ** 3)), flush=True)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, fourkn=(kind == "4kn")),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（payload SHA-256 校验在 TCG 下较慢）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-disks", "NEG2")

        # Tab: 刷新 -> 一键立国 ; Enter 请求安装 → init.sh 预检在清盘确认前拒绝 → 图形失败幕
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        snapshot(sess, shots, "02-disks-focus-install", "NEG2")
        sess.qmp.key("ret")
        if not sess.wait_scene("fail", 120, mark):
            fail("Tab+Enter on disks did not reach fail scene; serial tail:\n" + sess.serial_tail(40))
        print("scene fail reached via Tab+Enter (preflight refused before confirm)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, spec["fail_shot"], "NEG3")
        txt = sess.text()
        checks["neg_fail_scene_reached"] = "SY_UI_STATE scene=fail " in txt
        checks["neg_fail_state_line"] = "SY_UI_STATE scene=fail target=1 progress=0 disks=2" in txt
        checks["neg_candidate_logged"] = spec["candidate"] in txt
        checks["neg_default_selected"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in txt
        checks["neg_fail_reason_logged"] = ("SY_INSTALL_FAIL reason=" + spec["reason"]) in txt
        checks["neg_fail_ui_code_logged"] = ("SY_INSTALL_FAIL_UI code=" + spec["code"]) in txt
        checks["neg_log_saved_esp"] = ("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/" in txt) and ("where=esp:/dev/sda1" in txt)
        checks["neg_no_confirm_page"] = "confirm page shown" not in txt
        checks["neg_no_install_scene"] = "SY_UI_STATE scene=install" not in txt
        checks["neg_no_partitioning"] = "partitioning /dev/" not in txt
        checks["neg_no_sy_gpt"] = "sy-gpt:" not in txt
        checks["neg_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["neg_no_install_prompt"] = "Type INSTALL to erase" not in txt
        print("fail scene: code=%s state_line=%s" % (
            spec["code"], checks["neg_fail_state_line"]), flush=True)

        # 失败幕默认焦点 = 第一个选项【重新检测】：Enter → option=redetect → init.sh exec /init 重检。
        mark = sess.mark()
        sess.qmp.key("ret")
        if not sess.wait_for("redetect: restarting installer detection (exec /init)", 20, mark):
            fail("Enter on fail scene did not trigger 重新检测; serial tail:\n" + sess.serial_tail(30))
        checks["neg_redetect_event"] = "SY_UI_EVENT option=redetect" in sess.text()
        if not sess.wait_scene("disks", args.select_timeout, mark):
            fail("redetect did not return to disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("redetect returned to disks scene", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "04-disks-after-redetect", "NEG4")

        # 重检后再次点【一键立国】：同一预检必须再次拒绝。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("fail", 120, mark):
            fail("second Tab+Enter after redetect did not reach fail scene; serial tail:\n" + sess.serial_tail(40))
        print("second fail reached via Tab+Enter", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, spec["fail_shot2"], "NEG5")

        # 失败幕第二次：Tab 从【重新检测】移到【安全退出】，Enter → option=exit → 安全关机（QEMU 掉电退出）。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        exited_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["neg_exit_event"] = "SY_UI_EVENT option=exit" in sess.text()
        checks["neg_safe_exit_logged"] = exited_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["neg_qemu_powered_off"] = sess.p.poll() is not None
        print("safe exit: user chose safe exit=%s qemu_exited=%s (rc=%s)" % (
            exited_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["neg_two_fail_states"] = full.count("SY_UI_STATE scene=fail ") == 2
        checks["neg_two_ui_codes"] = full.count("SY_INSTALL_FAIL_UI code=" + spec["code"]) == 2
        checks["neg_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["neg_two_gui_boots"] = full.count("GUI mode enabled: efi-framebuffer + evdev") == 2
        checks["neg_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in full
        checks["neg_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in full
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    with open(target, "rb") as f:
        head = f.read(16 * 1024 * 1024)
        f.seek(-4096, os.SEEK_END)
        tail4k = f.read(4096)
    checks["neg_target_untouched_zero"] = (not any(head)) and (not any(tail4k))
    print("== post-fail host checks: USB failure report + untouched target ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, spec["expect_reason"]))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(spec["ok"], flush=True)
    return 0


NO_DISK_REASON = "no target NVMe whole disk found"
NO_DISK_STATE_LINE = "SY_UI_STATE scene=fail target=0 progress=0 disks=1"
NO_DISK_BOOT_STATE_LINE = "SY_UI_STATE scene=boot target=0 progress=0 disks=0"
NO_DISK_OK = (
    "QEMU_GUI_NO_DISK_CHECK_OK (graphical preflight refusal E-NO-DISK with no NVMe device attached: "
    "fail page straight from boot while the disks scene is never shown + 重新检测 re-probes and fails again + "
    "安全退出 poweroff; QEMU closed loop only; 3A6000 real-board unverified)")


def run_gui_no_disk(args, usb, work, shots):
    """图形无目标盘负向冒烟（--no-disk-check）：QEMU 只挂安装 U 盘，一块 NVMe 目标盘都不接。

    失败点与 --small-disk-check / --4kn-check 不同：那两者先到 disks 幕、Tab+Enter 点【一键立国】后才在
    清盘确认前被容量/LBA 预检拒绝；这里 gui_select_and_confirm 的第一次 probe_target_disks 就 COUNT=0
    → init.sh fail "no target NVMe whole disk found"（第 1165 行）→ 图形失败幕 E-NO-DISK，disks 幕从未出现。
    流程：GUI 启卷（SY_UI_STATE scene=boot target=0 progress=0 disks=0）→ payload 校验 →
      probing target NVMe disks → fail → SY_UI_STATE scene=fail target=0 progress=0 disks=1
      （disks=1 只有锁定的「安装 U 盘」行；target=-1 → 打印 0）→ Enter（默认焦点【重新检测】）
      → SY_UI_EVENT option=redetect → exec /init 重新探测（仍无盘）→ 第二次 fail
      → Tab（【重新检测】→【安全退出】）+ Enter → SY_UI_EVENT option=exit → 安全关机（QEMU 掉电退出）。
    宿主不创建、不触碰 target.img；失败报告由安装器自己写进 U 盘 ESP。"""
    expect_reason = NO_DISK_REASON
    target_img = os.path.join(work, "target.img")
    tgt_before = None
    if os.path.exists(target_img):
        st = os.stat(target_img)
        tgt_before = (st.st_size, st.st_mtime_ns)
    print("GUI no-disk smoke: usb=%s (%d bytes) target=none (no NVMe device attached)" % (
        args.usb, usb), flush=True)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, None, sock_path, no_disk=True),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 没有可装的盘：payload 校验后第一次探测就失败，disks 幕不该出现。
        if not sess.wait_scene("fail", args.select_timeout):
            fail("did not reach fail scene without a target disk in %ss; serial tail:\n%s" % (
                args.select_timeout, sess.serial_tail(40)))
        print("scene fail reached without any target disk (disks scene never shown)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-fail-no-disk", "ND1")
        txt = sess.text()
        checks["nd_boot_state_line"] = NO_DISK_BOOT_STATE_LINE in txt
        checks["nd_fail_scene_reached"] = "SY_UI_STATE scene=fail " in txt
        checks["nd_fail_state_line"] = NO_DISK_STATE_LINE in txt
        checks["nd_probe_logged"] = "probing target NVMe disks (excluding installation media)" in txt
        checks["nd_fail_reason_logged"] = ("SY_INSTALL_FAIL reason=" + expect_reason) in txt
        checks["nd_fail_ui_code_logged"] = "SY_INSTALL_FAIL_UI code=E-NO-DISK" in txt
        checks["nd_log_saved_esp"] = ("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/" in txt) and (
            "where=esp:/dev/sda1" in txt)
        checks["nd_no_candidate_target"] = "candidate target:" not in txt
        checks["nd_no_disks_scene"] = "SY_UI_STATE scene=disks" not in txt
        checks["nd_no_single_disk_default"] = "default-selected in UI" not in txt
        checks["nd_no_confirm_page"] = "confirm page shown" not in txt
        checks["nd_no_install_scene"] = "SY_UI_STATE scene=install" not in txt
        checks["nd_no_partitioning"] = "partitioning /dev/" not in txt
        checks["nd_no_sy_gpt"] = "sy-gpt:" not in txt
        checks["nd_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["nd_no_install_prompt"] = "Type INSTALL to erase" not in txt
        print("fail scene: code=E-NO-DISK state_line=%s" % checks["nd_fail_state_line"], flush=True)

        # 失败幕默认焦点 = 第一个选项【重新检测】：Enter → option=redetect → init.sh exec /init 重检（仍无盘）。
        mark = sess.mark()
        sess.qmp.key("ret")
        if not sess.wait_for("redetect: restarting installer detection (exec /init)", 20, mark):
            fail("Enter on fail scene did not trigger 重新检测; serial tail:\n" + sess.serial_tail(30))
        checks["nd_redetect_event"] = "SY_UI_EVENT option=redetect" in sess.text_since(mark)
        if not sess.wait_scene("fail", args.select_timeout, mark):
            fail("redetect without a target disk did not fail again in %ss; serial tail:\n%s" % (
                args.select_timeout, sess.serial_tail(40)))
        print("redetect re-probed and failed again (still no disks scene)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "02-fail-no-disk-second", "ND2")
        second = sess.text_since(mark)
        checks["nd_second_gui_boot"] = "GUI mode enabled: efi-framebuffer + evdev" in second
        checks["nd_second_boot_state"] = NO_DISK_BOOT_STATE_LINE in second
        checks["nd_second_no_disks_scene"] = "SY_UI_STATE scene=disks" not in second

        # 失败幕第二次：Tab 从【重新检测】移到【安全退出】，Enter → option=exit → 安全关机（QEMU 掉电退出）。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        exited_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["nd_exit_event"] = "SY_UI_EVENT option=exit" in sess.text_since(mark)
        checks["nd_safe_exit_logged"] = exited_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["nd_qemu_powered_off"] = sess.p.poll() is not None
        print("safe exit: user chose safe exit=%s qemu_exited=%s (rc=%s)" % (
            exited_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["nd_two_fail_states"] = full.count("SY_UI_STATE scene=fail ") == 2
        checks["nd_two_fail_state_lines_exact"] = full.count(NO_DISK_STATE_LINE + "\n") == 2
        checks["nd_two_ui_codes"] = full.count("SY_INSTALL_FAIL_UI code=E-NO-DISK") == 2
        checks["nd_two_ui_code_lines"] = full.count("SY_INSTALL_FAIL_UI code=") == 2
        checks["nd_two_fail_lines"] = full.count("FAIL: " + expect_reason) == 2
        checks["nd_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["nd_two_gui_boots"] = full.count("GUI mode enabled: efi-framebuffer + evdev") == 2
        checks["nd_two_boot_states"] = full.count(NO_DISK_BOOT_STATE_LINE + "\n") == 2
        checks["nd_two_probes"] = full.count("probing target NVMe disks (excluding installation media)") == 2
        checks["nd_never_disks_scene"] = "SY_UI_STATE scene=disks" not in full
        checks["nd_never_candidate_target"] = "candidate target:" not in full
        checks["nd_no_later_scenes"] = all(s not in full for s in (
            "SY_UI_STATE scene=confirm", "SY_UI_STATE scene=install",
            "SY_UI_STATE scene=done", "SY_UI_STATE scene=stay"))
        checks["nd_no_other_board_codes"] = all(("code=" + c) not in full for c in (
            "E-DISK-SMALL", "E-DISK-4KN", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-INSTALL", "E-PART-PREP", "E-PART-WAIT", "E-WRITE", "E-DATA"))
        checks["nd_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in full
        checks["nd_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in full
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    tgt_after = None
    if os.path.exists(target_img):
        st = os.stat(target_img)
        tgt_after = (st.st_size, st.st_mtime_ns)
    checks["nd_no_target_image_created_or_touched"] = (tgt_before == tgt_after)
    print("== post-fail host checks: USB failure report (no target image involved) ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(NO_DISK_OK, flush=True)
    return 0


TOO_MANY_DISKS = 5
TOO_MANY_REASON = "too many target NVMe disks for installer UI: 5"
TOO_MANY_STATE_LINE = "SY_UI_STATE scene=fail target=0 progress=0 disks=5"
TOO_MANY_BOOT_STATE_LINE = "SY_UI_STATE scene=boot target=0 progress=0 disks=0"
TOO_MANY_OK = (
    "QEMU_GUI_TOO_MANY_CHECK_OK (graphical preflight refusal E-TOO-MANY with 5 NVMe devices attached: "
    "fail page straight from boot while the disks scene is never shown + 重新检测 re-probes and fails again + "
    "安全退出 poweroff; QEMU closed loop only; 3A6000 real-board unverified)")


def run_gui_too_many(args, usb, work, shots, many, target_bytes):
    """图形过多目标盘负向冒烟（--too-many-check）：QEMU 挂安装 U 盘 + 5 块空白 NVMe（nvme0..nvme4）。

    失败点在 gui_select_and_confirm 第一次 probe_target_disks 之后、ui_show_disks_state 之前：
    COUNT=5；PAYLOAD_WHOLE=/dev/sda（安装 U 盘）存在 → _gsc_locked=1 → 上限 $((5 - 1)) = 4 →
    COUNT=5 > 4 → init.sh fail "too many target NVMe disks for installer UI: 5" → 图形失败幕 E-TOO-MANY
    （「检测到过多硬盘，请先移除不必要的硬盘后重新检测。」），disks 幕从未出现。
    状态行 disks=5 是 6 段 disks 行（5 条内置硬盘 + 1 条锁定「安装 U 盘」行）经 sy-yingshi-ui.c
    parse_disks 按 UI_MAX_DISKS=5 截断后的 ndisks（失败幕不画盘卡，用户看不到截断）。
    流程：GUI 启卷（SY_UI_STATE scene=boot target=0 progress=0 disks=0）→ payload 校验 →
      probing target NVMe disks → 5 条 candidate target: /dev/nvme0n1..nvme4n1 → fail →
      SY_UI_STATE scene=fail target=0 progress=0 disks=5（target=-1 → 打印 0）→ Enter（默认焦点【重新检测】）
      → SY_UI_EVENT option=redetect → exec /init 重新探测（仍 5 块）→ 第二次 fail
      → Tab（【重新检测】→【安全退出】）+ Enter → SY_UI_EVENT option=exit → 安全关机（QEMU 掉电退出）。
    宿主不创建、不触碰 target.img；5 块空白盘只被枚举/读取，运行前后 stat 不变；失败报告由安装器写进 U 盘 ESP。"""
    expect_reason = TOO_MANY_REASON
    assert len(many) == TOO_MANY_DISKS, many
    target_img = os.path.join(work, "target.img")
    tgt_before = None
    if os.path.exists(target_img):
        st = os.stat(target_img)
        tgt_before = (st.st_size, st.st_mtime_ns)
    disks_before = []
    for img in many:
        st = os.stat(img)
        disks_before.append((st.st_size, st.st_mtime_ns))
    sectors = target_bytes // 512
    mib = target_bytes // (1024 * 1024)
    cand_lines = ["candidate target: /dev/nvme%dn1 sectors=%d (%dMiB)" % (i, sectors, mib)
                  for i in range(TOO_MANY_DISKS)]
    print("GUI too-many smoke: usb=%s (%d bytes) targets=%d blank NVMe disks (nvme0..nvme%d, %d MiB each)" % (
        args.usb, usb, TOO_MANY_DISKS, TOO_MANY_DISKS - 1, mib), flush=True)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, None, sock_path, many=many),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 5 块 NVMe 超过图形选盘上限（5 - 1 锁定 U 盘 = 4）：首次探测后直接失败，disks 幕不该出现。
        if not sess.wait_scene("fail", args.select_timeout):
            fail("did not reach fail scene with 5 target disks in %ss; serial tail:\n%s" % (
                args.select_timeout, sess.serial_tail(40)))
        print("scene fail reached with 5 target disks (disks scene never shown)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-fail-too-many", "TM1")
        txt = sess.text()
        checks["tm_boot_state_line"] = TOO_MANY_BOOT_STATE_LINE in txt
        checks["tm_fail_scene_reached"] = "SY_UI_STATE scene=fail " in txt
        checks["tm_fail_state_line"] = TOO_MANY_STATE_LINE in txt
        checks["tm_probe_logged"] = "probing target NVMe disks (excluding installation media)" in txt
        checks["tm_candidate_count_first"] = txt.count("candidate target: /dev/nvme") == TOO_MANY_DISKS
        checks["tm_candidate_lines_exact"] = all(c in txt for c in cand_lines)
        checks["tm_fail_reason_logged"] = ("SY_INSTALL_FAIL reason=" + expect_reason) in txt
        checks["tm_fail_ui_code_logged"] = "SY_INSTALL_FAIL_UI code=E-TOO-MANY" in txt
        checks["tm_log_saved_esp"] = ("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/" in txt) and (
            "where=esp:/dev/sda1" in txt)
        checks["tm_no_disks_scene"] = "SY_UI_STATE scene=disks" not in txt
        checks["tm_no_single_disk_default"] = "default-selected in UI" not in txt
        checks["tm_no_confirm_page"] = "confirm page shown" not in txt
        checks["tm_no_install_scene"] = "SY_UI_STATE scene=install" not in txt
        checks["tm_no_partitioning"] = "partitioning /dev/" not in txt
        checks["tm_no_sy_gpt"] = "sy-gpt:" not in txt
        checks["tm_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["tm_no_install_prompt"] = "Type INSTALL to erase" not in txt
        print("fail scene: code=E-TOO-MANY state_line=%s" % checks["tm_fail_state_line"], flush=True)

        # 失败幕默认焦点 = 第一个选项【重新检测】：Enter → option=redetect → init.sh exec /init 重检（仍 5 块盘）。
        mark = sess.mark()
        sess.qmp.key("ret")
        if not sess.wait_for("redetect: restarting installer detection (exec /init)", 20, mark):
            fail("Enter on fail scene did not trigger 重新检测; serial tail:\n" + sess.serial_tail(30))
        checks["tm_redetect_event"] = "SY_UI_EVENT option=redetect" in sess.text_since(mark)
        if not sess.wait_scene("fail", args.select_timeout, mark):
            fail("redetect with 5 target disks did not fail again in %ss; serial tail:\n%s" % (
                args.select_timeout, sess.serial_tail(40)))
        print("redetect re-probed and failed again (still no disks scene)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "02-fail-too-many-second", "TM2")
        second = sess.text_since(mark)
        checks["tm_second_gui_boot"] = "GUI mode enabled: efi-framebuffer + evdev" in second
        checks["tm_second_boot_state"] = TOO_MANY_BOOT_STATE_LINE in second
        checks["tm_second_no_disks_scene"] = "SY_UI_STATE scene=disks" not in second
        checks["tm_second_candidate_count"] = second.count("candidate target: /dev/nvme") == TOO_MANY_DISKS

        # 失败幕第二次：Tab 从【重新检测】移到【安全退出】，Enter → option=exit → 安全关机（QEMU 掉电退出）。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        exited_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["tm_exit_event"] = "SY_UI_EVENT option=exit" in sess.text_since(mark)
        checks["tm_safe_exit_logged"] = exited_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["tm_qemu_powered_off"] = sess.p.poll() is not None
        print("safe exit: user chose safe exit=%s qemu_exited=%s (rc=%s)" % (
            exited_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["tm_two_fail_states"] = full.count("SY_UI_STATE scene=fail ") == 2
        checks["tm_two_fail_state_lines_exact"] = full.count(TOO_MANY_STATE_LINE + "\n") == 2
        checks["tm_two_ui_codes"] = full.count("SY_INSTALL_FAIL_UI code=E-TOO-MANY") == 2
        checks["tm_two_ui_code_lines"] = full.count("SY_INSTALL_FAIL_UI code=") == 2
        checks["tm_two_fail_lines"] = full.count("FAIL: " + expect_reason) == 2
        checks["tm_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["tm_two_gui_boots"] = full.count("GUI mode enabled: efi-framebuffer + evdev") == 2
        checks["tm_two_boot_states"] = full.count(TOO_MANY_BOOT_STATE_LINE + "\n") == 2
        checks["tm_two_probes"] = full.count("probing target NVMe disks (excluding installation media)") == 2
        checks["tm_ten_candidates"] = full.count("candidate target: /dev/nvme") == 2 * TOO_MANY_DISKS
        checks["tm_never_disks_scene"] = "SY_UI_STATE scene=disks" not in full
        checks["tm_no_later_scenes"] = all(s not in full for s in (
            "SY_UI_STATE scene=confirm", "SY_UI_STATE scene=install",
            "SY_UI_STATE scene=done", "SY_UI_STATE scene=stay"))
        checks["tm_no_other_board_codes"] = all(("code=" + c) not in full for c in (
            "E-DISK-SMALL", "E-DISK-4KN", "E-NO-DISK", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-INSTALL", "E-PART-PREP", "E-PART-WAIT", "E-WRITE", "E-DATA"))
        checks["tm_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in full
        checks["tm_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in full
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    tgt_after = None
    if os.path.exists(target_img):
        st = os.stat(target_img)
        tgt_after = (st.st_size, st.st_mtime_ns)
    checks["tm_no_target_image_created_or_touched"] = (tgt_before == tgt_after)
    disks_after = []
    for img in many:
        st = os.stat(img)
        disks_after.append((st.st_size, st.st_mtime_ns))
    checks["tm_disks_untouched"] = (disks_before == disks_after)
    print("== post-fail host checks: USB failure report (5 blank NVMe disks untouched) ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(TOO_MANY_OK, flush=True)
    return 0


INSTALL_FAIL_REASON = "sy-gpt failed rc=1"
INSTALL_FAIL_CODE = "E-PART-PREP"
INSTALL_FAIL_BOOT_STATE_LINE = "SY_UI_STATE scene=boot target=0 progress=0 disks=0"
INSTALL_FAIL_DISKS_STATE_LINE = "SY_UI_STATE scene=disks target=1 progress=0 disks=2"
INSTALL_FAIL_CONFIRM_STATE_LINE = "SY_UI_STATE scene=confirm target=1 progress=0 disks=2"
INSTALL_FAIL_START_STATE_LINE = "SY_UI_STATE scene=install target=1 progress=5 disks=2"
INSTALL_FAIL_PROGRESS_STATE_LINE = "SY_UI_STATE scene=install target=1 progress=8 disks=2"
INSTALL_FAIL_STATE_LINE = "SY_UI_STATE scene=fail target=1 progress=8 disks=2"
INSTALL_FAIL_OK = (
    "QEMU_GUI_INSTALL_FAIL_CHECK_OK (graphical install-phase failure E-PART-PREP on a read-only NVMe target: "
    "disks -> confirm pointer click -> install progress 5 -> progress 8 -> sy-gpt fails rc=1 -> auto retry once -> "
    "second failure -> fail page retry/replace_usb/exit -> 再试一次 re-enters install and fails again -> "
    "换个 U 盘重做安装盘 powers off; QEMU closed loop only; 3A6000 real-board unverified)")
INSTALL_FAIL_EXIT_OK = (
    "QEMU_GUI_INSTALL_FAIL_EXIT_CHECK_OK (graphical install-phase failure E-PART-PREP on a read-only NVMe target: "
    "disks -> confirm pointer click -> install progress 5 -> progress 8 -> sy-gpt fails rc=1 -> auto retry once -> "
    "second failure -> fail page retry/replace_usb/exit -> Tab+Tab+Enter on 安全退出 (third button, index 2) -> "
    "option=exit -> user chose safe exit -> poweroff; QEMU closed loop only; 3A6000 real-board unverified)")
CONFIRM_ESC_OK = (
    "QEMU_GUI_CONFIRM_ESC_CHECK_OK (graphical wipe-confirm page keyboard guard on a read-only NVMe target: "
    "disks -> confirm #1 -> Esc = 止 / 返回 -> re-probe -> disks -> confirm #2 -> Tab x3 + Enter still only "
    "reaches 止 / 返回 (准 / 继续 is mouse-only) -> disks -> confirm #3 -> pointer click on 准 / 继续 -> install "
    "progress 5 -> progress 8 -> sy-gpt fails rc=1 -> auto retry once -> second failure -> fail page E-PART-PREP "
    "retry/replace_usb/exit -> Tab+Tab+Enter on 安全退出 -> option=exit -> user chose safe exit -> poweroff; "
    "QEMU closed loop only; 3A6000 real-board unverified)")
FAIL_ESC_OK = (
    "QEMU_GUI_FAIL_ESC_CHECK_OK (graphical install-phase failure page Esc = 安全退出 on a read-only NVMe target: "
    "disks -> confirm pointer click -> install progress 5 -> progress 8 -> sy-gpt fails rc=1 -> auto retry once -> "
    "second failure -> fail page E-PART-PREP retry/replace_usb/exit (default focus on 再试一次 index 0) -> "
    "Esc with zero Tab presses -> option=exit -> user chose safe exit -> poweroff; "
    "QEMU closed loop only; 3A6000 real-board unverified)")
REFRESH_OK = (
    "QEMU_GUI_REFRESH_CHECK_OK (graphical disks-scene refresh branch on a read-only NVMe target: "
    "disks default focus on 刷新 -> Enter = refresh (never install) -> re-probe keeps single disk default-selected -> "
    "pointer click on 刷新 -> refresh again -> re-probe -> Tab+Enter -> confirm pointer click -> install progress 5 -> "
    "progress 8 -> sy-gpt fails rc=1 -> auto retry once -> second failure -> fail page E-PART-PREP "
    "retry/replace_usb/exit -> Esc with zero Tab presses -> option=exit -> user chose safe exit -> poweroff; "
    "QEMU closed loop only; 3A6000 real-board unverified)")
CONFIRM_CANCEL_CLICK_OK = (
    "QEMU_GUI_CONFIRM_CANCEL_CLICK_CHECK_OK (graphical wipe-confirm page pointer click on 止 / 返回 (left button) "
    "cancels on a read-only NVMe target: disks -> Tab+Enter -> confirm #1 -> pointer click on 止 / 返回 -> stop -> "
    "re-probe keeps single disk default-selected -> disks -> Tab+Enter -> confirm #2 -> pointer click on 准 / 继续 -> "
    "install progress 5 -> progress 8 -> sy-gpt fails rc=1 -> auto retry once -> second failure -> fail page "
    "E-PART-PREP retry/replace_usb/exit -> Esc with zero Tab presses -> option=exit -> user chose safe exit -> "
    "poweroff; QEMU closed loop only; 3A6000 real-board unverified)")
FAIL_EXIT_CLICK_OK = (
    "QEMU_GUI_FAIL_EXIT_CLICK_CHECK_OK (graphical install-phase failure page pointer click on 安全退出 on a "
    "read-only NVMe target: disks -> Tab+Enter -> confirm pointer click -> install progress 5 -> progress 8 -> "
    "sy-gpt fails rc=1 -> auto retry once -> second failure -> fail page E-PART-PREP retry,replace_usb,exit "
    "(default focus on 再试一次 index 0) -> pointer click on the third button 安全退出 (1122,696) rect "
    "(1045,667,1200,726) -> option=exit -> user chose safe exit -> poweroff; QEMU closed loop only; "
    "3A6000 real-board unverified)")
FAIL_REPLACE_CLICK_OK = (
    "QEMU_GUI_FAIL_REPLACE_CLICK_CHECK_OK (graphical install-phase failure page pointer click on 换个 U 盘重做安装盘 "
    "on a read-only NVMe target: disks -> Tab+Enter -> confirm pointer click -> install progress 5 -> progress 8 -> "
    "sy-gpt fails rc=1 -> auto retry once -> second failure -> fail page E-PART-PREP retry,replace_usb,exit "
    "(default focus on 再试一次 index 0) -> pointer click on the second button 换个 U 盘重做安装盘 (908,696) rect "
    "(788,667,1029,726) -> option=replace_usb -> user chose replace_usb; sync + safe shutdown -> poweroff; "
    "QEMU closed loop only; 3A6000 real-board unverified)")
FAIL_RETRY_CLICK_OK = (
    "QEMU_GUI_FAIL_RETRY_CLICK_CHECK_OK (graphical install-phase failure page pointer click on 再试一次 on a "
    "read-only NVMe target: disks -> Tab+Enter -> confirm pointer click -> install progress 5 -> progress 8 -> "
    "sy-gpt fails rc=1 -> auto retry once -> second failure -> fail page E-PART-PREP retry,replace_usb,exit "
    "(default focus on 再试一次 index 0) -> pointer click on the first button 再试一次 (694,696) rect "
    "(617,667,772,726) -> option=retry -> user chose retry from failure page -> install progress 8 -> third failure "
    "-> second fail page -> Tab+Enter on 换个 U 盘重做安装盘 -> option=replace_usb -> user chose replace_usb; "
    "sync + safe shutdown -> poweroff; QEMU closed loop only; 3A6000 real-board unverified)")
REDETECT_CLICK_OK = (
    "QEMU_GUI_REDETECT_CLICK_CHECK_OK (graphical boot-time preflight fail page E-DISK-SMALL options redetect,exit "
    "with a 4 GiB NVMe target: disks -> Tab+Enter -> preflight refuses before confirm -> fail page "
    "(default focus on 重新检测 index 0) -> pointer click on the first button 重新检测 (951,696) rect "
    "(874,667,1029,726) -> option=redetect -> redetect: restarting installer detection (exec /init) -> second boot -> "
    "second disks scene -> Tab+Enter -> second fail page -> Tab+Enter on 安全退出 -> option=exit -> user chose safe "
    "exit -> poweroff; target stays all-zero; QEMU closed loop only; 3A6000 real-board unverified)")
REDETECT_EXIT_CLICK_OK = (
    "QEMU_GUI_REDETECT_EXIT_CLICK_CHECK_OK (graphical boot-time preflight fail page E-DISK-SMALL options "
    "redetect,exit with a 4 GiB NVMe target: disks -> Tab+Enter -> preflight refuses before confirm -> fail page "
    "(default focus on 重新检测 index 0) -> pointer click on the second button 安全退出 (1122,696) rect "
    "(1045,667,1200,726) -> option=exit -> user chose safe exit -> poweroff; target stays all-zero; never "
    "option=redetect; QEMU closed loop only; 3A6000 real-board unverified)")


def run_gui_install_fail(args, usb, work, shots, target, target_bytes):
    """图形安装幕失败页分支（--install-fail-check）：QEMU 挂安装 U 盘 + 1 块只读空白 NVMe（nvme0）。

    目标盘以 -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on 挂载：单盘、过 8256 MiB 容量预检、
    512 字节逻辑扇区 → probe_target_disks COUNT=1 → 单盘默认选中（target=1，disks=2）→ disks 幕 Tab+Enter
    【一键立国】→ 容量预检过 → 确认幕（鼠标点【准 / 继续】）→ 铸基 install 幕 progress=5 → 8 →
    sy-gpt 打不开/写不进只读目标盘（rc=1）→ fail "sy-gpt failed rc=1"（子 shell IN_INSTALL=1：写 FAIL_FILE +
    save_report 失败报告后 exit 1）。
    父流程：install attempt failed: sy-gpt failed rc=1 → AUTO_RETRY_DONE=0 → auto retry once（progress 单调不重印
    scene=install progress=8）→ 第二次仍失败 → ui_install_fail_code "sy-gpt failed rc=1" = E-PART-PREP
    （「准备硬盘分区时出错，可能是硬盘写保护或连接不稳定。请再试一次。」）→ ui_show_fail "E-PART-PREP" …
    "retry,replace_usb,exit" → SY_UI_STATE scene=fail target=1 progress=8 disks=2。
    Enter（默认焦点 index 0【再试一次】）→ option=retry → user chose retry from failure page → 回 install 幕
    progress=8 → 第三次失败（AUTO_RETRY_DONE=1 不再自动重试）→ 第二次失败页 → Tab（index 1【换个 U 盘重做安装盘】）
    + Enter → option=replace_usb → user chose replace_usb; sync + safe shutdown → 安全关机（QEMU 掉电退出）。
    只读目标盘宿主侧运行前后 (size, mtime_ns) 不变；不落盘、不跑 stage2。"""
    expect_reason = INSTALL_FAIL_REASON
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/nvme0n1 sectors=%d (%dMiB)" % (sectors, mib)
    print("GUI install-fail smoke: usb=%s (%d bytes) target=%s (%d bytes, readonly=on) sectors=%d (%d MiB)" % (
        args.usb, usb, target, target_bytes, sectors, mib), flush=True)
    st0 = os.stat(target)
    tgt_before = (st0.st_size, st0.st_mtime_ns)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, readonly=True),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（单盘只读目标盘自动选中 target=1；disks=2 = 1 内置硬盘 + 1 锁定「安装 U 盘」行）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (single read-only NVMe target)", flush=True)
        txt = sess.text()
        checks["if_boot_state_line"] = INSTALL_FAIL_BOOT_STATE_LINE in txt
        checks["if_disks_state_line"] = INSTALL_FAIL_DISKS_STATE_LINE in txt
        checks["if_single_candidate"] = (txt.count("candidate target: /dev/nvme") == 1) and (cand in txt)
        checks["if_single_disk_default"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in txt
        checks["if_no_install_before_confirm"] = ("confirm page shown" not in txt) and (
            "SY_UI_EVENT install" not in txt)

        # disks 幕：Tab 移到【一键立国】→ Enter → 容量预检 → 确认幕（还没动盘）
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("Tab+Enter on disks did not reach confirm scene; serial tail:\n" + sess.serial_tail(40))
        print("scene confirm reached via keyboard Tab+Enter", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["if_install_event_logged"] = "SY_UI_EVENT install" in since
        checks["if_confirm_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        checks["if_confirm_capacity_ok"] = ("target capacity ok: %d MiB >= required 8256 MiB" % mib) in since
        checks["if_no_install_before_click"] = "SY_UI_STATE scene=install" not in since

        # 确认幕只能鼠标物理点击【准 / 继续】（键盘 Enter 默认焦点【止】只取消）：点击后进入铸基 install 幕
        cx, cy, rect = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx, cy, rect), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx, cy)
        if not sess.wait_scene("install", 25, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(30))
        print("scene install reached via physical pointer click", flush=True)

        # 铸基阶段：sy-gpt 失败 → 自动重试一次 → 第二次仍失败 → install 幕失败页（retry,replace_usb,exit）
        if not sess.wait_scene("fail", args.install_timeout, mark):
            fail("install did not reach the E-PART-PREP fail page in %ss; serial tail:\n%s" % (
                args.install_timeout, sess.serial_tail(50)))
        print("scene fail reached after two sy-gpt failures (first install-fail page)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-fail-install-part-prep", "IF1")
        since = sess.text_since(mark)
        txt = sess.text()
        checks["if_confirm_pointer_click"] = ("confirm: received physical click event" in since) and (
            "confirm: physical click verified; starting graphical install" in since)
        checks["if_install_start_state_line"] = INSTALL_FAIL_START_STATE_LINE in since
        checks["if_install_progress_state_line"] = INSTALL_FAIL_PROGRESS_STATE_LINE in since
        checks["if_partitioning_logged"] = since.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["if_fail_scene_reached"] = "SY_UI_STATE scene=fail " in since
        checks["if_fail_state_line"] = INSTALL_FAIL_STATE_LINE in since
        checks["if_auto_retry_logged"] = "auto retry once (graphical progress remains monotonic)" in since
        checks["if_attempt_failed_logged"] = since.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["if_fail_lines_two"] = since.count("FAIL: sy-gpt failed rc=1") == 2
        checks["if_reason_lines_two"] = since.count("SY_INSTALL_FAIL reason=sy-gpt failed rc=1") == 2
        checks["if_fail_ui_code_logged"] = since.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["if_log_saved_esp"] = (since.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2) and (
            "where=esp:/dev/sda1" in since)
        checks["if_no_sy_gpt_verify_ok"] = "sy-gpt: verify=ok" not in txt
        checks["if_no_other_board_codes"] = all(("code=" + c) not in txt for c in (
            "E-DISK-SMALL", "E-DISK-4KN", "E-NO-DISK", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-PART-WAIT", "E-WRITE", "E-DATA", "E-INSTALL"))
        checks["if_no_done_scene"] = "SY_UI_STATE scene=done" not in txt
        checks["if_no_stay_scene"] = "SY_UI_STATE scene=stay" not in txt
        checks["if_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in txt
        checks["if_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["if_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in txt
        checks["if_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in txt
        checks["if_no_confirm_stop"] = "confirm: user chose 止/返回" not in txt
        print("fail page #1: code=E-PART-PREP state_line=%s" % checks["if_fail_state_line"], flush=True)

        # 失败页默认焦点 = index 0【再试一次】：Enter → option=retry → 回 install 幕（progress=8）→ 第三次失败（不再自动重试）
        mark = sess.mark()
        sess.qmp.key("ret")
        if not sess.wait_for("user chose retry from failure page", 20, mark):
            fail("Enter on install-fail page (default focus 再试一次) did not log the retry choice; serial tail:\n"
                 + sess.serial_tail(30))
        if not sess.wait_scene("fail", args.install_timeout, mark):
            fail("retry from the install-fail page did not fail again in %ss; serial tail:\n%s" % (
                args.install_timeout, sess.serial_tail(50)))
        print("retry re-entered install and failed again (second install-fail page)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "02-fail-install-second", "IF2")
        since = sess.text_since(mark)
        checks["if_retry_event"] = "SY_UI_EVENT option=retry" in since
        checks["if_retry_logged"] = "user chose retry from failure page" in since
        checks["if_retry_install_state"] = INSTALL_FAIL_PROGRESS_STATE_LINE in since
        checks["if_retry_partitioning"] = since.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 1
        checks["if_retry_no_auto_retry"] = "auto retry once" not in since
        checks["if_retry_attempt_failed"] = since.count("install attempt failed: sy-gpt failed rc=1") == 1
        checks["if_retry_ui_code"] = since.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["if_retry_fail_state"] = INSTALL_FAIL_STATE_LINE in since

        # 第二次失败页：Tab（index 0【再试一次】→ index 1【换个 U 盘重做安装盘】）+ Enter → option=replace_usb → 安全关机
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        repl_ev = sess.wait_for("user chose replace_usb; sync + safe shutdown", 20, mark)
        checks["if_replace_usb_event"] = "SY_UI_EVENT option=replace_usb" in sess.text_since(mark)
        checks["if_replace_usb_logged"] = repl_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["if_qemu_powered_off"] = sess.p.poll() is not None
        print("replace_usb: logged=%s qemu_exited=%s (rc=%s)" % (
            repl_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["if_two_fail_states"] = full.count("SY_UI_STATE scene=fail ") == 2
        checks["if_two_fail_state_lines_exact"] = full.count(INSTALL_FAIL_STATE_LINE + "\n") == 2
        checks["if_two_ui_codes"] = full.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 2
        checks["if_two_ui_code_lines"] = full.count("SY_INSTALL_FAIL_UI code=") == 2
        checks["if_three_fail_lines"] = full.count("FAIL: sy-gpt failed rc=1") == 3
        checks["if_three_attempts"] = full.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 3
        checks["if_three_attempt_failed_logs"] = full.count("install attempt failed: sy-gpt failed rc=1") == 3
        checks["if_three_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 3
        checks["if_one_auto_retry"] = full.count("auto retry once") == 1
        checks["if_two_progress_state_lines"] = full.count(INSTALL_FAIL_PROGRESS_STATE_LINE + "\n") == 2
        checks["if_single_boot_state"] = full.count(INSTALL_FAIL_BOOT_STATE_LINE + "\n") == 1
        checks["if_single_disks_scene"] = full.count(INSTALL_FAIL_DISKS_STATE_LINE + "\n") == 1
        checks["if_single_confirm_scene"] = full.count(INSTALL_FAIL_CONFIRM_STATE_LINE + "\n") == 1
        checks["if_no_exit_event"] = "SY_UI_EVENT option=exit" not in full
        checks["if_no_safe_exit_logged"] = "user chose safe exit" not in full
        checks["if_no_redetect_event"] = "SY_UI_EVENT option=redetect" not in full
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    st1 = os.stat(target)
    tgt_after = (st1.st_size, st1.st_mtime_ns)
    checks["if_target_untouched"] = (tgt_before == tgt_after)
    print("== post-fail host checks: USB failure report (read-only target untouched) ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(INSTALL_FAIL_OK, flush=True)
    return 0


def run_gui_install_fail_exit(args, usb, work, shots, target, target_bytes):
    """图形安装幕失败页【安全退出】分支（--install-fail-exit-check）：QEMU 挂安装 U 盘 + 1 块只读空白 NVMe（nvme0）。

    前半段与 --install-fail-check 相同：目标盘以 -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on 只读挂载 →
    单盘默认选中（target=1，disks=2）→ disks 幕 Tab+Enter【一键立国】→ 容量预检过 → 确认幕鼠标点【准 / 继续】→
    铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读目标盘（rc=1）→ fail "sy-gpt failed rc=1" →
    AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code "sy-gpt failed rc=1" = E-PART-PREP →
    ui_show_fail "E-PART-PREP" … "retry,replace_usb,exit"（默认焦点 index 0【再试一次】）。
    区别在失败页按键：不按 Enter 选【再试一次】，而是 Tab（0 → 1【换个 U 盘重做安装盘】）→ Tab（1 → 2【安全退出】）
    → Enter → SY_UI_EVENT option=exit → user chose safe exit → ui_stop_process → ui_cleanup_mounts → sync →
    poweroff -f，QEMU 自行掉电退出（不得走 option=retry / option=replace_usb）。
    只读目标盘宿主侧运行前后 (size, mtime_ns) 不变；不落盘、不跑 stage2。"""
    expect_reason = INSTALL_FAIL_REASON
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/nvme0n1 sectors=%d (%dMiB)" % (sectors, mib)
    print("GUI install-fail-exit smoke: usb=%s (%d bytes) target=%s (%d bytes, readonly=on) sectors=%d (%d MiB)" % (
        args.usb, usb, target, target_bytes, sectors, mib), flush=True)
    st0 = os.stat(target)
    tgt_before = (st0.st_size, st0.st_mtime_ns)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, readonly=True),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（单盘只读目标盘自动选中 target=1；disks=2 = 1 内置硬盘 + 1 锁定「安装 U 盘」行）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (single read-only NVMe target)", flush=True)
        txt = sess.text()
        checks["fx_boot_state_line"] = INSTALL_FAIL_BOOT_STATE_LINE in txt
        checks["fx_disks_state_line"] = INSTALL_FAIL_DISKS_STATE_LINE in txt
        checks["fx_single_candidate"] = (txt.count("candidate target: /dev/nvme") == 1) and (cand in txt)
        checks["fx_single_disk_default"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in txt
        checks["fx_no_install_before_confirm"] = ("confirm page shown" not in txt) and (
            "SY_UI_EVENT install" not in txt)

        # disks 幕：Tab 移到【一键立国】→ Enter → 容量预检 → 确认幕（还没动盘）
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("Tab+Enter on disks did not reach confirm scene; serial tail:\n" + sess.serial_tail(40))
        print("scene confirm reached via keyboard Tab+Enter", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["fx_install_event_logged"] = "SY_UI_EVENT install" in since
        checks["fx_confirm_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        checks["fx_confirm_capacity_ok"] = ("target capacity ok: %d MiB >= required 8256 MiB" % mib) in since
        checks["fx_no_install_before_click"] = "SY_UI_STATE scene=install" not in since

        # 确认幕只能鼠标物理点击【准 / 继续】（键盘 Enter 默认焦点【止】只取消）：点击后进入铸基 install 幕
        cx, cy, rect = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx, cy, rect), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx, cy)
        if not sess.wait_scene("install", 25, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(30))
        print("scene install reached via physical pointer click", flush=True)

        # 铸基阶段：sy-gpt 失败 → 自动重试一次 → 第二次仍失败 → install 幕失败页（retry,replace_usb,exit）
        if not sess.wait_scene("fail", args.install_timeout, mark):
            fail("install did not reach the E-PART-PREP fail page in %ss; serial tail:\n%s" % (
                args.install_timeout, sess.serial_tail(50)))
        print("scene fail reached after two sy-gpt failures (install-fail page)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-fail-install-exit-page", "FX1")
        since = sess.text_since(mark)
        txt = sess.text()
        checks["fx_confirm_pointer_click"] = ("confirm: received physical click event" in since) and (
            "confirm: physical click verified; starting graphical install" in since)
        checks["fx_install_start_state_line"] = INSTALL_FAIL_START_STATE_LINE in since
        checks["fx_install_progress_state_line"] = INSTALL_FAIL_PROGRESS_STATE_LINE in since
        checks["fx_partitioning_logged"] = since.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["fx_fail_scene_reached"] = "SY_UI_STATE scene=fail " in since
        checks["fx_fail_state_line"] = INSTALL_FAIL_STATE_LINE in since
        checks["fx_auto_retry_logged"] = "auto retry once (graphical progress remains monotonic)" in since
        checks["fx_attempt_failed_logged"] = since.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["fx_fail_lines_two"] = since.count("FAIL: sy-gpt failed rc=1") == 2
        checks["fx_reason_lines_two"] = since.count("SY_INSTALL_FAIL reason=sy-gpt failed rc=1") == 2
        checks["fx_fail_ui_code_logged"] = since.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["fx_log_saved_esp"] = (since.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2) and (
            "where=esp:/dev/sda1" in since)
        checks["fx_no_sy_gpt_verify_ok"] = "sy-gpt: verify=ok" not in txt
        checks["fx_no_other_board_codes"] = all(("code=" + c) not in txt for c in (
            "E-DISK-SMALL", "E-DISK-4KN", "E-NO-DISK", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-PART-WAIT", "E-WRITE", "E-DATA", "E-INSTALL"))
        checks["fx_no_done_scene"] = "SY_UI_STATE scene=done" not in txt
        checks["fx_no_stay_scene"] = "SY_UI_STATE scene=stay" not in txt
        checks["fx_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in txt
        checks["fx_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["fx_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in txt
        checks["fx_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in txt
        checks["fx_no_confirm_stop"] = "confirm: user chose 止/返回" not in txt
        print("fail page #1: code=E-PART-PREP state_line=%s (next: Tab+Tab+Enter -> 安全退出)" % (
            checks["fx_fail_state_line"]), flush=True)

        # 失败页三按钮：index 0【再试一次】/ index 1【换个 U 盘重做安装盘】/ index 2【安全退出】：
        # Tab ×2（0 → 1 → 2）+ Enter → option=exit → user chose safe exit → poweroff -f（QEMU 掉电退出）。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        exit_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["fx_exit_event"] = "SY_UI_EVENT option=exit" in sess.text_since(mark)
        checks["fx_safe_exit_logged"] = exit_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["fx_qemu_powered_off"] = sess.p.poll() is not None
        print("exit: logged=%s qemu_exited=%s (rc=%s)" % (
            exit_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["fx_single_fail_state"] = full.count("SY_UI_STATE scene=fail ") == 1
        checks["fx_single_fail_state_line_exact"] = full.count(INSTALL_FAIL_STATE_LINE + "\n") == 1
        checks["fx_one_ui_code"] = full.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["fx_one_ui_code_line"] = full.count("SY_INSTALL_FAIL_UI code=") == 1
        checks["fx_two_fail_lines"] = full.count("FAIL: sy-gpt failed rc=1") == 2
        checks["fx_two_attempts"] = full.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["fx_two_attempt_failed_logs"] = full.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["fx_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["fx_one_auto_retry"] = full.count("auto retry once") == 1
        checks["fx_one_progress_state_line"] = full.count(INSTALL_FAIL_PROGRESS_STATE_LINE + "\n") == 1
        checks["fx_single_boot_state"] = full.count(INSTALL_FAIL_BOOT_STATE_LINE + "\n") == 1
        checks["fx_single_disks_scene"] = full.count(INSTALL_FAIL_DISKS_STATE_LINE + "\n") == 1
        checks["fx_single_confirm_scene"] = full.count(INSTALL_FAIL_CONFIRM_STATE_LINE + "\n") == 1
        checks["fx_no_retry_event"] = "SY_UI_EVENT option=retry" not in full
        checks["fx_no_retry_logged"] = "user chose retry from failure page" not in full
        checks["fx_no_replace_usb_event"] = "SY_UI_EVENT option=replace_usb" not in full
        checks["fx_no_replace_usb_logged"] = "user chose replace_usb" not in full
        checks["fx_no_redetect_event"] = "SY_UI_EVENT option=redetect" not in full
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    st1 = os.stat(target)
    tgt_after = (st1.st_size, st1.st_mtime_ns)
    checks["fx_target_untouched"] = (tgt_before == tgt_after)
    print("== post-fail host checks: USB failure report (read-only target untouched) ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(INSTALL_FAIL_EXIT_OK, flush=True)
    return 0


def run_gui_fail_esc(args, usb, work, shots, target, target_bytes):
    """图形安装幕失败页 Esc【安全退出】分支（--fail-esc-check）：QEMU 挂安装 U 盘 + 1 块只读空白 NVMe（nvme0）。

    前半段与 --install-fail-exit-check 相同：目标盘以 -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on
    只读挂载 → 单盘默认选中（target=1，disks=2）→ disks 幕 Tab+Enter【一键立国】→ 容量预检过 → 确认幕鼠标点
    【准 / 继续】→ 铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读目标盘（rc=1）→
    fail "sy-gpt failed rc=1" → AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code
    "sy-gpt failed rc=1" = E-PART-PREP → ui_show_fail "E-PART-PREP" … "retry,replace_usb,exit"
    （默认焦点 index 0【再试一次】）。
    区别在失败页按键：一次 Tab 都不按、也不按 Enter，直接按 Esc → sy-yingshi-ui.c keyboard_key 的
    scene_is("fail") 臂 → trigger_button(B_EXIT) → SY_UI_EVENT option=exit →
    ui_wait_event debug: got [option=exit] → user chose safe exit → ui_stop_process → ui_cleanup_mounts →
    sync → poweroff -f，QEMU 自行掉电退出（Esc 无视焦点：焦点虽停在 index 0【再试一次】，也不得走
    option=retry / option=replace_usb）。只读目标盘宿主侧运行前后 (size, mtime_ns) 不变；不落盘、不跑 stage2。"""
    expect_reason = INSTALL_FAIL_REASON
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/nvme0n1 sectors=%d (%dMiB)" % (sectors, mib)
    print("GUI fail-esc smoke: usb=%s (%d bytes) target=%s (%d bytes, readonly=on) sectors=%d (%d MiB)" % (
        args.usb, usb, target, target_bytes, sectors, mib), flush=True)
    st0 = os.stat(target)
    tgt_before = (st0.st_size, st0.st_mtime_ns)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, readonly=True),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（单盘只读目标盘自动选中 target=1；disks=2 = 1 内置硬盘 + 1 锁定「安装 U 盘」行）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (single read-only NVMe target)", flush=True)
        txt = sess.text()
        checks["fe_boot_state_line"] = INSTALL_FAIL_BOOT_STATE_LINE in txt
        checks["fe_disks_state_line"] = INSTALL_FAIL_DISKS_STATE_LINE in txt
        checks["fe_single_candidate"] = (txt.count("candidate target: /dev/nvme") == 1) and (cand in txt)
        checks["fe_single_disk_default"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in txt
        checks["fe_no_install_before_confirm"] = ("confirm page shown" not in txt) and (
            "SY_UI_EVENT install" not in txt)

        # disks 幕：Tab 移到【一键立国】→ Enter → 容量预检 → 确认幕（还没动盘）
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("Tab+Enter on disks did not reach confirm scene; serial tail:\n" + sess.serial_tail(40))
        print("scene confirm reached via keyboard Tab+Enter", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["fe_install_event_logged"] = "SY_UI_EVENT install" in since
        checks["fe_confirm_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        checks["fe_confirm_capacity_ok"] = ("target capacity ok: %d MiB >= required 8256 MiB" % mib) in since
        checks["fe_confirm_page_shown"] = (
            "confirm page shown for /dev/nvme0n1 (waiting for physical click on 准)" in since)
        checks["fe_no_install_before_click"] = "SY_UI_STATE scene=install" not in since
        checks["fe_no_confirm_event_before_click"] = "SY_UI_EVENT confirm" not in since
        checks["fe_no_click_before_click"] = "confirm: received physical click event" not in since

        # 确认幕只能鼠标物理点击【准 / 继续】（键盘 Enter 默认焦点【止】只取消）：点击后进入铸基 install 幕
        cx, cy, rect = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx, cy, rect), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx, cy)
        if not sess.wait_scene("install", 25, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(30))
        print("scene install reached via physical pointer click", flush=True)

        # 铸基阶段：sy-gpt 失败 → 自动重试一次 → 第二次仍失败 → install 幕失败页（retry,replace_usb,exit）
        if not sess.wait_scene("fail", args.install_timeout, mark):
            fail("install did not reach the E-PART-PREP fail page in %ss; serial tail:\n%s" % (
                args.install_timeout, sess.serial_tail(50)))
        print("scene fail reached after two sy-gpt failures (install-fail page)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-fail-install-esc-page", "FE1")
        since = sess.text_since(mark)
        txt = sess.text()
        checks["fe_confirm_pointer_click"] = ("confirm: received physical click event" in since) and (
            "confirm: physical click verified; starting graphical install" in since)
        checks["fe_install_start_state_line"] = INSTALL_FAIL_START_STATE_LINE in since
        checks["fe_install_progress_state_line"] = INSTALL_FAIL_PROGRESS_STATE_LINE in since
        checks["fe_partitioning_logged"] = since.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["fe_fail_scene_reached"] = "SY_UI_STATE scene=fail " in since
        checks["fe_fail_state_line"] = INSTALL_FAIL_STATE_LINE in since
        checks["fe_auto_retry_logged"] = "auto retry once (graphical progress remains monotonic)" in since
        checks["fe_attempt_failed_logged"] = since.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["fe_fail_lines_two"] = since.count("FAIL: sy-gpt failed rc=1") == 2
        checks["fe_reason_lines_two"] = since.count("SY_INSTALL_FAIL reason=sy-gpt failed rc=1") == 2
        checks["fe_fail_ui_code_logged"] = since.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["fe_log_saved_esp"] = (since.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2) and (
            "where=esp:/dev/sda1" in since)
        checks["fe_no_sy_gpt_verify_ok"] = "sy-gpt: verify=ok" not in txt
        checks["fe_no_other_board_codes"] = all(("code=" + c) not in txt for c in (
            "E-DISK-SMALL", "E-DISK-4KN", "E-NO-DISK", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-PART-WAIT", "E-WRITE", "E-DATA", "E-INSTALL"))
        checks["fe_no_done_scene"] = "SY_UI_STATE scene=done" not in txt
        checks["fe_no_stay_scene"] = "SY_UI_STATE scene=stay" not in txt
        checks["fe_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in txt
        checks["fe_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["fe_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in txt
        checks["fe_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in txt
        checks["fe_no_confirm_stop"] = "confirm: user chose 止/返回" not in txt
        checks["fe_no_exit_before_esc"] = "SY_UI_EVENT option=exit" not in txt
        print("fail page: code=E-PART-PREP focus=再试一次(index 0); next: Esc without any Tab -> 安全退出", flush=True)

        # 失败页按键：0 次 Tab、0 次 Enter，直接 Esc → keyboard_key scene_is("fail") → trigger_button(B_EXIT) →
        # option=exit → user chose safe exit → poweroff -f（QEMU 掉电退出）。
        mark = sess.mark()
        sess.qmp.key("esc")
        exit_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["fe_exit_event"] = "SY_UI_EVENT option=exit" in sess.text_since(mark)
        checks["fe_exit_debug_logged"] = (
            "[sy-install] ui_wait_event debug: got [option=exit]" in sess.text_since(mark))
        checks["fe_safe_exit_logged"] = exit_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["fe_qemu_powered_off"] = sess.p.poll() is not None
        print("exit: logged=%s qemu_exited=%s (rc=%s)" % (
            exit_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["fe_single_boot_state"] = full.count(INSTALL_FAIL_BOOT_STATE_LINE + "\n") == 1
        checks["fe_single_disks_scene"] = full.count(INSTALL_FAIL_DISKS_STATE_LINE + "\n") == 1
        checks["fe_single_confirm_scene"] = full.count(INSTALL_FAIL_CONFIRM_STATE_LINE + "\n") == 1
        checks["fe_single_fail_state"] = full.count("SY_UI_STATE scene=fail ") == 1
        checks["fe_single_fail_state_line_exact"] = full.count(INSTALL_FAIL_STATE_LINE + "\n") == 1
        checks["fe_confirm_events_one"] = full.count("SY_UI_EVENT confirm") == 1
        checks["fe_click_logged_one"] = full.count("confirm: received physical click event") == 1
        checks["fe_one_ui_code"] = full.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["fe_one_ui_code_line"] = full.count("SY_INSTALL_FAIL_UI code=") == 1
        checks["fe_two_fail_lines"] = full.count("FAIL: sy-gpt failed rc=1") == 2
        checks["fe_two_attempts"] = full.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["fe_two_attempt_failed_logs"] = full.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["fe_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["fe_one_auto_retry"] = full.count("auto retry once") == 1
        checks["fe_one_progress_state_line"] = full.count(INSTALL_FAIL_PROGRESS_STATE_LINE + "\n") == 1
        checks["fe_one_install_start_line"] = full.count(INSTALL_FAIL_START_STATE_LINE + "\n") == 1
        checks["fe_exit_event_once"] = full.count("SY_UI_EVENT option=exit") == 1
        checks["fe_safe_exit_once"] = full.count("user chose safe exit") == 1
        checks["fe_no_retry_event"] = "SY_UI_EVENT option=retry" not in full
        checks["fe_no_retry_logged"] = "user chose retry from failure page" not in full
        checks["fe_no_replace_usb_event"] = "SY_UI_EVENT option=replace_usb" not in full
        checks["fe_no_replace_usb_logged"] = "user chose replace_usb" not in full
        checks["fe_no_redetect_event"] = "SY_UI_EVENT option=redetect" not in full
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    st1 = os.stat(target)
    tgt_after = (st1.st_size, st1.st_mtime_ns)
    checks["fe_target_untouched"] = (tgt_before == tgt_after)
    print("== post-fail host checks: USB failure report (read-only target untouched) ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(FAIL_ESC_OK, flush=True)
    return 0


def run_gui_confirm_esc(args, usb, work, shots, target, target_bytes):
    """图形清盘确认幕 Esc【止 / 返回】+ 键盘禁入【准 / 继续】分支（--confirm-esc-check）：只读空白 NVMe（nvme0）。

    目标盘以 -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on 只读挂载（单盘、过 8256 MiB 容量预检）。
    ① disks 幕 Tab+Enter → 确认幕 #1 → 按 Esc（keyboard_key: scene=confirm 时 KEY_ESC → trigger_button(B_STOP)
       → send_event("stop")）→ SY_UI_EVENT stop → ui confirm event: [stop] → confirm: user chose 止/返回,
       returning to disk selection → 重新探测（单选盘再次默认选中）→ 回 disks 幕（第二条 disks 状态行）。
       全程不得出现 SY_UI_EVENT confirm / confirm: received physical click event / scene=install。
    ② 再 Tab+Enter → 确认幕 #2 → 连按 3 次 Tab + Enter：焦点只能在【止 / 返回】index 0（Tab 跳过 mouse_only=1 的
       【准 / 继续】，Enter 只触发非 mouse_only 按钮）→ 仍走 stop 回 disks 幕；若键盘能确认则应落到 confirm/install。
    ③ 第三次 Tab+Enter → 确认幕 #3 → 鼠标物理点击【准 / 继续】(confirm_button_center) → SY_UI_EVENT confirm →
       铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读盘（rc=1）→ fail "sy-gpt failed rc=1" →
       AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code → E-PART-PREP →
       ui_show_fail "E-PART-PREP" … "retry,replace_usb,exit" → 失败页 Tab+Tab+Enter【安全退出】→ SY_UI_EVENT option=exit
       → user chose safe exit → ui_stop_process → ui_cleanup_mounts → sync → poweroff -f，QEMU 自行掉电退出。
    只读目标盘宿主侧运行前后 (st_size, st_mtime_ns) 不变；不落盘、不跑 stage2。"""
    expect_reason = INSTALL_FAIL_REASON
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/nvme0n1 sectors=%d (%dMiB)" % (sectors, mib)
    print("GUI confirm-esc smoke: usb=%s (%d bytes) target=%s (%d bytes, readonly=on) sectors=%d (%d MiB)" % (
        args.usb, usb, target, target_bytes, sectors, mib), flush=True)
    st0 = os.stat(target)
    tgt_before = (st0.st_size, st0.st_mtime_ns)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, readonly=True),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（单盘只读目标盘自动选中 target=1；disks=2 = 1 内置硬盘 + 1 锁定「安装 U 盘」行）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (single read-only NVMe target)", flush=True)
        txt = sess.text()
        checks["ce_boot_state_line"] = INSTALL_FAIL_BOOT_STATE_LINE in txt
        checks["ce_disks_state_line"] = INSTALL_FAIL_DISKS_STATE_LINE in txt
        checks["ce_single_candidate"] = (txt.count("candidate target: /dev/nvme") == 1) and (cand in txt)
        checks["ce_single_disk_default"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in txt
        checks["ce_no_confirm_before_key"] = ("confirm page shown" not in txt) and (
            "SY_UI_EVENT install" not in txt)

        # ① 第一次确认幕：Esc → 止 / 返回（绝不得走 confirm；还没动盘）
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("Tab+Enter on disks did not reach confirm scene #1; serial tail:\n" + sess.serial_tail(40))
        print("scene confirm #1 reached via keyboard Tab+Enter", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["ce_confirm1_event_logged"] = "SY_UI_EVENT install" in since
        checks["ce_confirm1_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        checks["ce_confirm1_capacity_ok"] = ("target capacity ok: %d MiB >= required 8256 MiB" % mib) in since
        checks["ce_confirm1_page_shown"] = (
            "confirm page shown for /dev/nvme0n1 (waiting for physical click on 准)" in since)
        checks["ce_no_install_before_esc"] = "SY_UI_STATE scene=install" not in since
        mark = sess.mark()
        sess.qmp.key("esc")
        if not sess.wait_for("confirm: user chose 止/返回, returning to disk selection", 20, mark):
            fail("Esc on confirm #1 did not trigger 止 / 返回; serial tail:\n" + sess.serial_tail(40))
        if not sess.wait_scene("disks", 15, mark):
            fail("止 / 返回 (Esc) did not return to disks scene; serial tail:\n" + sess.serial_tail(40))
        print("confirm #1 Esc -> 止/返回 -> disks scene", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["ce_esc1_event_stop"] = "SY_UI_EVENT stop" in since
        checks["ce_esc1_confirm_event_stop"] = "ui confirm event: [stop]" in since
        checks["ce_esc1_disks_state"] = INSTALL_FAIL_DISKS_STATE_LINE in since
        checks["ce_esc1_reprobes_single"] = since.count(
            "single NVMe disk default-selected in UI: /dev/nvme0n1") == 1
        checks["ce_esc1_no_confirm_event"] = "SY_UI_EVENT confirm" not in since
        checks["ce_esc1_no_click"] = "confirm: received physical click event" not in since
        snapshot(sess, shots, "01-disks-after-confirm-esc", "CE1")

        # ② 第二次确认幕：连按 3 次 Tab + Enter —— Tab 跳过 mouse_only【准 / 继续】，Enter 只能落【止 / 返回】
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("second Tab+Enter on disks did not reach confirm scene #2; serial tail:\n" + sess.serial_tail(40))
        print("scene confirm #2 reached via keyboard Tab+Enter", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["ce_confirm2_event_logged"] = "SY_UI_EVENT install" in since
        checks["ce_confirm2_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.4)
        sess.qmp.key("tab")
        time.sleep(0.4)
        sess.qmp.key("tab")
        time.sleep(0.4)
        sess.qmp.key("ret")
        if not sess.wait_for("confirm: user chose 止/返回, returning to disk selection", 20, mark):
            fail("Tab x3 + Enter on confirm #2 did not stay on 止 / 返回 (keyboard must never reach 准 / 继续); "
                 "serial tail:\n" + sess.serial_tail(40))
        if not sess.wait_scene("disks", 15, mark):
            fail("止 / 返回 (Tab x3 + Enter) did not return to disks scene; serial tail:\n" + sess.serial_tail(40))
        print("confirm #2 Tab x3 + Enter -> still 止/返回 (准 / 继续 is mouse-only) -> disks scene", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["ce_tabguard_event_stop"] = "SY_UI_EVENT stop" in since
        checks["ce_tabguard_confirm_event_stop"] = "ui confirm event: [stop]" in since
        checks["ce_tabguard_disks_state"] = INSTALL_FAIL_DISKS_STATE_LINE in since
        checks["ce_tabguard_reprobes_single"] = since.count(
            "single NVMe disk default-selected in UI: /dev/nvme0n1") == 1
        checks["ce_tabguard_no_confirm_event"] = "SY_UI_EVENT confirm" not in sess.text()
        checks["ce_tabguard_no_click"] = "confirm: received physical click event" not in sess.text()
        checks["ce_tabguard_no_install_scene"] = "SY_UI_STATE scene=install" not in sess.text()

        # ③ 第三次确认幕：只能鼠标物理点击【准 / 继续】→ confirm → 铸基 install → sy-gpt 失败 → 失败页 → 安全退出
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("third Tab+Enter on disks did not reach confirm scene #3; serial tail:\n" + sess.serial_tail(40))
        print("scene confirm #3 reached via keyboard Tab+Enter", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["ce_confirm3_event_logged"] = "SY_UI_EVENT install" in since
        checks["ce_confirm3_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        cx, cy, rect = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx, cy, rect), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx, cy)
        if not sess.wait_scene("install", 25, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(30))
        print("scene install reached via physical pointer click", flush=True)
        if not sess.wait_scene("fail", args.install_timeout, mark):
            fail("install did not reach the E-PART-PREP fail page in %ss; serial tail:\n%s" % (
                args.install_timeout, sess.serial_tail(50)))
        print("scene fail reached after two sy-gpt failures (install-fail page)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "02-fail-install-exit-page", "CE2")
        since = sess.text_since(mark)
        txt = sess.text()
        checks["ce_confirm_pointer_click"] = ("confirm: received physical click event" in since) and (
            "confirm: physical click verified; starting graphical install" in since)
        checks["ce_install_start_state_line"] = INSTALL_FAIL_START_STATE_LINE in since
        checks["ce_install_progress_state_line"] = INSTALL_FAIL_PROGRESS_STATE_LINE in since
        checks["ce_partitioning_logged"] = since.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["ce_fail_scene_reached"] = "SY_UI_STATE scene=fail " in since
        checks["ce_fail_state_line"] = INSTALL_FAIL_STATE_LINE in since
        checks["ce_auto_retry_logged"] = "auto retry once (graphical progress remains monotonic)" in since
        checks["ce_attempt_failed_logged"] = since.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["ce_fail_lines_two"] = since.count("FAIL: sy-gpt failed rc=1") == 2
        checks["ce_reason_lines_two"] = since.count("SY_INSTALL_FAIL reason=sy-gpt failed rc=1") == 2
        checks["ce_fail_ui_code_logged"] = since.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["ce_log_saved_esp"] = (since.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2) and (
            "where=esp:/dev/sda1" in since)
        checks["ce_no_sy_gpt_verify_ok"] = "sy-gpt: verify=ok" not in txt
        checks["ce_no_other_board_codes"] = all(("code=" + c) not in txt for c in (
            "E-DISK-SMALL", "E-DISK-4KN", "E-NO-DISK", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-PART-WAIT", "E-WRITE", "E-DATA", "E-INSTALL"))
        checks["ce_no_done_scene"] = "SY_UI_STATE scene=done" not in txt
        checks["ce_no_stay_scene"] = "SY_UI_STATE scene=stay" not in txt
        checks["ce_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in txt
        checks["ce_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["ce_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in txt
        checks["ce_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in txt
        print("fail page: code=E-PART-PREP state_line=%s (next: Tab+Tab+Enter -> 安全退出)" % (
            checks["ce_fail_state_line"]), flush=True)

        # 失败页三按钮（retry,replace_usb,exit）：Tab ×2（0 → 1 → 2【安全退出】）+ Enter → option=exit → 安全关机。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        exit_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["ce_exit_event"] = "SY_UI_EVENT option=exit" in sess.text_since(mark)
        checks["ce_safe_exit_logged"] = exit_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["ce_qemu_powered_off"] = sess.p.poll() is not None
        print("exit: logged=%s qemu_exited=%s (rc=%s)" % (
            exit_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["ce_single_boot_state"] = full.count(INSTALL_FAIL_BOOT_STATE_LINE + "\n") == 1
        checks["ce_disks_state_three"] = full.count(INSTALL_FAIL_DISKS_STATE_LINE + "\n") == 3
        checks["ce_confirm_state_three"] = full.count(INSTALL_FAIL_CONFIRM_STATE_LINE + "\n") == 3
        checks["ce_single_fail_state"] = full.count("SY_UI_STATE scene=fail ") == 1
        checks["ce_single_fail_state_line_exact"] = full.count(INSTALL_FAIL_STATE_LINE + "\n") == 1
        checks["ce_confirm_page_three"] = full.count(
            "confirm page shown for /dev/nvme0n1 (waiting for physical click on 准)") == 3
        checks["ce_disks_install_event_three"] = full.count("SY_UI_EVENT install") == 3
        checks["ce_stop_events_two"] = full.count("SY_UI_EVENT stop") == 2
        checks["ce_stop_confirm_events_two"] = full.count("ui confirm event: [stop]") == 2
        checks["ce_stop_logged_two"] = full.count(
            "confirm: user chose 止/返回, returning to disk selection") == 2
        checks["ce_reprobe_default_three"] = full.count(
            "single NVMe disk default-selected in UI: /dev/nvme0n1") == 3
        checks["ce_confirm_events_one"] = full.count("SY_UI_EVENT confirm") == 1
        checks["ce_click_logged_one"] = full.count("confirm: received physical click event") == 1
        checks["ce_click_verified_one"] = full.count(
            "confirm: physical click verified; starting graphical install") == 1
        checks["ce_one_ui_code"] = full.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["ce_one_ui_code_line"] = full.count("SY_INSTALL_FAIL_UI code=") == 1
        checks["ce_two_fail_lines"] = full.count("FAIL: sy-gpt failed rc=1") == 2
        checks["ce_two_attempts"] = full.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["ce_two_attempt_failed_logs"] = full.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["ce_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["ce_one_auto_retry"] = full.count("auto retry once") == 1
        checks["ce_one_progress_state_line"] = full.count(INSTALL_FAIL_PROGRESS_STATE_LINE + "\n") == 1
        checks["ce_one_install_start_line"] = full.count(INSTALL_FAIL_START_STATE_LINE + "\n") == 1
        checks["ce_exit_event_once"] = full.count("SY_UI_EVENT option=exit") == 1
        checks["ce_safe_exit_once"] = full.count("user chose safe exit") == 1
        checks["ce_no_retry_event"] = "SY_UI_EVENT option=retry" not in full
        checks["ce_no_retry_logged"] = "user chose retry from failure page" not in full
        checks["ce_no_replace_usb_event"] = "SY_UI_EVENT option=replace_usb" not in full
        checks["ce_no_replace_usb_logged"] = "user chose replace_usb" not in full
        checks["ce_no_redetect_event"] = "SY_UI_EVENT option=redetect" not in full
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    st1 = os.stat(target)
    tgt_after = (st1.st_size, st1.st_mtime_ns)
    checks["ce_target_untouched"] = (tgt_before == tgt_after)
    print("== post-exit host checks: USB failure report (read-only target untouched) ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(CONFIRM_ESC_OK, flush=True)
    return 0


def run_gui_fail_kill(args, usb, work, shots, target, target_bytes):
    """图形失败幕看门狗重启恢复冒烟（--fail-kill-check）：fail 幕被 kill 一次 → 看门狗重启重绘 → 仍可重新检测/安全退出。

    需要 --usb 是测试副本：grub.cfg 的 linux 行带 sy.ui-kill-test=fail:1（仅测试钩子，正常启动不出现）。
    流程：4 GiB 小盘 → disks → Tab+Enter → 容量预检拒绝 → fail 幕（E-DISK-SMALL）
      → init.sh fail 等待循环的自测钩子在 fail 幕 kill -9 图形前端 → ui_revive_ui
        → SY_UI_RESTART scene=fail attempt=1 → SY_UI_RESTARTED scene=fail attempt=1 pid=…
        → 新前端读 /run/sy-ui.state 重绘失败页（再打印一条 SY_UI_STATE scene=fail target=1 progress=0 disks=2）
      → Enter（默认焦点【重新检测】）→ SY_UI_EVENT option=redetect → exec /init（cmdline 重新解析，fail:1 再次布防）
      → disks → Tab+Enter → 第二次 fail（E-DISK-SMALL）→ 再次 kill + 重启 attempt=1 + 重绘
      → Tab（【重新检测】→【安全退出】）+ Enter → SY_UI_EVENT option=exit → 安全关机（QEMU 掉电退出）。
    目标盘零写入（头 16 MiB + 尾 4 KiB），失败报告写进 U 盘 ESP（meta=result=fail, reason 匹配）。"""
    spec = NEGATIVE_MODES["small-disk"]
    armed_needle = "gui: SELFTEST ONLY sy.ui-kill-test armed for scene(s): fail:1"
    kill_needle = "SY_UI_SELFTEST_KILL scene=fail pid="
    restart_needle = "SY_UI_RESTART scene=fail attempt=1"
    restarted_needle = "SY_UI_RESTARTED scene=fail attempt=1 pid="
    warn_needle = "WARN graphical UI exited unexpectedly (pid="
    fail_state = "SY_UI_STATE scene=fail target=1 progress=0 disks=2"
    print("GUI fail-kill smoke: usb=%s (%d bytes) target=%s (%.1f GiB) kill=fail:1" % (
        args.usb, usb, target, target_bytes / float(1024 ** 3)), flush=True)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path), log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        if armed_needle not in sess.text():
            fail("--fail-kill-check needs a test USB copy whose grub.cfg linux line carries "
                 "sy.ui-kill-test=fail:1 (no 'armed for scene(s): fail:1' on the serial); serial tail:\n"
                 + sess.serial_tail(30))
        checks["fk_selftest_armed"] = True
        sess.connect_qmp(15)
        # 幕一 → 幕二：单 4 GiB 小盘默认选中 → disks
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-disks", "FK1")

        # Tab: 刷新 -> 一键立国 ; Enter 请求安装 → 容量预检在清盘确认前拒绝 → 图形失败幕
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        snapshot(sess, shots, "02-disks-focus-install", "FK2")
        sess.qmp.key("ret")
        if not sess.wait_scene("fail", 120, mark):
            fail("Tab+Enter on disks did not reach fail scene; serial tail:\n" + sess.serial_tail(40))
        print("scene fail reached via Tab+Enter (preflight refused before confirm)", flush=True)
        # fail 幕等待点：init.sh 的自测钩子 kill -9 图形前端 → 看门狗重启 attempt=1 → 新前端重绘失败页。
        if not wait_restarts(sess, "fail", 1, 30):
            fail("watchdog did not restart the graphical UI in fail scene; serial tail:\n" + sess.serial_tail(40))
        print("watchdog restarted UI in fail scene (1)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "03-fail-after-restart", "FK3")
        txt = sess.text()
        checks["fk_kill_logged_first"] = kill_needle in txt
        checks["fk_restart_logged_first"] = restart_needle in txt
        checks["fk_restarted_logged_first"] = restarted_needle in txt
        checks["fk_warn_exit_logged_first"] = (warn_needle in txt) and ("scene=fail); restarting attempt=1/2" in txt)
        checks["fk_fail_state_redrawn_after_restart1"] = txt.count(fail_state) == 2
        print("fail scene after restart 1: kill=%s restarted=%s state_lines=%d" % (
            checks["fk_kill_logged_first"], checks["fk_restarted_logged_first"],
            txt.count(fail_state)), flush=True)

        # 失败幕（重启后的新前端）默认焦点仍是【重新检测】：Enter → option=redetect → exec /init 重检。
        mark = sess.mark()
        sess.qmp.key("ret")
        if not sess.wait_for("redetect: restarting installer detection (exec /init)", 20, mark):
            fail("Enter on the restarted fail scene did not trigger 重新检测; serial tail:\n" + sess.serial_tail(30))
        checks["fk_redetect_event"] = "SY_UI_EVENT option=redetect" in sess.text_since(mark)
        if not sess.wait_scene("disks", args.select_timeout, mark):
            fail("redetect did not return to disks scene in %ss; serial tail:\n%s" % (
                args.select_timeout, sess.serial_tail(40)))
        print("redetect returned to disks scene", flush=True)
        checks["fk_rearmed_after_redetect"] = sess.text().count(armed_needle) == 2
        time.sleep(0.8)
        snapshot(sess, shots, "04-disks-after-redetect", "FK4")

        # 重检后再次 Tab+Enter：同一预检再次拒绝 → 第二次 fail → cmdline 再次布防 → 再杀一次 + 重启 attempt=1。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("fail", 120, mark):
            fail("second Tab+Enter after redetect did not reach fail scene; serial tail:\n" + sess.serial_tail(40))
        print("second fail reached via Tab+Enter", flush=True)
        if not wait_restarts(sess, "fail", 2, 30):
            fail("watchdog did not restart the graphical UI in fail scene the second time; serial tail:\n"
                 + sess.serial_tail(40))
        print("watchdog restarted UI in fail scene (2)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "05-fail-second-after-restart", "FK5")
        txt = sess.text()
        checks["fk_kill_logged_second"] = txt.count(kill_needle) == 2
        checks["fk_restarted_logged_second"] = txt.count(restarted_needle) == 2
        checks["fk_fail_state_redrawn_after_restart2"] = txt.count(fail_state) == 4

        # 第二次 fail（重启后的新前端）：Tab 从【重新检测】移到【安全退出】，Enter → option=exit → 安全关机。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        exited_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["fk_exit_event"] = "SY_UI_EVENT option=exit" in sess.text_since(mark)
        checks["fk_safe_exit_logged"] = exited_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["fk_qemu_powered_off"] = sess.p.poll() is not None
        print("safe exit: user chose safe exit=%s qemu_exited=%s (rc=%s)" % (
            exited_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["fk_fail_state_line"] = fail_state in full
        checks["fk_candidate_logged"] = spec["candidate"] in full
        checks["fk_default_selected"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in full
        checks["fk_fail_reason_logged"] = ("SY_INSTALL_FAIL reason=" + spec["reason"]) in full
        checks["fk_fail_ui_code_logged"] = ("SY_INSTALL_FAIL_UI code=" + spec["code"]) in full
        checks["fk_log_saved_esp"] = ("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/" in full) and (
            "where=esp:/dev/sda1" in full)
        checks["fk_no_confirm_page"] = "confirm page shown" not in full
        checks["fk_no_install_scene"] = "SY_UI_STATE scene=install" not in full
        checks["fk_no_install_ok"] = "SY_INSTALL_OK" not in full
        checks["fk_no_install_prompt"] = "Type INSTALL to erase" not in full
        checks["fk_no_partitioning"] = "partitioning /dev/" not in full
        checks["fk_no_sy_gpt"] = "sy-gpt:" not in full
        checks["fk_two_ui_codes"] = full.count("SY_INSTALL_FAIL_UI code=" + spec["code"]) == 2
        checks["fk_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["fk_two_gui_boots"] = full.count("GUI mode enabled: efi-framebuffer + evdev") == 2
        checks["fk_two_kills"] = full.count(kill_needle) == 2
        checks["fk_two_restarts"] = full.count(restart_needle) == 2
        checks["fk_two_restarted"] = full.count(restarted_needle) == 2
        checks["fk_four_fail_state_lines"] = full.count(fail_state) == 4
        checks["fk_two_armed"] = full.count(armed_needle) == 2
        checks["fk_never_dead_fatal"] = "SY_UI_DEAD_FATAL" not in full
        checks["fk_never_giving_up"] = "giving up" not in full
        checks["fk_only_fail_scene_restarts"] = (full.count("SY_UI_RESTART scene=") == 2) and (
            full.count("SY_UI_RESTARTED scene=") == 2)
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    with open(target, "rb") as f:
        head = f.read(16 * 1024 * 1024)
        f.seek(-4096, os.SEEK_END)
        tail4k = f.read(4096)
    checks["fk_target_untouched_zero"] = (not any(head)) and (not any(tail4k))
    print("== post-fail host checks: USB failure report + untouched target ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, spec["expect_reason"]))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print("QEMU_GUI_FAIL_KILL_CHECK_OK (graphical fail scene watchdog: kill -9 UI once at fail -> "
          "SY_UI_RESTART scene=fail attempt=1 -> SY_UI_RESTARTED -> fail page redrawn from /run/sy-ui.state -> "
          "重新检测 exec /init -> second fail killed+restarted again -> 安全退出 poweroff; target untouched, "
          "USB failure report written; QEMU closed loop only; 3A6000 real-board unverified)", flush=True)
    return 0


def run_gui_fail_exit_click(args, usb, work, shots, target, target_bytes):
    """图形安装幕失败页鼠标点击【安全退出】分支（--fail-exit-click-check）：QEMU 挂安装 U 盘 + 1 块只读空白 NVMe（nvme0）。

    前半段与 --fail-esc-check 相同：目标盘以 -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on
    只读挂载 → 单盘默认选中（target=1，disks=2）→ disks 幕 Tab+Enter【一键立国】→ 容量预检过 → 确认幕鼠标点
    【准 / 继续】→ 铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读目标盘（rc=1）→
    fail "sy-gpt failed rc=1" → AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code
    "sy-gpt failed rc=1" = E-PART-PREP → ui_show_fail "E-PART-PREP" … "retry,replace_usb,exit"
    （失败页三按钮右对齐：再试一次 / 换个 U 盘重做安装盘 / 安全退出；默认焦点 index 0【再试一次】）。
    区别只在失败页选法：0 次 Tab、0 次 Enter、0 次 Esc，用鼠标左键点击第三按钮【安全退出】按钮中心
    （fail_exit_center() = (1122,696)，rect (1045,667,1200,726)：fail_layout("retry,replace_usb,exit")
    镜像 layout_build() fail 臂 + layout_buttons_row() 的 text_width_px 逐字形步进——CJK 30*26/46=16px、
    空格 9*26/46=5px、'U' 22*26/46=12px → 三钮宽 155 / 241 / 155，total=583 <= 1280-160 不走 shrink）→
    pointer_press 记 g_press_id=B_EXIT → pointer_release 同点命中 → trigger_button(B_EXIT) →
    send_event("option=exit") → SY_UI_EVENT option=exit → ui_wait_event debug: got [option=exit] →
    user chose safe exit → ui_stop_process → ui_cleanup_mounts → sync → poweroff -f，QEMU 自行掉电退出
    （点击坐标在【安全退出】自身矩形内、且不在前两枚按钮矩形内，绝不会误触 option=retry / option=replace_usb）。
    只读目标盘宿主侧运行前后 (size, mtime_ns) 不变；不落盘、不跑 stage2。"""
    expect_reason = INSTALL_FAIL_REASON
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/nvme0n1 sectors=%d (%dMiB)" % (sectors, mib)
    print("GUI fail-exit-click smoke: usb=%s (%d bytes) target=%s (%d bytes, readonly=on) sectors=%d (%d MiB)" % (
        args.usb, usb, target, target_bytes, sectors, mib), flush=True)
    st0 = os.stat(target)
    tgt_before = (st0.st_size, st0.st_mtime_ns)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, readonly=True),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（单盘只读目标盘自动选中 target=1；disks=2 = 1 内置硬盘 + 1 锁定「安装 U 盘」行）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (single read-only NVMe target)", flush=True)
        txt = sess.text()
        checks["fc_boot_state_line"] = INSTALL_FAIL_BOOT_STATE_LINE in txt
        checks["fc_disks_state_line"] = INSTALL_FAIL_DISKS_STATE_LINE in txt
        checks["fc_single_candidate"] = (txt.count("candidate target: /dev/nvme") == 1) and (cand in txt)
        checks["fc_single_disk_default"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in txt
        checks["fc_no_install_before_confirm"] = ("confirm page shown" not in txt) and (
            "SY_UI_EVENT install" not in txt)

        # disks 幕：Tab 移到【一键立国】→ Enter → 容量预检 → 确认幕（还没动盘）
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("Tab+Enter on disks did not reach confirm scene; serial tail:\n" + sess.serial_tail(40))
        print("scene confirm reached via keyboard Tab+Enter", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["fc_install_event_logged"] = "SY_UI_EVENT install" in since
        checks["fc_confirm_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        checks["fc_confirm_capacity_ok"] = ("target capacity ok: %d MiB >= required 8256 MiB" % mib) in since
        checks["fc_confirm_page_shown"] = (
            "confirm page shown for /dev/nvme0n1 (waiting for physical click on 准)" in since)
        checks["fc_no_install_before_click"] = "SY_UI_STATE scene=install" not in since
        checks["fc_no_confirm_event_before_click"] = "SY_UI_EVENT confirm" not in since
        checks["fc_no_click_before_click"] = "confirm: received physical click event" not in since

        # 确认幕只能鼠标物理点击【准 / 继续】（键盘 Enter 默认焦点【止】只取消）：点击后进入铸基 install 幕
        cx, cy, rect = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx, cy, rect), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx, cy)
        if not sess.wait_scene("install", 25, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(30))
        print("scene install reached via physical pointer click", flush=True)

        # 铸基阶段：sy-gpt 失败 → 自动重试一次 → 第二次仍失败 → install 幕失败页（retry,replace_usb,exit）
        if not sess.wait_scene("fail", args.install_timeout, mark):
            fail("install did not reach the E-PART-PREP fail page in %ss; serial tail:\n%s" % (
                args.install_timeout, sess.serial_tail(50)))
        print("scene fail reached after two sy-gpt failures (install-fail page)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-fail-before-exit-click", "FC1")
        since = sess.text_since(mark)
        txt = sess.text()
        checks["fc_confirm_pointer_click"] = ("confirm: received physical click event" in since) and (
            "confirm: physical click verified; starting graphical install" in since)
        checks["fc_install_start_state_line"] = INSTALL_FAIL_START_STATE_LINE in since
        checks["fc_install_progress_state_line"] = INSTALL_FAIL_PROGRESS_STATE_LINE in since
        checks["fc_partitioning_logged"] = since.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["fc_fail_scene_reached"] = "SY_UI_STATE scene=fail " in since
        checks["fc_fail_state_line"] = INSTALL_FAIL_STATE_LINE in since
        checks["fc_auto_retry_logged"] = "auto retry once (graphical progress remains monotonic)" in since
        checks["fc_attempt_failed_logged"] = since.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["fc_fail_lines_two"] = since.count("FAIL: sy-gpt failed rc=1") == 2
        checks["fc_reason_lines_two"] = since.count("SY_INSTALL_FAIL reason=sy-gpt failed rc=1") == 2
        checks["fc_fail_ui_code_logged"] = since.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["fc_log_saved_esp"] = (since.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2) and (
            "where=esp:/dev/sda1" in since)
        checks["fc_no_sy_gpt_verify_ok"] = "sy-gpt: verify=ok" not in txt
        checks["fc_no_other_board_codes"] = all(("code=" + c) not in txt for c in (
            "E-DISK-SMALL", "E-DISK-4KN", "E-NO-DISK", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-PART-WAIT", "E-WRITE", "E-DATA", "E-INSTALL"))
        checks["fc_no_done_scene"] = "SY_UI_STATE scene=done" not in txt
        checks["fc_no_stay_scene"] = "SY_UI_STATE scene=stay" not in txt
        checks["fc_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in txt
        checks["fc_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["fc_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in txt
        checks["fc_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in txt
        checks["fc_no_confirm_stop"] = "confirm: user chose 止/返回" not in txt
        checks["fc_no_exit_before_click"] = "SY_UI_EVENT option=exit" not in txt
        print("fail page: code=E-PART-PREP focus=再试一次(index 0); next: pointer click on 安全退出 (third button)", flush=True)

        # 失败页三按钮几何（镜像 layout_build() fail 臂 + layout_buttons_row()）：
        # 再试一次 [617,772] / 换个 U 盘重做安装盘 [788,1029] / 安全退出 [1045,1200]，y 667..726。
        lay = fail_layout("retry,replace_usb,exit")
        ex, ey, erect = fail_exit_center()
        print("fail layout: %s" % [(bid, label, rect) for bid, label, rect in lay], flush=True)
        print("clicking fail-page exit (安全退出) button center=(%d,%d) rect=%s" % (ex, ey, erect), flush=True)
        checks["fc_fail_layout_ids"] = [bid for bid, _label, _rect in lay] == ["B_RETRY", "B_REPLACE_USB", "B_EXIT"]
        checks["fc_fail_layout_labels"] = [label for _bid, label, _rect in lay] == [
            "再试一次", "换个 U 盘重做安装盘", "安全退出"]
        checks["fc_fail_layout_rects"] = [rect for _bid, _label, rect in lay] == [
            (617, 667, 772, 726), (788, 667, 1029, 726), (1045, 667, 1200, 726)]
        checks["fc_fail_exit_center"] = (ex, ey, erect) == (1122, 696, (1045, 667, 1200, 726))
        checks["fc_fail_exit_center_in_own_rect"] = (erect[0] < ex < erect[2]) and (erect[1] < ey < erect[3])
        checks["fc_fail_exit_center_off_neighbours"] = all(
            not (r[0] <= ex < r[2] and r[1] <= ey < r[3]) for bid, _label, r in lay if bid != "B_EXIT")

        # 失败页：0 次 Tab、0 次 Enter、0 次 Esc，鼠标左键点击【安全退出】中心 → pointer_press 记 g_press_id=B_EXIT →
        # pointer_release 同点命中 → trigger_button(B_EXIT) → send_event("option=exit") → user chose safe exit → 掉电
        mark = sess.mark()
        sess.qmp.click(ex, ey)
        exit_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["fc_exit_event"] = "SY_UI_EVENT option=exit" in sess.text_since(mark)
        checks["fc_exit_debug_logged"] = (
            "[sy-install] ui_wait_event debug: got [option=exit]" in sess.text_since(mark))
        checks["fc_safe_exit_logged"] = exit_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["fc_qemu_powered_off"] = sess.p.poll() is not None
        print("exit: logged=%s qemu_exited=%s (rc=%s)" % (
            exit_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["fc_single_boot_state"] = full.count(INSTALL_FAIL_BOOT_STATE_LINE + "\n") == 1
        checks["fc_single_disks_scene"] = full.count(INSTALL_FAIL_DISKS_STATE_LINE + "\n") == 1
        checks["fc_single_confirm_scene"] = full.count(INSTALL_FAIL_CONFIRM_STATE_LINE + "\n") == 1
        checks["fc_single_fail_state"] = full.count("SY_UI_STATE scene=fail ") == 1
        checks["fc_single_fail_state_line_exact"] = full.count(INSTALL_FAIL_STATE_LINE + "\n") == 1
        checks["fc_confirm_events_one"] = full.count("SY_UI_EVENT confirm") == 1
        checks["fc_click_logged_one"] = full.count("confirm: received physical click event") == 1
        checks["fc_one_ui_code"] = full.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["fc_one_ui_code_line"] = full.count("SY_INSTALL_FAIL_UI code=") == 1
        checks["fc_two_fail_lines"] = full.count("FAIL: sy-gpt failed rc=1") == 2
        checks["fc_two_attempts"] = full.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["fc_two_attempt_failed_logs"] = full.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["fc_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["fc_one_auto_retry"] = full.count("auto retry once") == 1
        checks["fc_one_progress_state_line"] = full.count(INSTALL_FAIL_PROGRESS_STATE_LINE + "\n") == 1
        checks["fc_one_install_start_line"] = full.count(INSTALL_FAIL_START_STATE_LINE + "\n") == 1
        checks["fc_exit_event_once"] = full.count("SY_UI_EVENT option=exit") == 1
        checks["fc_safe_exit_once"] = full.count("user chose safe exit") == 1
        checks["fc_no_retry_event"] = "SY_UI_EVENT option=retry" not in full
        checks["fc_no_retry_logged"] = "user chose retry from failure page" not in full
        checks["fc_no_replace_usb_event"] = "SY_UI_EVENT option=replace_usb" not in full
        checks["fc_no_replace_usb_logged"] = "user chose replace_usb" not in full
        checks["fc_no_redetect_event"] = "SY_UI_EVENT option=redetect" not in full
        checks["fc_no_selection_click"] = ("selected target (ui click)" not in full) and (
            "SY_UI_EVENT select" not in full)
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    st1 = os.stat(target)
    tgt_after = (st1.st_size, st1.st_mtime_ns)
    checks["fc_target_untouched"] = (tgt_before == tgt_after)
    print("== post-fail host checks: USB failure report (read-only target untouched) ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(FAIL_EXIT_CLICK_OK, flush=True)
    return 0


def run_gui_multi_disk(args, usb, work, shots, target, decoy, target_bytes):
    """图形多盘冒烟：两枚 NVMe（诱饵 nvme0 + 目标 nvme1）走完整四幕营室安装。

    多盘不允许猜盘：disks 幕 target=0（【一键立国】禁用）；键盘 Enter 只刷新、Tab+Enter 只翻到
    【细看疆界】；鼠标点第二张盘卡才 select=1 → target=2；确认幕键盘 Enter（默认焦点【止 / 返回】）
    只取消 → 重新探测且选择被清空（target 回到 0）；必须重点第二张盘才能再进确认幕；鼠标点【准 / 继续】
    → 装到 /dev/nvme1n1（grub.cfg 等长改写）→ done → 立即重启；诱饵盘整盘全零未写；
    stage2 以同样双盘盘序启动并到达二阶段 init（nvme1n1p2/p3/p7）。"""
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/%s sectors=%d (%dMiB)"
    print("GUI multi-disk smoke: usb=%s (%d bytes) target=%s (%.1f GiB) decoy=%s (%.1f GiB)" % (
        args.usb, usb, target, target_bytes / float(1024 ** 3), decoy, target_bytes / float(1024 ** 3)),
        flush=True)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, decoy=decoy), log_path, sock_path)
    checks = {}
    fatal = None
    # UI 卡片数 = 2 枚候选盘 + 1 行锁定的「安装 U 盘」（build_ui_disk_lines 追加 locked 项）→ ndisks=3。
    # 第 2 张卡（下标 1）才是第二枚候选盘「内置硬盘 2」，下标 2 是锁定的 U 盘行。
    lay = disks_layout(3)
    card0, card1 = lay["cards"][0], lay["cards"][1]
    c1x, c1y = rect_center(card1)
    bx, by = rect_center(lay["install"])
    dx, dy = rect_center(lay["detail"])
    print("mirrored geometry: card0=%s card1=%s 一键立国=%s 细看疆界=%s" % (card0, card1, lay["install"], lay["detail"]),
          flush=True)
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（payload SHA-256 校验在 TCG 下较慢）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (two disks)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-disks-two-disks", "MD2")
        txt = sess.text()
        checks["md_both_candidates_logged"] = (
            (cand % ("nvme0n1", sectors, mib)) in txt and (cand % ("nvme1n1", sectors, mib)) in txt)
        checks["md_no_default_selected"] = "single NVMe disk default-selected in UI" not in txt
        checks["md_disks_state_no_selection"] = "SY_UI_STATE scene=disks target=0 progress=0 disks=3" in txt
        checks["md_no_confirm_before_select"] = ("confirm page shown" not in txt) and ("SY_UI_EVENT install" not in txt)

        # 未选盘：焦点默认在【刷新】，Enter 只触发 refresh 重新探测；绝不能产生选择/进确认幕/开始安装。
        mark = sess.mark()
        sess.qmp.key("ret")
        if not sess.wait_for("refresh requested from ui", 20, mark):
            fail("Enter on disks (default focus 刷新) did not trigger refresh; serial tail:\n" + sess.serial_tail(40))
        if not sess.wait_for(cand % ("nvme1n1", sectors, mib), 60, mark):
            fail("refresh did not re-probe target disks; serial tail:\n" + sess.serial_tail(40))
        time.sleep(0.5)
        since = sess.text_since(mark)
        checks["md_refresh_event_logged"] = (
            "ui disks event: [refresh]" in since) and ("refresh requested from ui" in since)
        checks["md_refresh_reprobed_both"] = (
            (cand % ("nvme0n1", sectors, mib)) in since) and ((cand % ("nvme1n1", sectors, mib)) in since)
        checks["md_refresh_keeps_no_selection"] = (
            ("confirm page shown" not in since) and ("SY_UI_EVENT install" not in since)
            and ("selected target (ui click)" not in since) and ("SY_UI_STATE scene=install" not in since))
        print("refresh re-probed both disks; selection still empty", flush=True)

        # 未选盘：Tab 跳过被禁用的【一键立国】落到【细看疆界】，Enter 只开详情浮层，不发任何事件。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        time.sleep(0.8)
        snapshot(sess, shots, "02-disks-unselected-tab-detail", "MD2")
        since = sess.text_since(mark)
        checks["md_unselected_tab_enter_no_install"] = (
            ("SY_UI_EVENT" not in since) and ("confirm page shown" not in since)
            and ("selected target (ui click)" not in since))
        print("unselected Tab+Enter opened details only (no SY_UI_EVENT)", flush=True)
        # 再点一次【细看疆界】（此时标签为 收起疆界，宽度相同）关掉浮层；不能因此选中任何盘。
        mark = sess.mark()
        sess.qmp.click(dx, dy, settle=0.6)
        time.sleep(0.4)
        since = sess.text_since(mark)
        checks["md_detail_toggle_no_select"] = (
            ("SY_UI_EVENT" not in since) and ("selected target (ui click)" not in since))

        # 鼠标点第二张盘卡 → select=1 → /dev/nvme1n1；状态行 target=2（下标 1 + 1）。
        mark = sess.mark()
        sess.qmp.click(c1x, c1y, settle=0.6)
        if not sess.wait_for("selected target (ui click): /dev/nvme1n1", 20, mark):
            fail("pointer click on second disk card did not select /dev/nvme1n1; serial tail:\n" + sess.serial_tail(40))
        if not sess.wait_for("SY_UI_STATE scene=disks target=2 progress=0 disks=3", 20, mark):
            fail("UI did not repaint disks scene with target=2 after select; serial tail:\n" + sess.serial_tail(40))
        print("second disk card clicked -> selected /dev/nvme1n1", flush=True)
        time.sleep(0.6)
        snapshot(sess, shots, "03-disks-selected-second", "MD2")
        since = sess.text_since(mark)
        checks["md_select_event_logged"] = "ui disks event: [select=1]" in since
        checks["md_select_second_logged"] = "selected target (ui click): /dev/nvme1n1" in since
        checks["md_select_state_target_2"] = "SY_UI_STATE scene=disks target=2 progress=0 disks=3" in since
        checks["md_select_no_device_write"] = "partitioning /dev/" not in sess.text()

        # 鼠标点【一键立国】→ 容量预检 → 确认幕（内置硬盘 2）。
        mark = sess.mark()
        sess.qmp.click(bx, by, settle=0.6)
        if not sess.wait_scene("confirm", 30, mark):
            fail("clicking 一键立国 after selecting the second disk did not reach confirm scene; serial tail:\n"
                 + sess.serial_tail(40))
        print("scene confirm reached for /dev/nvme1n1", flush=True)
        time.sleep(0.6)
        snapshot(sess, shots, "04-confirm-second-disk", "MD3")
        since = sess.text_since(mark)
        checks["md_install_button_emits_install"] = "SY_UI_EVENT install" in since
        checks["md_confirm_page_for_nvme1"] = "confirm page shown for /dev/nvme1n1 (waiting for physical click on 准)" in since
        checks["md_confirm_state_target_2"] = "SY_UI_STATE scene=confirm target=2 progress=0 disks=3" in since
        checks["md_confirm_capacity_ok"] = ("target capacity ok: %d MiB >= required 8256 MiB" % mib) in since
        checks["md_no_install_scene_before_confirm_click"] = "SY_UI_STATE scene=install" not in since

        # 确认幕默认焦点【止 / 返回】：键盘 Enter 只能取消；多盘下回到选盘幕时选择必须被清空（target=0），
        # 必须重新点选硬盘才能再次进入确认幕、才可能开始安装。
        mark = sess.mark()
        sess.qmp.key("ret")
        if not sess.wait_for("confirm: user chose 止/返回, returning to disk selection", 15, mark):
            fail("keyboard Enter on confirm did not trigger 止/返回; serial tail:\n" + sess.serial_tail(40))
        if not sess.wait_scene("disks", 30, mark):
            fail("止/返回 did not return to disks scene; serial tail:\n" + sess.serial_tail(40))
        print("confirm Enter -> 止/返回 -> disks scene", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "05-disks-after-stop-none-selected", "MD3")
        since = sess.text_since(mark)
        checks["md_stop_event_logged"] = "ui confirm event: [stop]" in since
        checks["md_stop_never_confirms"] = "confirm: received physical click event" not in since
        checks["md_stop_clears_selection"] = "SY_UI_STATE scene=disks target=0 progress=0 disks=3" in since
        checks["md_stop_never_installs"] = (
            ("SY_UI_STATE scene=install" not in since) and ("SY_INSTALL_OK" not in since)
            and ("partitioning /dev/" not in since) and ("sy-gpt:" not in since))

        # 重新点选第二张盘 → 才能再进确认幕。
        mark = sess.mark()
        sess.qmp.click(c1x, c1y, settle=0.6)
        if not sess.wait_for("selected target (ui click): /dev/nvme1n1", 20, mark):
            fail("re-selecting the second disk after 止/返回 failed; serial tail:\n" + sess.serial_tail(40))
        if not sess.wait_for("SY_UI_STATE scene=disks target=2 progress=0 disks=3", 20, mark):
            fail("UI did not repaint disks scene with target=2 after re-select; serial tail:\n" + sess.serial_tail(40))
        print("second disk re-selected after stop", flush=True)
        time.sleep(0.6)
        snapshot(sess, shots, "06-disks-reselected-second", "MD3")
        mark = sess.mark()
        sess.qmp.click(bx, by, settle=0.6)
        if not sess.wait_scene("confirm", 30, mark):
            fail("second click on 一键立国 did not reach confirm scene; serial tail:\n" + sess.serial_tail(40))
        time.sleep(0.6)
        cx2, cy2, rect2 = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx2, cy2, rect2), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx2, cy2, settle=0.6)
        if not sess.wait_scene("install", 30, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(40))
        checks["md_confirm_mouse_click_starts_install"] = True
        print("scene install reached via physical pointer click", flush=True)
        time.sleep(1.0)
        snapshot(sess, shots, "07-install-start", "MD3")

        # 进度单调采样（同正向分支），直到 done 幕或失败幕。
        prog_seen = []
        deadline = time.time() + args.install_timeout
        seen_state_idx = 0
        done = False
        shot_mid = False
        while time.time() < deadline:
            txt = sess.text()
            lines = [ln for ln in txt.splitlines() if ln.startswith("SY_UI_STATE scene=install ")]
            for ln in lines[seen_state_idx:]:
                try:
                    prog_seen.append(int(ln.split("progress=")[1].split()[0]))
                except Exception:
                    pass
            seen_state_idx = len(lines)
            if "SY_UI_STATE scene=done " in txt:
                done = True
                break
            if "SY_UI_STATE scene=fail " in txt:
                fail("installer entered fail scene; serial tail:\n" + sess.serial_tail(50))
            if not shot_mid and prog_seen and max(prog_seen) >= 30:
                time.sleep(0.3)
                snapshot(sess, shots, "08-install-mid", "MD3")
                shot_mid = True
            if sess.p.poll() is not None:
                break
            time.sleep(0.5)
        checks["md_install_reached_done_scene"] = done
        checks["md_install_progress_monotonic"] = bool(prog_seen) and all(
            b >= a for a, b in zip(prog_seen, prog_seen[1:]))
        checks["md_install_progress_advanced"] = bool(prog_seen) and max(prog_seen) >= 90
        print("install progress samples: %s" % prog_seen, flush=True)
        if not done:
            fail("install did not reach done scene within %ss; serial tail:\n%s" % (args.install_timeout, sess.serial_tail(50)))
        time.sleep(0.8)
        snapshot(sess, shots, "09-done", "MD4")
        done_state = sess.text()
        checks["md_done_state_target_2_progress_100"] = "SY_UI_STATE scene=done target=2 progress=100 disks=3" in done_state

        # Tab: 暂不重启 → 立即重启 ; Enter → reboot 事件 → sy-reboot → QEMU 掉电退出(-no-reboot)。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        snapshot(sess, shots, "10-done-focus-reboot", "MD4")
        sess.qmp.key("ret")
        reboot_req = sess.wait_for("SY_REBOOT_REQUESTED device=/dev/nvme1n1", 20, mark)
        checks["md_done_enter_requests_reboot_nvme1"] = reboot_req
        print("reboot requested for /dev/nvme1n1: %s" % reboot_req, flush=True)
        time.sleep(2.0)
        if sess.p.poll() is None:
            try:
                sess.p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
        checks["md_qemu_reset_or_exit_after_sy_reboot"] = sess.p.poll() is not None
        print("qemu exited after reboot request: %s (rc=%s)" % (sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["md_install_ok_nvme1"] = "SY_INSTALL_OK device=/dev/nvme1n1 verified=sha256 partitions=7" in full
        checks["md_grub_retarget_line"] = "p1: retarget grub.cfg nvme0n1 -> nvme1n1" in full
        checks["md_grub_retarget_log"] = "sy-efi-grub: patched=6 p2=2 p3=2 p7=2 verify=ok" in full
        checks["md_two_card_selects"] = full.count("selected target (ui click): /dev/nvme1n1") == 2
        checks["md_two_confirms_one_stop"] = (
            full.count("confirm page shown for /dev/nvme1n1") == 2
            and full.count("SY_UI_STATE scene=confirm target=2 progress=0 disks=3") == 2
            and full.count("confirm: user chose 止/返回, returning to disk selection") == 1
            and full.count("confirm: received physical click event") == 1)
        checks["md_install_after_confirm_click"] = (
            full.find("confirm: received physical click event") != -1
            and full.find("SY_UI_STATE scene=install ") > full.find("confirm: received physical click event"))
        checks["md_serial_no_install_fail"] = "SY_INSTALL_FAIL" not in full
        checks["md_serial_no_fail_scene"] = "SY_UI_STATE scene=fail" not in full
        checks["md_no_failure_report"] = "SY_LOG_SAVED" not in full
        checks["md_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in full
        checks["md_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in full
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1

    print("== post-install host checks on the selected target (/dev/nvme1n1) ==", flush=True)
    post = smoke.inspect_target_image(target, "nvme1n1")
    checks.update(post)
    decoy_gpt = smoke.inspect_target_image(decoy).get("target_gpt_primary", False)
    checks["md_only_one_disk_installed"] = (not decoy_gpt) and bool(post.get("target_gpt_primary"))
    checks["md_decoy_untouched_all_zero"] = (not decoy_gpt) and file_all_zero(decoy)
    print("decoy (nvme0n1): gpt_primary=%s full-file zero scan=%s" % (
        decoy_gpt, checks["md_decoy_untouched_all_zero"]), flush=True)
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1

    print("== stage 2: target-only NVMe boot (same two-disk order: nvme0=decoy, nvme1=target) ==", flush=True)
    if not run_stage2(target, work, args.boot_timeout, diskname="nvme1n1", decoy=decoy):
        return 1
    print("QEMU_GUI_MULTI_DISK_CHECK_OK (two-disk GUI flow: no default selection, click-select second disk, "
          "止/返回 clears selection, install to nvme1n1 with grub.cfg retarget, decoy untouched, two-disk "
          "stage2 reaches second-stage init; QEMU closed loop only; 3A6000 real-board unverified)", flush=True)
    return 0


def run_gui_fail_replace_click(args, usb, work, shots, target, target_bytes):
    """图形安装幕失败页鼠标点击【换个 U 盘重做安装盘】分支（--fail-replace-click-check）：QEMU 挂安装 U 盘 + 1 块只读空白 NVMe（nvme0）。

    前半段与 --fail-exit-click-check 相同：目标盘以 -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on
    只读挂载 → 单盘默认选中（target=1，disks=2）→ disks 幕 Tab+Enter【一键立国】→ 容量预检过 → 确认幕鼠标点
    【准 / 继续】→ 铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读目标盘（rc=1）→
    fail "sy-gpt failed rc=1" → AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code
    "sy-gpt failed rc=1" = E-PART-PREP → ui_show_fail "E-PART-PREP" … "retry,replace_usb,exit"
    （失败页三按钮右对齐：再试一次 / 换个 U 盘重做安装盘 / 安全退出；默认焦点 index 0【再试一次】）。
    区别只在失败页选法：0 次 Tab、0 次 Enter、0 次 Esc，用鼠标左键点击第二按钮【换个 U 盘重做安装盘】按钮中心
    （fail_replace_center() = (908,696)，rect (788,667,1029,726)：fail_layout("retry,replace_usb,exit")
    镜像 layout_build() fail 臂 + layout_buttons_row() 的 text_width_px 逐字形步进——CJK 30*26/46=16px、
    空格 9*26/46=5px、'U' 22*26/46=12px → 三钮宽 155 / 241 / 155，total=583 <= 1280-160 不走 shrink）→
    pointer_press 记 g_press_id=B_REPLACE_USB → pointer_release 同点命中 → trigger_button(B_REPLACE_USB) →
    send_event("option=replace_usb") → SY_UI_EVENT option=replace_usb → ui_wait_event debug: got [option=replace_usb] →
    user chose replace_usb; sync + safe shutdown → ui_stop_process → ui_cleanup_mounts → sync → poweroff -f，
    QEMU 自行掉电退出（点击坐标在【换个 U 盘重做安装盘】自身矩形内、且不在【再试一次】/【安全退出】矩形内，
    绝不会误触 option=retry / option=exit）。
    只读目标盘宿主侧运行前后 (size, mtime_ns) 不变；不落盘、不跑 stage2。"""
    expect_reason = INSTALL_FAIL_REASON
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/nvme0n1 sectors=%d (%dMiB)" % (sectors, mib)
    print("GUI fail-replace-click smoke: usb=%s (%d bytes) target=%s (%d bytes, readonly=on) sectors=%d (%d MiB)" % (
        args.usb, usb, target, target_bytes, sectors, mib), flush=True)
    st0 = os.stat(target)
    tgt_before = (st0.st_size, st0.st_mtime_ns)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, readonly=True),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（单盘只读目标盘自动选中 target=1；disks=2 = 1 内置硬盘 + 1 锁定「安装 U 盘」行）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (single read-only NVMe target)", flush=True)
        txt = sess.text()
        checks["fr_boot_state_line"] = INSTALL_FAIL_BOOT_STATE_LINE in txt
        checks["fr_disks_state_line"] = INSTALL_FAIL_DISKS_STATE_LINE in txt
        checks["fr_single_candidate"] = (txt.count("candidate target: /dev/nvme") == 1) and (cand in txt)
        checks["fr_single_disk_default"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in txt
        checks["fr_no_install_before_confirm"] = ("confirm page shown" not in txt) and (
            "SY_UI_EVENT install" not in txt)

        # disks 幕：Tab 移到【一键立国】→ Enter → 容量预检 → 确认幕（还没动盘）
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("Tab+Enter on disks did not reach confirm scene; serial tail:\n" + sess.serial_tail(40))
        print("scene confirm reached via keyboard Tab+Enter", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["fr_install_event_logged"] = "SY_UI_EVENT install" in since
        checks["fr_confirm_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        checks["fr_confirm_capacity_ok"] = ("target capacity ok: %d MiB >= required 8256 MiB" % mib) in since
        checks["fr_confirm_page_shown"] = (
            "confirm page shown for /dev/nvme0n1 (waiting for physical click on 准)" in since)
        checks["fr_no_install_before_click"] = "SY_UI_STATE scene=install" not in since
        checks["fr_no_confirm_event_before_click"] = "SY_UI_EVENT confirm" not in since
        checks["fr_no_click_before_click"] = "confirm: received physical click event" not in since

        # 确认幕只能鼠标物理点击【准 / 继续】（键盘 Enter 默认焦点【止】只取消）：点击后进入铸基 install 幕
        cx, cy, rect = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx, cy, rect), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx, cy)
        if not sess.wait_scene("install", 25, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(30))
        print("scene install reached via physical pointer click", flush=True)

        # 铸基阶段：sy-gpt 失败 → 自动重试一次 → 第二次仍失败 → install 幕失败页（retry,replace_usb,exit）
        if not sess.wait_scene("fail", args.install_timeout, mark):
            fail("install did not reach the E-PART-PREP fail page in %ss; serial tail:\n%s" % (
                args.install_timeout, sess.serial_tail(50)))
        print("scene fail reached after two sy-gpt failures (install-fail page)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-fail-before-replace-click", "FR1")
        since = sess.text_since(mark)
        txt = sess.text()
        checks["fr_confirm_pointer_click"] = ("confirm: received physical click event" in since) and (
            "confirm: physical click verified; starting graphical install" in since)
        checks["fr_install_start_state_line"] = INSTALL_FAIL_START_STATE_LINE in since
        checks["fr_install_progress_state_line"] = INSTALL_FAIL_PROGRESS_STATE_LINE in since
        checks["fr_partitioning_logged"] = since.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["fr_fail_scene_reached"] = "SY_UI_STATE scene=fail " in since
        checks["fr_fail_state_line"] = INSTALL_FAIL_STATE_LINE in since
        checks["fr_auto_retry_logged"] = "auto retry once (graphical progress remains monotonic)" in since
        checks["fr_attempt_failed_logged"] = since.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["fr_fail_lines_two"] = since.count("FAIL: sy-gpt failed rc=1") == 2
        checks["fr_reason_lines_two"] = since.count("SY_INSTALL_FAIL reason=sy-gpt failed rc=1") == 2
        checks["fr_fail_ui_code_logged"] = since.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["fr_log_saved_esp"] = (since.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2) and (
            "where=esp:/dev/sda1" in since)
        checks["fr_no_sy_gpt_verify_ok"] = "sy-gpt: verify=ok" not in txt
        checks["fr_no_other_board_codes"] = all(("code=" + c) not in txt for c in (
            "E-DISK-SMALL", "E-DISK-4KN", "E-NO-DISK", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-PART-WAIT", "E-WRITE", "E-DATA", "E-INSTALL"))
        checks["fr_no_done_scene"] = "SY_UI_STATE scene=done" not in txt
        checks["fr_no_stay_scene"] = "SY_UI_STATE scene=stay" not in txt
        checks["fr_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in txt
        checks["fr_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["fr_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in txt
        checks["fr_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in txt
        checks["fr_no_confirm_stop"] = "confirm: user chose 止/返回" not in txt
        checks["fr_no_replace_before_click"] = "SY_UI_EVENT option=replace_usb" not in txt
        print("fail page: code=E-PART-PREP focus=再试一次(index 0); next: pointer click on 换个 U 盘重做安装盘 (second button)", flush=True)

        # 失败页三按钮几何（镜像 layout_build() fail 臂 + layout_buttons_row()）：
        # 再试一次 [617,772] / 换个 U 盘重做安装盘 [788,1029] / 安全退出 [1045,1200]，y 667..726。
        lay = fail_layout("retry,replace_usb,exit")
        rx, ry, rrect = fail_replace_center()
        print("fail layout: %s" % [(bid, label, rect) for bid, label, rect in lay], flush=True)
        print("clicking fail-page replace button (换个 U 盘重做安装盘) center=(%d,%d) rect=%s" % (rx, ry, rrect), flush=True)
        checks["fr_fail_layout_ids"] = [bid for bid, _label, _rect in lay] == ["B_RETRY", "B_REPLACE_USB", "B_EXIT"]
        checks["fr_fail_layout_labels"] = [label for _bid, label, _rect in lay] == [
            "再试一次", "换个 U 盘重做安装盘", "安全退出"]
        checks["fr_fail_layout_rects"] = [rect for _bid, _label, rect in lay] == [
            (617, 667, 772, 726), (788, 667, 1029, 726), (1045, 667, 1200, 726)]
        checks["fr_fail_replace_center"] = (rx, ry, rrect) == (908, 696, (788, 667, 1029, 726))
        checks["fr_fail_replace_center_in_own_rect"] = (rrect[0] < rx < rrect[2]) and (rrect[1] < ry < rrect[3])
        checks["fr_fail_replace_center_off_neighbours"] = all(
            not (r[0] <= rx < r[2] and r[1] <= ry < r[3]) for bid, _label, r in lay if bid != "B_REPLACE_USB")

        # 失败页：0 次 Tab、0 次 Enter、0 次 Esc，鼠标左键点击【换个 U 盘重做安装盘】中心 → pointer_press 记
        # g_press_id=B_REPLACE_USB → pointer_release 同点命中 → trigger_button(B_REPLACE_USB) →
        # send_event("option=replace_usb") → user chose replace_usb; sync + safe shutdown → 掉电
        mark = sess.mark()
        sess.qmp.click(rx, ry)
        repl_ev = sess.wait_for("user chose replace_usb; sync + safe shutdown", 20, mark)
        checks["fr_replace_event"] = "SY_UI_EVENT option=replace_usb" in sess.text_since(mark)
        checks["fr_replace_debug_logged"] = (
            "[sy-install] ui_wait_event debug: got [option=replace_usb]" in sess.text_since(mark))
        checks["fr_replace_logged"] = repl_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["fr_qemu_powered_off"] = sess.p.poll() is not None
        print("replace_usb: logged=%s qemu_exited=%s (rc=%s)" % (
            repl_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["fr_single_boot_state"] = full.count(INSTALL_FAIL_BOOT_STATE_LINE + "\n") == 1
        checks["fr_single_disks_scene"] = full.count(INSTALL_FAIL_DISKS_STATE_LINE + "\n") == 1
        checks["fr_single_confirm_scene"] = full.count(INSTALL_FAIL_CONFIRM_STATE_LINE + "\n") == 1
        checks["fr_single_fail_state"] = full.count("SY_UI_STATE scene=fail ") == 1
        checks["fr_single_fail_state_line_exact"] = full.count(INSTALL_FAIL_STATE_LINE + "\n") == 1
        checks["fr_confirm_events_one"] = full.count("SY_UI_EVENT confirm") == 1
        checks["fr_click_logged_one"] = full.count("confirm: received physical click event") == 1
        checks["fr_one_ui_code"] = full.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["fr_one_ui_code_line"] = full.count("SY_INSTALL_FAIL_UI code=") == 1
        checks["fr_two_fail_lines"] = full.count("FAIL: sy-gpt failed rc=1") == 2
        checks["fr_two_attempts"] = full.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["fr_two_attempt_failed_logs"] = full.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["fr_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["fr_one_auto_retry"] = full.count("auto retry once") == 1
        checks["fr_one_progress_state_line"] = full.count(INSTALL_FAIL_PROGRESS_STATE_LINE + "\n") == 1
        checks["fr_one_install_start_line"] = full.count(INSTALL_FAIL_START_STATE_LINE + "\n") == 1
        checks["fr_replace_event_once"] = full.count("SY_UI_EVENT option=replace_usb") == 1
        checks["fr_replace_logged_once"] = full.count("user chose replace_usb; sync + safe shutdown") == 1
        checks["fr_no_exit_event"] = "SY_UI_EVENT option=exit" not in full
        checks["fr_no_safe_exit_logged"] = "user chose safe exit" not in full
        checks["fr_no_retry_event"] = "SY_UI_EVENT option=retry" not in full
        checks["fr_no_retry_logged"] = "user chose retry from failure page" not in full
        checks["fr_no_redetect_event"] = "SY_UI_EVENT option=redetect" not in full
        checks["fr_no_selection_click"] = ("selected target (ui click)" not in full) and (
            "SY_UI_EVENT select" not in full)
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    st1 = os.stat(target)
    tgt_after = (st1.st_size, st1.st_mtime_ns)
    checks["fr_target_untouched"] = (tgt_before == tgt_after)
    print("== post-fail host checks: USB failure report (read-only target untouched) ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(FAIL_REPLACE_CLICK_OK, flush=True)
    return 0


def run_gui_fail_retry_click(args, usb, work, shots, target, target_bytes):
    """图形安装幕失败页鼠标点击【再试一次】分支（--fail-retry-click-check）：QEMU 挂安装 U 盘 + 1 块只读空白 NVMe（nvme0）。

    目标盘以 -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on 只读挂载 → 单盘默认选中（target=1，disks=2）
    → disks 幕 Tab 移焦【一键立国】→ Enter → 容量预检过 → 确认幕鼠标点【准 / 继续】（confirm_button_center() =
    (859,581)）→ 铸基 install 幕 progress=5 → 8 → sy-gpt 打不开/写不进只读盘（rc=1）→ fail "sy-gpt failed rc=1" →
    AUTO_RETRY_DONE=0 自动重试一次 → 第二次仍失败 → ui_install_fail_code "sy-gpt failed rc=1" = E-PART-PREP →
    ui_show_fail "E-PART-PREP" … "retry,replace_usb,exit" → SY_UI_STATE scene=fail target=1 progress=8 disks=2
    （失败页三按钮右对齐：index 0【再试一次】= 默认焦点 / index 1【换个 U 盘重做安装盘】/ index 2【安全退出】）。

    区别只在失败页第一次选择：0 次 Tab、0 次 Enter、0 次 Esc，用鼠标左键点击第一按钮【再试一次】中心
    （fail_retry_center() = (694,696)，rect (617,667,772,726)：fail_layout("retry,replace_usb,exit") 按
    layout_build() fail 臂 + layout_buttons_row() 镜像，text_width_px 逐字形步进——CJK 30*26/46=16px、
    空格 9*26/46=5px、'U' 22*26/46=12px → 三钮宽 155 / 241 / 155，total=583 <= 1280-160 不触发 shrink）→
    sy-yingshi-ui.c pointer_press 记 g_press_id=B_RETRY → pointer_release 同点命中 → trigger_button(B_RETRY) →
    send_event("option=retry") → SY_UI_EVENT option=retry → ui_wait_event debug: got [option=retry] →
    init.sh 失败页 option=retry) 臂 → log "user chose retry from failure page" → 回 install 幕 progress=8 →
    AUTO_RETRY_DONE=1 不再自动重试 → 第三次 sy-gpt 失败 → 第二次失败页（默认焦点仍为 index 0【再试一次】）→
    Tab（0 → 1【换个 U 盘重做安装盘】）+ Enter → option=replace_usb → user chose replace_usb; sync + safe shutdown →
    ui_stop_process → ui_cleanup_mounts → sync → poweroff -f，QEMU 自行掉电退出。

    只读目标盘宿主侧运行前后 (size, mtime_ns) 不变；不落盘、不跑 stage2。"""
    expect_reason = INSTALL_FAIL_REASON
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/nvme0n1 sectors=%d (%dMiB)" % (sectors, mib)
    print("GUI fail-retry-click smoke: usb=%s (%d bytes) target=%s (%d bytes, readonly=on) sectors=%d (%d MiB)" % (
        args.usb, usb, target, target_bytes, sectors, mib), flush=True)
    st0 = os.stat(target)
    tgt_before = (st0.st_size, st0.st_mtime_ns)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, readonly=True),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（单盘只读目标盘自动选中 target=1；disks=2 = 1 内置硬盘 + 1 锁定「安装 U 盘」行）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (single read-only NVMe target)", flush=True)
        txt = sess.text()
        checks["rt_boot_state_line"] = INSTALL_FAIL_BOOT_STATE_LINE in txt
        checks["rt_disks_state_line"] = INSTALL_FAIL_DISKS_STATE_LINE in txt
        checks["rt_single_candidate"] = (txt.count("candidate target: /dev/nvme") == 1) and (cand in txt)
        checks["rt_single_disk_default"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in txt
        checks["rt_no_install_before_confirm"] = ("confirm page shown" not in txt) and (
            "SY_UI_EVENT install" not in txt)

        # disks 幕：Tab 移到【一键立国】→ Enter → 容量预检 → 确认幕（还没动盘）
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("Tab+Enter on disks did not reach confirm scene; serial tail:\n" + sess.serial_tail(40))
        print("scene confirm reached via keyboard Tab+Enter", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["rt_install_event_logged"] = "SY_UI_EVENT install" in since
        checks["rt_confirm_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        checks["rt_confirm_capacity_ok"] = ("target capacity ok: %d MiB >= required 8256 MiB" % mib) in since
        checks["rt_confirm_page_shown"] = (
            "confirm page shown for /dev/nvme0n1 (waiting for physical click on 准)" in since)
        checks["rt_no_install_before_click"] = "SY_UI_STATE scene=install" not in since
        checks["rt_no_confirm_event_before_click"] = "SY_UI_EVENT confirm" not in since
        checks["rt_no_click_before_click"] = "confirm: received physical click event" not in since

        # 确认幕只能鼠标物理点击【准 / 继续】（键盘 Enter 默认焦点【止】只取消）：点击后进入铸基 install 幕
        cx, cy, rect = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx, cy, rect), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx, cy)
        if not sess.wait_scene("install", 25, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(30))
        print("scene install reached via physical pointer click", flush=True)

        # 铸基阶段：sy-gpt 失败 → 自动重试一次 → 第二次仍失败 → install 幕失败页（retry,replace_usb,exit）
        if not sess.wait_scene("fail", args.install_timeout, mark):
            fail("install did not reach the E-PART-PREP fail page in %ss; serial tail:\n%s" % (
                args.install_timeout, sess.serial_tail(50)))
        print("scene fail reached after two sy-gpt failures (install-fail page)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-fail-before-retry-click", "RT1")
        since = sess.text_since(mark)
        txt = sess.text()
        checks["rt_confirm_pointer_click"] = ("confirm: received physical click event" in since) and (
            "confirm: physical click verified; starting graphical install" in since)
        checks["rt_install_start_state_line"] = INSTALL_FAIL_START_STATE_LINE in since
        checks["rt_install_progress_state_line"] = INSTALL_FAIL_PROGRESS_STATE_LINE in since
        checks["rt_partitioning_logged"] = since.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["rt_fail_scene_reached"] = "SY_UI_STATE scene=fail " in since
        checks["rt_fail_state_line"] = INSTALL_FAIL_STATE_LINE in since
        checks["rt_auto_retry_logged"] = "auto retry once (graphical progress remains monotonic)" in since
        checks["rt_attempt_failed_logged"] = since.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["rt_fail_lines_two"] = since.count("FAIL: sy-gpt failed rc=1") == 2
        checks["rt_reason_lines_two"] = since.count("SY_INSTALL_FAIL reason=sy-gpt failed rc=1") == 2
        checks["rt_fail_ui_code_logged"] = since.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["rt_log_saved_esp"] = (since.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2) and (
            "where=esp:/dev/sda1" in since)
        checks["rt_no_sy_gpt_verify_ok"] = "sy-gpt: verify=ok" not in txt
        checks["rt_no_other_board_codes"] = all(("code=" + c) not in txt for c in (
            "E-DISK-SMALL", "E-DISK-4KN", "E-NO-DISK", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-PART-WAIT", "E-WRITE", "E-DATA", "E-INSTALL"))
        checks["rt_no_done_scene"] = "SY_UI_STATE scene=done" not in txt
        checks["rt_no_stay_scene"] = "SY_UI_STATE scene=stay" not in txt
        checks["rt_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in txt
        checks["rt_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["rt_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in txt
        checks["rt_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in txt
        checks["rt_no_confirm_stop"] = "confirm: user chose 止/返回" not in txt
        checks["rt_no_retry_before_click"] = "SY_UI_EVENT option=retry" not in txt
        checks["rt_no_replace_before_click"] = "SY_UI_EVENT option=replace_usb" not in txt
        print("fail page: code=E-PART-PREP focus=再试一次(index 0); next: pointer click on 再试一次 (first button)", flush=True)

        # 失败页三按钮几何（镜像 layout_build() fail 臂 + layout_buttons_row()）：
        # 再试一次 [617,772] / 换个 U 盘重做安装盘 [788,1029] / 安全退出 [1045,1200]，y 667..726。
        lay = fail_layout("retry,replace_usb,exit")
        rx, ry, rrect = fail_retry_center()
        print("fail layout: %s" % [(bid, label, rect) for bid, label, rect in lay], flush=True)
        print("clicking fail-page retry button (再试一次) center=(%d,%d) rect=%s" % (rx, ry, rrect), flush=True)
        checks["rt_fail_layout_ids"] = [bid for bid, _label, _rect in lay] == ["B_RETRY", "B_REPLACE_USB", "B_EXIT"]
        checks["rt_fail_layout_labels"] = [label for _bid, label, _rect in lay] == [
            "再试一次", "换个 U 盘重做安装盘", "安全退出"]
        checks["rt_fail_layout_rects"] = [rect for _bid, _label, rect in lay] == [
            (617, 667, 772, 726), (788, 667, 1029, 726), (1045, 667, 1200, 726)]
        checks["rt_fail_retry_center"] = (rx, ry, rrect) == (694, 696, (617, 667, 772, 726))
        checks["rt_fail_retry_center_in_own_rect"] = (rrect[0] < rx < rrect[2]) and (rrect[1] < ry < rrect[3])
        checks["rt_fail_retry_center_off_neighbours"] = all(
            not (r[0] <= rx < r[2] and r[1] <= ry < r[3]) for bid, _label, r in lay if bid != "B_RETRY")

        # 失败页：0 次 Tab、0 次 Enter、0 次 Esc，鼠标左键点击【再试一次】中心 → pointer_press 记
        # g_press_id=B_RETRY → pointer_release 同点命中 → trigger_button(B_RETRY) →
        # send_event("option=retry") → user chose retry from failure page → 回 install 幕 → 第三次失败 → 第二次失败页
        mark = sess.mark()
        sess.qmp.click(rx, ry)
        ret_ev = sess.wait_for("user chose retry from failure page", 20, mark)
        checks["rt_retry_event"] = "SY_UI_EVENT option=retry" in sess.text_since(mark)
        checks["rt_retry_debug_logged"] = (
            "[sy-install] ui_wait_event debug: got [option=retry]" in sess.text_since(mark))
        checks["rt_retry_logged"] = ret_ev
        if not sess.wait_scene("fail", args.install_timeout, mark):
            fail("retry from the install-fail page did not fail again in %ss; serial tail:\n%s" % (
                args.install_timeout, sess.serial_tail(50)))
        print("retry re-entered install and failed again (second install-fail page)", flush=True)
        time.sleep(0.8)
        since = sess.text_since(mark)
        checks["rt_retry_install_state"] = INSTALL_FAIL_PROGRESS_STATE_LINE in since
        checks["rt_retry_partitioning"] = since.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 1
        checks["rt_retry_no_auto_retry"] = "auto retry once" not in since
        checks["rt_retry_attempt_failed"] = since.count("install attempt failed: sy-gpt failed rc=1") == 1
        checks["rt_retry_ui_code"] = since.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["rt_retry_fail_state"] = INSTALL_FAIL_STATE_LINE in since
        checks["rt_retry_fail_line"] = since.count("FAIL: sy-gpt failed rc=1") == 1
        checks["rt_retry_report_saved"] = since.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 1

        # 第二次失败页：Tab（index 0【再试一次】→ index 1【换个 U 盘重做安装盘】）+ Enter → option=replace_usb → 安全关机
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        repl_ev = sess.wait_for("user chose replace_usb; sync + safe shutdown", 20, mark)
        checks["rt_replace_event"] = "SY_UI_EVENT option=replace_usb" in sess.text_since(mark)
        checks["rt_replace_debug_logged"] = (
            "[sy-install] ui_wait_event debug: got [option=replace_usb]" in sess.text_since(mark))
        checks["rt_replace_logged"] = repl_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["rt_qemu_powered_off"] = sess.p.poll() is not None
        print("replace_usb: logged=%s qemu_exited=%s (rc=%s)" % (
            repl_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["rt_single_boot_state"] = full.count(INSTALL_FAIL_BOOT_STATE_LINE + "\n") == 1
        checks["rt_single_disks_scene"] = full.count(INSTALL_FAIL_DISKS_STATE_LINE + "\n") == 1
        checks["rt_single_confirm_scene"] = full.count(INSTALL_FAIL_CONFIRM_STATE_LINE + "\n") == 1
        checks["rt_two_fail_states"] = full.count("SY_UI_STATE scene=fail ") == 2
        checks["rt_two_fail_state_lines_exact"] = full.count(INSTALL_FAIL_STATE_LINE + "\n") == 2
        checks["rt_confirm_events_one"] = full.count("SY_UI_EVENT confirm") == 1
        checks["rt_click_logged_one"] = full.count("confirm: received physical click event") == 1
        checks["rt_two_ui_codes"] = full.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 2
        checks["rt_two_ui_code_lines"] = full.count("SY_INSTALL_FAIL_UI code=") == 2
        checks["rt_three_fail_lines"] = full.count("FAIL: sy-gpt failed rc=1") == 3
        checks["rt_three_attempts"] = full.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 3
        checks["rt_three_attempt_failed_logs"] = full.count("install attempt failed: sy-gpt failed rc=1") == 3
        checks["rt_three_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 3
        checks["rt_one_auto_retry"] = full.count("auto retry once") == 1
        checks["rt_two_progress_state_lines"] = full.count(INSTALL_FAIL_PROGRESS_STATE_LINE + "\n") == 2
        checks["rt_one_install_start_line"] = full.count(INSTALL_FAIL_START_STATE_LINE + "\n") == 1
        checks["rt_retry_event_once"] = full.count("SY_UI_EVENT option=retry") == 1
        checks["rt_retry_logged_once"] = full.count("user chose retry from failure page") == 1
        checks["rt_replace_event_once"] = full.count("SY_UI_EVENT option=replace_usb") == 1
        checks["rt_replace_logged_once"] = full.count("user chose replace_usb; sync + safe shutdown") == 1
        checks["rt_no_exit_event"] = "SY_UI_EVENT option=exit" not in full
        checks["rt_no_safe_exit_logged"] = "user chose safe exit" not in full
        checks["rt_no_redetect_event"] = "SY_UI_EVENT option=redetect" not in full
        checks["rt_no_selection_click"] = ("selected target (ui click)" not in full) and (
            "SY_UI_EVENT select" not in full)
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    st1 = os.stat(target)
    tgt_after = (st1.st_size, st1.st_mtime_ns)
    checks["rt_target_untouched"] = (tgt_before == tgt_after)
    print("== post-fail host checks: USB failure report (read-only target untouched) ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(FAIL_RETRY_CLICK_OK, flush=True)
    return 0


def run_gui_redetect_click(args, usb, work, shots, target, target_bytes):
    """图形启动前预检失败页鼠标点击【重新检测】分支（--redetect-click-check）：QEMU 挂安装 U 盘 + 1 块 4 GiB 空白 NVMe（nvme0）。

    小盘负向（同 --small-disk-check）：目标盘 4 GiB（NEGATIVE_MODES["small-disk"]["target_gib"] = 4.0）→ 单盘默认选中
    （target=1，disks=2）→ disks 幕 Tab（【刷新】→【一键立国】）+ Enter → init.sh 预检在清盘确认前拒绝
    "target too small: /dev/nvme0n1 has 4096 MiB, need at least 8256 MiB" → E-DISK-SMALL → 失败页只两钮
    （g_st.options="redetect,exit"：index 0【重新检测】= 默认焦点 / index 1【安全退出】）→
    SY_UI_STATE scene=fail target=1 progress=0 disks=2。

    区别只在第一次失败页的选择：0 次 Tab、0 次 Enter、0 次 Esc，用鼠标左键点击第一按钮【重新检测】中心
    （fail_redetect_center() = (951,696)，rect (874,667,1029,726)：fail_layout("redetect,exit") 按
    layout_build() fail 臂 + layout_buttons_row() 镜像——两钮宽 155 / 155，total=326 <= 1280-160 不触发 shrink）→
    sy-yingshi-ui.c pointer_press 记 g_press_id=B_REDETECT → pointer_release 同点命中 → trigger_button(B_REDETECT) →
    send_event("option=redetect") → SY_UI_EVENT option=redetect → ui_wait_event debug: got [option=redetect] →
    init.sh fail() 的 option=redetect) 臂 → log "redetect: restarting installer detection (exec /init)" → 第二次营室启卷 →
    再次探测到同一 4096 MiB 小盘 → 第二次 disks 幕 → Tab + Enter → 第二次 E-DISK-SMALL 失败页 →
    Tab（index 0【重新检测】→ index 1【安全退出】）+ Enter → option=exit → user chose safe exit →
    ui_stop_process → ui_cleanup_mounts → sync → poweroff -f，QEMU 自行掉电退出。

    宿主侧运行前后校验目标盘盘头 16 MiB + 盘尾 4K 全零；不落盘、不跑 stage2。"""
    spec = NEGATIVE_MODES["small-disk"]
    expect_reason = spec["expect_reason"]
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/nvme0n1 sectors=%d (%dMiB)" % (sectors, mib)
    print("GUI redetect-click smoke: usb=%s (%d bytes) target=%s (%d bytes, %d MiB)" % (
        args.usb, usb, target, target_bytes, mib), flush=True)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path), log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（4 GiB 单盘默认选中 target=1；disks=2 = 1 内置硬盘 + 1 锁定「安装 U 盘」行）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (single 4 GiB NVMe target)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-disks", "RD1")
        txt = sess.text()
        checks["rd_boot_state_line"] = INSTALL_FAIL_BOOT_STATE_LINE in txt
        checks["rd_disks_state_line"] = INSTALL_FAIL_DISKS_STATE_LINE in txt
        checks["rd_single_candidate"] = (txt.count("candidate target: /dev/nvme") == 1) and (cand in txt)
        checks["rd_single_disk_default"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in txt
        checks["rd_no_install_before_confirm"] = ("confirm page shown" not in txt) and (
            "SY_UI_EVENT install" not in txt)

        # disks 幕：Tab 移到【一键立国】→ Enter → 预检在清盘确认前拒绝 → 图形失败幕（redetect,exit 两钮）
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        snapshot(sess, shots, "02-disks-focus-install", "RD2")
        sess.qmp.key("ret")
        if not sess.wait_scene("fail", 120, mark):
            fail("Tab+Enter on disks did not reach fail scene; serial tail:\n" + sess.serial_tail(40))
        print("scene fail reached via Tab+Enter (preflight refused before confirm)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "03-fail-before-redetect-click", "RD3")
        since = sess.text_since(mark)
        txt = sess.text()
        checks["rd_install_event_logged"] = "SY_UI_EVENT install" in since
        checks["rd_fail_scene_reached"] = "SY_UI_STATE scene=fail " in since
        checks["rd_fail_state_line"] = "SY_UI_STATE scene=fail target=1 progress=0 disks=2" in since
        checks["rd_fail_reason_logged"] = ("SY_INSTALL_FAIL reason=" + spec["reason"]) in since
        checks["rd_fail_lines_one"] = since.count("FAIL: " + spec["reason"]) == 1
        checks["rd_fail_ui_code_logged"] = ("SY_INSTALL_FAIL_UI code=" + spec["code"]) in since
        checks["rd_log_saved_esp"] = ("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/" in since) and (
            "where=esp:/dev/sda1" in since)
        checks["rd_no_confirm_page"] = "confirm page shown" not in txt
        checks["rd_no_confirm_event"] = "SY_UI_EVENT confirm" not in txt
        checks["rd_no_install_scene"] = "SY_UI_STATE scene=install" not in txt
        checks["rd_no_partitioning"] = "partitioning /dev/" not in txt
        checks["rd_no_sy_gpt"] = "sy-gpt:" not in txt
        checks["rd_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["rd_no_confirm_stop"] = "confirm: user chose 止/返回" not in txt
        checks["rd_no_redetect_before_click"] = "SY_UI_EVENT option=redetect" not in txt
        checks["rd_no_exit_before_click"] = "SY_UI_EVENT option=exit" not in txt
        print("fail page: code=%s options=redetect,exit focus=重新检测(index 0); next: pointer click on 重新检测 (first button)" % (
            spec["code"]), flush=True)

        # 失败页两钮几何（镜像 layout_build() fail 臂 + layout_buttons_row()）：
        # 重新检测 [874,1029] / 安全退出 [1045,1200]，y 667..726。
        lay = fail_layout("redetect,exit")
        dx, dy, drect = fail_redetect_center()
        print("fail layout: %s" % [(bid, label, rect) for bid, label, rect in lay], flush=True)
        print("clicking fail-page redetect button (重新检测) center=(%d,%d) rect=%s" % (dx, dy, drect), flush=True)
        checks["rd_fail_layout_ids"] = [bid for bid, _label, _rect in lay] == ["B_REDETECT", "B_EXIT"]
        checks["rd_fail_layout_labels"] = [label for _bid, label, _rect in lay] == ["重新检测", "安全退出"]
        checks["rd_fail_layout_rects"] = [rect for _bid, _label, rect in lay] == [
            (874, 667, 1029, 726), (1045, 667, 1200, 726)]
        checks["rd_fail_redetect_center"] = (dx, dy, drect) == (951, 696, (874, 667, 1029, 726))
        checks["rd_fail_redetect_center_in_own_rect"] = (drect[0] < dx < drect[2]) and (drect[1] < dy < drect[3])
        checks["rd_fail_redetect_center_off_neighbours"] = all(
            not (r[0] <= dx < r[2] and r[1] <= dy < r[3]) for bid, _label, r in lay if bid != "B_REDETECT")

        # 失败页：0 次 Tab、0 次 Enter、0 次 Esc，鼠标左键点击【重新检测】中心 → pointer_press 记
        # g_press_id=B_REDETECT → pointer_release 同点命中 → trigger_button(B_REDETECT) →
        # send_event("option=redetect") → init.sh option=redetect) 臂 → redetect: restarting installer detection (exec /init)
        mark = sess.mark()
        sess.qmp.click(dx, dy)
        red_ev = sess.wait_for("redetect: restarting installer detection (exec /init)", 20, mark)
        checks["rd_redetect_event"] = "SY_UI_EVENT option=redetect" in sess.text_since(mark)
        checks["rd_redetect_debug_logged"] = (
            "[sy-install] ui_wait_event debug: got [option=redetect]" in sess.text_since(mark))
        checks["rd_redetect_logged"] = red_ev
        if not sess.wait_scene("disks", args.select_timeout, mark):
            fail("redetect did not return to disks scene in %ss; serial tail:\n%s" % (
                args.select_timeout, sess.serial_tail(40)))
        print("redetect returned to disks scene", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "04-disks-after-redetect", "RD4")

        # 重检后再次点【一键立国】：同一 4 GiB 小盘必须再次落 E-DISK-SMALL 失败页。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("fail", 120, mark):
            fail("second Tab+Enter after redetect did not reach fail scene; serial tail:\n" + sess.serial_tail(40))
        print("second fail reached via Tab+Enter", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "05-fail-small-disk-second", "RD5")

        # 失败幕第二次：Tab 从【重新检测】移到【安全退出】，Enter → option=exit → 安全关机（QEMU 掉电退出）。
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        exited_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["rd_exit_event"] = "SY_UI_EVENT option=exit" in sess.text_since(mark)
        checks["rd_exit_debug_logged"] = (
            "[sy-install] ui_wait_event debug: got [option=exit]" in sess.text_since(mark))
        checks["rd_safe_exit_logged"] = exited_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["rd_qemu_powered_off"] = sess.p.poll() is not None
        print("safe exit: user chose safe exit=%s qemu_exited=%s (rc=%s)" % (
            exited_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["rd_two_boot_states"] = full.count(INSTALL_FAIL_BOOT_STATE_LINE + "\n") == 2
        checks["rd_two_disks_scenes"] = full.count(INSTALL_FAIL_DISKS_STATE_LINE + "\n") == 2
        checks["rd_two_fail_states"] = full.count("SY_UI_STATE scene=fail ") == 2
        checks["rd_two_fail_state_lines_exact"] = full.count(
            "SY_UI_STATE scene=fail target=1 progress=0 disks=2\n") == 2
        checks["rd_two_ui_codes"] = full.count("SY_INSTALL_FAIL_UI code=" + spec["code"]) == 2
        checks["rd_two_ui_code_lines"] = full.count("SY_INSTALL_FAIL_UI code=") == 2
        checks["rd_two_gui_boots"] = full.count("GUI mode enabled: efi-framebuffer + evdev") == 2
        checks["rd_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["rd_two_candidates"] = full.count("candidate target: /dev/nvme") == 2
        checks["rd_two_default_selected"] = full.count("single NVMe disk default-selected in UI: /dev/nvme0n1") == 2
        checks["rd_two_fail_lines"] = full.count("FAIL: " + spec["reason"]) == 2
        checks["rd_two_reason_lines"] = full.count("[sy-install] SY_INSTALL_FAIL reason=" + spec["reason"]) == 2
        checks["rd_redetect_event_once"] = full.count("SY_UI_EVENT option=redetect") == 1
        checks["rd_redetect_logged_once"] = full.count(
            "redetect: restarting installer detection (exec /init)") == 1
        checks["rd_exit_event_once"] = full.count("SY_UI_EVENT option=exit") == 1
        checks["rd_safe_exit_logged_once"] = full.count("user chose safe exit") == 1
        checks["rd_no_other_board_codes"] = all(("code=" + c) not in full for c in (
            "E-DISK-4KN", "E-NO-DISK", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-PART-WAIT", "E-PART-PREP", "E-WRITE", "E-DATA", "E-INSTALL"))
        checks["rd_no_confirm_scene"] = "SY_UI_STATE scene=confirm" not in full
        checks["rd_no_install_scene_any"] = "SY_UI_STATE scene=install" not in full
        checks["rd_no_done_scene"] = "SY_UI_STATE scene=done" not in full
        checks["rd_no_stay_scene"] = "SY_UI_STATE scene=stay" not in full
        checks["rd_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in full
        checks["rd_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in full
        checks["rd_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in full
        checks["rd_no_selection_click"] = ("selected target (ui click)" not in full) and (
            "SY_UI_EVENT select" not in full)
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    with open(target, "rb") as f:
        head = f.read(16 * 1024 * 1024)
        f.seek(-4096, os.SEEK_END)
        tail4k = f.read(4096)
    checks["rd_target_untouched_zero"] = (not any(head)) and (not any(tail4k))
    print("== post-fail host checks: USB failure report + untouched all-zero 4 GiB target ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(REDETECT_CLICK_OK, flush=True)
    return 0


def run_gui_redetect_exit_click(args, usb, work, shots, target, target_bytes):
    """图形启动前预检失败页鼠标点击【安全退出】分支（--redetect-exit-click-check）：QEMU 挂安装 U 盘 + 1 块 4 GiB 空白 NVMe（nvme0）。

    小盘负向（同 --small-disk-check）：目标盘 4 GiB（NEGATIVE_MODES["small-disk"]["target_gib"] = 4.0）→ 单盘默认选中
    （target=1，disks=2）→ disks 幕 Tab（【刷新】→【一键立国】）+ Enter → init.sh 预检在清盘确认前拒绝
    "target too small: /dev/nvme0n1 has 4096 MiB, need at least 8256 MiB" → E-DISK-SMALL → 失败页只两钮
    （g_st.options="redetect,exit"：index 0【重新检测】= 默认焦点 / index 1【安全退出】）→
    SY_UI_STATE scene=fail target=1 progress=0 disks=2。

    区别只在失败页的选择：0 次 Tab、0 次 Enter、0 次 Esc，用鼠标左键点击第二按钮【安全退出】中心
    （fail_preflight_exit_center() = (1122,696)，rect (1045,667,1200,726)：fail_layout("redetect,exit") 按
    layout_build() fail 臂 + layout_buttons_row() 镜像——两钮宽 155 / 155，total=326 <= 1280-160 不触发 shrink）→
    sy-yingshi-ui.c pointer_press 记 g_press_id=B_EXIT → pointer_release 同点命中 → trigger_button(B_EXIT) →
    send_event("option=exit") → SY_UI_EVENT option=exit → ui_wait_event debug: got [option=exit] →
    init.sh fail() 的 option=exit) 臂 → log "user chose safe exit" → ui_stop_process → ui_cleanup_mounts → sync →
    poweroff -f，QEMU 自行掉电退出。

    宿主侧运行前后校验目标盘盘头 16 MiB + 盘尾 4K 全零；不落盘、不跑 stage2。"""
    spec = NEGATIVE_MODES["small-disk"]
    expect_reason = spec["expect_reason"]
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/nvme0n1 sectors=%d (%dMiB)" % (sectors, mib)
    print("GUI redetect-exit-click smoke: usb=%s (%d bytes) target=%s (%d bytes, %d MiB)" % (
        args.usb, usb, target, target_bytes, mib), flush=True)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path), log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 → 幕二 疆界勘定（4 GiB 单盘默认选中 target=1；disks=2 = 1 内置硬盘 + 1 锁定「安装 U 盘」行）
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (single 4 GiB NVMe target)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-disks", "RX1")
        txt = sess.text()
        checks["rx_boot_state_line"] = INSTALL_FAIL_BOOT_STATE_LINE in txt
        checks["rx_disks_state_line"] = INSTALL_FAIL_DISKS_STATE_LINE in txt
        checks["rx_single_candidate"] = (txt.count("candidate target: /dev/nvme") == 1) and (cand in txt)
        checks["rx_single_disk_default"] = "single NVMe disk default-selected in UI: /dev/nvme0n1" in txt
        checks["rx_no_install_before_confirm"] = ("confirm page shown" not in txt) and (
            "SY_UI_EVENT install" not in txt)

        # disks 幕：Tab 移到【一键立国】→ Enter → 预检在清盘确认前拒绝 → 图形失败幕（redetect,exit 两钮，默认焦点 index 0【重新检测】）
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        snapshot(sess, shots, "02-disks-focus-install", "RX2")
        sess.qmp.key("ret")
        if not sess.wait_scene("fail", 120, mark):
            fail("Tab+Enter on disks did not reach fail scene; serial tail:\n" + sess.serial_tail(40))
        print("scene fail reached via Tab+Enter (preflight refused before confirm)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "03-fail-before-exit-click", "RX3")
        since = sess.text_since(mark)
        txt = sess.text()
        checks["rx_install_event_logged"] = "SY_UI_EVENT install" in since
        checks["rx_fail_scene_reached"] = "SY_UI_STATE scene=fail " in since
        checks["rx_fail_state_line"] = "SY_UI_STATE scene=fail target=1 progress=0 disks=2" in since
        checks["rx_fail_reason_logged"] = ("SY_INSTALL_FAIL reason=" + spec["reason"]) in since
        checks["rx_fail_lines_one"] = since.count("FAIL: " + spec["reason"]) == 1
        checks["rx_fail_ui_code_logged"] = ("SY_INSTALL_FAIL_UI code=" + spec["code"]) in since
        checks["rx_log_saved_esp"] = ("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/" in since) and (
            "where=esp:/dev/sda1" in since)
        checks["rx_no_confirm_page"] = "confirm page shown" not in txt
        checks["rx_no_confirm_event"] = "SY_UI_EVENT confirm" not in txt
        checks["rx_no_install_scene"] = "SY_UI_STATE scene=install" not in txt
        checks["rx_no_partitioning"] = "partitioning /dev/" not in txt
        checks["rx_no_sy_gpt"] = "sy-gpt:" not in txt
        checks["rx_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["rx_no_confirm_stop"] = "confirm: user chose 止/返回" not in txt
        checks["rx_no_redetect_before_click"] = "SY_UI_EVENT option=redetect" not in txt
        checks["rx_no_exit_before_click"] = "SY_UI_EVENT option=exit" not in txt
        checks["rx_no_safe_exit_before_click"] = "user chose safe exit" not in txt
        print("fail page: code=%s options=redetect,exit focus=重新检测(index 0); next: pointer click on 安全退出 (second button)" % (
            spec["code"]), flush=True)

        # 失败页两钮几何（镜像 layout_build() fail 臂 + layout_buttons_row()）：
        # 重新检测 [874,1029] / 安全退出 [1045,1200]，y 667..726；安全退出是第二钮（index 1，styles=0）。
        lay = fail_layout("redetect,exit")
        ex, ey, erect = fail_preflight_exit_center()
        rdx, rdy, _rrect = fail_redetect_center()
        print("fail layout: %s" % [(bid, label, rect) for bid, label, rect in lay], flush=True)
        print("clicking fail-page exit button (安全退出) center=(%d,%d) rect=%s" % (ex, ey, erect), flush=True)
        checks["rx_fail_layout_ids"] = [bid for bid, _label, _rect in lay] == ["B_REDETECT", "B_EXIT"]
        checks["rx_fail_layout_labels"] = [label for _bid, label, _rect in lay] == ["重新检测", "安全退出"]
        checks["rx_fail_layout_rects"] = [rect for _bid, _label, rect in lay] == [
            (874, 667, 1029, 726), (1045, 667, 1200, 726)]
        checks["rx_fail_exit_center"] = (ex, ey, erect) == (1122, 696, (1045, 667, 1200, 726))
        checks["rx_fail_exit_center_in_own_rect"] = (erect[0] < ex < erect[2]) and (erect[1] < ey < erect[3])
        checks["rx_fail_exit_center_off_neighbours"] = all(
            not (r[0] <= ex < r[2] and r[1] <= ey < r[3]) for bid, _label, r in lay if bid != "B_EXIT")
        checks["rx_fail_exit_center_ne_redetect"] = (ex, ey) != (rdx, rdy)
        checks["rx_fail_exit_center_right_of_redetect"] = ex > rdx

        # 失败页：0 次 Tab、0 次 Enter、0 次 Esc，鼠标左键点击第二按钮【安全退出】中心 → pointer_press 记
        # g_press_id=B_EXIT → pointer_release 同点命中 → trigger_button(B_EXIT) → send_event("option=exit") →
        # init.sh option=exit) 臂 → log "user chose safe exit" → 安全关机。
        mark = sess.mark()
        sess.qmp.click(ex, ey)
        exited_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["rx_exit_event"] = "SY_UI_EVENT option=exit" in sess.text_since(mark)
        checks["rx_exit_debug_logged"] = (
            "[sy-install] ui_wait_event debug: got [option=exit]" in sess.text_since(mark))
        checks["rx_safe_exit_logged"] = exited_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["rx_qemu_powered_off"] = sess.p.poll() is not None
        print("safe exit: user chose safe exit=%s qemu_exited=%s (rc=%s)" % (
            exited_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["rx_one_boot_state"] = full.count(INSTALL_FAIL_BOOT_STATE_LINE + "\n") == 1
        checks["rx_one_disks_scene"] = full.count(INSTALL_FAIL_DISKS_STATE_LINE + "\n") == 1
        checks["rx_one_fail_state"] = full.count("SY_UI_STATE scene=fail ") == 1
        checks["rx_one_fail_state_line_exact"] = full.count(
            "SY_UI_STATE scene=fail target=1 progress=0 disks=2\n") == 1
        checks["rx_one_ui_code"] = full.count("SY_INSTALL_FAIL_UI code=" + spec["code"]) == 1
        checks["rx_one_ui_code_line"] = full.count("SY_INSTALL_FAIL_UI code=") == 1
        checks["rx_one_gui_boot"] = full.count("GUI mode enabled: efi-framebuffer + evdev") == 1
        checks["rx_one_report_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 1
        checks["rx_one_candidate"] = full.count("candidate target: /dev/nvme") == 1
        checks["rx_one_default_selected"] = full.count("single NVMe disk default-selected in UI: /dev/nvme0n1") == 1
        checks["rx_one_fail_line"] = full.count("FAIL: " + spec["reason"]) == 1
        checks["rx_one_reason_line"] = full.count("[sy-install] SY_INSTALL_FAIL reason=" + spec["reason"]) == 1
        checks["rx_exit_event_once"] = full.count("SY_UI_EVENT option=exit") == 1
        checks["rx_exit_debug_once"] = full.count(
            "[sy-install] ui_wait_event debug: got [option=exit]") == 1
        checks["rx_safe_exit_logged_once"] = full.count("user chose safe exit") == 1
        checks["rx_no_redetect_event"] = "SY_UI_EVENT option=redetect" not in full
        checks["rx_no_redetect_log"] = (
            "[sy-install] ui_wait_event debug: got [option=redetect]" not in full) and (
            "redetect: restarting installer detection (exec /init)" not in full)
        checks["rx_no_retry_replace_events"] = (
            ("SY_UI_EVENT option=retry" not in full) and ("SY_UI_EVENT option=replace_usb" not in full)
            and ("user chose retry from failure page" not in full) and ("user chose replace_usb" not in full))
        checks["rx_no_other_board_codes"] = all(("code=" + c) not in full for c in (
            "E-DISK-4KN", "E-NO-DISK", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-PART-WAIT", "E-PART-PREP", "E-WRITE", "E-DATA", "E-INSTALL"))
        checks["rx_no_confirm_scene"] = "SY_UI_STATE scene=confirm" not in full
        checks["rx_no_install_scene_any"] = "SY_UI_STATE scene=install" not in full
        checks["rx_no_done_scene"] = "SY_UI_STATE scene=done" not in full
        checks["rx_no_stay_scene"] = "SY_UI_STATE scene=stay" not in full
        checks["rx_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in full
        checks["rx_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in full
        checks["rx_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in full
        checks["rx_no_selection_click"] = ("selected target (ui click)" not in full) and (
            "SY_UI_EVENT select" not in full)
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    with open(target, "rb") as f:
        head = f.read(16 * 1024 * 1024)
        f.seek(-4096, os.SEEK_END)
        tail4k = f.read(4096)
    checks["rx_target_untouched_zero"] = (not any(head)) and (not any(tail4k))
    print("== post-fail host checks: USB failure report + untouched all-zero 4 GiB target ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(REDETECT_EXIT_CLICK_OK, flush=True)
    return 0


def run_gui_confirm_cancel_click(args, usb, work, shots, target, target_bytes):
    """图形清盘确认幕鼠标点【止 / 返回】取消分支（--confirm-cancel-click-check）：QEMU 挂安装 U 盘 + 1 块只读空白 NVMe（nvme0）。

    目标盘以 -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on 只读挂载 → 单盘默认选中（target=1，disks=2）
    → disks 幕 Tab 移焦【一键立国】→ Enter → 容量预检过 → 确认幕 #1（左键【止 / 返回】index 0 = 默认焦点，
    右键【准 / 继续】index 1 = mouse_only）。
    ① 鼠标点击确认幕左侧【止 / 返回】按钮中心（confirm_cancel_center()=(421,581)，rect (224,550,618,612)）→
       pointer_press 记 g_press_id=B_STOP → pointer_release 同点命中 → trigger_button(B_STOP) → send_event("stop") →
       SY_UI_EVENT stop → init.sh confirm 阶段 stop) 臂 → log "confirm: user chose 止/返回, returning to disk selection" →
       _gsc_stage=disks / _gsc_need_probe=1 → 重新 probe_target_disks → single NVMe disk default-selected in UI: /dev/nvme0n1
       → SY_UI_STATE scene=disks target=1 progress=0 disks=2（第二条）。
       此段绝不能出现 SY_UI_EVENT confirm / confirm: received physical click event / selected target (ui click) /
       SY_UI_STATE scene=install / partitioning。
    ② 再 Tab 移焦【一键立国】→ Enter → 确认幕 #2 → 鼠标物理点击【准 / 继续】(859,581) → 铸基 install progress=5 → 8 →
       sy-gpt rc=1 → 自动重试一次 → 第二次仍失败 → E-PART-PREP 失败页（retry,replace_usb,exit）→ 0 次 Tab 直接 Esc
       【安全退出】→ option=exit → user chose safe exit → 安全关机（QEMU 掉电退出）。"""
    expect_reason = INSTALL_FAIL_REASON
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/nvme0n1 sectors=%d (%dMiB)" % (sectors, mib)
    default_line = "single NVMe disk default-selected in UI: /dev/nvme0n1"
    probe_line = "probing target NVMe disks (excluding installation media)"
    confirm_page_line = "confirm page shown for /dev/nvme0n1 (waiting for physical click on 准)"
    print("GUI confirm-cancel-click smoke: usb=%s (%d bytes) target=%s (%d bytes, readonly=on) sectors=%d (%d MiB)" % (
        args.usb, usb, target, target_bytes, sectors, mib), flush=True)
    st0 = os.stat(target)
    tgt_before = (st0.st_size, st0.st_mtime_ns)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, readonly=True),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (single read-only NVMe target)", flush=True)
        time.sleep(0.8)
        txt = sess.text()
        checks["cx_boot_state_line"] = INSTALL_FAIL_BOOT_STATE_LINE in txt
        checks["cx_disks_state_line"] = INSTALL_FAIL_DISKS_STATE_LINE in txt
        checks["cx_single_candidate"] = (txt.count("candidate target: /dev/nvme") == 1) and (cand in txt)
        checks["cx_single_disk_default"] = default_line in txt
        checks["cx_no_confirm_before_key"] = ("confirm page shown" not in txt) and (
            "SY_UI_EVENT install" not in txt) and ("SY_UI_EVENT stop" not in txt)

        # ① disks 幕：Tab 移焦【一键立国】→ Enter → 容量预检 → 确认幕 #1
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("Tab+Enter on disks did not reach confirm scene #1; serial tail:\n" + sess.serial_tail(40))
        print("scene confirm #1 reached via keyboard Tab+Enter", flush=True)
        time.sleep(0.6)
        snapshot(sess, shots, "01-confirm-before-cancel-click", "CX1")
        since = sess.text_since(mark)
        checks["cx_confirm1_event_logged"] = "SY_UI_EVENT install" in since
        checks["cx_confirm1_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        checks["cx_confirm1_capacity_ok"] = ("target capacity ok: %d MiB >= required 8256 MiB" % mib) in since
        checks["cx_confirm1_page_shown"] = confirm_page_line in since
        checks["cx_no_install_before_cancel_click"] = ("SY_UI_STATE scene=install" not in since) and (
            "SY_UI_EVENT stop" not in since) and ("SY_UI_EVENT confirm" not in since)

        # ② 确认幕左侧【止 / 返回】按钮中心：鼠标按下 + 抬起同一坐标 → trigger_button(B_STOP) → stop → 回 disks 重探测
        sx, sy, srect = confirm_cancel_center()
        print("clicking cancel (止 / 返回) button center=(%d,%d) rect=%s" % (sx, sy, srect), flush=True)
        mark = sess.mark()
        sess.qmp.click(sx, sy)
        if not sess.wait_for("confirm: user chose 止/返回, returning to disk selection", 20, mark):
            fail("pointer click on 止 / 返回 did not trigger stop; serial tail:\n" + sess.serial_tail(40))
        if not sess.wait_for(INSTALL_FAIL_DISKS_STATE_LINE, 60, mark):
            fail("cancel click did not re-probe and repaint disks scene; serial tail:\n" + sess.serial_tail(40))
        time.sleep(0.5)
        snapshot(sess, shots, "02-disks-after-cancel-click", "CX2")
        since = sess.text_since(mark)
        checks["cx_cancel_event_stop"] = "SY_UI_EVENT stop" in since
        checks["cx_cancel_stop_debug_line"] = "[sy-install] ui_wait_event debug: got [stop]" in since
        checks["cx_cancel_confirm_event_stop"] = "ui confirm event: [stop]" in since
        checks["cx_cancel_logged"] = "confirm: user chose 止/返回, returning to disk selection" in since
        checks["cx_cancel_reprobing"] = since.count(probe_line) == 1
        checks["cx_cancel_reprobe_candidate"] = cand in since
        checks["cx_cancel_reprobes_single"] = since.count(default_line) == 1
        checks["cx_cancel_disks_state"] = INSTALL_FAIL_DISKS_STATE_LINE in since
        checks["cx_cancel_single_event"] = since.count("SY_UI_EVENT stop") == 1
        checks["cx_cancel_no_confirm_event"] = "SY_UI_EVENT confirm" not in since
        checks["cx_cancel_no_click"] = "confirm: received physical click event" not in since
        checks["cx_cancel_no_install_scene"] = "SY_UI_STATE scene=install" not in since
        checks["cx_cancel_no_partitioning"] = "partitioning /dev/" not in since
        checks["cx_cancel_no_select_click"] = ("selected target (ui click)" not in since) and (
            "SY_UI_EVENT select" not in since)
        print("cancel click -> stop -> re-probe -> disks scene repainted", flush=True)

        # ③ 回到 disks 幕后再次 Tab+Enter → 确认幕 #2 → 鼠标物理点击【准 / 继续】→ 铸基 install 幕 → sy-gpt 失败 → 自动重试 → 失败页
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("second Tab+Enter on disks did not reach confirm scene #2; serial tail:\n" + sess.serial_tail(40))
        print("scene confirm #2 reached via keyboard Tab+Enter (after pointer cancel)", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["cx_confirm2_event_logged"] = "SY_UI_EVENT install" in since
        checks["cx_confirm2_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        checks["cx_confirm2_capacity_ok"] = ("target capacity ok: %d MiB >= required 8256 MiB" % mib) in since
        checks["cx_confirm2_page_shown"] = confirm_page_line in since
        checks["cx_no_install_before_confirm_click"] = "SY_UI_STATE scene=install" not in since

        cx, cy, rect = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx, cy, rect), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx, cy)
        if not sess.wait_scene("install", 25, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(30))
        print("scene install reached via physical pointer click", flush=True)
        if not sess.wait_scene("fail", args.install_timeout, mark):
            fail("install did not reach the E-PART-PREP fail page in %ss; serial tail:\n%s" % (
                args.install_timeout, sess.serial_tail(50)))
        print("scene fail reached after two sy-gpt failures (install-fail page)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "03-fail-after-cancel-retry", "CX3")
        since = sess.text_since(mark)
        txt = sess.text()
        checks["cx_confirm_pointer_click"] = ("confirm: received physical click event" in since) and (
            "confirm: physical click verified; starting graphical install" in since)
        checks["cx_install_start_state_line"] = INSTALL_FAIL_START_STATE_LINE in since
        checks["cx_install_progress_state_line"] = INSTALL_FAIL_PROGRESS_STATE_LINE in since
        checks["cx_partitioning_logged"] = since.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["cx_fail_scene_reached"] = "SY_UI_STATE scene=fail " in since
        checks["cx_fail_state_line"] = INSTALL_FAIL_STATE_LINE in since
        checks["cx_auto_retry_logged"] = "auto retry once (graphical progress remains monotonic)" in since
        checks["cx_attempt_failed_logged"] = since.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["cx_fail_lines_two"] = since.count("FAIL: sy-gpt failed rc=1") == 2
        checks["cx_reason_lines_two"] = since.count("SY_INSTALL_FAIL reason=sy-gpt failed rc=1") == 2
        checks["cx_fail_ui_code_logged"] = since.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["cx_log_saved_esp"] = (since.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2) and (
            "where=esp:/dev/sda1" in since)
        checks["cx_no_sy_gpt_verify_ok"] = "sy-gpt: verify=ok" not in txt
        checks["cx_no_other_board_codes"] = all(("code=" + c) not in txt for c in (
            "E-DISK-SMALL", "E-DISK-4KN", "E-NO-DISK", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-PART-WAIT", "E-WRITE", "E-DATA", "E-INSTALL"))
        checks["cx_no_done_scene"] = "SY_UI_STATE scene=done" not in txt
        checks["cx_no_stay_scene"] = "SY_UI_STATE scene=stay" not in txt
        checks["cx_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in txt
        checks["cx_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["cx_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in txt
        checks["cx_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in txt
        checks["cx_no_exit_before_esc"] = "SY_UI_EVENT option=exit" not in txt
        print("fail page: code=E-PART-PREP focus=再试一次(index 0); next: Esc without any Tab -> 安全退出", flush=True)

        # ④ 失败页：0 次 Tab、0 次 Enter，直接 Esc → option=exit → user chose safe exit → QEMU 掉电
        mark = sess.mark()
        sess.qmp.key("esc")
        exit_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["cx_exit_event"] = "SY_UI_EVENT option=exit" in sess.text_since(mark)
        checks["cx_exit_debug_logged"] = (
            "[sy-install] ui_wait_event debug: got [option=exit]" in sess.text_since(mark))
        checks["cx_safe_exit_logged"] = exit_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["cx_qemu_powered_off"] = sess.p.poll() is not None
        print("exit: logged=%s qemu_exited=%s (rc=%s)" % (
            exit_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["cx_single_boot_state"] = full.count(INSTALL_FAIL_BOOT_STATE_LINE + "\n") == 1
        checks["cx_two_disks_scenes"] = full.count(INSTALL_FAIL_DISKS_STATE_LINE + "\n") == 2
        checks["cx_two_confirm_scenes"] = full.count(INSTALL_FAIL_CONFIRM_STATE_LINE + "\n") == 2
        checks["cx_single_fail_state"] = full.count("SY_UI_STATE scene=fail ") == 1
        checks["cx_single_fail_state_line_exact"] = full.count(INSTALL_FAIL_STATE_LINE + "\n") == 1
        checks["cx_confirm_page_two"] = full.count(confirm_page_line) == 2
        checks["cx_stop_events_one"] = full.count("SY_UI_EVENT stop") == 1
        checks["cx_stop_debug_lines_one"] = full.count("ui_wait_event debug: got [stop]") == 1
        checks["cx_stop_confirm_events_one"] = full.count("ui confirm event: [stop]") == 1
        checks["cx_stop_logged_one"] = full.count("confirm: user chose 止/返回, returning to disk selection") == 1
        checks["cx_install_events_two"] = full.count("SY_UI_EVENT install") == 2
        checks["cx_confirm_events_one"] = full.count("SY_UI_EVENT confirm") == 1
        checks["cx_click_logged_one"] = full.count("confirm: received physical click event") == 1
        checks["cx_click_verified_one"] = full.count(
            "confirm: physical click verified; starting graphical install") == 1
        checks["cx_two_probes"] = full.count(probe_line) == 2
        checks["cx_two_candidates"] = full.count("candidate target: /dev/nvme") == 2
        checks["cx_two_default_selected"] = full.count(default_line) == 2
        checks["cx_one_ui_code"] = full.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["cx_one_ui_code_line"] = full.count("SY_INSTALL_FAIL_UI code=") == 1
        checks["cx_two_fail_lines"] = full.count("FAIL: sy-gpt failed rc=1") == 2
        checks["cx_two_attempts"] = full.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["cx_two_attempt_failed_logs"] = full.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["cx_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["cx_one_auto_retry"] = full.count("auto retry once") == 1
        checks["cx_one_progress_state_line"] = full.count(INSTALL_FAIL_PROGRESS_STATE_LINE + "\n") == 1
        checks["cx_one_install_start_line"] = full.count(INSTALL_FAIL_START_STATE_LINE + "\n") == 1
        checks["cx_exit_event_once"] = full.count("SY_UI_EVENT option=exit") == 1
        checks["cx_safe_exit_once"] = full.count("user chose safe exit") == 1
        checks["cx_no_retry_event"] = "SY_UI_EVENT option=retry" not in full
        checks["cx_no_retry_logged"] = "user chose retry from failure page" not in full
        checks["cx_no_replace_usb_event"] = "SY_UI_EVENT option=replace_usb" not in full
        checks["cx_no_replace_usb_logged"] = "user chose replace_usb" not in full
        checks["cx_no_redetect_event"] = "SY_UI_EVENT option=redetect" not in full
        checks["cx_no_selection_click"] = ("selected target (ui click)" not in full) and (
            "SY_UI_EVENT select" not in full)
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    st1 = os.stat(target)
    tgt_after = (st1.st_size, st1.st_mtime_ns)
    checks["cx_target_untouched"] = (tgt_before == tgt_after)
    print("== post-fail host checks: USB failure report (read-only target untouched) ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(CONFIRM_CANCEL_CLICK_OK, flush=True)
    return 0


def run_gui_refresh(args, usb, work, shots, target, target_bytes):
    """图形 disks 幕【刷新】双路径分支（--refresh-check）：QEMU 挂安装 U 盘 + 1 块只读空白 NVMe（nvme0）。

    目标盘以 -drive if=none,id=nvme0,format=raw,file=<target>,readonly=on 只读挂载 → 单盘默认选中（target=1，disks=2）
    → disks 幕默认焦点 index 0【刷新】（不是【一键立国】）。
    ① 不按 Tab，直接 Enter → sy-yingshi-ui.c keyboard_key 的 KEY_ENTER 臂（!b->mouse_only）→ trigger_button(B_REFRESH)
       → SY_UI_EVENT refresh → init.sh disks 事件循环 refresh) 臂 → log "refresh requested from ui" →
       _gsc_need_probe=1 → 重新 probe_target_disks（candidate target 再打一次）→ single NVMe disk default-selected in
       UI: /dev/nvme0n1 → SY_UI_STATE scene=disks target=1 progress=0 disks=2（第二条）。
    ② 鼠标点击【刷新】按钮中心（disks_layout(1)["refresh"]）→ 同样的 refresh 事件 → 第二次重探测 → 第三条 disks 状态行。
    两次刷新期间绝不能出现 SY_UI_EVENT install / confirm / scene=confirm / scene=install / partitioning /
    selected target (ui click)（默认焦点 Enter 只刷新，不安装、不进确认幕）。
    ③ Tab 移焦到【一键立国】→ Enter → 容量预检过 → 确认幕鼠标物理点击【准 / 继续】→ 铸基 install progress=5 → 8 →
       sy-gpt rc=1 → 自动重试一次 → 第二次失败 → E-PART-PREP 失败页（retry,replace_usb,exit）→ 0 次 Tab 直接 Esc
       【安全退出】→ option=exit → user chose safe exit → 安全关机（QEMU 掉电退出）。"""
    expect_reason = INSTALL_FAIL_REASON
    sectors = target_bytes // 512
    mib = sectors // 2048
    cand = "candidate target: /dev/nvme0n1 sectors=%d (%dMiB)" % (sectors, mib)
    default_line = "single NVMe disk default-selected in UI: /dev/nvme0n1"
    probe_line = "probing target NVMe disks (excluding installation media)"
    print("GUI refresh smoke: usb=%s (%d bytes) target=%s (%d bytes, readonly=on) sectors=%d (%d MiB)" % (
        args.usb, usb, target, target_bytes, sectors, mib), flush=True)
    st0 = os.stat(target)
    tgt_before = (st0.st_size, st0.st_mtime_ns)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    sess = QemuSession(build_stage1_args(args.usb, target, sock_path, readonly=True),
                       log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached (single read-only NVMe target)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-disks-before-refresh", "RF1")
        txt = sess.text()
        checks["rf_boot_state_line"] = INSTALL_FAIL_BOOT_STATE_LINE in txt
        checks["rf_disks_state_line"] = INSTALL_FAIL_DISKS_STATE_LINE in txt
        checks["rf_single_candidate"] = (txt.count("candidate target: /dev/nvme") == 1) and (cand in txt)
        checks["rf_single_disk_default"] = default_line in txt
        checks["rf_no_install_before_refresh"] = ("confirm page shown" not in txt) and (
            "SY_UI_EVENT install" not in txt) and ("SY_UI_EVENT refresh" not in txt)

        # ① disks 幕默认焦点 index 0【刷新】：不按 Tab，直接 Enter → refresh（绝不能进确认幕/安装）
        mark = sess.mark()
        sess.qmp.key("ret")
        if not sess.wait_for("refresh requested from ui", 20, mark):
            fail("Enter on disks (default focus 刷新) did not trigger refresh; serial tail:\n" + sess.serial_tail(40))
        if not sess.wait_for(INSTALL_FAIL_DISKS_STATE_LINE, 60, mark):
            fail("first refresh did not re-probe and repaint disks scene; serial tail:\n" + sess.serial_tail(40))
        time.sleep(0.5)
        snapshot(sess, shots, "02-disks-after-enter-refresh", "RF2")
        since = sess.text_since(mark)
        checks["rf_enter_refresh_ui_event"] = "SY_UI_EVENT refresh" in since
        checks["rf_enter_refresh_debug_line"] = "[sy-install] ui_wait_event debug: got [refresh]" in since
        checks["rf_enter_refresh_event_logged"] = "ui disks event: [refresh]" in since
        checks["rf_enter_refresh_logged"] = "refresh requested from ui" in since
        checks["rf_enter_refresh_reprobed"] = probe_line in since
        checks["rf_enter_refresh_candidate"] = cand in since
        checks["rf_enter_refresh_default_selected"] = default_line in since
        checks["rf_enter_refresh_disks_state"] = INSTALL_FAIL_DISKS_STATE_LINE in since
        checks["rf_enter_refresh_single_event"] = since.count("SY_UI_EVENT refresh") == 1
        checks["rf_enter_refresh_no_install"] = "SY_UI_EVENT install" not in since
        checks["rf_enter_refresh_no_confirm"] = ("confirm page shown" not in since) and (
            "SY_UI_STATE scene=confirm" not in since) and ("SY_UI_STATE scene=install" not in since)
        checks["rf_enter_refresh_no_select"] = ("SY_UI_EVENT select" not in since) and (
            "selected target (ui click)" not in since)
        checks["rf_enter_refresh_no_partitioning"] = "partitioning /dev/" not in since
        print("Enter on disks (default focus 刷新) -> refresh requested; re-probe done", flush=True)

        # ② 鼠标物理点击【刷新】按钮中心（disks 幕右下按钮行第一个，disks_layout(1)["refresh"]）→ 第二次刷新
        lay = disks_layout(1)
        rx, ry = rect_center(lay["refresh"])
        print("clicking refresh button center=(%d,%d) rect=%s" % (rx, ry, lay["refresh"]), flush=True)
        mark = sess.mark()
        sess.qmp.click(rx, ry)
        if not sess.wait_for("refresh requested from ui", 20, mark):
            fail("pointer click on 刷新 did not trigger refresh; serial tail:\n" + sess.serial_tail(40))
        if not sess.wait_for(INSTALL_FAIL_DISKS_STATE_LINE, 60, mark):
            fail("second refresh did not re-probe and repaint disks scene; serial tail:\n" + sess.serial_tail(40))
        time.sleep(0.5)
        snapshot(sess, shots, "03-disks-after-click-refresh", "RF3")
        since = sess.text_since(mark)
        checks["rf_click_refresh_ui_event"] = "SY_UI_EVENT refresh" in since
        checks["rf_click_refresh_debug_line"] = "[sy-install] ui_wait_event debug: got [refresh]" in since
        checks["rf_click_refresh_event_logged"] = "ui disks event: [refresh]" in since
        checks["rf_click_refresh_logged"] = "refresh requested from ui" in since
        checks["rf_click_refresh_reprobed"] = probe_line in since
        checks["rf_click_refresh_candidate"] = cand in since
        checks["rf_click_refresh_default_selected"] = default_line in since
        checks["rf_click_refresh_disks_state"] = INSTALL_FAIL_DISKS_STATE_LINE in since
        checks["rf_click_refresh_single_event"] = since.count("SY_UI_EVENT refresh") == 1
        checks["rf_click_refresh_no_install"] = "SY_UI_EVENT install" not in since
        checks["rf_click_refresh_no_confirm"] = ("confirm page shown" not in since) and (
            "SY_UI_STATE scene=confirm" not in since) and ("SY_UI_STATE scene=install" not in since)
        checks["rf_click_refresh_no_select"] = ("SY_UI_EVENT select" not in since) and (
            "selected target (ui click)" not in since)
        txt = sess.text()
        checks["rf_no_install_before_tab"] = ("SY_UI_EVENT install" not in txt) and (
            "confirm page shown" not in txt) and ("SY_UI_STATE scene=confirm" not in txt) and (
            "SY_UI_STATE scene=install" not in txt) and ("partitioning /dev/" not in txt)
        print("refresh clicked -> second refresh requested; re-probe done", flush=True)

        # ③ 两次刷新后仍停在 disks 幕：Tab 移焦【一键立国】→ Enter → 容量预检 → 确认幕
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 30, mark):
            fail("Tab+Enter on disks after two refreshes did not reach confirm scene; serial tail:\n"
                 + sess.serial_tail(40))
        print("scene confirm reached via keyboard Tab+Enter (after two refreshes)", flush=True)
        time.sleep(0.6)
        since = sess.text_since(mark)
        checks["rf_install_event_logged"] = "SY_UI_EVENT install" in since
        checks["rf_confirm_state_line"] = INSTALL_FAIL_CONFIRM_STATE_LINE in since
        checks["rf_confirm_capacity_ok"] = ("target capacity ok: %d MiB >= required 8256 MiB" % mib) in since
        checks["rf_confirm_page_shown"] = (
            "confirm page shown for /dev/nvme0n1 (waiting for physical click on 准)" in since)
        checks["rf_no_install_before_click"] = "SY_UI_STATE scene=install" not in since
        checks["rf_no_confirm_event_before_click"] = "SY_UI_EVENT confirm" not in since

        # 确认幕鼠标物理点击【准 / 继续】→ 铸基 install 幕 → sy-gpt 失败 → 自动重试一次 → E-PART-PREP 失败页
        cx, cy, rect = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx, cy, rect), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx, cy)
        if not sess.wait_scene("install", 25, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(30))
        print("scene install reached via physical pointer click", flush=True)
        if not sess.wait_scene("fail", args.install_timeout, mark):
            fail("install did not reach the E-PART-PREP fail page in %ss; serial tail:\n%s" % (
                args.install_timeout, sess.serial_tail(50)))
        print("scene fail reached after two sy-gpt failures (install-fail page)", flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "04-fail-after-refresh", "RF4")
        since = sess.text_since(mark)
        txt = sess.text()
        checks["rf_confirm_pointer_click"] = ("confirm: received physical click event" in since) and (
            "confirm: physical click verified; starting graphical install" in since)
        checks["rf_install_start_state_line"] = INSTALL_FAIL_START_STATE_LINE in since
        checks["rf_install_progress_state_line"] = INSTALL_FAIL_PROGRESS_STATE_LINE in since
        checks["rf_partitioning_logged"] = since.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["rf_fail_scene_reached"] = "SY_UI_STATE scene=fail " in since
        checks["rf_fail_state_line"] = INSTALL_FAIL_STATE_LINE in since
        checks["rf_auto_retry_logged"] = "auto retry once (graphical progress remains monotonic)" in since
        checks["rf_attempt_failed_logged"] = since.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["rf_fail_lines_two"] = since.count("FAIL: sy-gpt failed rc=1") == 2
        checks["rf_reason_lines_two"] = since.count("SY_INSTALL_FAIL reason=sy-gpt failed rc=1") == 2
        checks["rf_fail_ui_code_logged"] = since.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["rf_log_saved_esp"] = (since.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2) and (
            "where=esp:/dev/sda1" in since)
        checks["rf_no_sy_gpt_verify_ok"] = "sy-gpt: verify=ok" not in txt
        checks["rf_no_other_board_codes"] = all(("code=" + c) not in txt for c in (
            "E-DISK-SMALL", "E-DISK-4KN", "E-NO-DISK", "E-TOO-MANY", "E-MEDIA", "E-IMG", "E-BOOT",
            "E-PART-WAIT", "E-WRITE", "E-DATA", "E-INSTALL"))
        checks["rf_no_done_scene"] = "SY_UI_STATE scene=done" not in txt
        checks["rf_no_stay_scene"] = "SY_UI_STATE scene=stay" not in txt
        checks["rf_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in txt
        checks["rf_no_install_ok"] = "SY_INSTALL_OK" not in txt
        checks["rf_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in txt
        checks["rf_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in txt
        checks["rf_no_confirm_stop"] = "confirm: user chose 止/返回" not in txt
        checks["rf_no_exit_before_esc"] = "SY_UI_EVENT option=exit" not in txt
        print("fail page: code=E-PART-PREP focus=再试一次(index 0); next: Esc without any Tab -> 安全退出", flush=True)

        # ④ 失败页：0 次 Tab、0 次 Enter，直接 Esc → option=exit → user chose safe exit → QEMU 掉电
        mark = sess.mark()
        sess.qmp.key("esc")
        exit_ev = sess.wait_for("user chose safe exit", 20, mark)
        checks["rf_exit_event"] = "SY_UI_EVENT option=exit" in sess.text_since(mark)
        checks["rf_exit_debug_logged"] = (
            "[sy-install] ui_wait_event debug: got [option=exit]" in sess.text_since(mark))
        checks["rf_safe_exit_logged"] = exit_ev
        end = time.time() + 25
        while time.time() < end and sess.p.poll() is None:
            time.sleep(0.25)
        checks["rf_qemu_powered_off"] = sess.p.poll() is not None
        print("exit: logged=%s qemu_exited=%s (rc=%s)" % (
            exit_ev, sess.p.poll() is not None, sess.p.poll()), flush=True)
        full = sess.text()
        checks["rf_single_boot_state"] = full.count(INSTALL_FAIL_BOOT_STATE_LINE + "\n") == 1
        checks["rf_three_disks_scenes"] = full.count(INSTALL_FAIL_DISKS_STATE_LINE + "\n") == 3
        checks["rf_single_confirm_scene"] = full.count(INSTALL_FAIL_CONFIRM_STATE_LINE + "\n") == 1
        checks["rf_single_fail_state"] = full.count("SY_UI_STATE scene=fail ") == 1
        checks["rf_single_fail_state_line_exact"] = full.count(INSTALL_FAIL_STATE_LINE + "\n") == 1
        checks["rf_refresh_events_two"] = full.count("SY_UI_EVENT refresh") == 2
        checks["rf_refresh_debug_lines_two"] = full.count("ui_wait_event debug: got [refresh]") == 2
        checks["rf_refresh_event_logged_two"] = full.count("ui disks event: [refresh]") == 2
        checks["rf_refresh_requested_two"] = full.count("refresh requested from ui") == 2
        checks["rf_three_probes"] = full.count(probe_line) == 3
        checks["rf_three_candidates"] = full.count("candidate target: /dev/nvme") == 3
        checks["rf_three_default_selected"] = full.count(default_line) == 3
        checks["rf_install_events_one"] = full.count("SY_UI_EVENT install") == 1
        checks["rf_confirm_events_one"] = full.count("SY_UI_EVENT confirm") == 1
        checks["rf_click_logged_one"] = full.count("confirm: received physical click event") == 1
        checks["rf_one_ui_code"] = full.count("SY_INSTALL_FAIL_UI code=E-PART-PREP") == 1
        checks["rf_one_ui_code_line"] = full.count("SY_INSTALL_FAIL_UI code=") == 1
        checks["rf_two_fail_lines"] = full.count("FAIL: sy-gpt failed rc=1") == 2
        checks["rf_two_attempts"] = full.count("partitioning /dev/nvme0n1 from /etc/sy-layout") == 2
        checks["rf_two_attempt_failed_logs"] = full.count("install attempt failed: sy-gpt failed rc=1") == 2
        checks["rf_two_reports_saved"] = full.count("SY_LOG_SAVED dir=/mnt/esp/SY-LOGS/") == 2
        checks["rf_one_auto_retry"] = full.count("auto retry once") == 1
        checks["rf_one_progress_state_line"] = full.count(INSTALL_FAIL_PROGRESS_STATE_LINE + "\n") == 1
        checks["rf_one_install_start_line"] = full.count(INSTALL_FAIL_START_STATE_LINE + "\n") == 1
        checks["rf_exit_event_once"] = full.count("SY_UI_EVENT option=exit") == 1
        checks["rf_safe_exit_once"] = full.count("user chose safe exit") == 1
        checks["rf_no_retry_event"] = "SY_UI_EVENT option=retry" not in full
        checks["rf_no_retry_logged"] = "user chose retry from failure page" not in full
        checks["rf_no_replace_usb_event"] = "SY_UI_EVENT option=replace_usb" not in full
        checks["rf_no_replace_usb_logged"] = "user chose replace_usb" not in full
        checks["rf_no_redetect_event"] = "SY_UI_EVENT option=redetect" not in full
        checks["rf_no_selection_click"] = ("selected target (ui click)" not in full) and (
            "SY_UI_EVENT select" not in full)
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(80), flush=True)
        return 1
    st1 = os.stat(target)
    tgt_after = (st1.st_size, st1.st_mtime_ns)
    checks["rf_target_untouched"] = (tgt_before == tgt_after)
    print("== post-fail host checks: USB failure report (read-only target untouched) ==", flush=True)
    checks.update(smoke.inspect_usb_logs(args.usb, expect_reason))
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1
    print(REFRESH_OK, flush=True)
    return 0


def execute(args):
    neg_modes = [name for name, on in (("small-disk", args.small_disk_check), ("4kn", args.fourkn_check)) if on]
    if len(neg_modes) > 1:
        fail("--small-disk-check and --4kn-check are mutually exclusive")
    neg_kind = neg_modes[0] if neg_modes else None
    if neg_kind and (args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--small-disk-check / --4kn-check cannot be combined with --ui-kill-test / --ui-kill-done-fatal")
    if args.multi_disk_check and (neg_kind or args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--multi-disk-check cannot be combined with --small-disk-check / --4kn-check / "
             "--ui-kill-test / --ui-kill-done-fatal")
    if args.stay_check and (neg_kind or args.multi_disk_check or args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--stay-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--ui-kill-test / --ui-kill-done-fatal")
    if args.fail_kill_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                 args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--fail-kill-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.no_disk_check and (neg_kind or args.multi_disk_check or args.stay_check or
                               args.fail_kill_check or args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--no-disk-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.too_many_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                args.fail_kill_check or args.no_disk_check or
                                args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--too-many-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.install_fail_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                    args.fail_kill_check or args.no_disk_check or args.too_many_check or
                                    args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--install-fail-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.install_fail_exit_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                         args.fail_kill_check or args.no_disk_check or args.too_many_check or
                                         args.install_fail_check or
                                         args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--install-fail-exit-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / "
             "--ui-kill-test / --ui-kill-done-fatal")
    if args.confirm_esc_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                   args.fail_kill_check or args.no_disk_check or args.too_many_check or
                                   args.install_fail_check or args.install_fail_exit_check or
                                   args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--confirm-esc-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / "
             "--install-fail-exit-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.fail_esc_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                args.fail_kill_check or args.no_disk_check or args.too_many_check or
                                args.install_fail_check or args.install_fail_exit_check or
                                args.confirm_esc_check or args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--fail-esc-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / "
             "--install-fail-exit-check / --confirm-esc-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.refresh_check and (neg_kind or args.multi_disk_check or args.stay_check or
                               args.fail_kill_check or args.no_disk_check or args.too_many_check or
                               args.install_fail_check or args.install_fail_exit_check or
                               args.confirm_esc_check or args.fail_esc_check or
                               args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--refresh-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / "
             "--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.confirm_cancel_click_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                            args.fail_kill_check or args.no_disk_check or args.too_many_check or
                                            args.install_fail_check or args.install_fail_exit_check or
                                            args.confirm_esc_check or args.fail_esc_check or args.refresh_check or
                                            args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--confirm-cancel-click-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / "
             "--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.fail_exit_click_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                       args.fail_kill_check or args.no_disk_check or args.too_many_check or
                                       args.install_fail_check or args.install_fail_exit_check or
                                       args.confirm_esc_check or args.fail_esc_check or args.refresh_check or
                                       args.confirm_cancel_click_check or
                                       args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--fail-exit-click-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / "
             "--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.fail_replace_click_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                          args.fail_kill_check or args.no_disk_check or args.too_many_check or
                                          args.install_fail_check or args.install_fail_exit_check or
                                          args.confirm_esc_check or args.fail_esc_check or args.refresh_check or
                                          args.confirm_cancel_click_check or args.fail_exit_click_check or
                                          args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--fail-replace-click-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / "
             "--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check / --fail-exit-click-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.redetect_click_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                      args.fail_kill_check or args.no_disk_check or args.too_many_check or
                                      args.install_fail_check or args.install_fail_exit_check or
                                      args.confirm_esc_check or args.fail_esc_check or args.refresh_check or
                                      args.confirm_cancel_click_check or args.fail_exit_click_check or
                                      args.fail_replace_click_check or args.fail_retry_click_check or
                                      args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--redetect-click-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / "
             "--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check / --fail-exit-click-check / --fail-replace-click-check / --fail-retry-click-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.redetect_exit_click_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                           args.fail_kill_check or args.no_disk_check or args.too_many_check or
                                           args.install_fail_check or args.install_fail_exit_check or
                                           args.confirm_esc_check or args.fail_esc_check or args.refresh_check or
                                           args.confirm_cancel_click_check or args.fail_exit_click_check or
                                           args.fail_replace_click_check or args.fail_retry_click_check or
                                           args.redetect_click_check or
                                           args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--redetect-exit-click-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / "
             "--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check / --fail-exit-click-check / --fail-replace-click-check / --fail-retry-click-check / --redetect-click-check / --ui-kill-test / --ui-kill-done-fatal")
    if args.fail_retry_click_check and (neg_kind or args.multi_disk_check or args.stay_check or
                                        args.fail_kill_check or args.no_disk_check or args.too_many_check or
                                        args.install_fail_check or args.install_fail_exit_check or
                                        args.confirm_esc_check or args.fail_esc_check or args.refresh_check or
                                        args.confirm_cancel_click_check or args.fail_exit_click_check or
                                        args.fail_replace_click_check or
                                        args.ui_kill_test or args.ui_kill_done_fatal):
        fail("--fail-retry-click-check cannot be combined with --small-disk-check / --4kn-check / --multi-disk-check / "
             "--stay-check / --fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / "
             "--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check / --fail-exit-click-check / --fail-replace-click-check / --ui-kill-test / --ui-kill-done-fatal")
    if neg_kind:
        # 负向分支的目标盘尺寸固定（小盘 4 GiB / 4Kn 10 GiB），忽略 --target-gib。
        args.target_gib = NEGATIVE_MODES[neg_kind]["target_gib"]
    if args.fail_kill_check:
        # fail 幕看门狗分支用 4 GiB 小盘触发 E-DISK-SMALL（同 --small-disk-check），忽略 --target-gib。
        args.target_gib = NEGATIVE_MODES["small-disk"]["target_gib"]
    if args.redetect_click_check:
        # 预检失败页鼠标点【重新检测】分支用 4 GiB 小盘触发 E-DISK-SMALL（同 --small-disk-check），忽略 --target-gib。
        args.target_gib = NEGATIVE_MODES["small-disk"]["target_gib"]
    if args.redetect_exit_click_check:
        # 预检失败页鼠标点【安全退出】分支用 4 GiB 小盘触发 E-DISK-SMALL（同 --redetect-click-check），忽略 --target-gib。
        args.target_gib = NEGATIVE_MODES["small-disk"]["target_gib"]
    if args.multi_disk_check and int(args.target_gib * 1024) < 8256:
        # 多盘分支要走到确认幕/安装：目标盘必须过 8256 MiB 容量预检（否则只会落 E-DISK-SMALL 失败幕）。
        fail("--multi-disk-check needs --target-gib >= 8.0625 (target must pass the 8256 MiB capacity preflight)")
    if args.install_fail_check and int(args.target_gib * 1024) < 8256:
        # 安装幕失败页分支要走到确认幕/铸基：目标盘必须过 8256 MiB 容量预检（否则只会落 E-DISK-SMALL 失败幕）。
        fail("--install-fail-check needs --target-gib >= 8.0625 (target must pass the 8256 MiB capacity preflight)")
    if args.install_fail_exit_check and int(args.target_gib * 1024) < 8256:
        # 安装幕失败页【安全退出】分支同样要走到确认幕/铸基：目标盘必须过 8256 MiB 容量预检（否则只会落 E-DISK-SMALL 失败幕）。
        fail("--install-fail-exit-check needs --target-gib >= 8.0625 (target must pass the 8256 MiB capacity preflight)")
    if args.confirm_esc_check and int(args.target_gib * 1024) < 8256:
        # 确认幕 Esc 分支要走到清盘确认幕：目标盘必须过 8256 MiB 容量预检（否则只会落 E-DISK-SMALL 失败幕）。
        fail("--confirm-esc-check needs --target-gib >= 8.0625 (target must pass the 8256 MiB capacity preflight)")
    if args.fail_esc_check and int(args.target_gib * 1024) < 8256:
        # 失败页 Esc【安全退出】分支要走到确认幕/铸基：目标盘必须过 8256 MiB 容量预检（否则只会落 E-DISK-SMALL 失败幕）。
        fail("--fail-esc-check needs --target-gib >= 8.0625 (target must pass the 8256 MiB capacity preflight)")
    if args.refresh_check and int(args.target_gib * 1024) < 8256:
        # disks 幕刷新双路径分支要走到确认幕/铸基：目标盘必须过 8256 MiB 容量预检（否则只会落 E-DISK-SMALL 失败幕）。
        fail("--refresh-check needs --target-gib >= 8.0625 (target must pass the 8256 MiB capacity preflight)")
    if args.confirm_cancel_click_check and int(args.target_gib * 1024) < 8256:
        # 确认幕鼠标点【止 / 返回】分支要走到确认幕/铸基：目标盘必须过 8256 MiB 容量预检（否则只会落 E-DISK-SMALL 失败幕）。
        fail("--confirm-cancel-click-check needs --target-gib >= 8.0625 (target must pass the 8256 MiB capacity preflight)")
    if args.fail_exit_click_check and int(args.target_gib * 1024) < 8256:
        # 失败页鼠标点【安全退出】分支要走到确认幕/铸基：目标盘必须过 8256 MiB 容量预检（否则只会落 E-DISK-SMALL 失败幕）。
        fail("--fail-exit-click-check needs --target-gib >= 8.0625 (target must pass the 8256 MiB capacity preflight)")
    if args.fail_replace_click_check and int(args.target_gib * 1024) < 8256:
        # 失败页鼠标点【换个 U 盘重做安装盘】分支要走到确认幕/铸基：目标盘必须过 8256 MiB 容量预检（否则只会落 E-DISK-SMALL 失败幕）。
        fail("--fail-replace-click-check needs --target-gib >= 8.0625 (target must pass the 8256 MiB capacity preflight)")
    if args.fail_retry_click_check and int(args.target_gib * 1024) < 8256:
        # 失败页鼠标点【再试一次】分支要走到确认幕/铸基：目标盘必须过 8256 MiB 容量预检（否则只会落 E-DISK-SMALL 失败幕）。
        fail("--fail-retry-click-check needs --target-gib >= 8.0625 (target must pass the 8256 MiB capacity preflight)")
    usb = smoke.validate_regular_file(args.usb, "--usb")
    work = smoke.validate_work_dir(args.work_dir)
    os.makedirs(work, exist_ok=True)
    if args.screens_dir:
        os.makedirs(args.screens_dir, exist_ok=True)
    shots = os.path.abspath(args.screens_dir) if args.screens_dir else work
    if args.no_disk_check:
        # 无目标盘分支：QEMU 只挂安装 U 盘（不挂任何 NVMe 设备），宿主不创建也不触碰 target.img；
        # --target-gib / --recreate-target 在该分支不生效。
        return run_gui_no_disk(args, usb, work, shots)
    target = os.path.join(work, "target.img")
    target_bytes = int(args.target_gib * 1024 * 1024 * 1024)
    if target_bytes < 512 or target_bytes % 512:
        fail("target disk size must be at least 512 bytes and 512-byte aligned")
    if args.too_many_check:
        # 过多目标盘分支：强制重建 5 块等大的空白盘 disk0.img..disk4.img → nvme0..nvme4（nvme0n1..nvme4n1）；
        # 宿主不创建也不触碰 target.img；--recreate-target 在该分支不生效。
        many = [os.path.join(work, "disk%d.img" % i) for i in range(TOO_MANY_DISKS)]
        for img in many:
            if os.path.exists(img):
                os.unlink(img)
            with open(img, "wb") as f:
                f.truncate(target_bytes)
        return run_gui_too_many(args, usb, work, shots, many, target_bytes)
    if args.multi_disk_check:
        # 多盘分支强制重建两块等大的空白盘：target.img → nvme1（目标）、decoy.img → nvme0（诱饵）。
        decoy = os.path.join(work, "decoy.img")
        for img in (target, decoy):
            if os.path.exists(img):
                os.unlink(img)
            with open(img, "wb") as f:
                f.truncate(target_bytes)
        return run_gui_multi_disk(args, usb, work, shots, target, decoy, target_bytes)
    if args.stay_check:
        # stay 分支要真的装到 done 幕才能验证「暂不重启」；与 --multi-disk-check 一样强制重建空白 target.img。
        args.recreate_target = True
    if args.install_fail_check:
        # install 幕失败页分支要进铸基阶段：同 --stay-check 强制重建空白 target.img（须过 8256 MiB 容量预检）。
        args.recreate_target = True
    if args.install_fail_exit_check:
        # install 幕失败页【安全退出】分支要进铸基阶段：同 --install-fail-check 强制重建空白 target.img。
        args.recreate_target = True
    if args.confirm_esc_check:
        # 确认幕 Esc 分支要走到清盘确认幕/铸基：同 --install-fail-check 强制重建空白 target.img。
        args.recreate_target = True
    if args.fail_esc_check:
        # 失败页 Esc【安全退出】分支要进铸基阶段：同 --install-fail-exit-check 强制重建空白 target.img。
        args.recreate_target = True
    if args.refresh_check:
        # disks 幕刷新双路径分支要走到清盘确认幕/铸基：同 --fail-esc-check 强制重建空白 target.img。
        args.recreate_target = True
    if args.confirm_cancel_click_check:
        # 确认幕鼠标点【止 / 返回】分支要走到清盘确认幕/铸基：同 --refresh-check 强制重建空白 target.img。
        args.recreate_target = True
    if args.fail_exit_click_check:
        # 失败页鼠标点【安全退出】分支要进铸基阶段：同 --confirm-cancel-click-check 强制重建空白 target.img。
        args.recreate_target = True
    if args.fail_replace_click_check:
        # 失败页鼠标点【换个 U 盘重做安装盘】分支要进铸基阶段：同 --fail-exit-click-check 强制重建空白 target.img。
        args.recreate_target = True
    if args.fail_retry_click_check:
        # 失败页鼠标点【再试一次】分支要进铸基阶段：同 --fail-replace-click-check 强制重建空白 target.img。
        args.recreate_target = True
    if args.redetect_click_check:
        # 预检失败页鼠标点【重新检测】分支用 4 GiB 小盘：同 --fail-kill-check 强制重建空白 target.img。
        args.recreate_target = True
    if args.redetect_exit_click_check:
        # 预检失败页鼠标点【安全退出】分支用 4 GiB 小盘：同 --redetect-click-check 强制重建空白 target.img。
        args.recreate_target = True
    if (args.recreate_target or neg_kind or args.fail_kill_check) and os.path.exists(target):
        os.unlink(target)
    if not os.path.exists(target) or os.path.getsize(target) != target_bytes:
        # New sparse file: never reuse a stale installed image for the GUI flow.
        with open(target, "wb") as f:
            f.truncate(target_bytes)
    if args.redetect_exit_click_check:
        return run_gui_redetect_exit_click(args, usb, work, shots, target, target_bytes)
    if args.redetect_click_check:
        return run_gui_redetect_click(args, usb, work, shots, target, target_bytes)
    if args.fail_retry_click_check:
        return run_gui_fail_retry_click(args, usb, work, shots, target, target_bytes)
    if args.fail_replace_click_check:
        return run_gui_fail_replace_click(args, usb, work, shots, target, target_bytes)
    if args.fail_exit_click_check:
        return run_gui_fail_exit_click(args, usb, work, shots, target, target_bytes)
    if neg_kind:
        return run_gui_negative(args, usb, work, shots, target, target_bytes, neg_kind)
    if args.confirm_cancel_click_check:
        return run_gui_confirm_cancel_click(args, usb, work, shots, target, target_bytes)
    if args.fail_kill_check:
        return run_gui_fail_kill(args, usb, work, shots, target, target_bytes)
    if args.refresh_check:
        return run_gui_refresh(args, usb, work, shots, target, target_bytes)
    if args.install_fail_check:
        return run_gui_install_fail(args, usb, work, shots, target, target_bytes)
    if args.fail_esc_check:
        return run_gui_fail_esc(args, usb, work, shots, target, target_bytes)
    if args.install_fail_exit_check:
        return run_gui_install_fail_exit(args, usb, work, shots, target, target_bytes)
    if args.confirm_esc_check:
        return run_gui_confirm_esc(args, usb, work, shots, target, target_bytes)
    log_path = os.path.join(work, "stage1.log")
    sock_path = os.path.join(work, "qmp.sock")
    args_dict = {"usb_bytes": usb, "target_bytes": target_bytes}
    # --ui-kill-test：逗号分隔的 scene 或 scene:N（N=1..9 次同幕连杀，默认 1）；按写入顺序保存。
    kill_counts = {}
    for tok in (args.ui_kill_test or "").split(","):
        tok = tok.strip()
        if not tok:
            continue
        sc, _, ns = tok.partition(":")
        sc = sc.strip()
        ns = ns.strip()
        if sc not in ("disks", "confirm", "done"):
            fail("--ui-kill-test supports disks,confirm,done (optional :N), got %r" % (tok,))
        if ns == "":
            cnt = 1
        elif ns.isdigit() and 1 <= int(ns) <= 9:
            cnt = int(ns)
        else:
            fail("--ui-kill-test count must be 1..9 in %r" % (tok,))
        kill_counts[sc] = kill_counts.get(sc, 0) + cnt
    print("GUI smoke: usb=%s (%d bytes) target=%s (%s GiB)%s%s" % (
        args.usb, usb, target, args.target_gib,
        (" ui_kill_test=%s" % ",".join("%s:%d" % (k, v) for k, v in kill_counts.items())) if kill_counts else "",
        " stay_check" if args.stay_check else ""),
        flush=True)

    sess = QemuSession(build_stage1_args(args.usb, target, sock_path), log_path, sock_path)
    checks = {}
    fatal = None
    try:
        if not sess.wait_for("GUI mode enabled", 120):
            fail("installer did not enter GUI mode; serial tail:\n" + sess.serial_tail(40))
        print("stage1 GUI enabled", flush=True)
        sess.connect_qmp(15)
        # 幕一 营室启卷 -> 幕二 疆界勘定 (payload SHA-256 verification under TCG is slow)
        if not sess.wait_scene("disks", args.select_timeout):
            fail("did not reach disks scene in %ss; serial tail:\n%s" % (args.select_timeout, sess.serial_tail(40)))
        print("scene disks reached", flush=True)
        if "disks" in kill_counts:
            # 自测钩子在此幕 kill -9 了图形前端（可连杀 N 次）：等看门狗把本幕重启完再截图/注入输入。
            if not wait_restarts(sess, "disks", kill_counts["disks"], 30):
                fail("watchdog did not restart the graphical UI in disks scene; serial tail:\n" + sess.serial_tail(40))
            print("watchdog restarted UI in disks scene (%d)" % kill_counts["disks"], flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "01-disks", "ACT2")

        # Tab: 刷新 -> 一键立国 ; Enter triggers install request -> confirm scene
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        snapshot(sess, shots, "02-disks-focus-install", "ACT2")
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 20, mark):
            fail("Tab+Enter on disks did not reach confirm scene; serial tail:\n" + sess.serial_tail(30))
        print("scene confirm reached via keyboard Tab+Enter", flush=True)
        if "confirm" in kill_counts:
            # 自测钩子在 confirm 幕等待点 kill -9 了图形前端（可连杀 N 次）：等看门狗重启并按状态文件重绘确认页，
            # 再截图/按 Enter——验证确认页（默认焦点【止】）重启后语义不变。
            if not wait_restarts(sess, "confirm", kill_counts["confirm"], 30):
                fail("watchdog did not restart the graphical UI in confirm scene; serial tail:\n" + sess.serial_tail(40))
            print("watchdog restarted UI in confirm scene (%d)" % kill_counts["confirm"], flush=True)
        time.sleep(0.6)
        snapshot(sess, shots, "03-confirm", "ACT3")

        # Safety: on confirm the default focus is 「止 / 返回」; keyboard Enter must
        # never confirm.  It should trigger 止 and return to disks scene.
        mark = sess.mark()
        sess.qmp.key("ret")
        returned = sess.wait_scene("disks", 15, mark)
        time.sleep(0.8)
        snapshot(sess, shots, "04-confirm-enter-returned-disks", "ACT3")
        checks["confirm_keyboard_enter_cannot_confirm"] = returned
        checks["confirm_scene_after_enter_not_install"] = "scene=install" not in sess.text_since(mark)
        print("confirm Enter -> returned to disks: %s" % returned, flush=True)
        if not returned:
            fail("keyboard Enter on confirm did not return to disks (safety check); serial tail:\n" + sess.serial_tail(30))

        # Re-open confirm with keyboard and physically click 「准 / 继续」.
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        sess.qmp.key("ret")
        if not sess.wait_scene("confirm", 20, mark):
            fail("second Tab+Enter did not reach confirm scene")
        time.sleep(0.6)
        cx, cy, rect = confirm_button_center()
        print("clicking confirm button center=(%d,%d) rect=%s" % (cx, cy, rect), flush=True)
        mark = sess.mark()
        sess.qmp.click(cx, cy)
        if not sess.wait_scene("install", 25, mark):
            fail("pointer click on 准 / 继续 did not enter install scene; serial tail:\n" + sess.serial_tail(30))
        checks["confirm_mouse_click_starts_install"] = True
        print("scene install reached via physical pointer click", flush=True)
        time.sleep(1.0)
        snapshot(sess, shots, "05-install-start", "ACT3")

        # Log detail overlay: open, screenshot, close via Enter (keyboard_key closes when shown).
        time.sleep(3.0)
        lx, ly = log_button_center()
        sess.qmp.click(lx, ly, settle=0.8)
        snapshot(sess, shots, "06-install-log-overlay", "ACT3")
        sess.qmp.key("ret")
        time.sleep(0.4)
        snapshot(sess, shots, "07-install-after-log-close", "ACT3")

        # Progress monotonic check while install runs.
        prog_seen = []
        deadline = time.time() + args.install_timeout
        last_state_len = 0
        done = False
        shot_mid = False
        while time.time() < deadline:
            txt = sess.text()
            lines = [ln for ln in txt.splitlines() if ln.startswith("SY_UI_STATE scene=install ")]
            for ln in lines[last_state_len:]:
                try:
                    prog_seen.append(int(ln.split("progress=")[1].split()[0]))
                except Exception:
                    pass
            last_state_len = len(lines)
            if "SY_UI_STATE scene=done " in txt:
                done = True
                break
            if "SY_UI_STATE scene=fail " in txt:
                fail("installer entered fail scene; serial tail:\n" + sess.serial_tail(50))
            if not shot_mid and prog_seen and max(prog_seen) >= 30:
                time.sleep(0.3)
                snapshot(sess, shots, "08-install-mid", "ACT3")
                shot_mid = True
            if sess.p.poll() is not None:
                break
            time.sleep(0.5)
        checks["install_reached_done_scene"] = done
        checks["install_progress_monotonic"] = bool(prog_seen) and all(
            b >= a for a, b in zip(prog_seen, prog_seen[1:]))
        checks["install_progress_advanced"] = bool(prog_seen) and max(prog_seen) >= 90
        print("install progress samples: %s" % prog_seen, flush=True)
        if not done:
            fail("install did not reach done scene within %ss; serial tail:\n%s" % (args.install_timeout, sess.serial_tail(50)))
        if args.ui_kill_done_fatal:
            # done 幕连杀 3 次 → 重启用尽 → ui_dead_fatal 的 done 分支：
            # 安装已写后校验通过，只记 SY_INSTALL_OK_UI_DEAD 并安全关机，不写失败报告、不自动重启。
            if not sess.wait_for("SY_UI_DEAD_FATAL scene=done restarts=2", 90):
                fail("ui_dead_fatal(done) not reached; serial tail:\n" + sess.serial_tail(50))
            dt_end = time.time() + 60
            while time.time() < dt_end and sess.p.poll() is None:
                time.sleep(0.25)
            txt = sess.text()
            checks["done_dead_fatal_logged"] = "SY_UI_DEAD_FATAL scene=done restarts=2" in txt
            checks["done_dead_fatal_keeps_install_ok"] = "SY_INSTALL_OK_UI_DEAD scene=done" in txt
            checks["done_dead_fatal_no_reboot_requested"] = "SY_REBOOT_REQUESTED" not in txt
            checks["done_dead_fatal_no_failure_report"] = "SY_LOG_SAVED" not in txt
            checks["done_dead_fatal_no_install_fail"] = "SY_INSTALL_FAIL" not in txt
            checks["done_dead_fatal_three_kills"] = txt.count("SY_UI_SELFTEST_KILL scene=done ") == 3
            checks["done_dead_fatal_restarted_twice"] = txt.count("SY_UI_RESTARTED scene=done ") == 2
            checks["done_dead_fatal_qemu_powered_off"] = sess.p.poll() is not None
            checks["done_dead_fatal_no_stay_scene"] = "SY_UI_STATE scene=stay" not in txt
            raise _DoneFatalHandled()
        if "done" in kill_counts:
            # 自测钩子在 done 幕等待点杀过图形前端（可连杀 N 次）：等看门狗重启并重绘“大政归位”后再截图/按键。
            if not wait_restarts(sess, "done", kill_counts["done"], 30):
                fail("watchdog did not restart the graphical UI in done scene; serial tail:\n" + sess.serial_tail(40))
            print("watchdog restarted UI in done scene (%d)" % kill_counts["done"], flush=True)
        time.sleep(0.8)
        snapshot(sess, shots, "09-done", "ACT4")
        done_state = sess.text()
        checks["done_state_progress_100"] = "SY_UI_STATE scene=done target=1 progress=100" in done_state

        if args.stay_check:
            # 大政归位默认焦点 = 【暂不重启】(index 0)：不按 Tab，直接 Enter → stay 事件 →
            # init.sh: user chose stay / safe power off → scene=stay → sleep 2 → 停前端 → 卸载 → sync →
            # poweroff -f（QEMU 自行掉电退出）；绝不能走 SY_REBOOT_REQUESTED / sy-reboot。
            mark = sess.mark()
            sess.qmp.key("ret")
            stayed = sess.wait_for("user chose stay / safe power off", 20, mark)
            if not stayed:
                fail("Enter on done scene (default focus 暂不重启) did not log the stay choice; serial tail:\n"
                     + sess.serial_tail(40))
            stay_state = sess.wait_for("SY_UI_STATE scene=stay ", 10, mark)
            snap_stay = ""
            if stay_state:
                # stay 幕只停留约 2 s 就安全关机：只抓 1 帧（常规 5 帧快照耗时可能错过窗口）。
                try:
                    snap_stay = snapshot(sess, shots, "10-stay-scene", "STAY", frames=1)
                except GuiSmokeError as exc:
                    print("WARN stay scene screenshot missed: %s" % exc, flush=True)
            stay_end = time.time() + 30
            while time.time() < stay_end and sess.p.poll() is None:
                time.sleep(0.25)
            full = sess.text()
            since = sess.text_since(mark)
            done_idx = full.find("SY_UI_STATE scene=done target=1 progress=100")
            stay_idx = full.find("SY_UI_STATE scene=stay ")
            checks["stay_enter_logged"] = stayed
            checks["stay_ui_event"] = "SY_UI_EVENT stay" in since
            checks["stay_scene_state_line"] = "SY_UI_STATE scene=stay target=1 progress=100 disks=2" in since
            checks["stay_scene_seen_once"] = full.count("SY_UI_STATE scene=stay ") == 1
            checks["stay_scene_after_done"] = (stay_idx != -1) and (done_idx != -1) and (stay_idx > done_idx)
            checks["stay_scene_screenshot"] = bool(snap_stay) and os.path.exists(snap_stay)
            checks["stay_qemu_powered_off"] = sess.p.poll() is not None
            checks["stay_never_requests_reboot"] = "SY_REBOOT_REQUESTED" not in full
            checks["stay_no_reboot_event"] = "SY_UI_EVENT reboot" not in full
            checks["stay_no_reboot_choice"] = "user chose reboot" not in full
            checks["stay_no_watchdog_restart"] = "SY_UI_RESTART scene=" not in full
            checks["stay_no_ui_dead_fatal"] = "SY_UI_DEAD_FATAL" not in full
            checks["stay_no_fail_scene"] = "SY_UI_STATE scene=fail" not in full
            checks["stay_no_failure_report"] = "SY_LOG_SAVED" not in full
            checks["stay_install_ok_logged"] = (
                "SY_INSTALL_OK device=/dev/nvme0n1 verified=sha256 partitions=7" in full)
            checks["serial_no_install_fail"] = "SY_INSTALL_FAIL" not in full
            print("stay: logged=%s state=%s qemu_exited=%s (rc=%s) screenshot=%s" % (
                stayed, stay_state, sess.p.poll() is not None, sess.p.poll(), snap_stay), flush=True)
            raise _StayHandled()

        # Tab: 暂不重启 -> 立即重启 ; Enter requests reboot -> sy-reboot -> QEMU exits (-no-reboot)
        mark = sess.mark()
        sess.qmp.key("tab")
        time.sleep(0.5)
        snapshot(sess, shots, "10-done-focus-reboot", "ACT4")
        sess.qmp.key("ret")
        reboot_req = sess.wait_for("SY_REBOOT_REQUESTED", 20, mark)
        checks["done_enter_requests_reboot"] = reboot_req
        print("reboot requested: %s" % reboot_req, flush=True)
        time.sleep(2.0)
        if sess.p.poll() is None:
            # Give the kernel reset a moment, then stop the VM ourselves.
            try:
                sess.p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
        checks["qemu_reset_or_exit_after_sy_reboot"] = sess.p.poll() is not None
        print("qemu exited after reboot request: %s (rc=%s)" % (sess.p.poll() is not None, sess.p.poll()), flush=True)
        snapshot_text = sess.text()
        checks["serial_no_install_fail"] = "SY_INSTALL_FAIL" not in snapshot_text
        if kill_counts:
            # 看门狗自测断言：只在本轮带 --ui-kill-test 时启用。
            checks["ui_kill_selftest_armed"] = "SELFTEST ONLY sy.ui-kill-test armed" in snapshot_text
            total_restart_lines = snapshot_text.count("SY_UI_RESTART scene=")
            for sc, cnt in kill_counts.items():
                checks["ui_selftest_kill_" + sc] = (
                    snapshot_text.count("SY_UI_SELFTEST_KILL scene=%s " % sc) == cnt)
                checks["ui_watchdog_restarted_" + sc] = (
                    snapshot_text.count("SY_UI_RESTARTED scene=%s " % sc) == cnt)
                # 重启预算按幕独立：每一幕的首次重启都必须是 attempt=1（不累计前几幕的失败次数）。
                checks["ui_watchdog_attempt1_" + sc] = ("SY_UI_RESTART scene=%s attempt=1" % sc) in snapshot_text
                if cnt >= 2:
                    checks["ui_watchdog_attempt2_" + sc] = ("SY_UI_RESTART scene=%s attempt=2" % sc) in snapshot_text
            checks["ui_watchdog_no_dead_fatal"] = "SY_UI_DEAD_FATAL" not in snapshot_text
            checks["ui_watchdog_restart_total_matches"] = total_restart_lines == sum(kill_counts.values())
            if sum(kill_counts.values()) > 2:
                # 跨幕累计重启超过旧的“整轮全局 2 次”上限仍全部恢复：按幕独立预算生效的直接证据。
                checks["ui_watchdog_beyond_old_global_budget2"] = total_restart_lines > 2
    except (_DoneFatalHandled, _StayHandled):
        pass
    except GuiSmokeError as exc:
        fatal = str(exc)
    finally:
        sess.stop()
    if fatal:
        print("ERROR: %s" % fatal, file=sys.stderr, flush=True)
        print("---- stage1 serial tail ----\n" + sess.serial_tail(60), flush=True)
        return 1

    print("== post-install host checks on target image ==", flush=True)
    post = smoke.inspect_target_image(target)
    checks.update(post)
    for k, v in checks.items():
        print("check %-36s %s" % (k, "PASS" if v else "FAIL"), flush=True)
    if not all(checks.values()):
        return 1

    if args.ui_kill_done_fatal:
        print("UI_DONE_FATAL_SMOKE_OK (watchdog dead_fatal at done scene: install kept verified, safe poweroff, "
              "no auto-reboot; QEMU closed loop only; 3A6000 real-board unverified)", flush=True)
        return 0

    if args.skip_stage2:
        if args.stay_check:
            print("QEMU_GUI_STAY_CHECK_OK (four-act GUI flow + done 暂不重启 -> stay scene -> safe poweroff; "
                  "stage2 skipped; QEMU closed loop only; 3A6000 real-board unverified)", flush=True)
        else:
            print("GUI_SMOKE_STAGE1_OK (stage2 skipped; QEMU flow only, 3A6000 real-board boot unverified)", flush=True)
        return 0

    print("== stage 2: target-only NVMe boot ==", flush=True)
    if not run_stage2(target, work, args.boot_timeout):
        return 1
    if args.stay_check:
        print("QEMU_GUI_STAY_CHECK_OK (four-act GUI flow + done 暂不重启 -> stay scene -> safe poweroff, "
              "target verified, target-only stage2 reached; QEMU closed loop only; "
              "3A6000 real-board USB boot/install remains unverified)", flush=True)
        return 0
    print("QEMU_GUI_SMOKE_OK (four-act GUI flow + target-only stage2; QEMU closed loop only; "
          "3A6000 real-board USB boot/install remains unverified)", flush=True)
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--usb", required=True)
    ap.add_argument("--work-dir", required=True)
    ap.add_argument("--screens-dir", default=None)
    ap.add_argument("--target-gib", type=float, default=12.0)
    ap.add_argument("--recreate-target", action="store_true")
    ap.add_argument("--select-timeout", type=int, default=480)
    ap.add_argument("--install-timeout", type=int, default=2400)
    ap.add_argument("--boot-timeout", type=int, default=180)
    ap.add_argument("--skip-stage2", action="store_true")
    ap.add_argument("--ui-kill-test", default=None,
                    help="comma list of scene[:N] tokens (disks,confirm,done; N=1..9 kills in that scene, "
                         "default 1) whose watchdog restarts are asserted; the watchdog has a per-scene budget "
                         "(UI_RESTART_MAX=2), so several scenes can each be killed in the same run; the booted "
                         "USB must carry the same sy.ui-kill-test=<list> on its kernel cmdline")
    ap.add_argument("--ui-kill-done-fatal", action="store_true",
                    help="assert the watchdog's ui_dead_fatal branch at the done scene (SY_INSTALL_OK_UI_DEAD + "
                         "safe poweroff, no report, no auto-reboot); the booted USB needs sy.ui-kill-test=done:3")
    ap.add_argument("--small-disk-check", action="store_true",
                    help="graphical negative branch: attach a 4 GiB target, Tab+Enter 一键立国 must fail preflight "
                         "into the fail scene (E-DISK-SMALL) with a USB failure report and an untouched target; "
                         "then Enter (重新检测) must exec /init back to disks and failing again, Tab+Enter "
                         "(安全退出) must power off")
    ap.add_argument("--4kn-check", dest="fourkn_check", action="store_true",
                    help="graphical negative branch: attach a 10 GiB NVMe target with logical_block_size=4096; "
                         "Tab+Enter 一键立国 must fail the LBA preflight into the fail scene (E-DISK-4KN) with "
                         "a USB failure report and an untouched target; then 重新检测 / 安全退出 as in --small-disk-check")
    ap.add_argument("--multi-disk-check", action="store_true",
                    help="two-disk graphical branch: attach a blank decoy NVMe (nvme0) and a blank target NVMe "
                         "(nvme1); disks scene shows both with no default selection (target=0) and keyboard cannot "
                         "start install; click the second card (select=1) then 一键立国 -> confirm for /dev/nvme1n1; "
                         "keyboard Enter on confirm (止/返回) must re-probe and clear the selection; re-select, "
                         "confirm, click 准 -> install to /dev/nvme1n1 with grub.cfg retargeted and the decoy disk "
                         "untouched; stage2 boots both disks in the same order and reaches second-stage init")
    ap.add_argument("--stay-check", action="store_true",
                    help="「暂不重启」branch (mutually exclusive with --small-disk-check / --4kn-check / "
                         "--multi-disk-check / --ui-kill-*): same single-disk four-act install on a freshly "
                         "recreated blank target; at the done scene press Enter WITHOUT Tab (default focus = "
                         "暂不重启) -> SY_UI_EVENT stay -> user chose stay / safe power off -> SY_UI_STATE "
                         "scene=stay target=1 progress=100 disks=2 -> safe poweroff (QEMU exits by itself); "
                         "never SY_REBOOT_REQUESTED; target verified on the host, then target-only stage2")
    ap.add_argument("--fail-kill-check", action="store_true",
                    help="graphical fail-scene watchdog branch (mutually exclusive with --small-disk-check / "
                         "--4kn-check / --multi-disk-check / --stay-check / --ui-kill-*): attach a 4 GiB target "
                         "(same E-DISK-SMALL preflight refusal as --small-disk-check) and use a test USB copy "
                         "whose grub.cfg linux line carries sy.ui-kill-test=fail:1; init.sh kills the graphical "
                         "UI once at the fail scene -> SY_UI_RESTART/SY_UI_RESTARTED scene=fail attempt=1 -> the "
                         "restarted UI redraws the fail page; Enter (重新检测) -> exec /init -> disks -> Tab+Enter "
                         "-> second fail killed+restarted again; Tab+Enter (安全退出) -> safe poweroff; target "
                         "untouched + USB failure report")
    ap.add_argument("--no-disk-check", action="store_true",
                    help="graphical no-target negative branch (mutually exclusive with --small-disk-check / "
                         "--4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / --ui-kill-*): "
                         "attach ONLY the installer USB and no NVMe device at all (no target.img is created); "
                         "the first probe_target_disks in gui_select_and_confirm finds COUNT=0 -> init.sh fail "
                         "'no target NVMe whole disk found' -> graphical fail page E-NO-DISK "
                         "(SY_UI_STATE scene=fail target=0 progress=0 disks=1, disks scene never shown); Enter "
                         "(重新检测) -> option=redetect -> exec /init -> second fail; Tab+Enter (安全退出) -> "
                         "option=exit -> safe poweroff; USB failure report meta=result=fail")
    ap.add_argument("--too-many-check", action="store_true",
                    help="graphical too-many-targets negative branch (mutually exclusive with --small-disk-check / "
                         "--4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / --no-disk-check / "
                         "--ui-kill-*): attach the installer USB plus 5 blank NVMe disks (nvme0..nvme4, work/"
                         "disk0.img..disk4.img, no target.img is created); the first probe_target_disks in "
                         "gui_select_and_confirm finds COUNT=5 > 5-1 (USB locked) -> init.sh fail 'too many target "
                         "NVMe disks for installer UI: 5' -> graphical fail page E-TOO-MANY (SY_UI_STATE scene=fail "
                         "target=0 progress=0 disks=5, disks scene never shown, 5 candidate target: lines); Enter "
                         "(重新检测) -> option=redetect -> exec /init -> second fail; Tab+Enter (安全退出) -> "
                         "option=exit -> safe poweroff; 5 disks untouched + USB failure report meta=result=fail")
    ap.add_argument("--install-fail-check", action="store_true",
                    help="graphical install-phase failure-page branch (mutually exclusive with --small-disk-check / "
                         "--4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / --no-disk-check / "
                         "--too-many-check / --ui-kill-*): one blank target disk attached READ-ONLY "
                         "(-drive if=none,id=nvme0,format=raw,file=target.img,readonly=on; needs --target-gib >= "
                         "8.0625); disks -> Tab+Enter -> confirm (pointer click on 准) -> install progress 5 -> 8 -> "
                         "sy-gpt fails rc=1 -> auto retry once -> second failure -> fail page E-PART-PREP "
                         "(SY_UI_STATE scene=fail target=1 progress=8 disks=2, options retry,replace_usb,exit); "
                         "Enter (再试一次) -> option=retry -> install again -> third failure; Tab+Enter "
                         "(换个 U 盘重做安装盘) -> option=replace_usb -> safe poweroff; readonly target untouched "
                         "+ USB failure report meta=result=fail")
    ap.add_argument("--install-fail-exit-check", action="store_true",
                    help="graphical install-phase failure-page 安全退出 branch (mutually exclusive with "
                         "--small-disk-check / --4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / "
                         "--no-disk-check / --too-many-check / --install-fail-check / --ui-kill-*): same read-only NVMe "
                         "target flow as --install-fail-check up to the first E-PART-PREP fail page "
                         "(retry,replace_usb,exit; focus starts on 再试一次); instead of Enter press Tab+Tab+Enter to "
                         "reach the third button 安全退出 (index 2) -> option=exit -> user chose safe exit -> safe "
                         "poweroff; never option=retry / option=replace_usb; readonly target untouched + USB failure "
                         "report meta=result=fail")
    ap.add_argument("--confirm-esc-check", action="store_true",
                    help="graphical wipe-confirm page keyboard-guard branch (mutually exclusive with "
                         "--small-disk-check / --4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / "
                         "--no-disk-check / --too-many-check / --install-fail-check / --install-fail-exit-check / "
                         "--ui-kill-*): read-only 12 GiB NVMe target (needs --target-gib >= 8.0625); disks -> Tab+Enter "
                         "-> confirm #1 -> Esc = 止 / 返回 (stop, re-probe, back to disks, never confirm/install) -> "
                         "Tab+Enter -> confirm #2 -> Tab x3 + Enter still only 止 / 返回 (准 / 继续 is mouse-only and "
                         "Tab skips it) -> back to disks -> Tab+Enter -> confirm #3 -> pointer click on 准 / 继续 -> "
                         "install progress 5 -> 8 -> sy-gpt fails rc=1 -> auto retry once -> fail page E-PART-PREP "
                         "retry/replace_usb/exit -> Tab+Tab+Enter on 安全退出 -> option=exit -> safe poweroff; "
                         "readonly target untouched + USB failure report meta=result=fail")
    ap.add_argument("--fail-esc-check", action="store_true",
                    help="graphical install-phase failure-page Esc branch (mutually exclusive with "
                         "--small-disk-check / --4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / "
                         "--no-disk-check / --too-many-check / --install-fail-check / --install-fail-exit-check / "
                         "--confirm-esc-check / --ui-kill-*): same read-only NVMe target flow as "
                         "--install-fail-exit-check up to the first E-PART-PREP fail page (retry,replace_usb,exit; "
                         "default focus on 再试一次 index 0); press Esc directly with zero Tab presses -> "
                         "keyboard_key scene_is('fail') -> trigger_button(B_EXIT) -> option=exit -> user chose safe "
                         "exit -> safe poweroff; never option=retry / option=replace_usb; readonly target untouched "
                         "+ USB failure report meta=result=fail")
    ap.add_argument("--refresh-check", action="store_true",
                    help="graphical disks-scene refresh branch (mutually exclusive with --small-disk-check / "
                         "--4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / --no-disk-check / "
                         "--too-many-check / --install-fail-check / --install-fail-exit-check / --confirm-esc-check / "
                         "--fail-esc-check / --ui-kill-*): read-only NVMe target (needs --target-gib >= 8.0625); "
                         "disks default focus is 刷新 -> Enter = refresh only (re-probe, single disk stays "
                         "default-selected; never install/confirm) -> pointer click on 刷新 -> refresh again -> "
                         "re-probe -> Tab+Enter -> confirm pointer click on 准 / 继续 -> install progress 5 -> 8 -> "
                         "sy-gpt fails rc=1 -> auto retry once -> fail page E-PART-PREP retry/replace_usb/exit -> Esc "
                         "with zero Tab presses -> option=exit -> safe poweroff; never option=retry / option=replace_usb; "
                         "readonly target untouched + USB failure report meta=result=fail")
    ap.add_argument("--confirm-cancel-click-check", action="store_true",
                    help="graphical wipe-confirm page pointer-click cancel branch (mutually exclusive with "
                         "--small-disk-check / --4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / "
                         "--no-disk-check / --too-many-check / --install-fail-check / --install-fail-exit-check / "
                         "--confirm-esc-check / --fail-esc-check / --refresh-check / --ui-kill-*): read-only NVMe "
                         "target (needs --target-gib >= 8.0625); disks -> Tab+Enter -> confirm #1 -> pointer click on "
                         "止 / 返回 (left button) -> stop -> re-probe -> disks -> Tab+Enter -> confirm #2 -> pointer "
                         "click on 准 / 继续 -> install progress 5 -> 8 -> sy-gpt fails rc=1 -> auto retry once -> "
                         "fail page E-PART-PREP retry/replace_usb/exit -> Esc with zero Tab presses -> option=exit -> "
                         "safe poweroff; never option=retry / option=replace_usb; readonly target untouched + USB "
                         "failure report meta=result=fail")
    ap.add_argument("--fail-exit-click-check", action="store_true",
                    help="graphical install-phase failure-page pointer-click 安全退出 branch (mutually exclusive with "
                         "--small-disk-check / --4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / "
                         "--no-disk-check / --too-many-check / --install-fail-check / --install-fail-exit-check / "
                         "--confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check / "
                         "--ui-kill-*): same read-only NVMe target flow as --fail-esc-check up to the first E-PART-PREP "
                         "fail page (retry,replace_usb,exit; default focus on 再试一次 index 0); instead of Esc, pointer "
                         "click on the third button 安全退出 (fail_exit_center() = (1122,696), rect "
                         "(1045,667,1200,726), mirrored from layout_build() + layout_buttons_row()) -> option=exit -> "
                         "user chose safe exit -> safe poweroff; never option=retry / option=replace_usb; readonly "
                         "target untouched + USB failure report meta=result=fail")
    ap.add_argument("--fail-replace-click-check", action="store_true",
                    help="graphical install-phase failure-page pointer-click 换个 U 盘重做安装盘 branch (mutually "
                         "exclusive with --small-disk-check / --4kn-check / --multi-disk-check / --stay-check / "
                         "--fail-kill-check / --no-disk-check / --too-many-check / --install-fail-check / "
                         "--install-fail-exit-check / --confirm-esc-check / --fail-esc-check / --refresh-check / "
                         "--confirm-cancel-click-check / --fail-exit-click-check / --ui-kill-*): same read-only NVMe "
                         "target flow as --fail-esc-check up to the first E-PART-PREP fail page "
                         "(retry,replace_usb,exit; default focus on 再试一次 index 0); instead of Esc, pointer click "
                         "on the second button 换个 U 盘重做安装盘 (fail_replace_center() = (908,696), rect "
                         "(788,667,1029,726), mirrored from layout_build() + layout_buttons_row()) -> "
                         "option=replace_usb -> user chose replace_usb; sync + safe shutdown -> poweroff; never "
                         "option=retry / option=exit; readonly target untouched + USB failure report meta=result=fail")
    ap.add_argument("--fail-retry-click-check", action="store_true",
                    help="graphical install-phase failure-page pointer-click 再试一次 branch (mutually exclusive with "
                         "--small-disk-check / --4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / "
                         "--no-disk-check / --too-many-check / --install-fail-check / --install-fail-exit-check / "
                         "--confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check / "
                         "--fail-exit-click-check / --fail-replace-click-check / --ui-kill-*): same read-only NVMe "
                         "target flow as --fail-replace-click-check up to the first E-PART-PREP fail page "
                         "(retry,replace_usb,exit; default focus on 再试一次 index 0); instead of another button, pointer "
                         "click on the first button 再试一次 (fail_retry_center() = (694,696), rect "
                         "(617,667,772,726), mirrored from layout_build() + layout_buttons_row()) -> option=retry -> "
                         "user chose retry from failure page -> install progress 8 -> third failure -> second fail page "
                         "-> Tab+Enter on 换个 U 盘重做安装盘 -> option=replace_usb -> user chose replace_usb; sync + "
                         "safe shutdown -> poweroff; never option=exit; readonly target untouched + USB failure "
                         "report meta=result=fail")
    ap.add_argument("--redetect-click-check", action="store_true",
                    help="graphical boot-time preflight failure-page pointer-click 重新检测 branch (mutually exclusive with "
                         "--small-disk-check / --4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / "
                         "--no-disk-check / --too-many-check / --install-fail-check / --install-fail-exit-check / "
                         "--confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check / "
                         "--fail-exit-click-check / --fail-replace-click-check / --fail-retry-click-check / --ui-kill-*): "
                         "4 GiB NVMe target (same fixed target as --small-disk-check, ignores --target-gib); disks -> "
                         "Tab+Enter -> preflight refuses before confirm -> fail page E-DISK-SMALL options redetect,exit "
                         "(default focus on 重新检测 index 0); instead of Enter, pointer click on the first button 重新检测 "
                         "(fail_redetect_center() = (951,696), rect (874,667,1029,726), mirrored from layout_build() + "
                         "layout_buttons_row()) -> option=redetect -> redetect: restarting installer detection (exec /init) "
                         "-> second boot -> second disks scene -> Tab+Enter -> second fail page -> Tab+Enter on 安全退出 "
                         "-> option=exit -> user chose safe exit -> poweroff; never option=retry / option=replace_usb")
    ap.add_argument("--redetect-exit-click-check", action="store_true",
                    help="graphical boot-time preflight failure-page pointer-click 安全退出 branch (mutually exclusive "
                         "with --small-disk-check / --4kn-check / --multi-disk-check / --stay-check / --fail-kill-check / "
                         "--no-disk-check / --too-many-check / --install-fail-check / --install-fail-exit-check / "
                         "--confirm-esc-check / --fail-esc-check / --refresh-check / --confirm-cancel-click-check / "
                         "--fail-exit-click-check / --fail-replace-click-check / --fail-retry-click-check / "
                         "--redetect-click-check / --ui-kill-*): 4 GiB NVMe target (same fixed target as "
                         "--small-disk-check, ignores --target-gib); disks -> Tab+Enter -> preflight refuses before "
                         "confirm -> fail page E-DISK-SMALL options redetect,exit (default focus on 重新检测 index 0); "
                         "instead of keyboard, pointer click on the second button 安全退出 "
                         "(fail_preflight_exit_center() = (1122,696), rect (1045,667,1200,726), mirrored from "
                         "layout_build() + layout_buttons_row()) -> option=exit -> user chose safe exit -> poweroff; "
                         "target stays all-zero; never option=redetect")
    args = ap.parse_args(argv)
    try:
        return execute(args)
    except (GuiSmokeError, smoke.SmokeError) as exc:
        print("ERROR: %s" % exc, file=sys.stderr)
        return 1
    except OSError as exc:
        print("ERROR: %s" % (exc.strerror or exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())