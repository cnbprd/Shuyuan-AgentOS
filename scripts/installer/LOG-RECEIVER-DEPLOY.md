# 日志归集端部署指南（log-receiver）

本文件说明怎样把 `scripts/installer/log-receiver.py` 部署成第一版正式版之后的安装报错日志归集端，并把 `upload-install-log.sh` 切过去。代码侧（http 后端、协议、参考接收器）已就绪并实测，见 `install-logs/README.md`。

## 0. 时机

- **正式版 tag 之前**：上传默认走 `repo` 后端（提交到 `install-logs/`），与现在完全一致；可先把接收端部署好并填好 `ENDPOINT=`，不影响现状。
- **正式版 tag 一打**（`v[0-9]*` 且不带 `-rc`/`-dev` 等后缀）：`upload-install-log.sh` 自动改走 `http` 后端；`repo` 后端默认被拒（exit 3）。
- 过渡期回退：临时设 `SY_LOG_BACKEND=repo SY_LOG_ALLOW_AFTER_RELEASE=1`；或显式 `SY_LOG_BACKEND=http SY_LOG_ENDPOINT=...`。

## 1. 形态选择

| 形态 | 做法 | 适用 |
|---|---|---|
| A. 反代终止 TLS（推荐） | receiver 监听 `127.0.0.1:8080`，Nginx/Caddy 对公网提供 HTTPS 并转发 | 有域名/证书，需限流、访问日志 |
| B. receiver 直接 HTTPS | `--host 0.0.0.0 --tls-cert fullchain.pem --tls-key privkey.pem`（TLS ≥ 1.2） | 单机、内网、小规模 |

两种形态都支持 Bearer token（`--token` 或环境变量 `SY_LOG_TOKEN`）与 `GET /healthz`。

## 2. 安装（Ubuntu/Debian + systemd 示例）

```bash
# 1) 专用用户与目录（storage 归该用户可写）
sudo useradd --system --no-create-home --shell /usr/sbin/nologin sy-log-receiver
sudo install -d -m 0750 -o sy-log-receiver -g sy-log-receiver /var/lib/sy-install-logs
sudo install -d -m 0755 /opt/sy-log-receiver
sudo install -d -m 0750 /etc/sy-log-receiver

# 2) 拷贝程序与 systemd 单元
sudo install -m 0644 scripts/installer/log-receiver.py /opt/sy-log-receiver/log-receiver.py
sudo install -m 0644 scripts/installer/log-receiver.service /etc/systemd/system/sy-log-receiver.service

# 3) 写入 token（不入库；改用强随机串）
printf 'SY_LOG_TOKEN=%s\n' '<TOKEN>' | sudo tee /etc/sy-log-receiver/env >/dev/null
sudo chmod 0600 /etc/sy-log-receiver/env

# 4) 校对并启动
sudo systemd-analyze verify /etc/systemd/system/sy-log-receiver.service
sudo systemctl daemon-reload
sudo systemctl enable --now sy-log-receiver
systemctl status --no-pager sy-log-receiver
curl -fsS http://127.0.0.1:8080/healthz    # 期望 {"ok": true, "service": "sy-log-receiver"}
```

直接 HTTPS（形态 B）时把 unit 的 `ExecStart` 改为：

```
ExecStart=/usr/bin/python3 /opt/sy-log-receiver/log-receiver.py --dir /var/lib/sy-install-logs --host 0.0.0.0 --port 443 --tls-cert /etc/sy-log-receiver/fullchain.pem --tls-key /etc/sy-log-receiver/privkey.pem
```

（证书可用 Let's Encrypt 签发，或内网自签；自签时客户端需配 `SY_LOG_CACERT`，见 §4。）

## 3. 反向代理示例（形态 A）

Caddy（自动 HTTPS）：

```
logs.example.com {
    reverse_proxy 127.0.0.1:8080
}
```

Nginx（证书路径按实际；建议同时加 `client_max_body_size 32m;` 与 `limit_req` 限流）：

```
server {
    listen 443 ssl;
    server_name logs.example.com;
    ssl_certificate     /etc/letsencrypt/live/logs.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/logs.example.com/privkey.pem;
    client_max_body_size 32m;
    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }
}
```

## 4. 客户端配置与切换

1. 编辑 `scripts/installer/log-destination.conf`，填 `ENDPOINT=https://logs.example.com/v1/install-logs`（若用自签/私有 CA，再填 `CACERT=/path/to/ca.pem` 或让客户端设 `SY_LOG_CACERT`）。
2. **不要**把 `TOKEN` 写进入库配置；各上传机设环境变量 `SY_LOG_TOKEN=<TOKEN>`（Windows 经 `collect-install-log.ps1 -Upload` 调用 WSL 时，需在 WSL 侧设置该变量，例如写入 `~/.bashrc` 或 `/etc/environment`）。
3. 冒烟验证（任意一份报告目录，例如 QEMU 样本 `release/installer/qemu-smoke-cancel/SY-LOGS-sample` 复制为 `<report-id>` 目录名后）：

