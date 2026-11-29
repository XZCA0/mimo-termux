#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
INSTALLER="$ROOT/install.sh"
ORIGINAL_PATH="$PATH"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/mimo-installer-tests.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

STUBS="$WORK/stubs"
mkdir -p "$STUBS"

cat >"$STUBS/uname" <<'STUB_EOF'
#!/usr/bin/env bash
case "${1:-}" in
    -s) printf '%s\n' "${FAKE_OS:-Linux}" ;;
    -m) printf '%s\n' "${FAKE_ARCH:-x86_64}" ;;
    -o) printf '%s\n' "${FAKE_OS_OPTION-GNU/Linux}" ;;
    *) exit 1 ;;
esac
STUB_EOF

cat >"$STUBS/curl" <<'STUB_EOF'
#!/usr/bin/env bash
set -euo pipefail
out=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        *) shift ;;
    esac
done
[ -n "$out" ] || exit 2
if [ "${FAKE_CURL_MODE:-copy}" = "empty" ]; then
    : >"$out"
else
    cp "$FAKE_OFFICIAL" "$out"
fi
STUB_EOF
chmod +x "$STUBS/uname" "$STUBS/curl"

FAKE_OFFICIAL_SOURCE="$WORK/fake-official.sh"
cat >"$FAKE_OFFICIAL_SOURCE" <<'FAKE_EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$@" >"$FAKE_ARGS_FILE"
if [ "${FAKE_OFFICIAL_EXIT:-0}" -ne 0 ]; then
    exit "$FAKE_OFFICIAL_EXIT"
fi
mkdir -p "$HOME/.mimocode/bin"
cat >"$HOME/.mimocode/bin/mimo" <<'BIN_EOF'
#!/usr/bin/env bash
printf '%s\n' 'mimo-test'
BIN_EOF
chmod +x "$HOME/.mimocode/bin/mimo"
FAKE_EOF

export PATH="$STUBS:$ORIGINAL_PATH"
CASE_INDEX=0
PASS_COUNT=0
OUTPUT=""
STATUS=0
CASE_DIR=""

setup_case() {
    CASE_INDEX=$((CASE_INDEX + 1))
    CASE_DIR="$WORK/case-$CASE_INDEX"
    mkdir -p "$CASE_DIR/home" "$CASE_DIR/tmp"
    export HOME="$CASE_DIR/home"
    export PREFIX="$CASE_DIR/prefix"
    export TMPDIR="$CASE_DIR/tmp"
    export FAKE_OFFICIAL="$FAKE_OFFICIAL_SOURCE"
    export FAKE_ARGS_FILE="$CASE_DIR/official-args"
    export FAKE_OFFICIAL_EXIT=0
    export FAKE_CURL_MODE=copy
    export FAKE_OS=Linux
    export FAKE_ARCH=x86_64
    export FAKE_OS_OPTION=GNU/Linux
    unset ANDROID_ROOT WSL_DISTRO_NAME WSL_INTEROP
}

run_installer() {
    set +e
    OUTPUT=$(bash "$INSTALLER" "$@" 2>&1)
    STATUS=$?
    set -e
}

assert_status() {
    [ "$STATUS" -eq "$1" ] || {
        printf 'Expected status %s, got %s\n%s\n' "$1" "$STATUS" "$OUTPUT" >&2
        exit 1
    }
}

assert_output() {
    [[ "$OUTPUT" == *"$1"* ]] || {
        printf 'Output does not contain: %s\n%s\n' "$1" "$OUTPUT" >&2
        exit 1
    }
}

pass() {
    PASS_COUNT=$((PASS_COUNT + 1))
    printf 'ok %d - %s\n' "$PASS_COUNT" "$1"
}

setup_case
run_installer --yes --version v1.2.3 --no-modify-path
assert_status 0
assert_output 'Linux (x64)'
[ "$(<"$FAKE_ARGS_FILE")" = $'--version\n1.2.3\n--no-modify-path' ] || {
    printf 'Official arguments were not forwarded correctly\n' >&2
    exit 1
}
[ "$("$HOME/.mimocode/bin/mimo")" = 'mimo-test' ] || exit 1
pass 'Linux delegates and filters wrapper arguments'

setup_case
export FAKE_OS=Darwin
export FAKE_OS_OPTION=
export FAKE_ARCH=arm64
run_installer
assert_status 0
assert_output 'macOS (arm64)'
pass 'macOS ARM64 delegates to the official installer'

setup_case
export WSL_DISTRO_NAME=Ubuntu
run_installer
assert_status 0
assert_output 'WSL (x64)'
pass 'WSL is identified as a Linux environment'

setup_case
export FAKE_OS_OPTION=Android
export FAKE_ARCH=aarch64
mkdir -p "$PREFIX/bin" "$HOME/.local/mimocode"
: >"$PREFIX/bin/pkg"
chmod +x "$PREFIX/bin/pkg"
: >"$HOME/.local/mimocode/not-used"
: >"$HOME/.local/mimocode/stale"
run_installer --uninstall
assert_status 0
assert_output 'Termux (Android ARM64)'
[ ! -d "$HOME/.local/mimocode" ] || exit 1
pass 'Android Termux routes to the existing Termux uninstall'

setup_case
export FAKE_OS_OPTION=Android
export FAKE_ARCH=aarch64
run_installer
assert_status 1
assert_output '不是可识别的 Termux 环境'
pass 'Android without Termux fails before delegation'

setup_case
export FAKE_OS=MINGW64_NT-10.0
export FAKE_OS_OPTION=Msys
run_installer
assert_status 1
assert_output 'install.ps1'
pass 'Windows Bash directs users to PowerShell'

setup_case
export FAKE_OS=FreeBSD
export FAKE_OS_OPTION=FreeBSD
run_installer
assert_status 1
assert_output '不支持的操作系统'
pass 'Unknown operating systems are rejected'

setup_case
export FAKE_ARCH=armv7l
run_installer
assert_status 1
assert_output '不支持的 CPU 架构'
[ ! -e "$FAKE_ARGS_FILE" ] || exit 1
pass 'Unsupported architectures fail before download'

setup_case
export FAKE_OFFICIAL_EXIT=37
run_installer
assert_status 37
assert_output '退出码 37'
pass 'Official installer exit status is preserved'

setup_case
export FAKE_CURL_MODE=empty
run_installer
assert_status 1
assert_output '官方安装器内容无效'
pass 'Empty official installer downloads are rejected'

setup_case
mkdir -p "$HOME/.mimocode/bin"
: >"$HOME/.mimocode/bin/mimo"
chmod +x "$HOME/.mimocode/bin/mimo"
: >"$HOME/.mimocode/config.json"
run_installer --uninstall
assert_status 0
[ ! -e "$HOME/.mimocode/bin/mimo" ] || exit 1
[ -f "$HOME/.mimocode/config.json" ] || exit 1
pass 'Native uninstall preserves user configuration'

setup_case
export FAKE_OS_OPTION=Android
export FAKE_ARCH=aarch64
mkdir -p "$PREFIX/bin"
: >"$PREFIX/bin/pkg"
chmod +x "$PREFIX/bin/pkg"
run_installer --version 1.2.3
assert_status 1
assert_output '仅适用于普通 Linux/macOS'
pass 'Official-only options are rejected on Termux'

setup_case
run_installer --version latest
assert_status 1
assert_output '版本号格式无效'
pass 'Invalid versions are rejected'

setup_case
run_installer --uninstall --no-modify-path
assert_status 1
assert_output '不能与安装参数同时使用'
pass 'Uninstall rejects conflicting install options'

printf 'PASS: %d installer tests\n' "$PASS_COUNT"
