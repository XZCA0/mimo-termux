# mimo-termux

在 Termux (Android aarch64) 上一键安装官方 **MiMo Code**，采用官方 musl 版本 + `patchelf` 只改 interpreter 的原生方案，正常路径不需要 proot。

## 一键安装

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.sh)
```

如果 `gh-proxy.com` 不可用，可以换成：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.sh)
```

## pkg 安装（自建源）

添加源（只需一次）：

```bash
echo "deb [trusted=yes] https://xzca0.github.io/mimo-termux stable main" > $PREFIX/etc/apt/sources.list.d/mimo-termux.list
```

然后安装：

```bash
pkg update
pkg install mimo-termux
```

更新：`pkg upgrade mimo-termux`；卸载：`pkg uninstall mimo-termux`。

## npm 安装

需要 Termux 内已安装 Node.js（`pkg install nodejs`）。

```bash
npm install -g https://github.com/XZCA0/mimo-termux/archive/refs/heads/npm.tar.gz
```

安装过程会自动下载官方 musl 版本并生成 `mimo` 命令。卸载：

```bash
npm uninstall -g mimo-termux
rm -rf ~/.local/mimocode /sdcard/.mimo-resolv
```

## 使用

安装完成后，直接在终端输入：

```bash
mimo
```

再次运行安装脚本即可更新到最新版本：

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.sh)
```

卸载：

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.sh) --uninstall
```

非交互安装（跳过存储权限弹窗）：

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/XZCA0/mimo-termux/main/install.sh) --yes
```

## 特性

- 自动检测官方最新版本：官方 CDN → GitHub → npm 自动回退
- 安装包多线路下载：官方 CDN → GitHub 直连 → gh-proxy / ghfast / ghproxy 自动切换
- 自动从 Alpine 获取 `ld-musl-aarch64.so.1`、`libstdc++`、`libgcc_s`
- DNS 修补：私有 musl loader 将 `/etc/resolv.conf` 指向 `/sdcard/.mimo-resolv`
- 生成 `~/.local/bin/mimo` 并链接到 `$PREFIX/bin/mimo`，安装完即可使用
- 支持 `--uninstall`、`--yes`

## 要求

- Termux，ARM64 (aarch64)
- 首次运行需要授予存储权限（DNS 配置放在 `/sdcard/.mimo-resolv`）

## 原理

官方 `mimocode-linux-arm64-musl` 是动态链接 musl 的 Bun 二进制，Android 没有 musl 运行环境：

1. 从 Alpine 安装 musl loader 与 C++ 运行库
2. 把二进制 interpreter 改为私有 loader 副本
3. 在私有 loader 中把 `/etc/resolv.conf` 改写到可写的 `/sdcard/.mimo-resolv`
4. wrapper 通过 `LD_LIBRARY_PATH` 提供运行库并启动

## 官方链接

- MiMo Code: https://mimo.xiaomi.com/coder
- GitHub: https://github.com/XiaomiMiMo/MiMo-Code
- 文档: https://mimo.xiaomi.com/coder/docs

## License

MIT
