#!/bin/sh
#==============================================================================
#  sb 协议面板  v3.16  ·   3/4 协议可选（Alpine 64MB 可跑 3 协议）
#  VLESS-XHTTP(Xray) + AnyTLS + Snell + Hysteria2(sing-box)
#
#  安装（一行，装完直接进面板）：
#    (curl -LfsS https://raw.githubusercontent.com/peter1629/sb/main/sb.sh \
#       -o /usr/local/bin/sb || wget -q -O /usr/local/bin/sb \
#       https://raw.githubusercontent.com/peter1629/sb/main/sb.sh) \
#     && chmod +x /usr/local/bin/sb && sb
#
#  面板：sb            装/看/改端口/重启/日志/升级/卸载
#  命令：sb install --port 20000     sb info     sb port 30000
#        sb sub      sb res      sb st      sb ups      sb del
#
#  端口：P(xhttp) P+1(anytls) P+2(snell/udp) P+3(hy2/udp) P+4(订阅http)
#  混淆：xhttp 填充 / snell obfs=http / hy2 salamander / anytls padding
#==============================================================================
set -u

SCRIPT_VER="3.16"
SELF_URL="${SB_SELF_URL:-https://raw.githubusercontent.com/peter1629/sb/main/sb.sh}"
SB_ASSET_BASE="${SB_ASSET_BASE:-https://github.com/peter1629/sb/releases/download/v3.15}"
SB_SUB_BASE="${SB_SUB_BASE:-https://github.com/peter1629/sb/releases/download/v3.8}"

if [ -t 1 ] && [ "${TERM:-dumb}" != "dumb" ]; then
    C_RESET=$(printf '\033[0m');  C_RED=$(printf '\033[1;31m')
    C_GRN=$(printf '\033[1;32m'); C_YEL=$(printf '\033[1;33m')
    C_CYAN=$(printf '\033[1;36m'); C_DIM=$(printf '\033[2m')
else
    C_RESET=""; C_RED=""; C_GRN=""; C_YEL=""; C_CYAN=""; C_DIM=""
fi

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
DEF_SNI="www.apple.com"

DRY=0; NO_SUB=0; NEW_CERT=0; FORCE=0; PROTO_ARG=""
P_ARG=""; IP_ARG=""; SNI_ARG=""; SNELLVER_ARG=""; SNELL_OBFS_ARG=""; UUID_ARG=""; SUBPORT_ARG=""

# 状态默认值（load 时被 sb.env 覆盖）
P_XHTTP=""; P_VLESS=""; P_ANYTLS=""; P_SNELL=""; P_HY2=""; P_SUB=""
UUID=""; XPATH=""; ANY_PW=""; HY2_PW=""; SNELL_PSK=""; SNI=""; SERVER_IP=""
TOKEN=""; BASE_PORT=""; SUBMODE=""; SUB_WHY=""; REALITY_PRIV=""; REALITY_PUB=""; REALITY_SID=""; SNELL_VER=6; SNELL_CV=6; SNELL_OBFS="http"; SUB_ON=1; PROTO=4; SUB_PORT=0
HY2_OBFS_PW=""; XPAD="100-1000"

msg()  { printf '%s[信息]%s %s\n' "$C_CYAN" "$C_RESET" "$*"; }
ok()   { printf '%s[成功]%s %s\n' "$C_GRN" "$C_RESET" "$*"; }
warn() { printf '%s[注意]%s %s\n' "$C_YEL" "$C_RESET" "$*" >&2; }
die()  {
    printf '%s[错误]%s %s\n' "$C_RED" "$C_RESET" "$*" >&2
    [ -d "$LOG" ] && printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$LOG/install.err" 2>/dev/null
    exit 1
}
have() { command -v "$1" >/dev/null 2>&1; }

need_root() { [ "$(id -u)" = "0" ] || die "请用 root 运行（Alpine 上一般就是 root）"; }

#------------------------------------------------------------------------------
# 基础工具
#------------------------------------------------------------------------------
rand_hex() { # $1=字节数
    _n="${1:-8}"
    _h=$(od -An -tx1 -N "$_n" /dev/urandom 2>/dev/null | tr -d ' \n')
    [ -n "$_h" ] || _h=$(tr -dc 'a-f0-9' </dev/urandom 2>/dev/null | head -c "$(( _n * 2 ))")
    [ -n "$_h" ] || _h=$(date +%s%N 2>/dev/null | tail -c "$(( _n * 2 + 1 ))")
    [ -n "$_h" ] || _h="$$$(date +%s)"
    printf '%s' "$_h"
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
    if [ -n "${SB_MEM_MB:-}" ]; then printf '%s' "$SB_MEM_MB"; return; fi
    awk '/^MemTotal:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 128
}

# 根据内存给出 Go 运行时参数（64MB 也压得住）
go_tune() {
    _m=$(mem_mb)
    _c=$(nproc 2>/dev/null || echo 1)
    if   [ "$_m" -le 96 ];  then GOGC_V=10; GOMEM_V="8MiB"; GOMAX_V=1
    elif [ "$_m" -le 192 ]; then GOGC_V=40; GOMEM_V="28MiB"; GOMAX_V="$_c"
    elif [ "$_m" -le 384 ]; then GOGC_V=70; GOMEM_V="64MiB"; GOMAX_V="$_c"
    else                         GOGC_V=100; GOMEM_V=""; GOMAX_V="$_c"
    fi
}

has_openrc() { [ -x "$ROOT/sbin/openrc-run" ] && [ -d "$ROOT/run/openrc" ]; }

# Alpine 基础 busybox 不含 httpd（在 busybox-extras 里）
httpd_cmd() {
    if command -v httpd >/dev/null 2>&1; then echo "httpd"
    elif busybox --list 2>/dev/null | grep -qx httpd; then echo "busybox httpd"
    else echo ""
    fi
}

# 没有 httpd 时的退路：python3 目录服务器
sub_server_cmd() {
    _h=$(httpd_cmd)
    if [ -n "$_h" ]; then printf '%s -f -p %s -h %s' "$_h" "$1" "$2"; return 0; fi
    if have python3; then printf 'python3 -m http.server %s --bind 0.0.0.0 --directory %s' "$1" "$2"; return 0; fi
    if have nc; then printf 'nc:%s' "$1"; return 0; fi
    return 1
}

# 下载内置订阅服务（没有 httpd/nc 的机器）
sub_bin_dl() {
    [ -x "$BIN/sbsub" ] && return 0
    detect_arch
    case "$SBA" in
        linux-amd64) _a=amd64 ;;
        linux-arm64) _a=arm64 ;;
        linux-armv7) _a=armv7 ;;
        linux-386)   _a=386 ;;
        *) return 1 ;;
    esac
    msg "下载内置订阅服务 sbsub-linux-$_a"
    fetch "$SB_SUB_BASE/sbsub-linux-$_a" "$BIN/.sbsub" 120 4 || return 1
    [ -s "$BIN/.sbsub" ] || return 1
    chmod 0755 "$BIN/.sbsub" && mv -f "$BIN/.sbsub" "$BIN/sbsub"
}

# 没有 unzip 时用自带解包器（含 armv7/386）
unzip_bin_dl() {
    [ -x "$BIN/sbunzip" ] && return 0
    detect_arch
    case "$SBA" in
        linux-amd64) _a=amd64 ;;
        linux-arm64) _a=arm64 ;;
        linux-armv7) _a=armv7 ;;
        linux-386)   _a=386 ;;
        *) return 1 ;;
    esac
    msg "下载内置解包器 sbunzip-linux-$_a"
    fetch "https://github.com/peter1629/sb/releases/download/v3.15/sbunzip-linux-$_a" "$BIN/.sbunzip" || return 1
    [ -s "$BIN/.sbunzip" ] || return 1
    chmod 0755 "$BIN/.sbunzip" && mv -f "$BIN/.sbunzip" "$BIN/sbunzip"
}

# 选一个能用的订阅服务实现，并记录模式
ensure_sub_server() {
    [ "$SUB_ON" = 1 ] || return 0
    if command -v httpd >/dev/null 2>&1 || busybox --list 2>/dev/null | grep -qx httpd; then
        SUBMODE=httpd; return 0
    fi
    if [ ! -x "$BIN/sbsub" ] && have apk; then
        apk add --no-cache busybox-extras >/dev/null 2>&1
        if command -v httpd >/dev/null 2>&1 || busybox --list 2>/dev/null | grep -qx httpd; then
            SUBMODE=httpd; return 0
        fi
    fi
    if sub_bin_dl; then SUBMODE=sbsub; return 0; fi
    if have nc; then SUBMODE=nc; return 0; fi
    if have python3; then SUBMODE=python; return 0; fi
    SUBMODE=""
    SUB_WHY="没有 httpd / nc / python3，且内置订阅服务下载失败"
    SUB_ON=0
    warn "订阅服务不可用，改为文件模式"
    return 1
}

