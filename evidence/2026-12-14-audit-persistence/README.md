# 审计链落盘 + 启动回放 + 篡改即拒（2026-12-14）

同一张 `system_audit_persist19.img` 跑三次，每次 userdata 都从 `userdata_CR15_clean0.img` 重做，
不复用上一轮目录（复用脏 userdata 会让探针读到旧任务/旧链，结论不可信）。

## 镜像与输入

| 项 | 值 |
| --- | --- |
| `system_audit_persist19.img` | 104,857,600 B，`51eea88cf7c2c1bd0ea290138abaabcaa66017f1112bc57b4a5669dcf72faf56`（`system_dispatch_verify15.img` + 9 产物；`qemu-verify-image.sh` 9/9 `match`） |
| `userdata_persist19_boot1.img`（运行前） | `de9d23dfcdfb9bb7ff18e33ffacdfbcc3916e0bb17c04605cfd833dbd6365e77` |
| `userdata_persist19_boot2.img`（运行前，含回填 `audit.log`） | `de14248fdf1e67f9878017c8ee27e2e28dfdfc96cac6d2ce5273eb53b8c12e56` |
| `userdata_persist19_boot3.img`（运行前，含篡改 `audit.log`） | `b50826126629272b25835adf0048dd7888e00c9c8521c1e91871d0860a4706bf` |
| 回填/篡改的源文件 | `audit-boot1-55lines.log`（37,026 B，55 行，seq 0–54）；篡改点是第 1 条记录的 `resource` 字段首字符（`6970…` → `0970…`），字段数与十六进制合法性都保持 |

## 三轮结论

| 轮次 | 预置 | `audit_boot_seq` | 百工 | 落盘 |
| --- | --- | --- | --- | --- |
| boot1 | 无（全新设备） | `0` | 19 项全 `ok`，`result=PASS` | 55 行（seq 0–54），37,026 B |
| boot2 | boot1 的 `audit.log` 原样回填 | `55` | 19 项全 `ok`，`result=PASS` | 110 行，74,206 B |
| boot3 | 同文件，改 1 个十六进制位 | `-1`（链未加载） | `result=FAIL`（**预期**） | 37,026 B，`sha256` 未变 |

`55` 是这轮的核心数字：boot1 的最后一条是 seq 54、文件正好 55 行，所以 boot2 的第一条新记录只能是 55。
它同时排除了“重启后又从 0 起一条新链”这种假通过。

boot3 的判定标准是下面这行 `reason`，不是退出码：

```text
[shuyuan-baigong] baigong_public_read_allow=FAIL ret=-4 v=1 bytes=0  reason=audit log unavailable
```

## 文件

| 文件 | 说明 |
| --- | --- |
| `qemu-boot1-fresh.log` / `qemu-boot2-restored.log` / `qemu-boot3-tampered.log` | 三次 QEMU 串口全量日志（各约 156 KB），均以 `QEMU_RC=124`（`timeout` 正常收尾）结束 |
| `baigong-result-boot{1,2,3}.log` | 设备内 `/shuyuan/baigong/result.log` 原文（用 `debugfs -R "cat"` 取出） |
| `audit-boot1-55lines.log` / `audit-boot2-110lines.log` | 设备内 `/shuyuan/jingzhi/audit.log` 原文；14 字段/行，`\t` 分隔、每字段十六进制 |
| `SHA256SUMS` | 上述文件的校验和（`sha256sum -c` 可直接验证） |

> 说明：按仓库既有约定，`*.log` 不进版本库（`.gitignore` 第 18 行），所以这里只提交 `README.md` 与 `SHA256SUMS`。
> `SHA256SUMS` 是构建机上那批原始文件的哈希记录，用于事后核对同一批文件是否被换过，不等于这些文件随仓分发。

## 复现要点

- `scripts/qemu-clean-userdata.sh` 每次从基版重做 userdata；回填 `audit.log` 时用 `debugfs write`，
  写完必须 `cat` 回读并 `cmp`——`debugfs` 的 `write` 在源路径含空格时**静默失败**，这次踩过一次。
- 回填文件的属主/权限必须是 `1000:1000`、`0600`、父目录 `0700`：知止服务以 uid 1000 运行，
  属主不对会走“不可读 → faulty”这条分支，看起来像篡改，实际是自造故障。
- 判读顺序：先看 `audit_boot_seq`，再看 `baigong_public_read_allow` 的 `reason`，最后才看 `result=`。