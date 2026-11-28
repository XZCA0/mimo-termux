#!/data/data/com.termux/files/usr/bin/bash
# ============================================================
# mimo-termux — 在 Termux (Android aarch64) 上安装官方 MiMo Code
# 方案: 官方 musl 动态链接版 + patchelf 只改 interpreter, 原生直跑
#
# 用法:
#   bash mimo.sh               安装 / 更新
#   bash mimo.sh --uninstall   卸载
#   bash mimo.sh --yes         非交互安装 (跳过存储权限弹窗)
#
# 原理:
#   官方 mimocode-linux-arm64-musl 是动态链接 musl 的 Bun 二进制,
#   Android 没有 musl 运行环境, 需从 Alpine 获取 ld-musl-aarch64.so.1
#   + libstdc++.so.6 + libgcc_s.so.1, 再用 patchelf 只改 interpreter:
#     interpreter -> ~/.local/mimocode/ld-musl-aarch64.so.1
#   运行库由 wrapper 用 LD_LIBRARY_PATH=$PREFIX/lib/musl 提供。
#   DNS: 私有 loader 副本里把 /etc/resolv.conf 改写到 /sdcard/.mimo-resolv。
# ============================================================
set -euo pipefail

# ---------- 常量 ----------
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
HOME_DIR="${HOME:-/data/data/com.termux/files/home}"

MIMO_DIR="$HOME_DIR/.local/mimocode"
REAL_BIN="$MIMO_DIR/mimo"
VERSION_FILE="$MIMO_DIR/.version"
MUSL_LOADER="$MIMO_DIR/ld-musl-aarch64.so.1"
INTERP="$PREFIX/lib/ld-musl-aarch64.so.1"
RPATH="$PREFIX/lib/musl"
CERT_FILE="${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}"
RESOLV_SRC="$PREFIX/etc/resolv.conf"
RESOLV_SHIM="/sdcard/.mimo-resolv"
WRAPPER_PATH="$HOME_DIR/.local/bin/mimo"
LINK_PATH="$PREFIX/bin/mimo"

FDS_BASE="https://mimocode.cnbj1.mi-fds.com/mimocode/mimocode"
LATEST_FDS="$FDS_BASE/releases/latest"
GH_REPO="XiaomiMiMo/MiMo-Code"
GH_API="https://api.github.com/repos/$GH_REPO/releases/latest"
NPM_PKG="@mimo-ai/cli"
ARCHIVE_NAME="mimocode-linux-arm64-musl.tar.gz"

# ---------- 颜色 ----------
RED='\033[0;31m'; GRN='\033[0;32m'; YEL='\033[1;33m'; BLU='\033[1;36m'; NC='\033[0m'
ok()   { echo -e "${GRN}✓${NC} $*"; }
info() { echo -e "${BLU}▸${NC} $*"; }
warn() { echo -e "${YEL}⚠${NC} $*"; }
fail() { echo -e "${RED}✗${NC} $*"; exit 1; }

# ---------- 环境检查 ----------
check_environment() {
    if [ "$(uname -o 2>/dev/null || true)" != "Android" ] && [ ! -x "$PREFIX/bin/pkg" ]; then
        fail "此脚本仅支持 Termux (Android)"
    fi
    [ "$(uname -m)" = "aarch64" ] || fail "仅支持 aarch64 (ARM64) 架构, 当前: $(uname -m)"
    command -v curl >/dev/null || { info "安装 curl…"; pkg install -y curl; }
    ok "环境检查通过 (Termux aarch64)"
}