#------------------------------------------------------------------------------
# 下载（GitHub 直连失败走镜像）
#------------------------------------------------------------------------------
fetch() { # $1=url $2=输出文件 [$3=单次超时秒] [$4=最多尝试几个源]
    _u="$1"; _o="$2"; _t="${3:-90}"; _max="${4:-8}"; _i=0
    for _p in "" "https://ghfast.top/" "https://gh-proxy.com/" "https://ghproxy.net/" \
              "https://gh.llkk.cc/" "https://github.moeyy.xyz/" "https://ghproxy.cc/" "https://gh-proxy.net/"; do
        _i=$((_i+1))
        [ "$_i" -gt "$_max" ] && break
        _url="${_p}${_u}"
        rm -f "$_o"
        if have wget; then
            wget -q -T "$_t" -O "$_o" "$_url" 2>/dev/null && [ -s "$_o" ] && return 0
            wget -q -T "$_t" --no-check-certificate -O "$_o" "$_url" 2>/dev/null && [ -s "$_o" ] && return 0
        fi
        if have curl; then
            curl -fsSL -m "$_t" -o "$_o" "$_url" 2>/dev/null && [ -s "$_o" ] && return 0
            curl -fsSLk -m "$_t" -o "$_o" "$_url" 2>/dev/null && [ -s "$_o" ] && return 0
        fi
        rm -f "$_o"
    done
    return 1
}

latest_tag() { # $1=owner/repo -> 版本号（无 v）
    _j=$( (wget -q -T 10 -O - "https://api.github.com/repos/$1/releases/latest" 2>/dev/null \
            || curl -fsSL -m 10 "https://api.github.com/repos/$1/releases/latest" 2>/dev/null) )
    printf '%s' "$_j" | grep -o '"tag_name"[^,]*' | head -n1 \
        | sed -e 's/.*"v//' -e 's/"$//'
}

is_musl() { ls /lib/ld-musl-*.so.1 >/dev/null 2>&1; }

detect_arch() {
    MUSL_OK=0
    case "$(uname -m)" in
        x86_64|amd64)   SBA="linux-amd64";  XRA="Xray-linux-64.zip";        MUSL_OK=1 ;;
        aarch64|arm64)  SBA="linux-arm64";  XRA="Xray-linux-arm64-v8a.zip"; MUSL_OK=1 ;;
        armv7l|armv7)   SBA="linux-armv7";  XRA="Xray-linux-arm32-v7a.zip"; MUSL_OK=1 ;;
        armv6l)         SBA="linux-armv6";  XRA="Xray-linux-arm32-v6.zip";  MUSL_OK=0 ;;
        i386|i686)      SBA="linux-386";    XRA="Xray-linux-32.zip";        MUSL_OK=1 ;;
        *) die "不支持的架构: $(uname -m)" ;;
    esac
    # Alpine 默认带 musl：官方 linux 包是 glibc 版，必须换 -musl 包
    SB_ASSET="$SBA"
    if [ "$MUSL_OK" = 1 ] && is_musl; then
        SB_ASSET="${SBA}-musl"
    fi
}

install_kernels() {
    detect_arch
    mkdir -p "$BIN" "$LOG" "$RUN"

    # 迁移：旧版三套 openrc 服务
    for _o in sing-box xray sub; do
        [ -f "$ROOT/etc/init.d/sb-$_o" ] && rc-service "sb-$_o" stop >/dev/null 2>&1
        rm -f "$ROOT/etc/init.d/sb-$_o"
    done

    if ! have wget && ! have curl; then
        have apk && apk add --no-cache ca-certificates curl >/dev/null 2>&1
    fi

    # 极简系统常常没有 CA，先补上，省得 TLS 一直失败
    if have apk && [ ! -d /etc/ssl/certs ] && [ ! -f /etc/ssl/cert.pem ]; then
        apk add --no-cache ca-certificates-bundle >/dev/null 2>&1
    fi

    # 磁盘空间预检：两个内核约 120MB，留点余量
    _free=$(df -k / 2>/dev/null | awk 'NR==2{print int($4/1024)}')
    if [ -n "${_free:-}" ] && [ "$_free" -lt 220 ]; then
        die "磁盘剩余 ${_free}MB，安装需要 ~220MB（df -h / 看看）"
    fi

    # 临时目录放在目标同盘，绝不占 /tmp（小内存机器 /tmp 常是 tmpfs）
    _dl="$BIN/.dl"
    rm -rf "$_dl"
    mkdir -p "$_dl" || die "无法创建 $_dl"

    if [ ! -x "$BIN/sing-box" ] || [ "$FORCE" = 1 ]; then
        msg "下载 sing-box $SB_VER ($SB_ASSET)"
        if ! fetch "https://github.com/SagerNet/sing-box/releases/download/v$SB_VER/sing-box-$SB_VER-$SB_ASSET.tar.gz" "$_dl/sb.tgz" 300 4; then
            if [ "$SB_ASSET" != "$SBA" ]; then
                msg "musl 包不可用，回退 $SBA"
                fetch "https://github.com/SagerNet/sing-box/releases/download/v$SB_VER/sing-box-$SB_VER-$SBA.tar.gz" "$_dl/sb.tgz" 300 4 \
                    || die "sing-box 下载失败：检查网络或改 SB_VER"
            else
                die "sing-box 下载失败：检查网络或改 SB_VER"
            fi
        fi
        tar -xzf "$_dl/sb.tgz" -C "$_dl" || die "sing-box 解包失败（空间不足？df -h 看看）"
        _b=$(find "$_dl" -type f -name sing-box | head -n1)
        [ -n "$_b" ] || die "包内没有 sing-box"
        cp -f "$_b" "$BIN/sing-box" || die "写入 $BIN/sing-box 失败（磁盘满？）"
        chmod 0755 "$BIN/sing-box"
        rm -rf "$_dl"
    fi

    if [ "$PROTO" = 3 ]; then
        [ -x "$BIN/xray" ] && msg "3 协议模式不启用 Xray（已存在但不会启动）"
    fi
    mkdir -p "$_dl"
    if [ "$PROTO" = 4 ] && { [ ! -x "$BIN/xray" ] || [ "$FORCE" = 1 ]; }; then
        msg "下载 Xray $XR_VER"
        _got=0
        _xa=""
        case "$SBA" in
            linux-amd64) _xa=amd64 ;;
            linux-arm64) _xa=arm64 ;;
        esac
        # 优先拿裸二进制（目标机可能没有 unzip）
        if [ -n "$_xa" ] && fetch "$SB_ASSET_BASE/xray-linux-$_xa" "$_dl/xray.bin" 300 4; then
            if [ -s "$_dl/xray.bin" ] && [ "$(wc -c <"$_dl/xray.bin")" -gt 5000000 ]; then
                chmod 0755 "$_dl/xray.bin"
                if "$_dl/xray.bin" version >/dev/null 2>&1; then
                    mv -f "$_dl/xray.bin" "$_dl/xray"
                    _got=1
                fi
            fi
        fi
        # 回退：官方 zip
        if [ "$_got" = 0 ]; then
            fetch "https://github.com/XTLS/Xray-core/releases/download/v$XR_VER/$XRA" "$_dl/x.zip" 300 4 \
                || die "Xray 下载失败：检查网络"
            if have unzip; then
                unzip -o -q "$_dl/x.zip" xray -d "$_dl" || die "Xray 解包失败"
            elif busybox --list 2>/dev/null | grep -qx unzip; then
                busybox unzip -o -q "$_dl/x.zip" xray -d "$_dl" || die "Xray 解包失败"
            else
                have apk && apk add --no-cache unzip >/dev/null 2>&1
                if have unzip; then
                    unzip -o -q "$_dl/x.zip" xray -d "$_dl" || die "Xray 解包失败"
                else
                    unzip_bin_dl || die "没有 unzip 且 sbunzip 下载失败（网络不通？）"
                    "$BIN/sbunzip" "$_dl/x.zip" xray "$_dl" || die "sbunzip 解包失败"
                fi
            fi
        fi
        cp -f "$_dl/xray" "$BIN/xray" || die "写入 $BIN/xray 失败（磁盘满？）"
        chmod 0755 "$BIN/xray"
    fi
    rm -rf "$_dl"

    if ! "$BIN/sing-box" version >/dev/null 2>&1; then
        if is_musl && have apk; then
            msg "sing-box 启动失败，尝试补 gcompat 兼容库"
            apk add --no-cache gcompat >/dev/null 2>&1
        fi
        "$BIN/sing-box" version >/dev/null 2>&1 \
            || die "sing-box 无法运行（$(uname -m) musl=$MUSL_OK）：试 apk add gcompat"
    fi
    if [ "$PROTO" = 4 ]; then
        "$BIN/xray" version >/dev/null 2>&1 || die "Xray 无法运行：试 apk add gcompat"
    fi
    if [ "$PROTO" = 4 ]; then
        msg "内核就绪：sing-box $(ls -lh "$BIN/sing-box" 2>/dev/null | awk '{print $5}') · Xray $(ls -lh "$BIN/xray" 2>/dev/null | awk '{print $5}')"
    else
        msg "内核就绪：sing-box $(ls -lh "$BIN/sing-box" 2>/dev/null | awk '{print $5}')（3 协议只用这一个）"
    fi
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
P_VLESS=$P_VLESS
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
PROTO=$PROTO
SUB_PORT=$SUB_PORT
BASE_PORT=$BASE_PORT
SUBMODE=$SUBMODE
SUB_WHY=$SUB_WHY
HY2_OBFS_PW=$HY2_OBFS_PW
SB_VER=$SB_VER
XR_VER=$XR_VER
SNI=$SNI
REALITY_PRIV=$REALITY_PRIV
REALITY_PUB=$REALITY_PUB
REALITY_SID=$REALITY_SID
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
    msg "生成自签证书 (CN=$SNI)"
    _t=$(mktemp "$ETC/.cert.XXXXXX" 2>/dev/null) || _t="$ETC/.cert.tmp"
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
    if [ "$(mem_mb)" -le 96 ]; then _BS=16; elif [ "$(mem_mb)" -le 192 ]; then _BS=32; else _BS=64; fi
    cat > "$XRAY_ETC/config.json" <<EOF
{
  "log": { "loglevel": "warning", "access": "none" },
  "policy": {
    "levels": {
      "0": { "handshake": 3, "connIdle": 120, "uplinkOnly": 0, "downlinkOnly": 0, "bufferSize": $_BS }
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

    if [ "$PROTO" = 3 ]; then
        _vless_in="    {
      \"type\": \"vless\",
      \"tag\": \"vless-in\",
      \"listen\": \"$_la\",
      \"listen_port\": $P_VLESS,
      \"users\": [ { \"name\": \"u1\", \"uuid\": \"$UUID\" } ],
      \"tls\": {
        \"enabled\": true,
        \"server_name\": \"$SNI\",
        \"reality\": {
          \"enabled\": true,
          \"handshake\": { \"server\": \"$SNI\", \"server_port\": 443 },
          \"private_key\": \"$REALITY_PRIV\",
          \"short_id\": [ \"$REALITY_SID\" ]
        }
      }
    },"
    else
        _vless_in=""
    fi

    if [ "$PROTO" = 4 ]; then
        if [ "$SNELL_VER" = 6 ]; then
            _snell="\"version\": 6, \"mode\": \"default\""
            SNELL_CV=6
            SNELL_OBFS="none"
        else
            _snell="\"version\": 5, \"obfs_mode\": \"$SNELL_OBFS\""
            SNELL_CV=4
        fi
        _snell_in="    {
      \"type\": \"snell\",
      \"tag\": \"snell-in\",
      \"listen\": \"$_la\",
      \"listen_port\": $P_SNELL,
      $_snell,
      \"psk\": \"$SNELL_PSK\"
    },"
    else
        _snell_in=""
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
$_vless_in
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
$_snell_in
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
    if [ "$PROTO" = 4 ] && [ -x "$BIN/xray" ]; then
        "$BIN/xray" -test -c "$XRAY_ETC/config.json" >/dev/null 2>&1 || die "Xray 配置校验失败：$("$BIN/xray" -test -c "$XRAY_ETC/config.json" 2>&1 | tail -n1)"
    fi
    [ -x "$BIN/sing-box" ] && { "$BIN/sing-box" check -c "$BOX_ETC/config.json" >/dev/null 2>&1 || die "sing-box 配置校验失败：$("$BIN/sing-box" check -c "$BOX_ETC/config.json" 2>&1 | tail -n1)"; }
}

