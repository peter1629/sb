#!/bin/sh
#==============================================================================
# sb.sh  v1.0   Alpine 64MB 四协议小钢炮
#   VLESS-XHTTP(Xray) + AnyTLS + Snell + Hysteria2(sing-box)
#
#   一条命令装完四个协议，端口连续：P(xhttp) P+1(anytls) P+2(snell) P+3(hy2)
#   订阅用本机公网 IP 生成，内置 tiny http 订阅服务（可选）
#
#   用法：
#     sh sb.sh install --port 20000          # 安装（默认端口 20000）
#     sh sb.sh install --port 20000 --ip 1.2.3.4 --sni www.bing.com
#     sb info | sb port 30000 | sb res | sb sub | sb st | sb del | sb ups
#
#   说明：xhttp 只有 Xray 内核支持，anytls/snell/hy2 由 sing-box 承担，
#         两个内核同一次安装、同一套端口与订阅，不需要单独为 xhttp 装一套。
#==============================================================================
set -u

APP="sb"
SB_VER="${SB_VER:-1.14.9}"
XR_VER="${XR_VER:-26.11.9}"
ROOT="${SB_ROOT:-}"                     # 测试用根前缀，正式运行为空
ETC="$ROOT/etc/sb"
XRAY_ETC="$ROOT/etc/xray"
BOX_ETC="$ROOT/etc/sing-box"
BIN="$ROOT/usr/local/bin"
LOG="$ROOT/var/log/sb"
RUN="$ROOT/run"
SUB="$ETC/sub"
TLS="$ETC/tls"
ENVF="$ETC/sb.env"
DEF_PORT=20000
DEF_SNI="www.bing.com"

DRY=0; NO_SUB=0; SUB_FORCE=0; NEW_CERT=0; FORCE=0
P_ARG=""; IP_ARG=""; SNI_ARG=""; SNELLVER_ARG=""; SNELL_OBFS_ARG=""; UUID_ARG=""

# 状态默认值（load 时被 sb.env 覆盖）
P_XHTTP=""; P_ANYTLS=""; P_SNELL=""; P_HY2=""; P_SUB=""
UUID=""; XPATH=""; ANY_PW=""; HY2_PW=""; SNELL_PSK=""; SNI=""; SERVER_IP=""
TOKEN=""; SNELL_VER=5; SNELL_CV=4; SNELL_OBFS="http"; SUB_ON=1
HY2_OBFS_PW=""; XPAD="100-1000"

msg()  { printf '%s\n' "$*"; }
warn() { printf '! %s\n' "$*" >&2; }
die()  { printf 'x %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

need_root() { [ "$(id -u)" = "0" ] || die "请用 root 运行（Alpine 上一般就是 root）"; }

#------------------------------------------------------------------------------
# 基础工具
#------------------------------------------------------------------------------
rand_hex() { # $1=字节数
    od -An -tx1 -N "${1:-8}" /dev/urandom 2>/dev/null | tr -d ' \n' \
      || tr -dc 'a-f0-9' </dev/urandom | head -c "$(( ${1:-8} * 2 ))"
}

rand_uuid() {
    if [ -r /proc/sys/kernel/random/uuid ]; then
        cat /proc/sys/kernel/random/uuid
    else
        _h=$(rand_hex 16)
        printf '%s-%s-4%s-a%s-%s\n' \
            "$(echo "$_h" | cut -c1-8)" "$(echo "$_h" | cut -c9-12)" \
            "$(echo "$_h" | cut -c14-16)" "$(echo "$_h" | cut -c18-20)" \
            "$(echo "$_h" | cut -c21-32)"
    fi
}

b64() { base64 2>/dev/null | tr -d '\n'; }

mem_mb() {
    awk '/^MemTotal:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 128
}

# 根据内存给出 Go 运行时参数（64MB 也压得住）
go_tune() {
    _m=$(mem_mb)
    if   [ "$_m" -le 96 ];  then GOGC_V=25; GOMEM_V="16MiB"
    elif [ "$_m" -le 192 ]; then GOGC_V=45; GOMEM_V="32MiB"
    elif [ "$_m" -le 384 ]; then GOGC_V=70; GOMEM_V="64MiB"
    else                         GOGC_V=100; GOMEM_V=""
    fi
}

has_openrc() { [ -x "$ROOT/sbin/openrc-run" ] && [ -d "$ROOT/run/openrc" ]; }

#------------------------------------------------------------------------------
# 下载（GitHub 直连失败走镜像）
#------------------------------------------------------------------------------
fetch() { # $1=url $2=输出文件
    _u="$1"; _o="$2"
    for _p in "" "https://ghfast.top/" "https://gh-proxy.com/" "https://ghproxy.net/"; do
        rm -f "$_o"
        if have wget; then
            wget -q -T 30 -O "$_o" "${_p}${_u}" 2>/dev/null && [ -s "$_o" ] && return 0
        elif have curl; then
            curl -fsSL -m 90 -o "$_o" "${_p}${_u}" 2>/dev/null && [ -s "$_o" ] && return 0
        else
            die "系统里没有 wget/curl，先执行: apk add --no-cache ca-certificates"
        fi
        [ -s "$_o" ] && [ "$(wc -c <"$_o")" -gt 1024 ] && return 0
    done
    return 1
}

latest_tag() { # $1=owner/repo -> 版本号（无 v）
    _j=$( (wget -q -T 10 -O - "https://api.github.com/repos/$1/releases/latest" 2>/dev/null \
            || curl -fsSL -m 10 "https://api.github.com/repos/$1/releases/latest" 2>/dev/null) )
    printf '%s' "$_j" | grep -o '"tag_name"[^,]*' | head -n1 \
        | sed -e 's/.*"v//' -e 's/"$//'
}

detect_arch() {
    case "$(uname -m)" in
        x86_64|amd64)   SBA="linux-amd64";  XRA="Xray-linux-64.zip" ;;
        aarch64|arm64)  SBA="linux-arm64";  XRA="Xray-linux-arm64-v8a.zip" ;;
        armv7l|armv7)   SBA="linux-armv7";  XRA="Xray-linux-arm32-v7a.zip" ;;
        armv6l)         SBA="linux-armv6";  XRA="Xray-linux-arm32-v6.zip" ;;
        i386|i686)      SBA="linux-386";    XRA="Xray-linux-32.zip" ;;
        *) die "不支持的架构: $(uname -m)" ;;
    esac
}