# ---------- 版本检测: 官方 CDN -> GitHub -> npm ----------
is_version() {
    [[ "$1" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]
}

get_latest_version() {
    local v=""

    v=$(curl -fsSL --connect-timeout 8 --max-time 15 -A mimo-installer "$LATEST_FDS" 2>/dev/null \
        | tr -d '[:space:]' | sed 's/^v//') || v=""
    if is_version "$v"; then printf '%s' "$v"; return 0; fi

    v=$(curl -fsSL --connect-timeout 10 --max-time 20 -A mimo-installer "$GH_API" 2>/dev/null \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
        | head -1 | sed 's/^v//') || v=""
    if is_version "$v"; then printf '%s' "$v"; return 0; fi

    v=$(curl -fsSL --connect-timeout 10 --max-time 20 -A mimo-installer \
        "https://registry.npmjs.org/${NPM_PKG}/latest" 2>/dev/null \
        | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1) || v=""
    if is_version "$v"; then printf '%s' "$v"; return 0; fi

    return 1
}

# ---------- 共享存储权限 (DNS shim 需要 /sdcard 可写) ----------
ensure_storage_permission() {
    local interactive="${1:-1}"
    local probe="/sdcard/.mimo-write-test.$$" i granted=0

    if ( : >"$probe" ) 2>/dev/null; then
        rm -f "$probe" 2>/dev/null
        ok "存储权限已就绪"
        return 0
    fi
    if ! command -v termux-setup-storage >/dev/null 2>&1; then
        warn "缺少 termux-setup-storage, 跳过存储权限检查"
        return 1
    fi
    if [ "$interactive" != "1" ]; then
        warn "非交互模式: 未获得存储权限, DNS 可能超时"
        warn "  请手动运行: termux-setup-storage"
        return 1
    fi

    info "需要存储权限 (DNS 配置放在 /sdcard/.mimo-resolv), 请在手机上点“允许”…"
    printf 'y\n' | termux-setup-storage >/dev/null 2>&1 || true
    for i in $(seq 1 60); do
        ( : >"$probe" ) 2>/dev/null && { granted=1; break; }
        sleep 1
    done
    rm -f "$probe" 2>/dev/null
    if [ "$granted" = 1 ]; then
        printf 'y\n' | termux-setup-storage >/dev/null 2>&1 || true
        ok "存储权限已授予"
        return 0
    fi
    warn "未获得存储权限: 继续安装, 但 MiMo Code 联网时 DNS 可能超时"
    return 1
}

# ---------- 依赖 ----------
install_dependencies() {
    local p
    for p in curl tar gzip patchelf; do
        if ! command -v "$p" >/dev/null 2>&1; then
            info "安装 $p…"
            pkg install -y "$p" >/dev/null 2>&1 || fail "$p 安装失败"
            ok "$p 已安装"
        fi
    done
    ok "依赖已就绪"
}

# ---------- Alpine musl 运行库 ----------
ALPINE_MIRRORS=(
    "https://mirrors.tuna.tsinghua.edu.cn/alpine/latest-stable/main/aarch64"
    "https://mirrors.aliyun.com/alpine/latest-stable/main/aarch64"
    "https://mirrors.ustc.edu.cn/alpine/latest-stable/main/aarch64"
    "https://dl-cdn.alpinelinux.org/alpine/latest-stable/main/aarch64"
)
ALPINE_BASE=""

apk_mirror_host() { local h="${1#https://}"; printf '%s' "${h%%/*}"; }

alpine_select_mirror() {
    local m
    for m in "${ALPINE_MIRRORS[@]}"; do
        if curl -fsSL --connect-timeout 8 --max-time 30 "$m/APKINDEX.tar.gz" -o "$1"; then
            ALPINE_BASE="$m"
            ok "Alpine 镜像: $(apk_mirror_host "$m")"
            return 0
        fi
        warn "镜像不可用: $(apk_mirror_host "$m")"
    done
    fail "所有 Alpine 镜像都取不到 APKINDEX"
}

alpine_version() {
    local idx="$1" pkg="$2" out=""
    out=$( { tar -xzOf "$idx" APKINDEX 2>/dev/null || true; } \
        | awk -F: -v p="$pkg" '$1=="P" && $2==p {f=1; next} f && $1=="V" {print $2; exit}') || true
    [ -n "$out" ] || out=$( { gzip -dc "$idx" 2>/dev/null || true; } | tar -xOf - APKINDEX 2>/dev/null \
        | awk -F: -v p="$pkg" '$1=="P" && $2==p {f=1; next} f && $1=="V" {print $2; exit}') || true
    printf '%s' "$out"
}

alpine_fetch_apk() {
    local idx="$1" pkg="$2" out="$3" ver="" m
    local mirrors=()
    ver="$(alpine_version "$idx" "$pkg")" || true
    [ -n "$ver" ] || fail "无法从 APKINDEX 解析 $pkg 版本号"
    [ -n "${ALPINE_BASE:-}" ] && mirrors+=("$ALPINE_BASE")
    for m in "${ALPINE_MIRRORS[@]}"; do
        [ "$m" = "${ALPINE_BASE:-}" ] && continue
        mirrors+=("$m")
    done
    for m in "${mirrors[@]}"; do
        if curl -fsSL --connect-timeout 10 --max-time 120 "$m/$pkg-$ver.apk" -o "$out"; then
            info "$pkg-$ver.apk ← $(apk_mirror_host "$m")"
            return 0
        fi
        warn "$pkg-$ver.apk 下载失败: $(apk_mirror_host "$m")"
    done
    fail "$pkg.apk 下载失败"
}

install_musl_libs() {
    if [ -x "$INTERP" ] && [ -f "$RPATH/libstdc++.so.6" ] && [ -f "$RPATH/libgcc_s.so.1" ]; then
        ok "musl 运行库已就绪 (ld-musl + libstdc++ + libgcc)"
        return
    fi

    local work idx so_real
    work=$(mktemp -d "${TMPDIR:-$PREFIX/tmp}/musl.XXXXXX")
    idx="$work/APKINDEX.tar.gz"
    alpine_select_mirror "$idx"

    info "获取 musl 动态链接器 (Alpine musl 包)…"
    alpine_fetch_apk "$idx" musl "$work/musl.apk"
    (cd "$work" && tar xzf musl.apk) || fail "musl.apk 解压失败"
    [ -f "$work/lib/ld-musl-aarch64.so.1" ] || fail "musl.apk 内容异常"
    cp "$work/lib/ld-musl-aarch64.so.1" "$PREFIX/lib/"
    chmod +x "$PREFIX/lib/ld-musl-aarch64.so.1"
    ok "ld-musl-aarch64.so.1 已安装"

    info "获取 C++ 运行库 (Alpine libgcc + libstdc++)…"
    mkdir -p "$RPATH"
    alpine_fetch_apk "$idx" libgcc "$work/libgcc.apk"
    alpine_fetch_apk "$idx" "libstdc++" "$work/libstdcxx.apk"
    (cd "$work" && tar xzf libgcc.apk && tar xzf libstdcxx.apk) || fail "C++ 库解压失败"
    cp "$work/usr/lib/libgcc_s.so.1" "$RPATH/"

    so_real=""
    for so_real in "$work/usr/lib/libstdc++.so.6".*; do :; done
    [ -f "$so_real" ] || so_real="$work/usr/lib/libstdc++.so.6"
    [ -f "$so_real" ] || fail "libstdc++.apk 内容异常"
    cp "$so_real" "$RPATH/libstdc++.so.6"
    cp "$so_real" "$RPATH/$(basename "$so_real")"
    chmod +x "$RPATH/libstdc++.so.6" "$RPATH/$(basename "$so_real")" "$RPATH/libgcc_s.so.1"
    rm -rf "$work"
    ok "C++ 运行库已安装到 $RPATH"
}

# ---------- 私有 musl loader + DNS shim ----------
sync_resolv_shim() {
    if [ -s "$RESOLV_SRC" ]; then
        cmp -s "$RESOLV_SRC" "$RESOLV_SHIM" 2>/dev/null && return 0
        cp -f "$RESOLV_SRC" "$RESOLV_SHIM" 2>/dev/null || return 1
        return 0
    fi
    [ -s "$RESOLV_SHIM" ] && return 0
    printf 'nameserver 223.5.5.5\nnameserver 1.1.1.1\nnameserver 8.8.8.8\n' \
        >"$RESOLV_SHIM" 2>/dev/null || return 1
}

ensure_musl_loader() {
    local src="$INTERP" off
    [ -f "$src" ] || { warn "找不到 musl loader: $src"; return 1; }
    mkdir -p "$MIMO_DIR"

    if [ ! -f "$MUSL_LOADER" ] || ! grep -qaF "$RESOLV_SHIM" "$MUSL_LOADER"; then
        cp -f "$src" "$MUSL_LOADER" || return 1
        chmod 755 "$MUSL_LOADER"
        off=$(grep -aboF '/etc/resolv.conf' "$MUSL_LOADER" | head -1 | cut -d: -f1)
        [ -n "$off" ] || { rm -f "$MUSL_LOADER"; warn "loader 里找不到 /etc/resolv.conf"; return 1; }
        printf '%s\0' "$RESOLV_SHIM" | dd of="$MUSL_LOADER" bs=1 seek="$off" conv=notrunc 2>/dev/null || return 1
        grep -qaF "$RESOLV_SHIM" "$MUSL_LOADER" || { rm -f "$MUSL_LOADER"; return 1; }
    fi
    sync_resolv_shim || warn "写不进 $RESOLV_SHIM (存储权限?), DNS 可能不可用"
    return 0
}

# ---------- 下载并安装 MiMo Code ----------
download_package() {
    local ver="$1" out="$2"
    local gh_url="https://github.com/$GH_REPO/releases/download/v$ver/$ARCHIVE_NAME"
    local urls=(
        "$FDS_BASE/releases/v$ver/$ARCHIVE_NAME"
        "$gh_url"
        "https://gh-proxy.com/$gh_url"
        "https://ghfast.top/$gh_url"
        "https://ghproxy.net/$gh_url"
    )
    local u name
    for u in "${urls[@]}"; do
        case "$u" in
            "$FDS_BASE"*)          name="官方 CDN" ;;
            https://github.com/*)  name="GitHub 直连" ;;
            https://gh-proxy.com/*) name="gh-proxy.com" ;;
            https://ghfast.top/*)  name="ghfast.top" ;;
            https://ghproxy.net/*) name="ghproxy.net" ;;
            *)                     name="$u" ;;
        esac
        info "下载: $name"
        if curl -fSL --progress-bar --connect-timeout 15 --max-time 900 "$u" -o "$out"; then
            if gzip -t "$out" 2>/dev/null && tar -tzf "$out" 2>/dev/null | grep -x 'mimo' >/dev/null; then
                return 0
            fi
            warn "文件校验失败, 换源重试…"
        else
            warn "下载中断, 换源重试…"
        fi
    done
    return 1
}