#------------------------------------------------------------------------------
# 启动器 + 服务
#------------------------------------------------------------------------------
write_runners() {
    _goenv="export GOGC=$GOGC_V
export GOMAXPROCS=${GOMAX_V:-1}"
    [ -n "$GOMEM_V" ] && _goenv="$_goenv
export GOMEMLIMIT=$GOMEM_V"
    _goenv="$_goenv
export GODEBUG=madvdontneed=1"
    cat > "$BIN/sb-sing-box-run" <<EOF
#!/bin/sh
$_goenv
ulimit -n 8192 2>/dev/null || ulimit -n 4096 2>/dev/null
echo -500 > /proc/self/oom_score_adj 2>/dev/null || true
exec $BIN/sing-box run -c $BOX_ETC/config.json
EOF
    cat > "$BIN/sb-xray-run" <<EOF
#!/bin/sh
$_goenv
ulimit -n 8192 2>/dev/null || ulimit -n 4096 2>/dev/null
echo -500 > /proc/self/oom_score_adj 2>/dev/null || true
exec $BIN/xray run -c $XRAY_ETC/config.json
EOF
    _subcmd=$(sub_server_cmd "$P_SUB" "$SUB")
    case "$SUBMODE" in
        sbsub)
            printf '#!/bin/sh\nexec %s/sbsub -addr :%s -dir %s\n' "$BIN" "$P_SUB" "$SUB" > "$BIN/sb-sub-run"
            chmod +x "$BIN/sb-sub-run"
            chmod +x "$BIN/sb-sing-box-run" "$BIN/sb-xray-run" 2>/dev/null
            return 0
            ;;
    esac
    case "$_subcmd" in
        nc:*)
            _ncp=${_subcmd#nc:}
            {
                echo '#!/bin/sh'
                echo "D=\"$SUB/$TOKEN\""
                echo 'while :; do'
                printf '  { printf "HTTP/1.0 200 OK\\r\\nContent-Type: text/plain\\r\\nConnection: close\\r\\n\\r\\n"; cat "$D/v2ray.txt" 2>/dev/null; } | nc -l -p %s -w 3\n' "$_ncp"
                echo 'done'
            } > "$BIN/sb-sub-run"
            ;;
        *)
            printf '#!/bin/sh\nexec %s\n' "$_subcmd" > "$BIN/sb-sub-run"
            ;;
    esac
    chmod +x "$BIN/sb-sing-box-run" "$BIN/sb-xray-run" "$BIN/sb-sub-run"
}

write_init() {
    mkdir -p "$ROOT/etc/init.d"
    cat > "$ROOT/etc/init.d/sb" <<EOF
#!/sbin/openrc-run
name="sb"
description="sb 四协议 (xhttp/anytls/snell/hy2)"

depend() {
    use net
    after net firewall
}

start() {
    ebegin "Starting sb"
    $BIN/sb boot
    eend \$?
}

stop() {
    ebegin "Stopping sb"
    $BIN/sb halt
    eend \$?
}

status() {
    ebegin "sb status"
    $BIN/sb st
    eend \$?
}
EOF
    chmod +x "$ROOT/etc/init.d/sb"
}

# 自己管进程：不依赖 openrc 的 supervise-daemon，避免 lock 卡死与重复实例
svc_pid() { cat "$RUN/sb-$1.pid" 2>/dev/null; }