install_kernels() {
    detect_arch
    mkdir -p "$BIN" "$LOG" "$RUN"

    if ! have wget && ! have curl; then
        have apk && apk add --no-cache ca-certificates curl >/dev/null 2>&1
    fi

    if [ ! -x "$BIN/sing-box" ] || [ "$FORCE" = 1 ]; then
        msg "· 下载 sing-box $SB_VER ($SBA)"
        _t=$(mktemp -d)
        fetch "https://github.com/SagerNet/sing-box/releases/download/v$SB_VER/sing-box-$SB_VER-$SBA.tar.gz" "$_t/sb.tgz" \
            || die "sing-box 下载失败，检查网络或换 SB_VER"
        tar -xzf "$_t/sb.tgz" -C "$_t" || die "sing-box 解包失败"
        _b=$(find "$_t" -type f -name sing-box | head -n1)
        [ -n "$_b" ] || die "包内没有 sing-box"
        cp -f "$_b" "$BIN/sing-box" && chmod 0755 "$BIN/sing-box"
        rm -rf "$_t"
    fi

    if [ ! -x "$BIN/xray" ] || [ "$FORCE" = 1 ]; then
        msg "· 下载 Xray $XR_VER ($XRA)"
        _t=$(mktemp -d)
        fetch "https://github.com/XTLS/Xray-core/releases/download/v$XR_VER/$XRA" "$_t/x.zip" \
            || die "Xray 下载失败，检查网络或换 XR_VER"
        if ! have unzip; then
            have apk && apk add --no-cache unzip >/dev/null 2>&1
            have unzip || die "缺少 unzip，先执行 apk add unzip"
        fi
        unzip -o -q "$_t/x.zip" -d "$_t" || die "Xray 解包失败"
        cp -f "$_t/xray" "$BIN/xray" && chmod 0755 "$BIN/xray"
        rm -rf "$_t"
    fi

    "$BIN/sing-box" version >/dev/null 2>&1 || die "sing-box 无法运行（musl 环境缺 gcompat 时执行 apk add gcompat）"
    "$BIN/xray" version >/dev/null 2>&1 || die "Xray 无法运行（缺 gcompat 时执行 apk add gcompat）"
}

#------------------------------------------------------------------------------
# 状态
#------------------------------------------------------------------------------
load_state() {
    # shellcheck disable=SC1090
    [ -f "$ENVF" ] && . "$ENVF"
    if [ "${SNELL_VER:-5}" = 6 ]; then SNELL_CV=6; else SNELL_CV=4; fi
}