```bash
SY_LOG_BACKEND=http SY_LOG_ENDPOINT=https://logs.example.com/v1/install-logs \
SY_LOG_TOKEN=<TOKEN> bash scripts/installer/upload-install-log.sh <report-dir>
# 期望：SY_LOG_UPLOADED backend=http ... http=201（内容完全相同的重复上传为 http=200 already-exists）
```

4. 提交 `log-destination.conf`；等正式版 tag 打出后自动生效。

## 5. 存储、备份与保留

- 落盘结构同 `install-logs/`：`<存储根>/<report-id>/{meta.txt,install.log,dmesg.txt,probe.txt,...}`；同 report-id 仅当解包后的目录树与已落盘内容逐字节相同才幂等返回 200（不覆盖），内容不同返回 409 `already exists with different content` 并保留第一份报告，上传端可用新的 report-id 重传第二份日志。
- 服务只增不删：不做自动清理；容量监控/归档/清理策略由运维按“只增不改、长期保留”原则人工执行（可参考 `install-logs/README.md` 的规则）。
- 报告含 `dmesg.txt`，可能带磁盘序列号/UUID/MAC：存储盘与备份按内部敏感数据管理，不对外公开。
- 建议限制：单请求 body ≤ 32 MiB（接收器内置）、解包 ≤ 64 MiB、成员 ≤ 200；接收器对 gzip 解压流另有硬上限（单次 `read` ≤ 1 MiB、累计解压 ≤ 72 MiB = 64 MiB 解包上限 + 8 MiB 头部/对齐余量），避免 GNU longname/PAX 扩展头在成员校验前按声明大小放大内存，超限返回 413；写入磁盘前做 sha256 校验（请求头 `X-Sy-Sha256` 不匹配返回 400）。

### 5.1 连接与请求上限（2026-12-25，D1055 / CR-027）

旧版只有 body/解压上限，没有连接与时间上限：TLS 直连形态下 `wrap_socket(listen_socket)` 的握手在
`serve_forever` 主线程里做，一条只建连不发 ClientHello 的 TCP 连接就能卡死整个监听；明文形态没有
空闲超时、并发上限与请求总时长上限，慢连接可永久占住线程与 32 MiB 请求体缓冲。现默认值（可用同名
命令行参数覆盖）：

| 参数 | 默认 | 含义 |
|---|---|---|
| `--max-connections` | 64 | 全局同时在处理的连接数上限（含 TLS 握手、慢请求）；超限明文回 `503 Service Unavailable` 并关连接，TLS 未握手直接关 |
| `--max-per-ip` | 16 | 单个源 IP 同时占用的连接数上限；超限同样 503 |
| `--handshake-timeout` | 10 s | TLS 握手超时（握手在工作线程执行，不再阻塞 accept） |
| `--idle-timeout` | 30 s | 单次读/写空闲超时（慢请求头在无数据 30 s 后被踢掉） |
| `--request-deadline` | 300 s | 单个连接从接受到响应的总时长硬上限（到点 `shutdown` 连接，线程与槽位释放） |

边界：这些上限只挡单源慢连接与资源无界增长；**多 IP 分布式洪泛仍可打满 64 槽**——公网暴露请保持
形态 A（反代负责限流/缓冲慢客户端），并把 `--request-deadline` 按链路速度调整（到点会掐掉超慢但合法的
大包上传）。上传端 `upload-install-log.sh` 自 2026-12-25 起不再把 Bearer token 放进 curl 命令行
（写到私有 TMP 下 0600 `curl.cfg`，由 `curl -K` 读取）。

## 6. 排障

| 现象 | 排查 |
|---|---|
| `curl: (60) SSL certificate problem` | 证书链不完整或私有 CA：补全链，或客户端配 `SY_LOG_CACERT` / `CACERT=` |
| 401 `unauthorized` | 服务端 `SY_LOG_TOKEN` 与客户端不一致，或代理剥掉了 `Authorization` 头 |
| 400 `sha256 mismatch` / `unsafe member path` / `member path (component) too long` / `too many members` / `missing or empty required file` / `corrupt tar.gz` | 报告包被改动、截断/损坏、条目/路径超限或非安装器产出，重新从 U 盘收集，勿编辑原始日志；上传脚本已提前拦截 >199 条目与 >20 MiB |
| 413 `body exceeds` / `decompressed tar stream too large` | 报告异常过大（目录 > 20 MiB 上传脚本已先拒绝），或 tar 头/扩展头声明解压体积超限（单次读取 >1 MiB 或累计解压 >72 MiB）；检查日志是否暴涨或包是否为安装器产出 |
| 502/504 | 反代连不上 `127.0.0.1:8080`：`systemctl status sy-log-receiver`、`journalctl -u sy-log-receiver` |
| 503 `Service Unavailable` | 连接数超过上限（默认全局 64 / 单 IP 16）或慢连接占满槽位：等几秒重试；频繁出现说明被刷或 `--max-connections` 太小 |
| 脚本 exit 4 且重试 3 次 | 网络不通/服务未起/TLS 失败；看 `curl` 报错与接收器日志 |