svc_alive() {
    _p=$(svc_pid "$1")
    [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null
}

svc_start() { # $1=名字
    svc_alive "$1" && return 0
    [ -x "$BIN/sb-$1-run" ] || return 0
    nohup "$BIN/sb-$1-run" >> "$LOG/$1.log" 2>&1 &
    echo $! > "$RUN/sb-$1.pid"
    sleep 0.3
    svc_alive "$1"
}

svc_stop() { # $1=名字
    _p=$(svc_pid "$1")
    if [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null; then
        kill "$_p" 2>/dev/null
        _i=0
        while [ "$_i" -lt 15 ] && kill -0 "$_p" 2>/dev/null; do
            sleep 0.2
            _i=$((_i+1))
        done
        kill -0 "$_p" 2>/dev/null && kill -9 "$_p" 2>/dev/null
    fi
    rm -f "$RUN/sb-$1.pid"
}

# 清掉旧版本/异常退出留下的同配置进程（pid 文件丢失时也能收拾干净）
kill_orphans() {
    for _pat in "$BOX_ETC/config.json" "$XRAY_ETC/config.json" "$SUB"; do
        ps 2>/dev/null | grep -F "$_pat" | grep -v grep | awk '{print $1}' | while read -r _op; do
            [ -n "$_op" ] && kill -9 "$_op" 2>/dev/null
        done
    done
}

start_all() {
    kill_orphans
    if [ "$SUB_ON" = 1 ]; then svc_start sub; fi
    if [ "$PROTO" = 3 ]; then
        svc_stop xray
        svc_start sing-box
        sleep 0.5
        return 0
    fi
    svc_start xray
    # 小内存机器：先让 xray 内存稳定，再起 sing-box，避免同时初始化被 OOM 挑中
    if [ "$(mem_mb)" -le 96 ]; then sleep 3; else sleep 0.3; fi
    svc_start sing-box
    sleep 0.5
}

stop_all() {
    svc_stop sub
    svc_stop xray
    svc_stop sing-box
}

enable_boot() {
    has_openrc || return 0
    [ -x "$ROOT/etc/init.d/sb" ] && rc-update add sb default >/dev/null 2>&1
}

disable_boot() {
    has_openrc || return 0
    rc-update del sb default >/dev/null 2>&1
}

#------------------------------------------------------------------------------
# 订阅
#------------------------------------------------------------------------------
detect_ip() {
    [ -n "$IP_ARG" ] && { SERVER_IP="$IP_ARG"; return; }
    [ -n "$SERVER_IP" ] && return
    _old="$SERVER_IP"
    for u in "https://api.ipify.org" "https://ipv4.icanhazip.com" "https://ifconfig.me/ip" \
             "https://api-ipv4.ip.sb/ip" "https://www.cloudflare.com/cdn-cgi/trace" "https://4.ipw.cn"; do
        _r=$( (wget -q -T 8 -O - "$u" 2>/dev/null || curl -fsSL -m 8 "$u" 2>/dev/null) | tr -d ' \r\n' )
        case "$_r" in
            *[0-9].[0-9]*.[0-9]*.[0-9]*) SERVER_IP=$(printf '%s' "$_r" | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}' | head -n1); return ;;
        esac
    done
    SERVER_IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1);exit}}')
    [ -n "$SERVER_IP" ] || SERVER_IP="${_old:-127.0.0.1}"
}

is_private_ip() {
    case "$1" in
        10.*|127.*|192.168.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*|0.*|"") return 0 ;;
        *) return 1 ;;
    esac
}

urlenc_path() { printf '%s' "$1" | sed 's|/|%2F|g'; }