save_state() {
    cat > "$ENVF" <<EOF
# sb 状态文件，删除后重装会换新密钥
P_XHTTP=$P_XHTTP
P_ANYTLS=$P_ANYTLS
P_SNELL=$P_SNELL
P_HY2=$P_HY2
P_SUB=$P_SUB
UUID=$UUID
XPATH=$XPATH
ANY_PW=$ANY_PW
HY2_PW=$HY2_PW
SNELL_PSK=$SNELL_PSK
SNELL_VER=$SNELL_VER
SNELL_OBFS=$SNELL_OBFS
SUB_ON=$SUB_ON
HY2_OBFS_PW=$HY2_OBFS_PW
SB_VER=$SB_VER
XR_VER=$XR_VER
SNI=$SNI
SERVER_IP=$SERVER_IP
TOKEN=$TOKEN
EOF
    chmod 600 "$ENVF" 2>/dev/null
}

#------------------------------------------------------------------------------
# TLS（自签，给 anytls / hy2 用）
#------------------------------------------------------------------------------
gen_cert() {
    mkdir -p "$TLS"
    if [ -s "$TLS/cert.pem" ] && [ -s "$TLS/key.pem" ] && [ "$NEW_CERT" != 1 ]; then
        return 0
    fi
    msg "· 生成自签证书 (CN=$SNI)"
    _t=$(mktemp)
    "$BIN/sing-box" generate tls-keypair "$SNI" > "$_t" 2>/dev/null
    if grep -q "BEGIN CERTIFICATE" "$_t" 2>/dev/null; then
        awk '/BEGIN CERTIFICATE/{f=1} f' "$_t" > "$TLS/cert.pem"
        awk '/BEGIN CERTIFICATE/{f=0} !f' "$_t" > "$TLS/key.pem"
        rm -f "$_t"
    else
        rm -f "$_t"
        have openssl || die "证书生成失败，且没有 openssl（apk add openssl）"
        openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
            -days 3650 -subj "/CN=$SNI" -keyout "$TLS/key.pem" -out "$TLS/cert.pem" >/dev/null 2>&1 \
            || die "openssl 生成证书失败"
    fi
    chmod 600 "$TLS/key.pem"
}

#------------------------------------------------------------------------------
# 配置
#------------------------------------------------------------------------------
listen_addr() {
    if [ -f /proc/net/if_inet6 ] && grep -qv '::1' /proc/net/if_inet6 2>/dev/null; then
        echo "::"
    else
        echo "0.0.0.0"
    fi
}

