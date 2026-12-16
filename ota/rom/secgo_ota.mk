# Include this file from device/rockchip/rk3399/rk3399_hst_d1/rk3399_hst_d1.mk
# Place prebuilt fixed-signed SecGoSupervisor.apk alongside Android.bp in:
#   device/rockchip/rk3399/rk3399_hst_d1/prebuilt/SecGoSupervisor/

PRODUCT_PACKAGES += \
    SecGoSupervisor \
    privapp-permissions-com.secgo.supervisor.xml

# Custom ROM version identifier read by Supervisor SystemOtaManager
PRODUCT_SYSTEM_DEFAULT_PROPERTIES += \
    ro.secgo.rom.version=hst-d1-a10-$(shell date +%Y%m%d)
