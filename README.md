# 键盘增强 KeyboardEnhance

键盘增强插件，键盘工具栏：原生键盘上方工具栏。
按钮：粘贴 / 全选 / 复制 / 剪切 / 光标左 / 光标右 / 行首 / 行尾 / 收起键盘

目标：iOS 16.2，arm64e，rootless 编译（roothide 设备可用 Patcher 转换）

## 编译

本机 Linux 编不了 iOS tweak，需 macOS + Theos 或 GitHub Actions。

### GitHub Actions（推荐）
1. 把本目录推到 GitHub 仓库
2. Actions 自动跑 `.github/workflows/build.yml`，或手动 Run workflow
3. 下载 artifact 里的 `.deb`

注意：workflow 文件需 kai 手动在网页创建/确认（GitHub App 不能写 workflows）。

### 本地 Theos（Mac）
```bash
export THEOS=~/theos
make package FINALPACKAGE=1
# packages/*.deb
```

Makefile 里 `THEOS_PACKAGE_SCHEME = rootless`。roothide 设备装前可用 Patcher 转换。

## 安装
- 把 deb 传到手机，Sileo / Filza 打开安装，或 `dpkg -i xxx.deb`
- 注销（respring）后打开任意输入框，键盘上方出现工具栏
- 已有 inputAccessoryView 的 App 不会覆盖，避免冲突

## 已知限制（第一版）
- 只 hook UITextField / UITextView，微信等自绘输入框可能不生效，需后续 hook UIKeyboardImpl 直接加 subview
- 剪贴板历史、快捷短语、自定义按钮未做，第二版加
- 未在本机编译验证，首次编译报错把日志发回来改
