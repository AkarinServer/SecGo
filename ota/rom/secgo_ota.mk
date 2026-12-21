# Include this file from device/rockchip/rk3399/rk3399_hst_d1/rk3399_hst_d1.mk
# Place prebuilt fixed-signed SecGoSupervisor.apk alongside Android.bp in:
#   device/rockchip/rk3399/rk3399_hst_d1/prebuilt/SecGoSupervisor/

PRODUCT_PACKAGES += \
    SecGoSupervisor \
    privapp-permissions-com.secgo.supervisor.xml \
    secgo-whitelist.xml

# Boot-time kiosk, eMMC protection & OTA staging init script
SECGO_OTA_DIR := $(call my-dir)
PRODUCT_COPY_FILES += \
    $(SECGO_OTA_DIR)/init.secgo.rc:$(TARGET_COPY_OUT_SYSTEM)/etc/init/init.secgo.rc

# Custom ROM version identifier & HST-D1 kiosk defaults read by Android / Supervisor
PRODUCT_SYSTEM_DEFAULT_PROPERTIES += \
    ro.secgo.rom.version=hst-d1-a10-$(shell date +%Y%m%d) \
    ro.secgo.kiosk.package=com.secgo.kiosk \
    persist.sys.timezone=Asia/Shanghai \
    persist.audio.force.headset=false \
    persist.logd.size=256K \
    ro.lmk.psi_partial_stall_ms=70 \
    ro.lmk.psi_complete_stall_ms=700 \
    ro.lmk.thrashing_limit=100 \
    ro.lmk.swap_free_low_percentage=10 \
    wifi.supplicant_scan_interval=180
