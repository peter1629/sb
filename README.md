# sb — 协议面板（3/4 协议可选，Alpine 64MB 可跑，v3.16）

一条命令装完，装完直接进面板。**三协议** = AnyTLS + Snell + Hysteria2，只装 sing-box，64MB 机器直接跑；**四协议** = 再加 VLESS-XHTTP，多装一个 Xray。

- 目标系统：Alpine（musl），Debian/Ubuntu 等任意 `sh` 环境也能跑
- 架构：x86_64 / aarch64 / armv7 / armv6 / i386
- 订阅：本机公网 IP 生成，端口默认「起始端口 - 1」，可自选

## 安装

```sh
(curl -LfsS https://raw.githubusercontent.com/peter1629/sb/main/sb.sh \
  -o /usr/local/bin/sb || wget -q -O /usr/local/bin/sb \
  https://raw.githubusercontent.com/peter1629/sb/main/sb.sh) \
&& chmod +x /usr/local/bin/sb && sb
```

面板第一问就是协议数；想直接命令行：

```sh
sb install --port 3200 --proto 3     # 三协议，64MB 可跑
sb install --port 3200 --proto 4     # 四协议，需要 Xray
```

## 端口

| 模式 | 节点端口 | 订阅 |
|---|---|---|
| 3 协议 | P(VLESS-REALITY) / P+1(anytls) / P+2(hy2) | P-1 |
| 4 协议 | P(xhttp) / P+1(anytls) / P+2(snell) / P+3(hy2) | P-1 |

切换协议数（3↔4）会沿用你第一次填的起始端口（状态里的 `BASE_PORT`），不会跳回 20000。

订阅端口想换：`--sub-port 30000`；起始端口是 1 时前面没位置，会提示订阅关闭（只留文件）。

## 面板

```
  协议面板 v3.0     3/4 协议可选 · 3 协议 64MB 可跑
  ────────────────────────────────────────────────
  系统 Alpine Linux v3.25    内存 64MB    模式 openrc
  内核 sing-box 1.14.9（3 协议，仅此一个内核）
  服务 sing-box ● 运行   订阅 ● 运行
  节点 snell 3200 · anytls 3201 · hy2 3202 · 订阅 3199  (3 协议)
  ────────────────────────────────────────────────

  【节点】
    [1] 一键安装 / 重装      [2] 查看节点与订阅
    [3] 修改起始端口         [4] 重新生成订阅
  【服务】
    [5] 重启服务             [6] 停止服务
    [7] 运行状态             [8] 查看日志
  【维护】
    [9] 升级内核             [10] 检查配置
    [11] 更新脚本            [12] 卸载
    [13] 诊断信息（装不上时看这个）
```

## 命令行

```sh
sb install --port 3200 [--proto 3|4] [--sub-port 3199] [--ip 1.2.3.4] [--sni www.bing.com]
           [--snell-ver 6|5] [--snell-obfs http|none] [--uuid <uuid>] [--no-sub] [--new-cert]
sb info | sb port 3300 | sb sub | sb res | sb st | sb ups | sb del | sb check | sb update | sb diag
sb --dry-run      # 只生成并校验配置，不动服务
```

## 配置要点

- **内存**：≤96MB → `GOGC=10 GOMEMLIMIT=8MiB GOMAXPROCS=1`，Xray `bufferSize=16`、`connIdle=120`；≤192MB → `40 / 28MiB / bufferSize=32`
- **sing-box**：DNS 走 1.1.1.1 + 223.5.5.5（`prefer_ipv4`），`route.default_domain_resolver` 必填，sniff + hijack-dns
- **AnyTLS**：协议自带 padding，TLS 自签
- **VLESS-REALITY**（三协议首位）：sing-box 原生 REALITY，握手站点默认 `www.apple.com`，安装时会探测服务器能否访问该 SNI，不通会提示换 `--sni`；密钥/短 ID 自动生成
- **Snell**（仅四协议）：默认 **v6**（`version=6` + `mode=default` 流量整形，无 obfs，客户端填 `version=6`）；老客户端用 `--snell-ver 5` 退回 v5（`obfs=http`，客户端填 `version=4`）
- **Hysteria2**：`obfs: salamander` + 独立密码，`ignore_client_bandwidth`，masquerade 走 bing
- **XHTTP**：`xPaddingBytes=100-1000` + 随机 path，明文（配 CDN 直接可用）
- **服务**：脚本按 pidfile 自管进程（TERM→3s→KILL），openrc 只有一个开机项 `sb`；启动前清理同配置残留进程
- **安装**：临时文件在 `/usr/local/bin/.dl`（同盘，不占 `/tmp`），8 个镜像轮询，缺 CA 自动补并降级重试，装前预检磁盘

## Alpine 上的坑（已修）

| 现象 | 原因 | 处理 |
|---|---|---|
| `sing-box 无法运行` | 官方 `linux-*` 是 glibc 包 | 自动下 `-musl` 包，失败再 `apk add gcompat` |
| `缺少 unzip`，四协议装不上 | 极小镜像没有 unzip / busybox unzip | Xray 改为直接下载**裸二进制**（自带 release 资产，amd64/arm64），zip 仅作兜底；下载改为大文件 300s 超时、最多 4 个源，且不再把半截文件当成功 |
| 订阅起不来 / 只有文件没有链接 | Alpine 基础 busybox 没 httpd，busybox-extras/nc/python3 也没有 | 依次尝试 httpd → busybox-extras → **内置 sbsub 静态服务（4.6MB，随包下载）** → nc → python3，保证有订阅链接 |
| 服务启动失败 | 精简系统没有 `net` 服务 | 改软依赖 `use net` |
| 重装后端口被占、实例并存 | 异常退出的孤儿进程 | 启动前按配置路径清理 |
| 订阅不再生成 | `SUB_ON=0` 被写死 | 每次安装重算，生成后自检文件与进程 |
