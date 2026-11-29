#!/usr/bin/env bash
# ============================================================
# mimo-termux — 自动检测环境并安装官方 MiMo Code
# 支持: Termux (Android aarch64) / Linux / macOS / WSL
# 原生 Windows 请使用 install.ps1
#
# 用法:
#   bash install.sh               安装 / 更新
#   bash install.sh --uninstall   卸载
#   bash install.sh --yes         Termux 非交互安装
#
# Termux 原理:
#   官方 musl 动态链接版 + patchelf 只改 interpreter, 原生直跑。
#   Alpine 提供 ld-musl-aarch64.so.1 + libstdc++.so.6 + libgcc_s.so.1。
#   私有 loader 将 /etc/resolv.conf 改写到 /sdcard/.mimo-resolv。
# 普通 Linux/macOS 由官方安装器检测 libc、AVX2 和 Rosetta。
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

    info "需要存储权限 (DNS 配置放在 /sdcard/.mimo-resolv), 请在手机上点允许…"
    printf 'y\n' | termux-setup-storage >/dev/null 2>&1 || true
    for ((i = 1; i <= 60; i++)); do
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
    echo "    bash install.sh               更新到最新版"
    echo "    bash install.sh --uninstall   卸载"
    echo
    echo "  当前会话即可使用: mimo"
    echo "  如果仍提示找不到命令: exec \$SHELL -l 或新开一个会话。"
    echo
    echo "  官方文档: https://mimo.xiaomi.com/coder/docs"
    echo "=============================================================="
}

# ---------- 跨平台入口 ----------
usage() {
    cat <<'USAGE_EOF'
用法:
  bash install.sh [选项]

选项:
  --yes, -y             Termux 跳过存储权限弹窗
  --uninstall           卸载当前平台标准目录中的 MiMo Code
  --version, -v <版本>  普通 Linux/macOS 安装指定版本
  --binary, -b <路径>   普通 Linux/macOS 从本地二进制安装
  --no-modify-path      普通 Linux/macOS 不修改 shell 配置
  --help, -h            显示帮助

支持: Termux aarch64、Linux x64/ARM64、macOS x64/ARM64、WSL。
原生 Windows 请使用 install.ps1。
USAGE_EOF
}

NONINTERACTIVE=0
UNINSTALL=0
OFFICIAL_ARGS=()
PLATFORM=""
ARCH=""

parse_args() {
    local version
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --yes|-y)
                NONINTERACTIVE=1
                shift
                ;;
            --uninstall)
                UNINSTALL=1
                shift
                ;;
            --help|-h)
                usage
                exit 0
                ;;
            --version|-v)
                [ "$#" -ge 2 ] || fail "$1 需要版本号"
                version="${2#v}"
                is_version "$version" || fail "版本号格式无效: $2"
                OFFICIAL_ARGS+=(--version "$version")
                shift 2
                ;;
            --binary|-b)
                [ "$#" -ge 2 ] || fail "$1 需要文件路径"
                OFFICIAL_ARGS+=(--binary "$2")
                shift 2
                ;;
            --no-modify-path)
                OFFICIAL_ARGS+=(--no-modify-path)
                shift
                ;;
            *)
                fail "未知参数: $1 (使用 --help 查看帮助)"
                ;;
        esac
    done
    if [ "$UNINSTALL" = 1 ] && [ "${#OFFICIAL_ARGS[@]}" -gt 0 ]; then
        fail "--uninstall 不能与安装参数同时使用"
    fi
}