write_xray_conf() {
    mkdir -p "$XRAY_ETC"
    _la=$(listen_addr)
    cat > "$XRAY_ETC/config.json" <<EOF
{
  "log": { "loglevel": "warning", "access": "none" },
  "policy": {
    "levels": {
      "0": { "handshake": 3, "connIdle": 300, "uplinkOnly": 0, "downlinkOnly": 0, "bufferSize": 64 }
    },
    "system": {
      "statsInboundUplink": false, "statsInboundDownlink": false,
      "statsOutboundUplink": false, "statsOutboundDownlink": false
    }
  },
  "inbounds": [
    {
      "tag": "xhttp-in",
      "listen": "$_la",
      "port": $P_XHTTP,
      "protocol": "vless",
      "settings": {
        "clients": [ { "id": "$UUID", "flow": "" } ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "xhttp",
        "security": "none",
        "xhttpSettings": {
          "path": "/$XPATH",
          "host": "",
          "mode": "auto",
          "extra": { "xPaddingBytes": "$XPAD", "scMaxEachPostBytes": 1000000, "scMinPostsIntervalMs": 30 }
        }
      }
    }
  ],
  "outbounds": [ { "tag": "direct", "protocol": "freedom" } ]
}
EOF
}

write_box_conf() {
    mkdir -p "$BOX_ETC"
    _la=$(listen_addr)
    if [ "$SNELL_VER" = 6 ]; then
        _snell="\"version\": 6, \"mode\": \"default\""
        SNELL_CV=6
        SNELL_OBFS="none"
    else
        _snell="\"version\": 5, \"obfs_mode\": \"$SNELL_OBFS\""
        SNELL_CV=4
    fi
    cat > "$BOX_ETC/config.json" <<EOF
{
  "log": { "level": "warn", "timestamp": true },
  "dns": {
    "servers": [
      { "type": "udp", "tag": "dns-cf", "server": "1.1.1.1" },
      { "type": "udp", "tag": "dns-ali", "server": "223.5.5.5" }
    ],
    "final": "dns-cf",
    "strategy": "prefer_ipv4"
  },
  "inbounds": [
    {
      "type": "anytls",
      "tag": "anytls-in",
      "listen": "$_la",
      "listen_port": $P_ANYTLS,
      "users": [ { "name": "u1", "password": "$ANY_PW" } ],
      "tls": {
        "enabled": true,
        "server_name": "$SNI",
        "certificate_path": "$TLS/cert.pem",
        "key_path": "$TLS/key.pem"
      }
    },
    {
      "type": "snell",
      "tag": "snell-in",
      "listen": "$_la",
      "listen_port": $P_SNELL,
      $_snell,
      "psk": "$SNELL_PSK"
    },
    {
      "type": "hysteria2",
      "tag": "hy2-in",
      "listen": "$_la",
      "listen_port": $P_HY2,
      "users": [ { "name": "u1", "password": "$HY2_PW" } ],
      "ignore_client_bandwidth": true,
      "obfs": { "type": "salamander", "password": "$HY2_OBFS_PW" },
      "masquerade": "https://www.bing.com",
      "tls": {
        "enabled": true,
        "server_name": "$SNI",
        "certificate_path": "$TLS/cert.pem",
        "key_path": "$TLS/key.pem"
      }
    }
  ],
  "outbounds": [ { "type": "direct", "tag": "direct" } ],
  "route": {
    "default_domain_resolver": "dns-cf",
    "rules": [ { "action": "sniff" }, { "protocol": "dns", "action": "hijack-dns" } ],
    "final": "direct"
  }
}
EOF
}

check_conf() {
    [ -x "$BIN/sing-box" ] && { "$BIN/sing-box" check -c "$BOX_ETC/config.json" >/dev/null 2>&1 || die "sing-box 配置校验失败：$("$BIN/sing-box" check -c "$BOX_ETC/config.json" 2>&1 | tail -n1)"; }
    [ -x "$BIN/xray" ] && { "$BIN/xray" -test -c "$XRAY_ETC/config.json" >/dev/null 2>&1 || die "Xray 配置校验失败：$("$BIN/xray" -test -c "$XRAY_ETC/config.json" 2>&1 | tail -n1)"; }
}

#------------------------------------------------------------------------------
# 启动器 + 服务
#------------------------------------------------------------------------------
write_runners() {
    _goenv="export GOGC=$GOGC_V"
    [ -n "$GOMEM_V" ] && _goenv="$_goenv
export GOMEMLIMIT=$GOMEM_V"
    _goenv="$_goenv
export GODEBUG=madvdontneed=1"
    cat > "$BIN/sb-sing-box-run" <<EOF
#!/bin/sh
$_goenv
ulimit -n 8192 2>/dev/null || ulimit -n 4096 2>/dev/null
exec $BIN/sing-box run -c $BOX_ETC/config.json
EOF
    cat > "$BIN/sb-xray-run" <<EOF
#!/bin/sh
$_goenv
ulimit -n 8192 2>/dev/null || ulimit -n 4096 2>/dev/null
exec $BIN/xray run -c $XRAY_ETC/config.json
EOF
    cat > "$BIN/sb-sub-run" <<EOF
#!/bin/sh
exec busybox httpd -f -p $P_SUB -h $SUB
EOF
    chmod +x "$BIN/sb-sing-box-run" "$BIN/sb-xray-run" "$BIN/sb-sub-run"
}

write_init() { # $1=名字 $2=启动器 $3=描述
    mkdir -p "$ROOT/etc/init.d"
    if [ -x "$ROOT/sbin/supervise-daemon" ]; then
        _sup='supervisor="supervise-daemon"
respawn_delay=5
respawn_max=0'
    else
        _sup='command_background="true"'
    fi
    cat > "$ROOT/etc/init.d/sb-$1" <<EOF
#!/sbin/openrc-run
name="sb-$1"
description="$3"
command="$2"
$_sup
pidfile="/run/sb-$1.pid"
output_log="$LOG/$1.log"
error_log="$LOG/$1.log"

depend() {
    need net
    after firewall
}
EOF
    chmod +x "$ROOT/etc/init.d/sb-$1"
}

svc_do() { # $1=start|stop|restart $2=名字
    if has_openrc; then
        rc-service "sb-$2" "$1" >/dev/null 2>&1
        return $?
    fi
    _pidf="$RUN/sb-$2.pid"
    case "$1" in
        start)
            if [ -f "$_pidf" ] && kill -0 "$(cat "$_pidf")" 2>/dev/null; then return 0; fi
            nohup "$BIN/sb-$2-run" >> "$LOG/$2.log" 2>&1 &
            echo $! > "$_pidf"
            ;;
        stop)
            if [ -f "$_pidf" ]; then
                _p=$(cat "$_pidf")
                kill "$_p" 2>/dev/null
                _i=0; while [ $_i -lt 20 ] && kill -0 "$_p" 2>/dev/null; do sleep 0.2; _i=$((_i+1)); done
                kill -9 "$_p" 2>/dev/null
                rm -f "$_pidf"
            fi
            ;;
        restart) sq_stop "$2"; sleep 1; sq_start "$2" ;;
    esac
}