build_subs() {
    mkdir -p "$SUB/$TOKEN"
    _d="$SUB/$TOKEN"
    _xp=$(urlenc_path "/$XPATH")
    if [ "$SNELL_VER" = 6 ]; then
        _sobs=""
        _sobs_m=", mode: default, udp: true"
    elif [ "$SNELL_OBFS" = "http" ]; then
        _sobs="obfs=http, obfs-host=$SNI"
        _sobs_m=", obfs-opts: {mode: http, host: $SNI}, udp: true"
    else
        _sobs=""
        _sobs_m=", udp: true"
    fi

    # 节点列表（顺序 = 故障切换顺序）
    _px=""
    _links=""
    if [ "$PROTO" = 4 ]; then
        _px="  - {name: $APP-xhttp, type: vless, server: $SERVER_IP, port: $P_XHTTP, uuid: $UUID, network: xhttp, tls: false, udp: true, xhttp-opts: {path: \"/$XPATH\", mode: auto}}
"
        _links="vless://$UUID@$SERVER_IP:$P_XHTTP?encryption=none&security=none&type=xhttp&path=$_xp&mode=auto#$APP-xhttp
"
        _px="${_px}  - {name: $APP-snell, type: snell, server: $SERVER_IP, port: $P_SNELL, psk: \"$SNELL_PSK\", version: $SNELL_CV$_sobs_m}
"
    else
        _px="  - {name: $APP-reality, type: vless, server: $SERVER_IP, port: $P_VLESS, uuid: $UUID, network: tcp, tls: true, servername: $SNI, reality-opts: {public-key: \"$REALITY_PUB\", short-id: \"$REALITY_SID\"}, client-fingerprint: chrome, udp: true}
"
        _links="vless://$UUID@$SERVER_IP:$P_VLESS?encryption=none&security=reality&sni=$SNI&fp=chrome&pbk=$REALITY_PUB&sid=$REALITY_SID&type=tcp&headerType=none#$APP-reality
"
    fi
    _px="${_px}  - {name: $APP-anytls, type: anytls, server: $SERVER_IP, port: $P_ANYTLS, password: \"$ANY_PW\", sni: $SNI, skip-cert-verify: true, udp: true}
  - {name: $APP-hy2, type: hysteria2, server: $SERVER_IP, port: $P_HY2, password: \"$HY2_PW\", sni: $SNI, skip-cert-verify: true, obfs: salamander, obfs-password: \"$HY2_OBFS_PW\"}"
    _links="${_links}anytls://$ANY_PW@$SERVER_IP:$P_ANYTLS?security=tls&sni=$SNI&allowInsecure=1#$APP-anytls
hysteria2://$HY2_PW@$SERVER_IP:$P_HY2?sni=$SNI&insecure=1&obfs=salamander&obfs-password=$HY2_OBFS_PW#$APP-hy2"

    {
        printf '%s\n\n' "$_links"
        echo "# Snell 无标准 URI（仅 4 协议模式），Surge/Stash 手动添加："
        if [ "$PROTO" = 4 ]; then
            echo "# $APP-snell = snell, $SERVER_IP, $P_SNELL, psk=$SNELL_PSK, version=$SNELL_CV${_sobs:+, $_sobs}, tfo=true"
        else
            echo "# （3 协议模式没有 snell，首位是 VLESS-REALITY）"
        fi
    } > "$_d/links.txt"

    grep '://' "$_d/links.txt" | b64 > "$_d/v2ray.txt"

    if [ "$PROTO" = 4 ]; then
        _gpx="[$APP-xhttp, $APP-snell, $APP-anytls, $APP-hy2]"
    else
        _gpx="[$APP-reality, $APP-anytls, $APP-hy2]"
    fi
    _gname="🛡️故障切换"

    cat > "$_d/mihomo.yaml" <<EOF
# mihomo / Clash.Meta 节点片段（${PROTO} 协议）
proxies:
$_px
proxy-groups:
  - name: $_gname
    type: fallback
    url: http://www.gstatic.com/generate_204
    interval: 600
    lazy: true
    timeout: 5000
    proxies: $_gpx
EOF

    cat > "$_d/clash.yaml" <<EOF
# sb clash / mihomo 订阅（${PROTO} 协议）
# 国内直连，国外走节点；只有一个分组：故障切换
mixed-port: 7890
allow-lan: false
mode: rule
log-level: warning
external-controller: 127.0.0.1:9090
proxies:
$_px
proxy-groups:
  - name: $_gname
    type: fallback
    url: http://www.gstatic.com/generate_204
    interval: 600
    lazy: true
    timeout: 5000
    proxies: $_gpx
rules:
  # 订阅地址本身直连，避免客户端在无代理/节点全挂时更新失败
  - IP-CIDR,$SERVER_IP/32,DIRECT,no-resolve
  - DOMAIN-SUFFIX,cn,DIRECT
  - DOMAIN-KEYWORD,-cn,DIRECT
  - DOMAIN-SUFFIX,baidu.com,DIRECT
  - DOMAIN-SUFFIX,qq.com,DIRECT
  - DOMAIN-SUFFIX,tencent.com,DIRECT
  - DOMAIN-SUFFIX,wechat.com,DIRECT
  - DOMAIN-SUFFIX,taobao.com,DIRECT
  - DOMAIN-SUFFIX,tmall.com,DIRECT
  - DOMAIN-SUFFIX,alicdn.com,DIRECT
  - DOMAIN-SUFFIX,aliyun.com,DIRECT
  - DOMAIN-SUFFIX,alipay.com,DIRECT
  - DOMAIN-SUFFIX,jd.com,DIRECT
  - DOMAIN-SUFFIX,bilibili.com,DIRECT
  - DOMAIN-SUFFIX,zhihu.com,DIRECT
  - DOMAIN-SUFFIX,weibo.com,DIRECT
  - DOMAIN-SUFFIX,douyin.com,DIRECT
  - DOMAIN-SUFFIX,bytedance.com,DIRECT
  - DOMAIN-SUFFIX,163.com,DIRECT
  - DOMAIN-SUFFIX,126.net,DIRECT
  - DOMAIN-SUFFIX,mi.com,DIRECT
  - DOMAIN-SUFFIX,huawei.com,DIRECT
  - DOMAIN-SUFFIX,csdn.net,DIRECT
  - MATCH,$_gname
EOF

    cat > "$_d/singbox.json" <<EOF
{
  "outbounds": [
    { "type": "anytls", "tag": "$APP-anytls", "server": "$SERVER_IP", "server_port": $P_ANYTLS,
      "password": "$ANY_PW", "tls": { "enabled": true, "server_name": "$SNI", "insecure": true } },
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

    {
        echo "IP       : $SERVER_IP"
        echo "协议数    : $PROTO"
        if [ "$PROTO" = 3 ]; then
            echo "reality  : $P_VLESS  uuid=$UUID  sni=$SNI  pbk=$REALITY_PUB  sid=$REALITY_SID"
        else
            echo "xhttp    : $P_XHTTP  uuid=$UUID  path=/$XPATH  (无 TLS)"
            echo "snell    : $P_SNELL  psk=$SNELL_PSK  v$SNELL_VER"
        fi
        echo "anytls   : $P_ANYTLS  pw=$ANY_PW  sni=$SNI (自签)"
        echo "hy2      : $P_HY2  pw=$HY2_PW  sni=$SNI (自签) obfs=salamander/$HY2_OBFS_PW"
    } > "$_d/info.txt"
    chmod -R 755 "$SUB" 2>/dev/null
    chmod 644 "$_d"/* 2>/dev/null
}

sub_hint() {
    if [ "$SUB_ON" = 1 ] && [ "$SUBMODE" = nc ]; then
        msg "v2ray 订阅: $(sub_url)"
        msg "（当前无 httpd，clash 订阅请取文件 clash.yaml）"
    elif [ "$SUB_ON" = 1 ]; then
        msg "clash 订阅: $(sub_url_clash)"
        msg "v2ray 订阅: $(sub_url)"
    else
        msg "订阅文件: $SUB/$TOKEN/"
    fi
}

sub_selftest() {
    [ "$SUB_ON" = 1 ] || return 0
    _u="http://127.0.0.1:$P_SUB/$TOKEN/v2ray.txt"
    wget -q -T 3 -O /dev/null "$_u" 2>/dev/null && return 0
    curl -fsS -m 3 -o /dev/null "$_u" 2>/dev/null && return 0
    return 1
}

sub_url() {
    [ "$SUB_ON" = 1 ] || return 0
    printf 'http://%s:%s/%s/v2ray.txt\n' "$SERVER_IP" "$P_SUB" "$TOKEN"
}

sub_url_clash() {
    [ "$SUB_ON" = 1 ] || return 0
    [ "$SUBMODE" = nc ] && return 0
    printf 'http://%s:%s/%s/clash.yaml\n' "$SERVER_IP" "$P_SUB" "$TOKEN"
}

#------------------------------------------------------------------------------
# 安装
#------------------------------------------------------------------------------
do_install() {
    need_root
    load_state
    # 每次安装都按参数重算，避免上一次失败把 SUB_ON=0 永久写死
    if [ "$NO_SUB" = 1 ]; then SUB_ON=0; else SUB_ON=1; fi
    [ -n "$PROTO_ARG" ] && PROTO="$PROTO_ARG"
    case "$PROTO" in 3|4) ;; *) PROTO=4 ;; esac
    mkdir -p "$ETC" "$LOG" "$RUN" "$SUB" "$TLS"

    # 端口
    _p="${P_ARG:-${BASE_PORT:-${P_XHTTP:-${P_ANYTLS:-$DEF_PORT}}}}"
    case "$_p" in ''|*[!0-9]*) die "端口必须是数字: $_p" ;; esac
    if [ "$_p" -lt 1 ] || [ "$_p" -gt 65530 ]; then die "端口范围 1-65530: $_p"; fi
    if [ "$PROTO" = 4 ]; then
        P_XHTTP="$_p"; P_VLESS=""; P_ANYTLS=$((_p+1)); P_SNELL=$((_p+2)); P_HY2=$((_p+3)); _last=$P_HY2
    else
        P_XHTTP=""; P_SNELL=""; P_VLESS="$_p"; P_ANYTLS=$((_p+1)); P_HY2=$((_p+2)); _last=$P_HY2
    fi
    if [ "$_last" -gt 65535 ]; then die "起始端口太靠后，${PROTO} 协议放不下"; fi
    [ -n "$SUBPORT_ARG" ] && SUB_PORT="$SUBPORT_ARG"
    case "$SUB_PORT" in ''|*[!0-9]*) SUB_PORT=0 ;; esac
    if [ "$SUB_PORT" != 0 ]; then
        if [ "$SUB_PORT" -lt 1 ] || [ "$SUB_PORT" -gt 65535 ]; then die "订阅端口 1-65535: $SUB_PORT"; fi
        for _u in "$P_XHTTP" "$P_VLESS" "$P_ANYTLS" "$P_SNELL" "$P_HY2"; do
            [ -n "$_u" ] || continue
            [ "$SUB_PORT" = "$_u" ] && die "订阅端口 $SUB_PORT 和协议端口冲突，换一个"
        done
        P_SUB="$SUB_PORT"
    else
        # 默认放在第一个端口前一位，例如 32 → 31
        P_SUB=$((_p-1))
        if [ "$P_SUB" -lt 1 ]; then
            warn "起始端口是 $_p，前面没有可用端口，订阅服务关闭（可用 --sub-port 指定）"
            P_SUB=0
            SUB_ON=0
        fi
    fi

    BASE_PORT="$_p"

    # 密钥：已有就保留
    UUID="${UUID_ARG:-${UUID:-$(rand_uuid)}}"
    XPATH="${XPATH:-sb$(rand_hex 4)}"
    ANY_PW="${ANY_PW:-$(rand_hex 8)}"
    HY2_PW="${HY2_PW:-$(rand_hex 8)}"
    SNELL_PSK="${SNELL_PSK:-$(rand_hex 8)}"
    TOKEN="${TOKEN:-$(rand_hex 6)}"
    HY2_OBFS_PW="${HY2_OBFS_PW:-$(rand_hex 8)}"
    SNI="${SNI_ARG:-${SNI:-$DEF_SNI}}"
    if [ -n "$SNELLVER_ARG" ]; then
        SNELL_VER="$SNELLVER_ARG"
    elif [ "${SNELL_VER:-6}" = 5 ]; then
        SNELL_VER=6
        msg "snell 默认已改为 v6（要留在 v5 加 --snell-ver 5）"
    fi
    case "$SNELL_VER" in 5|6) ;; *) SNELL_VER=6 ;; esac
    if [ "$SNELL_VER" = 6 ]; then SNELL_CV=6; SNELL_OBFS="none"; else SNELL_CV=4; fi
    [ "$SNELL_VER" = 6 ] || SNELL_OBFS="${SNELL_OBFS_ARG:-http}"

    go_tune
    msg "内存 $(mem_mb)MB · ${PROTO} 协议 → GOGC=$GOGC_V GOMEMLIMIT=${GOMEM_V:-auto}"

    if [ "$DRY" != 1 ]; then
        install_kernels
    else
        [ -x "$BIN/sing-box" ] || die "dry-run 需要先把 sing-box 放到 $BIN"
        [ -x "$BIN/xray" ] || die "dry-run 需要先把 xray 放到 $BIN"
    fi

    if [ "$PROTO" = 3 ]; then
        if ! wget -q -T 5 -O /dev/null "https://$SNI" 2>/dev/null \
           && ! curl -fsS -m 5 -o /dev/null "https://$SNI" 2>/dev/null; then
            warn "SNI $SNI 从本机访问不了，REALITY 可能握手失败；换一个可达站点: --sni www.microsoft.com"
        fi
    fi
    if [ "$PROTO" = 3 ] && { [ -z "$REALITY_PRIV" ] || [ -z "$REALITY_PUB" ]; }; then
        _kp=$("$BIN/sing-box" generate reality-keypair 2>/dev/null)
        REALITY_PRIV=$(printf '%s\n' "$_kp" | sed -n 's/^PrivateKey: *//p' | head -n1)
        REALITY_PUB=$(printf '%s\n' "$_kp" | sed -n 's/^PublicKey: *//p' | head -n1)
        [ -n "$REALITY_SID" ] || REALITY_SID=$(rand_hex 8)
        [ -n "$REALITY_PRIV" ] && [ -n "$REALITY_PUB" ] || die "REALITY 密钥生成失败"
        ok "REALITY 密钥已生成"
    fi
    gen_cert
    if [ "$PROTO" = 4 ]; then write_xray_conf; fi
    write_box_conf
    check_conf
    msg "配置校验通过"

    ensure_sub_server

    detect_ip
    save_state
    write_runners
    write_init

    if [ "$DRY" = 1 ]; then
        msg "dry-run 完成，配置在 $XRAY_ETC 与 $BOX_ETC"
        build_subs
        print_info
        return 0
    fi

    if [ -f "$0" ] && [ "$0" != "$BIN/sb" ]; then
        cp -f "$0" "$BIN/sb" 2>/dev/null && chmod 0755 "$BIN/sb" \
            && msg "已安装命令: sb（sb info / sb res / sb del）"
    fi

    stop_all
    start_all
    enable_boot
    build_subs
    if [ "$SUB_ON" = 1 ]; then
        if [ ! -s "$SUB/$TOKEN/v2ray.txt" ]; then
            warn "订阅文件没生成：$SUB/$TOKEN/"
        elif ! svc_alive sub; then
            warn "订阅服务没起来，日志：$LOG/sub.log"
            tail -n 3 "$LOG/sub.log" 2>/dev/null | sed 's/^/    /'
        fi
    fi
    if [ "$SUB_ON" = 1 ]; then
        if sub_selftest; then
            ok "订阅自测通过：http://127.0.0.1:$P_SUB/$TOKEN/v2ray.txt"
        else
            warn "订阅自测失败：$P_SUB 端口没响应"
            tail -n 3 "$LOG/sub.log" 2>/dev/null | sed 's/^/    /'
            if [ "$(mem_mb)" -le 96 ] && [ "$PROTO" = 4 ]; then
                warn "64MB 跑四协议会把 httpd 挤掉，建议改用 3 协议"
            fi
        fi
    fi
    if is_private_ip "$SERVER_IP"; then
        warn "探测到的 IP 是内网地址 $SERVER_IP，订阅链接不可用，请加 --ip 你的公网IP"
    fi
    print_info

    _bad=0
    for _s in sing-box xray; do
        [ "$PROTO" = 3 ] && [ "$_s" = xray ] && continue
        svc_alive "$_s" || { _bad=1; warn "$_s 没起来，日志末尾："; tail -n 5 "$LOG/$_s.log" 2>/dev/null | sed 's/^/    /'; }
    done
    [ "$SUB_ON" = 1 ] && ! svc_alive sub && { _bad=1; warn "订阅服务没起来，日志末尾："; tail -n 5 "$LOG/sub.log" 2>/dev/null | sed 's/^/    /'; }
    if [ "$_bad" = 0 ]; then
        ok "服务已就绪（${PROTO} 协议，sb st 可复查）"
    elif [ "$(mem_mb)" -le 96 ] && [ "$PROTO" = 4 ]; then
        warn "64MB 跑不动两个内核：重装时选 3 协议（anytls/snell/hy2）"
    fi
}

#------------------------------------------------------------------------------
# 展示
#------------------------------------------------------------------------------
print_info() {
    [ -f "$ENVF" ] || { warn "还没安装，先执行: sb install --port 20000"; return 1; }
    load_state
    printf '\n  %s节点信息%s   %s%s%s   %s%s 协议%s\n' "$C_CYAN" "$C_RESET" "$C_DIM" "$SERVER_IP" "$C_RESET" "$C_DIM" "$PROTO" "$C_RESET"
    ui_rule
    [ "$PROTO" = 4 ] && {
        printf '  %s[1] VLESS-XHTTP%s  tcp %s:%s\n' "$C_GRN" "$C_RESET" "$SERVER_IP" "$P_XHTTP"
        printf '      uuid %s   path /%s\n' "$UUID" "$XPATH"
    }
    if [ "$PROTO" = 4 ]; then
        printf '  %s[2] Snell v%s%s    udp %s:%s\n' "$C_GRN" "$SNELL_VER" "$C_RESET" "$SERVER_IP" "$P_SNELL"
        printf '      psk  %s   混淆 %s\n' "$SNELL_PSK" "$SNELL_OBFS"
        printf '  %s[3] AnyTLS%s       tcp %s:%s\n' "$C_GRN" "$C_RESET" "$SERVER_IP" "$P_ANYTLS"
        printf '      密码 %s   sni %s\n' "$ANY_PW" "$SNI"
    else
        printf '  %s[1] VLESS-REALITY%s  tcp %s:%s\n' "$C_GRN" "$C_RESET" "$SERVER_IP" "$P_VLESS"
        printf '      uuid %s   sni %s\n' "$UUID" "$SNI"
        printf '      pbk  %s   sid %s\n' "$REALITY_PUB" "$REALITY_SID"
        printf '  %s[2] AnyTLS%s       tcp %s:%s\n' "$C_GRN" "$C_RESET" "$SERVER_IP" "$P_ANYTLS"
        printf '      密码 %s   sni %s\n' "$ANY_PW" "$SNI"
    fi
    printf '  %s[%s] Hysteria2%s    udp %s:%s\n' "$C_GRN" "$([ "$PROTO" = 4 ] && echo 4 || echo 3)" "$C_RESET" "$SERVER_IP" "$P_HY2"
    printf '      密码 %s   混淆 salamander/%s\n' "$HY2_PW" "$HY2_OBFS_PW"
    ui_rule
    if [ "$SUB_ON" = 1 ] && [ "$SUBMODE" = nc ]; then
        printf '  %s订阅%s v2ray %s  %s(无 httpd，clash 用文件)%s\n' "$C_CYAN" "$C_RESET" "$(sub_url)" "$C_DIM" "$C_RESET"
    elif [ "$SUB_ON" = 1 ]; then
        printf '  %s订阅%s clash %s\n' "$C_CYAN" "$C_RESET" "$(sub_url_clash)"
        printf '        v2ray %s\n' "$(sub_url)"
    else
        printf '  %s订阅%s 文件目录 %s/%s/\n' "$C_CYAN" "$C_RESET" "$SUB" "$TOKEN"
    fi
    if [ "$PROTO" = 4 ]; then
        printf '  %s提示%s snell 客户端填 version=%s；hy2 需填 obfs 密码\n' "$C_DIM" "$C_RESET" "$SNELL_CV"
    else
        printf '  %s提示%s reality 客户端需 pbk+sid；hy2 需填 obfs 密码\n' "$C_DIM" "$C_RESET"
    fi
}

do_status() {
    for s in sing-box xray sub; do
        [ "$s" = xray ] && [ ! -x "$BIN/xray" ] && continue
        if svc_alive "$s"; then
            printf '%-10s running (pid %s)\n' "sb-$s" "$(svc_pid "$s")"
        else
            printf '%-10s stopped\n' "sb-$s"
        fi
    done
    if have ss; then
        ss -lntup 2>/dev/null | grep -E ":$P_XHTTP|:$P_ANYTLS|:$P_SNELL|:$P_HY2|:$P_SUB" || true
    elif have netstat; then
        netstat -lntup 2>/dev/null | grep -E ":$P_XHTTP|:$P_ANYTLS|:$P_SNELL|:$P_HY2|:$P_SUB" || true
    fi
    return 0
}

do_uninstall() {
    need_root
    load_state
    disable_boot
    stop_all
    rm -f "$BIN/sb-sing-box-run" "$BIN/sb-xray-run" "$BIN/sb-sub-run"
    rm -f "$ROOT/etc/init.d/sb" "$ROOT/etc/init.d/sb-sing-box" "$ROOT/etc/init.d/sb-xray" "$ROOT/etc/init.d/sb-sub"
    rm -rf "$ETC" "$XRAY_ETC" "$BOX_ETC" "$LOG"
    [ -f "$BIN/sb" ] && rm -f "$BIN/sb"
    msg "已卸载（sing-box / xray 二进制保留在 $BIN）"
}

#------------------------------------------------------------------------------
# 菜单
#------------------------------------------------------------------------------
usage() {
    cat <<'EOF'
用法: sb            直接进面板（推荐）
      sb install --port 3200 [--proto 3|4] [--ip 1.2.3.4] [--sni www.bing.com]
                            [--snell-ver 5|6] [--snell-obfs http|none]
                            [--uuid <uuid>] [--no-sub] [--new-cert]
                            [--sub-port 3199]    订阅端口（默认起始端口-1）
      3 协议：anytls + snell + hy2（只装 sing-box，64MB 可跑）
      4 协议：再加 xhttp（额外装 Xray）
      sb info      节点与订阅        sb port 30000  只改起始端口
      sb sub       重建订阅          sb res         重启
      sb st        运行状态          sb ups         升级内核
      sb del       卸载              sb check       校验配置
      sb update    更新脚本自身      sb --dry-run   只生成并校验配置
EOF
}

#------------------------------------------------------------------------------
# 管理面板
#------------------------------------------------------------------------------
ui_clear() { [ -t 1 ] || return 0; clear 2>/dev/null || printf '\033[H\033[2J\033[3J'; }

ui_rule() { printf '  %s────────────────────────────────────────────────%s\n' "$C_DIM" "$C_RESET"; }

svc_state() { # $1=名字 -> run|stop
    if svc_alive "$1"; then echo run; else echo stop; fi
}

pid_of() { [ -f "$RUN/sb-$1.pid" ] && cat "$RUN/sb-$1.pid" 2>/dev/null; }

dot() { # $1=run|stop
    if [ "$1" = run ]; then printf '%s●%s 运行' "$C_GRN" "$C_RESET"
    else printf '%s○%s 停止' "$C_RED" "$C_RESET"; fi
}

ui_header() {
    ui_clear
    printf '%s' "$C_CYAN"
    cat <<'BANNER'
   ____  ____        VLESS-XHTTP · AnyTLS
  / ___|| __ )       Snell       · Hysteria2
  \___ \|  _ \
   ___) | |_) |
  |____/|____/
BANNER
    printf '%s\n' "$C_RESET"
    printf '  %s协议面板 v%s%s     %s3/4 协议可选 · 3 协议 64MB 可跑%s\n' \
        "$C_GRN" "$SCRIPT_VER" "$C_RESET" "$C_DIM" "$C_RESET"
    ui_rule

    _os="Linux"
    [ -f /etc/os-release ] && _os=$(. /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-Linux}")
    _mode="nohup"
    has_openrc && _mode="openrc"
    printf '  %s系统%s %s    %s内存%s %sMB    %s模式%s %s\n' \
        "$C_DIM" "$C_RESET" "$_os" "$C_DIM" "$C_RESET" "$(mem_mb)" "$C_DIM" "$C_RESET" "$_mode"

    if [ -x "$BIN/sing-box" ]; then
        _sv=$("$BIN/sing-box" version 2>/dev/null | head -n1 | awk '{print $3}')
        _xv=$("$BIN/xray" version 2>/dev/null | head -n1 | awk '{print $2}')
        if [ "$PROTO" = 3 ]; then
            printf '  %s内核%s sing-box %s（3 协议，仅此一个内核）\n' "$C_DIM" "$C_RESET" "${_sv:-?}"
        else
            printf '  %s内核%s sing-box %s · Xray %s\n' "$C_DIM" "$C_RESET" "${_sv:-?}" "${_xv:-?}"
        fi
    else
        printf '  %s内核%s 未安装\n' "$C_DIM" "$C_RESET"
    fi

    if [ -f "$ENVF" ]; then
        load_state
        if [ "$PROTO" = 3 ]; then
            printf '  %s服务%s sing-box %s   订阅 %s\n' \
                "$C_DIM" "$C_RESET" "$(dot "$(svc_state sing-box)")" "$(dot "$(svc_state sub)")"
        else
            printf '  %s服务%s sing-box %s   xray %s   订阅 %s\n' \
                "$C_DIM" "$C_RESET" "$(dot "$(svc_state sing-box)")" \
                "$(dot "$(svc_state xray)")" "$(dot "$(svc_state sub)")"
        fi
        if [ "$PROTO" = 4 ]; then
            printf '  %s节点%s xhttp %s · anytls %s · snell %s · hy2 %s · 订阅 %s\n' \
                "$C_DIM" "$C_RESET" "$P_XHTTP" "$P_ANYTLS" "$P_SNELL" "$P_HY2" "$P_SUB"
        else
            printf '  %s节点%s reality %s · anytls %s · hy2 %s · 订阅 %s  %s(3 协议)%s\n' \
                "$C_DIM" "$C_RESET" "$P_VLESS" "$P_ANYTLS" "$P_HY2" "$P_SUB" "$C_DIM" "$C_RESET"
        fi
    else
        printf '  %s服务%s 未安装，选 %s[1]%s 开始\n' "$C_DIM" "$C_RESET" "$C_GRN" "$C_RESET"
    fi
    ui_rule
}

