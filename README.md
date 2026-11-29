# mimo-termux

自动检测运行环境并安装官方 **MiMo Code**。Termux 使用本项目的 musl 兼容方案；普通 Linux、macOS、WSL 和 Windows 使用官方安装器选择对应产物。

## 支持环境

| 环境 | 架构 | 产物选择 |
| --- | --- | --- |
| Android Termux | aarch64 | 本项目专用 musl + patchelf 适配 |
| Linux | x64、ARM64 | 官方自动检测 glibc/musl、AVX2/baseline |
| macOS | x64、ARM64 | 官方自动检测 Rosetta、AVX2/baseline |
| WSL | x64、ARM64 | 按 WSL 内的 Linux 环境安装 |
| 原生 Windows | x64、ARM64 | 官方 PowerShell 安装器自动检测 AVX2/baseline |

不支持 Android 非 Termux、32 位系统、armv7、BSD 或其他没有官方对应产物的平台。不支持的系统会在下载前明确报错。

## Termux / Linux / macOS / WSL 一键安装

```bash
curl -fsSL https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.sh | bash
```

Termux 如需使用代理源：

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.sh)
```

安装完成后运行：

```bash
mimo
```

再次执行安装命令即可更新。普通 Linux/macOS 如提示找不到命令，请新开终端或将 `~/.mimocode/bin` 加入 PATH。

### 指定版本（普通 Linux/macOS）

```bash
curl -fsSL https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.sh | bash -s -- --version 0.1.18
```

### Termux 非交互安装

跳过存储权限弹窗；未授予权限时 DNS 可能不可用：

```bash
curl -fsSL https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.sh | bash -s -- --yes
```

### Unix 卸载

```bash
curl -fsSL https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.sh | bash -s -- --uninstall
```

普通 Linux/macOS 卸载只删除 `~/.mimocode/bin/mimo`，不会删除用户配置；shell 中手动添加的 PATH 行可按提示清理。

## 原生 Windows 安装

在 Windows PowerShell 中运行：

```powershell
powershell -ExecutionPolicy Bypass -Command "irm https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.ps1 | iex"
```

安装完成后打开新终端并运行 `mimo`。

Windows 卸载：

```powershell
irm https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.ps1 -OutFile "$env:TEMP\mimo-install.ps1"
powershell -ExecutionPolicy Bypass -File "$env:TEMP\mimo-install.ps1" -Uninstall
```

## pkg 安装（仅 Termux aarch64）

`pkg` 与 curl 是两种独立安装方式，选择一种即可。首次使用 pkg 前需要添加一次自建源：

```bash
echo "deb [trusted=yes] https://xzca0.github.io/mimo-termux stable main" > "$PREFIX/etc/apt/sources.list.d/mimo-termux.list"
pkg update
```

之后直接安装、更新和卸载：

```bash
pkg install mimo-termux
pkg upgrade mimo-termux
pkg uninstall mimo-termux
```

APT 包只包含 Termux aarch64 适配，不因 Unix 入口支持其他系统而变为跨平台软件包。

## 安装位置

| 环境 | 二进制位置 |
| --- | --- |
| Termux | `~/.local/mimocode/mimo`，wrapper 为 `~/.local/bin/mimo` |
| Linux / macOS / WSL | `~/.mimocode/bin/mimo` |
| Windows | `%USERPROFILE%\.mimocode\bin\mimo.exe` |

## Termux 专用实现原理

官方 `mimocode-linux-arm64-musl` 是动态链接 musl 的 Bun 二进制，Android 没有对应运行环境：

1. 从 Alpine 获取 musl loader、`libstdc++.so.6` 和 `libgcc_s.so.1`。
2. 用 patchelf 只修改二进制的 interpreter。
3. 在私有 loader 中将 `/etc/resolv.conf` 改写到 `/sdcard/.mimo-resolv`。
4. wrapper 通过 `LD_LIBRARY_PATH` 提供运行库并启动 MiMo Code。
5. 下载失败时按官方 CDN、GitHub 直连和代理线路自动切换。

普通 Linux/macOS/Windows 不进入 Alpine、patchelf 或 DNS shim 流程。

## 开发与验证

```bash
bash -n install.sh
shellcheck install.sh tests/installer_tests.sh
bash tests/installer_tests.sh
```

路由测试使用临时 stub，不等同于 Android、macOS 或 Windows 实机验证。

## 官方链接

- MiMo Code: https://mimo.xiaomi.com/coder
- GitHub: https://github.com/XiaomiMiMo/MiMo-Code
- 文档: https://mimo.xiaomi.com/coder/docs

## License

MIT