install_mimo() {
    local ver="$1"
    local work

    work=$(mktemp -d "${TMPDIR:-$PREFIX/tmp}/mimo.XXXXXX")
    info "获取 MiMo Code v$ver…"
    download_package "$ver" "$work/$ARCHIVE_NAME" || { rm -rf "$work"; fail "所有线路均下载失败"; }
    tar -xzf "$work/$ARCHIVE_NAME" -C "$work" || { rm -rf "$work"; fail "安装包解压失败"; }
    [ -f "$work/mimo" ] || { rm -rf "$work"; fail "安装包内容异常"; }

    mkdir -p "$MIMO_DIR"
    ensure_musl_loader || { rm -rf "$work"; fail "musl loader 准备失败"; }

    info "正在安装…"
    cp -f "$work/mimo" "$REAL_BIN"
    chmod 755 "$REAL_BIN"
    patchelf --set-interpreter "$MUSL_LOADER" "$REAL_BIN" || { rm -rf "$work"; fail "patchelf 失败"; }

    if ! env -u LD_PRELOAD "LD_LIBRARY_PATH=$RPATH" "SSL_CERT_FILE=$CERT_FILE" \
        "$REAL_BIN" --version >/dev/null 2>&1; then
        rm -rf "$work"
        fail "安装包无法运行 (patchelf 校验失败)"
    fi

    printf '%s\n' "$ver" >"$VERSION_FILE"
    rm -rf "$work"
    ok "MiMo Code v$ver 安装完成"
}

