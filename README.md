# 键盘增强 KeyboardEnhance

键盘工具栏插件：在原生键盘上方加一排工具按钮。
按钮：粘贴 / 全选 / 复制 / 剪切 / 撤销 / 光标左 / 光标右 / 行首 / 行尾 / 收起键盘

目标：iOS 16.2，arm64e，rootless 编译（roothide 设备可用 Patcher 转换）

## 实现方式（0.2.0 重写）

- 不用 `inputAccessoryView`，也不找第一响应者。
- Hook `UIKeyboardImpl`（`setInputDelegate:`）和键盘 layout
  （`UIKeyboardLayoutStar`），把工具栏作为子视图加进键盘视图层级，
  用关联对象防重复；因此在任意 App、任意输入框（含自绘输入框）都能出现。
- 给键盘 layout 增加顶部 padding，让系统把键盘撑高，
  工具栏不遮挡候选栏。
- 文本操作走 `[[UIKeyboardImpl activeInstance] inputDelegate]`，
  即系统当前正在编辑的 `UITextInput` 对象；光标移动用
  `moveCursorLeftShifted:` / `moveCursorRightShifted:` 私有方法。
- 监听 `UITextInputResponderDidChangeNotification` 和键盘显示/尺寸变化
  通知刷新工具栏；密码输入框内自动隐藏。
- 深浅色自适应，按钮带触感反馈，工具栏可横向滑动。

## 编译

本机 Linux 编不了 iOS tweak，需 macOS + Theos 或 GitHub Actions。

### GitHub Actions（推荐）
1. 把本目录推到 GitHub 仓库
2. Actions 自动跑 `.github/workflows/build.yml`，或手动 Run workflow
3. 下载 artifact 里的 `.deb`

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

## 已知限制
- 剪贴板历史、快捷短语、自定义按钮、设置页未做，后续版本加
- 表情键盘等非标准 layout 下工具栏可能不出现
