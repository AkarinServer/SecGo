# SecGo 全自动应用 OTA + 半自动系统 OTA（HST-D1 Android 10）集成指南

HST-D1 下拉快捷设置中的「强制横屏」由 SystemUI 和 WindowManager 共同实现。合入新系统时请保留[横屏补丁和验证步骤](force-landscape/README.md)。

## 1. 架构总览

- **应用层全自动静默 OTA**：`SecGoSupervisor`（`/system/priv-app/SecGoSupervisor`）定期拉取 `ota-manifest.json`（或接收 Manager 局域网直推），完成 SHA-256 + 固定签名校验后，在 Kiosk 购物车为空且无待支付订单的安全窗口内，通过 `PackageInstaller` 静默更新 `com.secgo.kiosk` 与自身；若新版 Kiosk 60 秒内未报健康心跳或连续崩溃 2 次，自动降级回滚至 `last_known_good_kiosk.apk`。
- **双端互相拉起与互相升级**：
  - `Supervisor` 每 15 秒检查 `Kiosk` 心跳，异常退出超宽限期后自动拉起（管理员打开桌面时自动暂停守护 15 分钟）；
  - `Kiosk` 每 15 秒发送业务空闲心跳并反向监测 `Supervisor` 状态，超时或收到 `ACTION_SUPERVISOR_UPGRADE_PREPARE` / `PACKAGE_REPLACED` 时立即唤醒新版 `SupervisorDaemonService`。
  - 跨应用控制通道受 `signature` 级权限 `com.secgo.permission.OTA_CONTROL` 保护，**要求 `Kiosk` 与 `Supervisor` 必须使用同一把固定发布密钥签名**。
- **系统层半自动 OTA**：`Supervisor` 后台下载 `update.zip` 至 `/data/ota_package/secgo_system_update.zip`，完成 SHA-256 与 `RecoverySystem.verifyPackage()` 校验后停留在 `READY_FOR_INSTALL` 状态，**绝不自动重启**；管理员在 Kiosk 设置页（PIN 校验）或 Manager 远程确认后，检查电源与无待支付订单、备份 `kiosk.db`，再调用 `RecoverySystem.installPackage()` 进 Recovery 升级。

---

## 2. 第一步：生成固定应用签名密钥（应用 OTA 必需）

> 原因：Gradle 默认 debug keystore 在每次 CI 运行都会随机重新生成，会导致 Android 报 `INSTALL_FAILED_UPDATE_INCOMPATIBLE` 且无法满足 `signature` 级互控权限。

```bash
keytool -genkeypair -v \
  -keystore secgo-release.jks \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -alias secgo-release
```

1. **本地构建**：在 `Kiosk/android/`、`Manager/android/`、`Supervisor/` 下放置 `key.properties`（已被 `.gitignore` 忽略）：
   ```properties
   storeFile=/abs/path/to/secgo-release.jks
   storePassword=YOUR_STORE_PASSWORD
   keyAlias=secgo-release
   keyPassword=YOUR_KEY_PASSWORD
   ```
2. **GitHub Actions CI**：在仓库 `Settings -> Secrets and variables -> Actions` 配置：
   - `SECGO_KEYSTORE_BASE64`：`base64 -i secgo-release.jks | tr -d '\n'`
   - `SECGO_KEYSTORE_PASSWORD`
   - `SECGO_KEY_ALIAS`
   - `SECGO_KEY_PASSWORD`

---

## 3. 第二步：把 `SecGoSupervisor` 集成进 HST-D1 Android 10 ROM

在 Bazzite 编译机的 `~/aosp10-rk3399/rk3399-android-10/` 源码树中：

1. 将固定签名编出的 `SecGo-Supervisor-*.apk` 复制并重命名为：
   `device/rockchip/rk3399/rk3399_hst_d1/prebuilt/SecGoSupervisor/SecGoSupervisor.apk`
2. 复制本目录中的文件到同一目录：
   - `Android.bp`
   - `privapp-permissions-com.secgo.supervisor.xml`（含 `INSTALL_PACKAGES`、`DELETE_PACKAGES`、`REBOOT`、`RECOVERY`、`ACCESS_CACHE_FILESYSTEM`、`WRITE_SECURE_SETTINGS`）
   - `secgo-whitelist.xml`（`/system/etc/sysconfig/secgo-whitelist.xml`，将 Kiosk、Supervisor、微信、支付宝加入 Android 10 Doze 省电白名单，杜绝后台收款通知延迟或漏单）
   - `secgo_ota.mk`
   - `init.secgo.rc`（开机初始化 `/data/ota_package`、8 GB eMMC 写入节流、4 GB RAM/ZRAM 平衡与 RK3399 24×7 温控调度参数）
3. 在 `device/rockchip/rk3399/rk3399_hst_d1/rk3399_hst_d1.mk` 末尾追加：
   ```makefile
   $(call inherit-product, device/rockchip/rk3399/rk3399_hst_d1/prebuilt/SecGoSupervisor/secgo_ota.mk)
   ```
   > **ROM 级深度融合能力**：合入后 `SecGoSupervisor` 以 `/system/priv-app/SecGoSupervisor` 运行，开机或重装 `Kiosk` 后自动通过 `WRITE_SECURE_SETTINGS` 恢复 `SecgoNotificationListenerService` 通知监听授权、`stay_on_while_plugged_in=3`、`wifi_sleep_policy=2` 与 `show_ime_with_hard_keyboard=1`，并在每日凌晨空闲时段自动触发滚动 7 天 `kiosk.db` 冷备（以及可选的空闲自动重启）。