sq_stop()  { svc_do stop "$1"; }
sq_start() { svc_do start "$1"; }

enable_boot() {
    has_openrc || return 0
    for s in sing-box xray; do
        [ -x "$ROOT/etc/init.d/sb-$s" ] && rc-update add "sb-$s" default >/dev/null 2>&1
    done
    if [ "$SUB_ON" = 1 ]; then
        rc-update add sb-sub default >/dev/null 2>&1
    fi
}

disable_boot() {
    has_openrc || return 0
    for s in sing-box xray sub; do
        rc-update del "sb-$s" default >/dev/null 2>&1
    done
}

start_all() {
    sq_start sing-box; sq_start xray
    if [ "$SUB_ON" = 1 ]; then sq_start sub; fi
    sleep 1
}

stop_all() {
    sq_stop sub; sq_stop xray; sq_stop sing-box
}

#------------------------------------------------------------------------------
# 订阅
#------------------------------------------------------------------------------
detect_ip() {
    [ -n "$IP_ARG" ] && { SERVER_IP="$IP_ARG"; return; }
    [ -n "$SERVER_IP" ] && return
    _old="$SERVER_IP"
    for u in "https://api.ipify.org" "https://ipv4.icanhazip.com" "https://4.ipw.cn"; do
        _r=$( (wget -q -T 8 -O - "$u" 2>/dev/null || curl -fsSL -m 8 "$u" 2>/dev/null) | tr -d ' \r\n' )
        case "$_r" in
            *[0-9].[0-9]*.[0-9]*.[0-9]*) SERVER_IP=$(printf '%s' "$_r" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n1); return ;;
        esac
    done
    SERVER_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1);exit}}')
    [ -n "$SERVER_IP" ] || SERVER_IP="${_old:-127.0.0.1}"
}

urlenc_path() { printf '%s' "$1" | sed 's|/|%2F|g'; }