detect_environment() {
    local raw_os raw_arch android=0
    raw_os=$(uname -s)
    raw_arch=$(uname -m)

    case "$raw_arch" in
        x86_64|amd64) ARCH="x64" ;;
        aarch64|arm64) ARCH="arm64" ;;
        *) ARCH="$raw_arch" ;;
    esac

    if [ "$(uname -o 2>/dev/null || true)" = "Android" ] || [ -n "${ANDROID_ROOT:-}" ]; then
        android=1
    fi
    if [ "$android" = 1 ] || [ -x "$PREFIX/bin/pkg" ]; then
        [ -x "$PREFIX/bin/pkg" ] || fail "检测到 Android，但当前不是可识别的 Termux 环境"
        [ "$ARCH" = "arm64" ] || fail "Termux 仅支持 aarch64，当前: $raw_arch"
        PLATFORM="termux"
        info "检测到 Termux (Android ARM64)，使用专用 musl 适配"
        return
    fi

    case "$raw_os" in
        Linux*)
            PLATFORM="linux"
            if [ -n "${WSL_DISTRO_NAME:-}${WSL_INTEROP:-}" ]; then
                ENV_NAME="WSL"
            else
                ENV_NAME="Linux"
            fi
            ;;
        Darwin*)
            PLATFORM="darwin"
            ENV_NAME="macOS"
            ;;
        MINGW*|MSYS*|CYGWIN*)
            fail "原生 Windows 请使用 PowerShell 运行 install.ps1"
            ;;
        *)
            fail "不支持的操作系统: $raw_os"
            ;;
    esac

    case "$ARCH" in
        x64|arm64) ;;
        *) fail "不支持的 CPU 架构: $raw_arch" ;;
    esac
    info "检测到 $ENV_NAME ($ARCH)，将使用官方安装器选择适配产物"
}

delegate_official_unix() {
    local work status installed version
    local url="https://mimo.xiaomi.com/install"
    command -v curl >/dev/null 2>&1 || fail "需要 curl，请先安装后重试"

    work=$(mktemp -d "${TMPDIR:-/tmp}/mimo-official.XXXXXX") || fail "无法创建临时目录"
    info "获取 MiMo Code 官方安装器…"
    if ! curl -fsSL --connect-timeout 15 --max-time 120 "$url" -o "$work/install"; then
        rm -rf "$work"
        fail "官方安装器下载失败，请检查 DNS、代理和 TLS 网络"
    fi
    if [ ! -s "$work/install" ] || ! bash -n "$work/install"; then
        rm -rf "$work"
        fail "官方安装器内容无效"
    fi

    if bash "$work/install" "${OFFICIAL_ARGS[@]}"; then
        status=0
    else
        status=$?
    fi
    if [ "$status" -ne 0 ]; then
        rm -rf "$work"
        warn "官方安装器执行失败 (退出码 $status)"
        return "$status"
    fi
    rm -rf "$work"

    installed="$HOME/.mimocode/bin/mimo"
    [ -x "$installed" ] || fail "官方安装器已结束，但未找到 $installed"
    version=$("$installed" --version 2>/dev/null) || fail "MiMo Code 已安装，但无法执行 $installed"
    ok "安装成功: $version"
    if [[ ":$PATH:" != *":$HOME/.mimocode/bin:"* ]]; then
        warn "如提示找不到 mimo，请新开终端或将 $HOME/.mimocode/bin 加入 PATH"
    fi
}

uninstall_official() {
    local install_dir="$HOME/.mimocode/bin"
    local installed="$install_dir/mimo"
    if [ -e "$installed" ] || [ -L "$installed" ]; then
        rm -f "$installed"
        ok "已移除 $installed"
        rmdir "$install_dir" "$HOME/.mimocode" 2>/dev/null || true
        warn "如 shell 配置包含 $install_dir 的 PATH 行，可手动删除对应配置"
    else
        info "未找到 $installed，无需卸载"
    fi
}

# ---------- Termux 主流程 ----------
termux_main() {
    local latest
    [ "${#OFFICIAL_ARGS[@]}" -eq 0 ] || fail "--version、--binary 和 --no-modify-path 仅适用于普通 Linux/macOS"

    info "mimo-termux 安装脚本 — Termux aarch64"
    check_environment

    if [ "$NONINTERACTIVE" = 1 ]; then
        info "非交互模式: 跳过存储权限弹窗"
        ensure_storage_permission 0 || true
    else
        ensure_storage_permission || true
    fi

    install_dependencies
    install_musl_libs

    latest="$(get_latest_version)" || fail "无法获取最新版本 (官方 CDN / GitHub / npm 均不可用)"
    info "最新版本: v$latest"

    install_mimo "$latest"
    write_wrapper
    verify

    if [ "$NONINTERACTIVE" != 1 ]; then
        show_guide
    fi
}

parse_args "$@"
detect_environment
case "$PLATFORM" in
    termux)
        if [ "$UNINSTALL" = 1 ]; then
            uninstall
        fi
        termux_main
        ;;
    linux|darwin)
        if [ "$UNINSTALL" = 1 ]; then
            uninstall_official
            exit 0
        fi
        delegate_official_unix
        ;;
esac
