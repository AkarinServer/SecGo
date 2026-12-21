# HST-D1 强制横屏

在 Android 10 下拉快捷设置中点「强制横屏」。默认开启，按钮亮起时内置主屏固定在设备的正向横屏，自动旋转按钮暂时不可用。关闭后，系统重新按应用请求和原来的旋转设置决定方向。关闭时桌面仍可能是横屏。只支持竖屏的应用可能居中显示，两侧留空。

首次加载时将按钮放到第三位，已有布局中其他按钮的相对顺序不变。之后可以拖动或移除，移除不会关闭功能。需要找回时，从快捷设置的编辑页添加。

## 合入 ROM

[补丁](hst-d1-android10.patch)适用于 FriendlyELEC 的 Android 10、SecGo HST-D1 基线 `8eb96daca4de3bee89a7c0bd8682ac289aa80ae8`。在独立的 HST-D1 源码树根目录执行，`PATCH` 指向补丁的绝对路径。

```sh
git apply --check "$PATCH"
git apply "$PATCH"
source build/envsetup.sh
lunch rk3399_hst_d1-userdebug
make -j10 SystemUI services
```

发布时同时重建 system 和 product 及配套的预编译文件，沿用当前板级配置，包括已部署的 AP6255 CN/38 修复。上面的命令只编译两个模块。请使用现有 HST-D1 镜像构建和备份校验流程。Kiosk、Supervisor 的 APK 升级不会替换这两个系统组件。

## 实现和排查

- `Settings.Secure.secgo_force_landscape` 按 Android 用户保存。未设置时默认开启，显式 `1` 开启，`0` 关闭。WindowManager 只对 `rk3399_hst_d1` 的默认显示屏应用该策略。SystemUI 与 WindowManager 使用相同的默认值。
- DisplayRotation 复用固定方向策略，返回当前面板的 `mLandscapeRotation`。原有的 `user_rotation`、`accelerometer_rotation` 和厂商旋转属性都不写入。切换用户或状态变更时，重新计算方向和传感器监听状态。
- `DisplayContent.computeImeParent()` 同时校验目标 `AppWindowToken` 的实际 bounds 与显示屏一致且未处于 `sizeCompat` 模式，避免竖屏应用在居中 Letterbox（`Task` 带水平偏移）下将 `mImeWindowsContainers` 挂到偏移容器导致全宽输入法向右偏出屏幕；并在显示配置变更、Task bounds 变更与 `AppWindowToken` bounds 变更时同步刷新 IME 父容器。
- HST-D1 的导航栏在重建和返回自然方向时，保留用户选择的锁定角度。这样可避免把临时横屏或应用请求的竖屏角度写回用户偏好。其他机型沿用原有逻辑。
- `secgo_landscape_tile_added` 记录该用户是否已迁移过快捷面板。`sysui_qs_tiles` 中的按钮名为 `force_landscape`。显示状态以 `dumpsys window displays` 中的 `mForceLandscape` 为准。

## 实机回归

在此目录运行 `python3 check-device.py 设备序列号 on` 或 `python3 check-device.py 设备序列号 off`，检查当前用户的面板、设置和窗口管理状态。脚本只读取信息，需要先在设备上手动切换按钮。测试前确保没有交易进行中。

1. 升级后首次展开面板，确认第三个按钮是「强制横屏」，默认点亮，自动旋转不可用。运行 `on` 检查。
2. 打开声明竖屏的测试 Activity。主屏应保持 1920 × 1080。点灭开关并收起面板，确认该 Activity 可以恢复竖屏。运行 `off` 检查。
3. 保持关闭并重启，确认开关仍为关闭。重新开启，确认显示回到正向横屏。两次检查输出的原始旋转设置应一致。
4. 在桌面上以竖屏锁定为起点，再开启和关闭一次。开启时应横屏，关闭后应恢复竖屏。检查两次输出中的 `user_rotation` 都保留最初的竖屏角度，最后还原测试前的设置。
5. 对已经自定义过的面板，检查其他按钮的相对顺序。可选验证移除后的行为，重启后应仍然移除，最后从编辑页加回。
