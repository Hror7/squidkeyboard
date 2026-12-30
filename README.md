# 键盘增强 KeyboardEnhance

键盘工具栏插件：在原生键盘上方加一排可自定义工具按钮。

目标：iOS 16.2，arm64e，rootless 编译（roothide 设备可用 Patcher 转换）

## 功能（0.3.0）

- 设置页（设置 → 键盘增强）：总开关、密码框停用、触感/音效/动画、
  面板高度/边距、按钮数量/圆角/字号/间距、深浅色（十六进制）、测试输入框
- 按钮模型：每个按钮可配点按 / 上下左右滑动 / 长按子菜单，
  设置页「按钮与动作」可增删、排序、编辑，保存立即生效（Darwin 通知热刷新）
- 动作：粘贴/全选粘贴、复制/剪切（含全部）、全选/选词/选行/选句/选段、
  撤销/重做、清空/恢复、选区扩大缩小、光标四向、行首行尾/文首文尾、
  插入模板（{{CURSOR}} {{SELECTION}} {{PASTEBOARD}}）、回车、发送、
  收键盘、地球键、听写、简繁转换、加粗/斜体/下划线（Markdown）、
  计算器（选中算式）、剪贴板历史、JS 脚本
- JS 脚本：设置页可编辑，`function main(str){ return ...; }`
  （支持 async），处理选中文字，没选中处理全文
- AI：ChatGPT 兼容接口，设置页填服务器/模型/Key/提示词；
  翻译有 Key 走 AI，没 Key 走免费翻译接口

## 挂载方式（0.3.0 重做，修复 0.2.0 顶部重复条 + 挡键盘）

- 工具栏是全局单例，只作为 `UIKeyboardLayoutStar`（键盘 layout 本身）
  的子视图添加；从不搜索窗口、从不挂到 `UIInputSetHostView` 等其他视图，
  因此不会出现在屏幕顶部，也不会出现两条。
- 通过 `deviceSpecificPaddingForInterfaceOrientation:inputMode:` 给键盘
  增加 panelHeight 顶部 padding 让系统把键盘撑高，并在 `layoutSubviews`
  里把键盘自身内容下移 panelHeight，工具栏占新增空间，
  不遮候选栏和第一行按键。
- 文本操作走 `[[UIKeyboardImpl activeInstance] inputDelegate]`，
  光标移动用 `moveCursorLeftShifted:` / `moveCursorRightShifted:`。
- 配置存 `com.kai.keyboardenhance` 偏好域，Darwin 通知
  `com.kai.keyboardenhance/prefs` 热刷新；密码框内可自动隐藏。

## 编译

本机 Linux 编不了 iOS tweak，需 macOS + Theos 或 GitHub Actions
（`.github/workflows/build.yml`，push 自动编译，artifact 里是 deb）。

Makefile 里 `THEOS_PACKAGE_SCHEME = rootless`。roothide 设备装前可用
Patcher 转换。

## 安装

- 把 deb 传到手机，Sileo / Filza 打开安装，或 `dpkg -i xxx.deb`
- 注销（respring）后打开任意输入框，键盘上方出现工具栏
- 设置 → 键盘增强 里改按钮、布局、AI、脚本，改完立即生效

## 已知限制

- 地球键/听写走私有 selector，个别系统版本可能无效（会提示）
- 简繁转换是常用字表，非常用字不转换
- 表情键盘等非标准 layout 下工具栏可能不出现
