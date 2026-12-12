# sb — Alpine 64MB 四协议小钢炮

一条命令装完 **VLESS-XHTTP + AnyTLS + Snell + Hysteria2**，端口连续、订阅带本机 IP、四个协议都开各自能开的混淆。

- 目标系统：Alpine（musl），也适用于 Debian/Ubuntu 等任意带 `sh` 的发行版
- 目标内存：64MB 起，自动按内存调 Go 运行时参数，不依赖 swap
- 架构：x86_64 / aarch64 / armv7 / armv6 / i386
- 内核：Xray（xhttp）+ sing-box 1.14+（anytls / snell / hy2），一次安装，一套端口与订阅

## 安装

```sh
wget -O sb.sh https://raw.githubusercontent.com/peter1629/sb/main/sb.sh
sh sb.sh install --port 20000
```

装完会打印四个节点和订阅地址，同时生成 `sb` 命令：

```sh
sb            # 菜单
sb info       # 节点 + 订阅
sb port 30000 # 只改起始端口，其余自动 +1
sb sub        # 重新探测 IP 并重建订阅
sb res        # 重启
sb st         # 状态
sb ups        # 升级内核到最新
sb del        # 卸载
```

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

安装时自动探测公网 IP，生成到 `/etc/sb/sub/<token>/`：

- `v2ray.txt` — base64，v2rayN / v2rayNG / NekoBox 直接导入
- `mihomo.yaml` — mihomo / Clash.Meta（xhttp 需 mihomo 1.19+）
- `singbox.json` — sing-box 客户端 outbounds（anytls / snell / hy2）
- `surge.txt` — Surge / Stash 的 snell 行
- `links.txt` — 明文分享链接

订阅地址形如 `http://<IP>:<P+4>/<token>/v2ray.txt`，可用 `--no-sub` 关掉内置 http 服务只留文件。

## 常用参数

```
--port 20000        起始端口（默认 20000）
--ip 1.2.3.4        固定订阅里的服务器 IP（默认自动探测）
--sni www.bing.com  TLS 证书 CN 与伪装域名
--snell-ver 5|6     snell 版本，v5 有 obfs，v6 是流量整形
--snell-obfs http|none
--uuid <uuid>       固定 UUID
--no-sub / --sub    关闭 / 开启内置订阅服务
--new-cert          重新生成自签证书
--dry-run           只生成并校验配置，不动服务
```

## 说明

- xhttp 走明文（`security: none`），配 CDN 可直接用；要上 TLS 把 Xray 里的 `security` 改成 `tls` 并补证书。
- Snell 客户端填 `version=4`（v5 线路与 v4 等价）+ `obfs=http, obfs-host=<SNI>`；`--snell-ver 6` 时没有 obfs。
- Hysteria2 的 obfs 密码在订阅里已带，手动添加节点时别漏 `obfs-password`。
- 64MB 实测：sing-box 匿名内存约 9MB、Xray 约 6MB，其余是二进制文件页，内存紧张时内核回收。
- 服务用 openrc `supervise-daemon` 守护并开机自启；没有 init 的环境退化为 nohup + pidfile。