# ---------- 生成 wrapper + 命令链接 ----------
write_wrapper() {
    mkdir -p "$(dirname "$WRAPPER_PATH")" "$(dirname "$LINK_PATH")"

    cat >"$WRAPPER_PATH" <<'WRAPPER_EOF'
#!/data/data/com.termux/files/usr/bin/bash
set -euo pipefail
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
export LD_LIBRARY_PATH="$PREFIX/lib/musl${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export SSL_CERT_FILE="${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}"
unset LD_PRELOAD
exec "$HOME/.local/mimocode/mimo" "$@"
WRAPPER_EOF
    chmod 755 "$WRAPPER_PATH"

    if [ "${MIMO_NO_LINK:-0}" = "1" ]; then
        return 0
    fi

    if [ -e "$LINK_PATH" ] && [ ! -L "$LINK_PATH" ]; then
        mv -f "$LINK_PATH" "$LINK_PATH.pre-mimo.bak"
        warn "已备份原 $LINK_PATH -> $LINK_PATH.pre-mimo.bak"
    fi
    ln -sf "$WRAPPER_PATH" "$LINK_PATH"
    ok "命令链接: $LINK_PATH"
}

# ---------- 验证 ----------
verify() {
    local ver
    ver=$(PATH="$HOME_DIR/.local/bin:$PATH" "$WRAPPER_PATH" --version 2>/dev/null) \
        || fail "验证失败: mimo 无法运行"
    ok "安装成功: $ver"
}