build_subs() {
    mkdir -p "$SUB/$TOKEN"
    _d="$SUB/$TOKEN"
    _xp=$(urlenc_path "/$XPATH")
    if [ "$SNELL_OBFS" = "http" ]; then
        _sobs="obfs=http, obfs-host=$SNI"
        _sobs_m=", obfs: http, obfs-host: $SNI"
    else
        _sobs=""
        _sobs_m=""
    fi

    cat > "$_d/links.txt" <<EOF
vless://$UUID@$SERVER_IP:$P_XHTTP?encryption=none&security=none&type=xhttp&path=$_xp&mode=auto#$APP-xhttp
anytls://$ANY_PW@$SERVER_IP:$P_ANYTLS?security=tls&sni=$SNI&allowInsecure=1#$APP-anytls
hysteria2://$HY2_PW@$SERVER_IP:$P_HY2?sni=$SNI&insecure=1&obfs=salamander&obfs-password=$HY2_OBFS_PW#$APP-hy2

# Snell 无标准 URI，客户端里手动加（Surge/Stash 写法）
# $APP-snell = snell, $SERVER_IP, $P_SNELL, psk=$SNELL_PSK, version=$SNELL_CV${_sobs:+, $_sobs}, tfo=true
EOF

    grep '://' "$_d/links.txt" | b64 > "$_d/v2ray.txt"

    cat > "$_d/mihomo.yaml" <<EOF
# mihomo / Clash.Meta（xhttp 需 mihomo 1.19+）
proxies:
  - {name: $APP-xhttp, type: vless, server: $SERVER_IP, port: $P_XHTTP, uuid: $UUID, network: xhttp, tls: false, udp: true, xhttp-opts: {path: "/$XPATH", mode: auto}}
  - {name: $APP-anytls, type: anytls, server: $SERVER_IP, port: $P_ANYTLS, password: "$ANY_PW", sni: $SNI, skip-cert-verify: true, udp: true}
  - {name: $APP-hy2, type: hysteria2, server: $SERVER_IP, port: $P_HY2, password: "$HY2_PW", sni: $SNI, skip-cert-verify: true, obfs: salamander, obfs-password: "$HY2_OBFS_PW"}
  - {name: $APP-snell, type: snell, server: $SERVER_IP, port: $P_SNELL, psk: "$SNELL_PSK", version: $SNELL_CV$_sobs_m}
proxy-groups:
  - {name: $APP, type: select, proxies: [$APP-xhttp, $APP-anytls, $APP-hy2, $APP-snell]}
EOF

    cat > "$_d/singbox.json" <<EOF
{
  "outbounds": [
    { "type": "anytls", "tag": "$APP-anytls", "server": "$SERVER_IP", "server_port": $P_ANYTLS,
      "password": "$ANY_PW", "tls": { "enabled": true, "server_name": "$SNI", "insecure": true } },
    { "type": "snell", "tag": "$APP-snell", "server": "$SERVER_IP", "server_port": $P_SNELL,
      "psk": "$SNELL_PSK", "version": $SNELL_VER, "obfs_mode": "$SNELL_OBFS" },
    { "type": "hysteria2", "tag": "$APP-hy2", "server": "$SERVER_IP", "server_port": $P_HY2,
      "password": "$HY2_PW", "obfs": { "type": "salamander", "password": "$HY2_OBFS_PW" },
      "tls": { "enabled": true, "server_name": "$SNI", "insecure": true } }
  ]
}
EOF

    cat > "$_d/surge.txt" <<EOF
[Proxy]
$APP-snell = snell, $SERVER_IP, $P_SNELL, psk=$SNELL_PSK, version=$SNELL_CV${_sobs:+, $_sobs}, tfo=true
EOF

    cat > "$_d/info.txt" <<EOF
IP       : $SERVER_IP
xhttp    : $P_XHTTP  uuid=$UUID  path=/$XPATH  (无 TLS)
anytls   : $P_ANYTLS  pw=$ANY_PW  sni=$SNI (自签)
snell    : $P_SNELL  psk=$SNELL_PSK  v$SNELL_VER
hy2      : $P_HY2  pw=$HY2_PW  sni=$SNI (自签) obfs=salamander/$HY2_OBFS_PW
snell obfs: $SNELL_OBFS
EOF
    chmod -R 755 "$SUB" 2>/dev/null
    chmod 644 "$_d"/* 2>/dev/null
}

sub_hint() {
    if [ "$SUB_ON" = 1 ]; then msg "订阅链接: $(sub_url)"; else msg "订阅文件: $SUB/$TOKEN/"; fi
}

sub_url() {
    [ "$SUB_ON" = 1 ] || return 0
    printf 'http://%s:%s/%s/v2ray.txt\n' "$SERVER_IP" "$P_SUB" "$TOKEN"
}

#------------------------------------------------------------------------------
# 安装
#------------------------------------------------------------------------------
do_install() {
    need_root
    load_state
    [ "$NO_SUB" = 1 ] && SUB_ON=0
    [ "$SUB_FORCE" = 1 ] && SUB_ON=1
    mkdir -p "$ETC" "$LOG" "$RUN" "$SUB" "$TLS"

    # 端口
    _p="${P_ARG:-${P_XHTTP:-$DEF_PORT}}"
    case "$_p" in ''|*[!0-9]*) die "端口必须是数字: $_p" ;; esac
    if [ "$_p" -lt 1 ] || [ "$_p" -gt 65530 ]; then die "端口范围 1-65530: $_p"; fi
    P_XHTTP="$_p"; P_ANYTLS=$((_p+1)); P_SNELL=$((_p+2)); P_HY2=$((_p+3)); P_SUB=$((_p+4))

    # 密钥：已有就保留
    UUID="${UUID_ARG:-${UUID:-$(rand_uuid)}}"
    XPATH="${XPATH:-sb$(rand_hex 4)}"
    ANY_PW="${ANY_PW:-$(rand_hex 8)}"
    HY2_PW="${HY2_PW:-$(rand_hex 8)}"
    SNELL_PSK="${SNELL_PSK:-$(rand_hex 8)}"
    TOKEN="${TOKEN:-$(rand_hex 6)}"
    HY2_OBFS_PW="${HY2_OBFS_PW:-$(rand_hex 8)}"
    SNI="${SNI_ARG:-${SNI:-$DEF_SNI}}"
    [ -n "$SNELLVER_ARG" ] && SNELL_VER="$SNELLVER_ARG"
    case "$SNELL_VER" in 5|6) ;; *) SNELL_VER=5 ;; esac
    if [ "$SNELL_VER" = 6 ]; then SNELL_CV=6; SNELL_OBFS="none"; else SNELL_CV=4; fi
    [ "$SNELL_VER" = 6 ] || SNELL_OBFS="${SNELL_OBFS_ARG:-http}"

    go_tune
    msg "内存 $(mem_mb)MB → GOGC=$GOGC_V GOMEMLIMIT=${GOMEM_V:-auto}"

    if [ "$DRY" != 1 ]; then
        install_kernels
    else
        [ -x "$BIN/sing-box" ] || die "dry-run 需要先把 sing-box 放到 $BIN"
        [ -x "$BIN/xray" ] || die "dry-run 需要先把 xray 放到 $BIN"
    fi

    gen_cert
    write_xray_conf
    write_box_conf
    check_conf
    msg "· 配置校验通过"

    detect_ip
    save_state
    write_runners
    write_init sing-box "$BIN/sb-sing-box-run" "sb sing-box (anytls/snell/hy2)"
    write_init xray "$BIN/sb-xray-run" "sb xray (vless-xhttp)"
    write_init sub "$BIN/sb-sub-run" "sb subscription http"

    if [ "$DRY" = 1 ]; then
        msg "· dry-run 完成，配置在 $XRAY_ETC 与 $BOX_ETC"
        build_subs
        print_info
        return 0
    fi

    if [ -f "$0" ] && [ "$0" != "$BIN/sb" ]; then
        cp -f "$0" "$BIN/sb" 2>/dev/null && chmod 0755 "$BIN/sb" \
            && msg "· 已安装命令: sb（sb info / sb res / sb del）"
    fi

    stop_all
    start_all
    enable_boot
    build_subs
    print_info
}

#------------------------------------------------------------------------------
# 展示
#------------------------------------------------------------------------------
print_info() {
    [ -f "$ENVF" ] || { warn "还没安装，先执行: sb install --port 20000"; return 1; }
    load_state
    echo "============================================================"
    echo " sb 四协议节点        IP: $SERVER_IP"
    echo "------------------------------------------------------------"
    printf ' 1) VLESS-XHTTP  tcp  %-15s 端口 %s\n' "$SERVER_IP" "$P_XHTTP"
    echo "    uuid : $UUID    path: /$XPATH    传输: 明文无 TLS"
    printf ' 2) AnyTLS       tcp  %-15s 端口 %s\n' "$SERVER_IP" "$P_ANYTLS"
    echo "    密码 : $ANY_PW    sni: $SNI（自签，跳过证书校验）"
    printf ' 3) Snell v%s    udp  %-15s 端口 %s\n' "$SNELL_VER" "$SERVER_IP" "$P_SNELL"
    echo "    psk  : $SNELL_PSK    混淆: $SNELL_OBFS (客户端填 version=$SNELL_CV)"
    printf ' 4) Hysteria2    udp  %-15s 端口 %s\n' "$SERVER_IP" "$P_HY2"
    echo "    密码 : $HY2_PW    sni: $SNI（自签）  obfs: salamander/$HY2_OBFS_PW"
    echo "------------------------------------------------------------"
    if [ "$SUB_ON" != 1 ]; then
        echo " 订阅文件: $SUB/$TOKEN/  (v2ray.txt / mihomo.yaml / singbox.json)"
    else
        echo " 订阅链接: $(sub_url)"
        echo " 订阅目录: $SUB/$TOKEN/"
    fi
    echo "============================================================"
}

do_status() {
    if has_openrc; then
        for s in sing-box xray sub; do
            [ -x "$ROOT/etc/init.d/sb-$s" ] || continue
            printf '%-10s %s\n' "sb-$s" "$(rc-service "sb-$s" status 2>&1 | tail -n1)"
        done
    else
        for s in sing-box xray sub; do
            _f="$RUN/sb-$s.pid"
            if [ -f "$_f" ] && kill -0 "$(cat "$_f")" 2>/dev/null; then
                printf '%-10s running (pid %s)\n' "sb-$s" "$(cat "$_f")"
            else
                printf '%-10s stopped\n' "sb-$s"
            fi
        done
    fi
    if have ss; then ss -lntup 2>/dev/null | grep -E ":$P_XHTTP|:$P_ANYTLS|:$P_SNELL|:$P_HY2|:$P_SUB" ; fi
}

do_uninstall() {
    need_root
    load_state
    disable_boot
    stop_all
    rm -f "$BIN/sb-sing-box-run" "$BIN/sb-xray-run" "$BIN/sb-sub-run"
    rm -f "$ROOT/etc/init.d/sb-sing-box" "$ROOT/etc/init.d/sb-xray" "$ROOT/etc/init.d/sb-sub"
    rm -rf "$ETC" "$XRAY_ETC" "$BOX_ETC" "$LOG"
    [ -f "$BIN/sb" ] && rm -f "$BIN/sb"
    msg "已卸载（sing-box / xray 二进制保留在 $BIN）"
}

#------------------------------------------------------------------------------
# 菜单
#------------------------------------------------------------------------------
usage() {
    cat <<'EOF'
用法: sh sb.sh <命令> [参数]
  install  安装/重装    --port 20000 --ip 1.2.3.4 --sni www.bing.com
                        --snell-ver 5|6 --snell-obfs http|none --uuid <uuid> --no-sub|--sub --new-cert
  info     显示节点与订阅
  port N   只改第一协议端口（其余自动 +1 连续）
  sub      重新生成订阅
  res      重启     st 状态     ups 升级内核     del 卸载
  --dry-run 只生成并校验配置，不动服务
EOF
}

menu() {
    load_state
    echo "========== sb 四协议 =========="
    echo " 1) 安装 / 重装"
    echo " 2) 修改端口"
    echo " 3) 查看节点与订阅"
    echo " 4) 重启服务"
    echo " 5) 运行状态"
    echo " 6) 重新生成订阅"
    echo " 7) 升级内核"
    echo " 8) 卸载"
    echo " 0) 退出"
    echo "==============================="
    printf '选择: '
    read -r _c || exit 0
    case "$_c" in
        1) printf '起始端口 [%s]: ' "${P_XHTTP:-$DEF_PORT}"; read -r _p; P_ARG="$_p"; do_install ;;
        2) printf '起始端口: '; read -r _p; P_ARG="$_p"; do_install ;;
        3) print_info ;;
        4) stop_all; start_all; do_status ;;
        5) do_status ;;
        6) load_state; SERVER_IP=""; detect_ip; save_state; build_subs; sub_hint ;;
        7) FORCE=1; do_install ;;
        8) do_uninstall ;;
        *) exit 0 ;;
    esac
}

#------------------------------------------------------------------------------
# 入口
#------------------------------------------------------------------------------
cmd="${1:-menu}"
[ $# -gt 0 ] && shift

while [ $# -gt 0 ]; do
    case "$1" in
        --port)      P_ARG="${2:-}"; shift 2 ;;
        --port=*)    P_ARG="${1#*=}"; shift ;;
        --ip)        IP_ARG="${2:-}"; shift 2 ;;
        --ip=*)      IP_ARG="${1#*=}"; shift ;;
        --sni)       SNI_ARG="${2:-}"; shift 2 ;;
        --sni=*)     SNI_ARG="${1#*=}"; shift ;;
        --snell-ver) SNELLVER_ARG="${2:-}"; shift 2 ;;
        --snell-obfs) SNELL_OBFS_ARG="${2:-}"; shift 2 ;;
        --uuid)      UUID_ARG="${2:-}"; shift 2 ;;
        --no-sub)    NO_SUB=1; shift ;;
        --sub)       SUB_FORCE=1; shift ;;
        --new-cert)  NEW_CERT=1; shift ;;
        --dry-run)   DRY=1; shift ;;
        [0-9]*)      P_ARG="$1"; shift ;;
        -h|--help)   usage; exit 0 ;;
        *) shift ;;
    esac
done

case "$cmd" in
    install)   do_install ;;
    info|list) print_info ;;
    port)      [ -f "$ENVF" ] || die "还没安装"; load_state; [ -n "$P_ARG" ] || die "用法: sb port 20000"; do_install ;;
    sub)       [ -f "$ENVF" ] || die "还没安装"; load_state; SERVER_IP=""; detect_ip; save_state; build_subs; sub_hint ;;
    res|restart) [ -f "$ENVF" ] || die "还没安装"; load_state; stop_all; start_all; do_status ;;
    start)     load_state; start_all; do_status ;;
    stop)      load_state; stop_all; msg stopped ;;
    st|status) load_state; do_status ;;
    ups|upgrade)
        _v=$(latest_tag SagerNet/sing-box); [ -n "$_v" ] && SB_VER="$_v"
        _x=$(latest_tag XTLS/Xray-core);    [ -n "$_x" ] && XR_VER="$_x"
        msg "目标版本: sing-box $SB_VER / Xray $XR_VER"
        FORCE=1; do_install ;;
    del|uninstall) do_uninstall ;;
    menu|"")   menu ;;
    *)         usage ;;
esac