---

## 6. HST-D1（RK3399 Android 10）系统级优化清单

1. **微信 / 支付宝 / SecGo Doze 省电白名单**：由 `secgo-whitelist.xml` 在 ROM 层内置；已交付实机可直接运行零清盘脚本：
   ```bash
   bash ota/rom/hst-d1-apply-runtime.sh <ADB_SERIAL>
   ```
2. **8 GB eMMC 寿命与空间保护**：`init.secgo.rc` 限制 `persist.logd.size=256K` 与 `tombstoned.max_tombstone_count=10`；在 AOSP 产品 makefile 中可按需移除收银机无需使用的系统应用（如 `Calendar`、`Email`、`Gallery2`、`Music`、`QuickSearchBox`、`LiveWallpapersPicker`）释放 `/system` 体积。
3. **Kiosk 专属启动器（开机直入收银台，无桌面闪屏）**：`Kiosk` 已声明 `CATEGORY_HOME` 与 `CATEGORY_DEFAULT`，且“回到桌面”逻辑会自动排除自身并安全切到 `com.android.launcher3`，可在系统默认主屏幕中直接将 `SecGo Kiosk` 设为默认桌面。
4. **RK3399 内存与温控**：4 GB RAM + ZRAM（约 1.9 GB）搭配 `vm.swappiness=60` 及 `init.secgo.rc` 中的 A53/A72 `interactive` 温控负载阈值，保证 Kiosk + 微信 + 支付宝 24×7 稳定常驻。
5. **硬件看门狗与插电自启（Kernel / U-Boot 核对项）**：在内核与 U-Boot 编译时确认开启 `CONFIG_DW_WATCHDOG`（RK3399 硬件看门狗）及 RK808 PMIC 来电自动开机配置，确保门店断电恢复后无人值守自启。
4. **验证 `/data/ota_package` 与权限**：
   - 确认系统启动脚本（`init.rc`）存在 `/data/ota_package`（通常 AOSP 默认创建，属主 `system:cache`，权限 `0770`）；
   - 如需让非 `system` UID 的 `priv-app` 写入 `/data/ota_package`，在 `device/rockchip/rk3399/rk3399_hst_d1/init.rk3399_hst_d1.rc` 或 SELinux policy 中授予写权限，或由 `SecGoSupervisor` 放回 `filesDir/ota/`（注意 Recovery 需能经 `uncrypt` 读取 `/data/ota_package`）。
5. **刷机前必做（来自 `hst-d1-audit-20261214` 审查记录）**：
   - 修复 Recovery 的 `fstab`，补齐动态分区 `super`（`system`/`vendor`/`product`/`odm`）映射；
   - 替换默认 `testkey`，使用私有 `releasekey` 签名构建 `target-files` 与 `otacerts.zip`；
   - 确认 `misc.img` 已移除 `--wipe_all`。

---

## 4. 第三步：生成系统差分 OTA 包并合并到 `ota-manifest.json`

在 AOSP 编译机生成差分（或整包）系统 OTA：

```bash
# 全量系统 OTA 包
./build/tools/releasetools/ota_from_target_files \
  -k ~/secgo-rom-keys/releasekey \
  out/dist/rk3399_hst_d1-target_files-NEW.zip \
  hst-d1-system-ota-full.zip

# 推荐：差分系统 OTA 包（体积小、刷写快）
./build/tools/releasetools/ota_from_target_files \
  -k ~/secgo-rom-keys/releasekey \
  -i out/dist/rk3399_hst_d1-target_files-OLD.zip \
  out/dist/rk3399_hst_d1-target_files-NEW.zip \
  hst-d1-system-ota-incremental.zip
```

将系统包合并写入现有的 `ota-manifest.json`：

```bash
python3 ota/scripts/generate_manifest.py \
  --base artifacts/ota-manifest.json \
  --output artifacts/ota-manifest.json \
  --system-zip hst-d1-system-ota-incremental.zip \
  --system-rom-version hst-d1-a10-20261216 \
  --system-incremental 2026121601 \
  --system-device rk3399_hst_d1 \
  --system-url https://your-ota-host/hst-d1-system-ota-incremental.zip \
  --system-notes "合入 GT9271 触控、ES8316 扬声器与 NTC 休眠充电保护修复"
```

---

## 5. 局域网直推接口（供 Manager 或脚本使用）

Kiosk 在设置页开启内嵌 HTTP 服务（默认端口 `8081`，Header `Authorization: Bearer <PIN>`）后提供：

- `GET  /ota/status`：查询双端版本、守护状态、权限状态、应用 OTA 与系统 OTA 状态
- `POST /ota/check`：立即触发远端 manifest 检查
- `POST /ota/config`：远程更新 `manifestUrl`、`mirrorPrefix`、自动更新与守护开关
- `POST /ota/push?target=kiosk|supervisor|system&immediate=true`：流式上传本地 `.apk` 或系统 `.zip`（支持 `X-Sha256`、`X-Rom-Version`、`X-Release-Notes`）
- `POST /ota/system/confirm`：显式确认重启进入 Recovery 安装已验证的系统 OTA 包
- `POST /ota/system/cancel`：删除已暂存的系统 OTA 包
