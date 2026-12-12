# sb — 四协议面板（Alpine 64MB 起，v2.6）

一条命令装完 **VLESS-XHTTP + AnyTLS + Snell + Hysteria2**，装完直接进面板：装/看/改端口/重启/日志/升级/卸载都在菜单里。

- 目标系统：Alpine（musl），Debian/Ubuntu 等任意 `sh` 环境也能跑
- 目标内存：64MB 起（无 swap），按内存自动调 Go 运行时参数
- 架构：x86_64 / aarch64 / armv7 / armv6 / i386
- 内核：Xray（xhttp）+ sing-box 1.14+（anytls / snell / hy2），一次安装、一套端口与订阅

## 安装

```sh
(curl -LfsS https://raw.githubusercontent.com/peter1629/sb/main/sb.sh \
  -o /usr/local/bin/sb || wget -q -O /usr/local/bin/sb \
  https://raw.githubusercontent.com/peter1629/sb/main/sb.sh) \
&& chmod +x /usr/local/bin/sb && sb
```

再执行一次 `sb` 随时回到面板。

## 面板

```
   ____  ____        VLESS-XHTTP · AnyTLS
  / ___|| __ )       Snell       · Hysteria2
  \___ \|  _ \
   ___) | |_) |
  |____/|____/

  四协议面板 v2.0     64MB 起 · 无 swap
  ────────────────────────────────────────────────
  系统 Alpine Linux v3.21    内存 64MB    模式 openrc
  内核 sing-box 1.14.9 · Xray 26.11.9
  服务 sing-box ● 运行   xray ● 运行   订阅 ● 运行
  节点 xhttp 20000 · anytls 20001 · snell 20002 · hy2 20003 · 订阅 20004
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
```

- `[1]` 只需填起始端口，其余端口自动 +1，密钥/证书已存在则复用
- `[7]` 看服务状态、pid、匿名内存占用、监听端口
- `[9]` 拉 GitHub 最新 sing-box / Xray 重装，密钥不变
- `[11]` 从本仓库拉最新脚本覆盖 `/usr/local/bin/sb`

## 端口规则

只填第一个端口 `P`，后面自动连续：

| 协议 | 端口 | 传输 | 混淆 |
|---|---|---|---|
| VLESS-XHTTP | P | TCP | 下行随机填充 `xPaddingBytes=100-1000` + 随机 path |
| AnyTLS | P+1 | TCP + TLS(自签) | 协议自带 padding scheme |
| Snell | P+2 | UDP | v5 `obfs_mode=http`，伪装成 HTTP |
| Hysteria2 | P+3 | UDP + TLS(自签) | `obfs: salamander` + 独立随机密码 |
| 订阅 HTTP | P+4 | TCP | 随机 token 路径 |

防火墙放通：TCP `P`~`P+1`、UDP `P+2`~`P+3`、TCP `P+4`。

## 订阅

安装时探测公网 IP，生成到 `/etc/sb/sub/<token>/`：

- `v2ray.txt` — base64，v2rayN / v2rayNG / NekoBox 直接导入
- `mihomo.yaml` — mihomo / Clash.Meta（xhttp 需 mihomo 1.19+）
- `singbox.json` — sing-box 客户端 outbounds
- `surge.txt` — Surge / Stash 的 snell 行
- `links.txt` — 明文分享链接

订阅地址：`http://<IP>:<订阅端口>/<token>/v2ray.txt`，端口默认是**起始端口前一位**（如 3200 → 3199），可用 `--sub-port 30000` 自选，`--no-sub` 关掉内置 http 只留文件。每次安装都会重新开启订阅，不会因为上次失败一直关着。

## 命令行（不想用面板时）

```sh
sb install --port 20000 [--ip 1.2.3.4] [--sni www.bing.com] \
           [--snell-ver 5|6] [--snell-obfs http|none] [--no-sub|--sub] [--new-cert] \
           [--sub-port 30000] [--lite|--full]
sb info | sb port 30000 | sb sub | sb res | sb st | sb ups | sb del | sb check | sb update
sb --dry-run      # 只生成并校验配置，不动服务
```

## 说明

- xhttp 走明文（`security: none`），配 CDN 可直接用；要上 TLS 把 Xray 配置里的 `security` 改成 `tls` 并补证书。
- Snell 客户端填 `version=4`（v5 线路与 v4 等价）+ `obfs=http, obfs-host=<SNI>`；`--snell-ver 6` 时没有 obfs，改用流量整形。
- Hysteria2 的 obfs 密码订阅里已带，手动加节点别漏 `obfs-password`。
- 64MB 实测：sing-box 匿名内存约 9MB、Xray 约 6MB，其余是二进制文件页，内存紧张时内核回收。
- 服务由脚本自己按 pidfile 拉起/停止，openrc 只负责开机自启（`/etc/init.d/sb`）。

## 64MB 机型

- 磁盘：两个内核合计约 116MB，安装前建议 `/` 至少 250MB 可用（脚本会预检，不够直接报错）
- 运行：常驻匿名内存 sing-box ≈ 9MB、Xray ≈ 6MB，其余是可回收的文件页
- 自动调参（按 `MemTotal`）：≤96MB → `GOGC=20 GOMEMLIMIT=12MiB GOMAXPROCS=1`，Xray `bufferSize=32`；≤192MB → `GOGC=40 / 28MiB / bufferSize=32`；更大则放宽
- 安装临时文件放 `/usr/local/bin/.dl`（同盘），不再写 `/tmp`——小内存机器的 `/tmp` 常是 tmpfs
- 64MB 无 swap 时自动进入 **lite 模式**：只跑 sing-box 一个内核，但仍是四个节点——`VLESS-WS + AnyTLS + Snell + Hysteria2`（xhttp 只有 Xray 有，两个内核在这点内存里放不下）
- 想用 xhttp：`sb xhttp`（Xray 单内核，仅 xhttp）；内存 ≥128MB 或能开 swap 时 `sb full` 四协议同开
- 面板 `[14]` = `sb lite`

## Alpine 上踩过的坑（v2.1~v2.2 已修）

| 现象 | 原因 | 处理 |
|---|---|---|
| `sing-box 无法运行` | 官方 `linux-*` 包是 glibc 链接，Alpine 是 musl | 自动改下 `-musl` 包；失败再 `apk add gcompat` |
| 订阅服务起不来、`httpd: applet not found` | Alpine 基础 busybox 没有 httpd | 自动 `apk add busybox-extras`；无 apk 时用 python3 兜底 |
| `rc-service` 启动失败 / 卡在 stopping | `need net` 在精简系统上没有 net 服务；supervise-daemon 停止会拿锁 | 改软依赖 `use net`，进程改由脚本自管，单服务 `sb` |
| 重装后端口被占、新旧实例并存 | 异常退出留下的孤儿进程 | 启动前清理同配置路径的残留进程 |
| 下载失败 / TLS 报错 | 极简系统没有 CA，或 GitHub 直连不稳 | 自动补 ca-certificates，8 个镜像轮询，TLS 校验失败自动降级重试 |

自检：`sb check`（校验配置）、`sb st`（进程与端口）、`sb diag`（装不上时把这段发出来：系统/内存/磁盘/内核版本/服务状态/最近错误）。