ui_menu() {
    printf '\n  %s【节点】%s\n' "$C_CYAN" "$C_RESET"
    printf '    %s[1]%s 一键安装 / 重装      %s[2]%s 查看节点与订阅\n' "$C_GRN" "$C_RESET" "$C_GRN" "$C_RESET"
    printf '    %s[3]%s 修改起始端口         %s[4]%s 重新生成订阅\n' "$C_GRN" "$C_RESET" "$C_GRN" "$C_RESET"
    printf '  %s【服务】%s\n' "$C_CYAN" "$C_RESET"
    printf '    %s[5]%s 重启服务             %s[6]%s 停止服务\n' "$C_GRN" "$C_RESET" "$C_GRN" "$C_RESET"
    printf '    %s[7]%s 运行状态             %s[8]%s 查看日志\n' "$C_GRN" "$C_RESET" "$C_GRN" "$C_RESET"
    printf '  %s【维护】%s\n' "$C_CYAN" "$C_RESET"
    printf '    %s[9]%s 升级内核             %s[10]%s 检查配置\n' "$C_GRN" "$C_RESET" "$C_GRN" "$C_RESET"
    printf '    %s[11]%s 更新脚本            %s[12]%s 卸载\n' "$C_GRN" "$C_RESET" "$C_RED" "$C_RESET"
    printf '    %s[13]%s 诊断信息（装不上时看这个）\n' "$C_GRN" "$C_RESET"
    printf '\n    %s[0]%s 退出\n' "$C_YEL" "$C_RESET"
}