# ---------- 卸载 ----------
uninstall() {
    warn "将卸载 MiMo Code…"
    local backup="$LINK_PATH.pre-mimo.bak"
    if [ -L "$LINK_PATH" ] && [ "$(readlink -f "$LINK_PATH" 2>/dev/null)" = "$(readlink -f "$WRAPPER_PATH" 2>/dev/null)" ]; then
        rm -f "$LINK_PATH"
        ok "已移除 $LINK_PATH"
    fi
    if [ -e "$backup" ] && [ ! -e "$LINK_PATH" ]; then
        mv -f "$backup" "$LINK_PATH" && warn "已还原原先的 $LINK_PATH"
    fi
    rm -f "$WRAPPER_PATH"
    rm -rf "$MIMO_DIR"
    rm -f "$RESOLV_SHIM"
    ok "已卸载"
    exit 0
}

# ---------- 完成指引 ----------
show_guide() {
    echo
    echo "=============================================================="
    echo "  安装完成! 下一步: 启动 MiMo Code"
    echo "=============================================================="
    echo
    echo "  常用命令:"
    echo "    mimo                       启动"
    echo "    bash mimo.sh               更新到最新版"
    echo "    bash mimo.sh --uninstall   卸载"
    echo
    echo "  当前会话即可使用: mimo"
    echo "  如果仍提示找不到命令: exec \$SHELL -l 或新开一个会话。"
    echo
    echo "  官方文档: https://mimo.xiaomi.com/coder/docs"
    echo "=============================================================="
}

# ---------- 主流程 ----------
NONINTERACTIVE=0
case "${1:-}" in
    --uninstall) uninstall ;;
    --yes|-y) NONINTERACTIVE=1 ;;
esac

info "mimo-termux 安装脚本 — 仅支持 Termux aarch64"
check_environment

if [ "$NONINTERACTIVE" = "1" ]; then
    info "非交互模式: 跳过存储权限弹窗"
    ensure_storage_permission 0 || true
else
    ensure_storage_permission || true
fi

install_dependencies
install_musl_libs

LATEST="$(get_latest_version)" || fail "无法获取最新版本 (官方 CDN / GitHub / npm 均不可用)"
info "最新版本: v$LATEST"

install_mimo "$LATEST"
write_wrapper
verify

if [ "$NONINTERACTIVE" != "1" ]; then
    show_guide
fi