p_install() { # $1=提示词
    load_state
    printf '\n  协议数 [3=anytls/snell/hy2 · 4=再加 xhttp]（回车用 %s）: ' "${PROTO:-4}"
    read -r _n || return 0
    case "$_n" in 3|4) PROTO_ARG="$_n" ;; *) PROTO_ARG="" ;; esac
    _cur="${P_XHTTP:-${P_ANYTLS:-3200}}"
    printf '\n  %s（回车沿用 %s，其余端口自动 +1）: ' "${1:-起始端口}" "$_cur"
    read -r _p || return 0
    [ -n "$_p" ] && P_ARG="$_p"
    case "${_p:-$_cur}" in
        *[!0-9]*) _base="$_cur" ;;
        *)        _base="${_p:-$_cur}" ;;
    esac
    _def=$((_base - 1))
    [ "${SUB_PORT:-0}" != 0 ] && _def="$SUB_PORT"
    [ "$_def" -lt 1 ] && _def=0
    printf '  订阅端口（回车用 %s）: ' "$_def"
    read -r _s || return 0
    [ -n "$_s" ] && SUBPORT_ARG="$_s"
    echo
    do_install
}

p_view() {
    [ -f "$ENVF" ] || { warn "还没安装，先选 [1]"; return 0; }
    echo
    print_info
    echo
    if [ "$SUB_ON" != 1 ] && [ -n "$SUB_WHY" ]; then
        warn "订阅服务未开启：$SUB_WHY"
    fi
    printf '  订阅文件 %s\n' "$SUB/$TOKEN/"
    ls -1 "$SUB/$TOKEN" 2>/dev/null | sed 's/^/    /'
}

p_sub() {
    [ -f "$ENVF" ] || { warn "还没安装，先选 [1]"; return 0; }
    load_state
    SERVER_IP=""
    ensure_sub_server

    detect_ip
    save_state
    build_subs
    echo
    sub_hint
    ok "订阅已重建（IP: $SERVER_IP）"
}

p_restart() {
    [ -f "$ENVF" ] || { warn "还没安装，先选 [1]"; return 0; }
    load_state
    echo
    stop_all
    start_all
    ok "已重启"
    do_status
}

p_stop() {
    [ -f "$ENVF" ] || { warn "还没安装，先选 [1]"; return 0; }
    load_state
    echo
    stop_all
    ok "已停止"
}

p_status() {
    [ -f "$ENVF" ] || { warn "还没安装，先选 [1]"; return 0; }
    load_state
    echo
    printf '  %-12s %s\n' "sb-sing-box" "$(dot "$(svc_state sing-box)")"
    printf '  %-12s %s\n' "sb-xray" "$(dot "$(svc_state xray)")"
    printf '  %-12s %s\n' "sb-sub" "$(dot "$(svc_state sub)")"
    echo
    for _n in sing-box xray; do
        _pid=$(pid_of "$_n")
        [ -n "$_pid" ] || continue
        _rss=$(awk '/RssAnon/{printf "%d", $2/1024}' "/proc/$_pid/status" 2>/dev/null)
        [ -n "$_rss" ] && printf '  %-12s pid %-7s 匿名内存 %s MB\n' "$_n" "$_pid" "$_rss"
    done
    echo
    if have ss; then
        ss -lntup 2>/dev/null | grep -E ":$P_XHTTP |:$P_ANYTLS |:$P_SNELL |:$P_HY2 |:$P_SUB " | sed 's/^/  /'
    elif have netstat; then
        netstat -lntup 2>/dev/null | grep -E ":$P_XHTTP |:$P_ANYTLS |:$P_SNELL |:$P_HY2 |:$P_SUB " | sed 's/^/  /'
    fi
    echo
    printf '  端口 xhttp %s/tcp · anytls %s/tcp · snell %s/udp · hy2 %s/udp · 订阅 %s/tcp\n' \
        "$P_XHTTP" "$P_ANYTLS" "$P_SNELL" "$P_HY2" "$P_SUB"
    return 0
}

p_log() {
    echo
    for _n in sing-box xray; do
        printf '  %s%s%s %s\n' "$C_DIM" "$_n" "$C_RESET" "$LOG/$_n.log"
        if [ -f "$LOG/$_n.log" ]; then
            tail -n 15 "$LOG/$_n.log" | sed 's/^/  /'
        else
            printf '    （还没有日志）\n'
        fi
        echo
    done
}

p_upgrade() {
    [ -f "$ENVF" ] || { warn "还没安装，先选 [1]"; return 0; }
    _v=$(latest_tag SagerNet/sing-box)
    _x=$(latest_tag XTLS/Xray-core)
    [ -n "$_v" ] && SB_VER="$_v"
    [ -n "$_x" ] && XR_VER="$_x"
    echo
    msg "目标版本 sing-box $SB_VER · Xray $XR_VER"
    FORCE=1
    do_install
}

p_check() {
    [ -x "$BIN/sing-box" ] || { warn "内核未安装"; return 0; }
    echo
    if "$BIN/sing-box" check -c "$BOX_ETC/config.json" >/dev/null 2>&1; then
        ok "sing-box 配置正常"
    else
        "$BIN/sing-box" check -c "$BOX_ETC/config.json" 2>&1 | tail -n 3 | sed 's/^/  /'
    fi
    if "$BIN/xray" -test -c "$XRAY_ETC/config.json" >/dev/null 2>&1; then
        ok "Xray 配置正常"
    else
        "$BIN/xray" -test -c "$XRAY_ETC/config.json" 2>&1 | tail -n 3 | sed 's/^/  /'
    fi
}

p_update() {
    echo
    msg "从 $SELF_URL 拉取最新脚本"
    _t=$(mktemp)
    if fetch "$SELF_URL" "$_t" && sh -n "$_t" 2>/dev/null && grep -q 'SCRIPT_VER=' "$_t" 2>/dev/null; then
        cp -f "$_t" "$BIN/sb" && chmod 0755 "$BIN/sb"
        rm -f "$_t"
        ok "已更新，重新执行 sb 生效"
    else
        rm -f "$_t"
        warn "更新失败（网络不通或文件异常）"
    fi
}

p_uninstall() {
    printf '\n  确认卸载？配置、证书、密钥都会删除 [y/N]: '
    read -r _y || return 0
    case "$_y" in
        y|Y) echo; do_uninstall ;;
        *)   warn "已取消" ;;
    esac
}

p_diag() {
    echo
    printf '  %s系统%s %s\n' "$C_DIM" "$C_RESET" "$(. /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-unknown}")"
    printf '  %s内核%s %s   %s架构%s %s   %smusl%s %s   %sinit%s %s\n' \
        "$C_DIM" "$C_RESET" "$(uname -r)" "$C_DIM" "$C_RESET" "$(uname -m)" \
        "$C_DIM" "$C_RESET" "$(is_musl && echo yes || echo no)" \
        "$C_DIM" "$C_RESET" "$(has_openrc && echo openrc || echo nohup)"
    echo
    printf '  内存 %sMB  磁盘 / 剩余 %s\n' "$(mem_mb)" "$(df -h / 2>/dev/null | awk 'NR==2{print $4}')"
    df -h / /tmp 2>/dev/null | sed 's/^/  /'
    echo
    printf '  订阅实现: %s   httpd=%s python3=%s nc=%s\n' \
        "${SUBMODE:-未启用}${SUB_WHY:+（$SUB_WHY）}" \
        "$(command -v httpd 2>/dev/null || echo -)" \
        "$(command -v python3 2>/dev/null || echo -)" \
        "$(command -v nc 2>/dev/null || echo -)"
    printf '  %s内核文件%s\n' "$C_DIM" "$C_RESET"
    ls -lh "$BIN/sing-box" "$BIN/xray" 2>/dev/null | sed 's/^/  /' || echo "  未安装"
    "$BIN/sing-box" version 2>&1 | head -2 | sed 's/^/  /'
    "$BIN/xray" version 2>&1 | head -2 | sed 's/^/  /'
    echo
    printf '  %s服务%s\n' "$C_DIM" "$C_RESET"
    do_status | sed 's/^/  /'
    echo
    printf '  %s最近错误%s %s/install.err\n' "$C_DIM" "$C_RESET" "$LOG"
    tail -n 6 "$LOG/install.err" 2>/dev/null | sed 's/^/  /' || echo "  无"
}

panel() {
    load_state
    while :; do
        ui_header
        ui_menu
        printf '\n  请输入选项 [0-13]: '
        read -r _c || exit 0
        case "$_c" in
            1)  p_install "起始端口" ;;
            2)  p_view ;;
            3)  p_install "新的起始端口" ;;
            4)  p_sub ;;
            5)  p_restart ;;
            6)  p_stop ;;
            7)  p_status ;;
            8)  p_log ;;
            9)  p_upgrade ;;
            10) p_check ;;
            11) p_update ;;
            12) p_uninstall ;;
            13) p_diag ;;
            0)  printf '\n  已退出\n'; exit 0 ;;
            *)  warn "无效输入，请输入 0-13" ;;
        esac
        printf '\n  按回车返回主菜单...'
        read -r _x || exit 0
        printf '\n' 
    done
}

#------------------------------------------------------------------------------
# 入口
#------------------------------------------------------------------------------
cmd="${1:-panel}"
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
        --sub)       shift ;;                 # 默认就是开，保留兼容
        --new-cert)  NEW_CERT=1; shift ;;
        --sub-port)  SUBPORT_ARG="${2:-}"; shift 2 ;;
        --sub-port=*) SUBPORT_ARG="${1#*=}"; shift ;;
        --proto)     PROTO_ARG="${2:-}"; shift 2 ;;
        --proto=*)   PROTO_ARG="${1#*=}"; shift ;;
        -3|--3)      PROTO_ARG=3; shift ;;
        -4|--4)      PROTO_ARG=4; shift ;;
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
    sub)       [ -f "$ENVF" ] || die "还没安装"
               load_state
               ensure_sub_server
               SERVER_IP=""
               detect_ip
               save_state
               build_subs
               if [ "$SUB_ON" = 1 ] && ! svc_alive sub; then svc_start sub; fi
               sub_hint
               sub_selftest && ok "订阅自测通过" || warn "订阅自测失败：$P_SUB 端口没响应" ;;
    res|restart) [ -f "$ENVF" ] || die "还没安装"; load_state; stop_all; start_all; do_status ;;
    start|boot) load_state; start_all; do_status ;;
    halt)      load_state; stop_all; msg stopped ;;
    stop)      load_state; stop_all; msg stopped ;;
    st|status) load_state; do_status ;;
    check)     p_check ;;
    diag)      p_diag ;;
    update)    p_update ;;
    ups|upgrade)
        _v=$(latest_tag SagerNet/sing-box); [ -n "$_v" ] && SB_VER="$_v"
        _x=$(latest_tag XTLS/Xray-core);    [ -n "$_x" ] && XR_VER="$_x"
        msg "目标版本: sing-box $SB_VER / Xray $XR_VER"
        FORCE=1; do_install ;;
    del|uninstall) do_uninstall ;;
    panel|menu|"")   panel ;;
    *)         usage ;;
esac
