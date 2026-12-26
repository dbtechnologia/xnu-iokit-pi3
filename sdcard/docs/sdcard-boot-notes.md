# SD boot path — PureDarwin 2026 BCM2837

The active product boot path is the experimental PureDarwin 2026 image built by `tools/build_puredarwin2026_rpi3_boot.sh`:

`Raspberry Pi firmware → U-Boot ARM64 → EFI xnu-loader (firmware FDT) → XNU Kernel Collection → Darwin root filesystem`.

The current image uses the Pi 3B+ U-Boot profile. Pi 2 Model B v1.2 and Pi 3 Model B still require explicit bootloader/device-tree selection and physical validation.

Old XNU 7195, `bootxnu`, HFS+ recovery-image and `make_realhw_sd_image.sh` procedures are not the active PureDarwin 2026 boot path. Do not use their DTBs, kernel artifacts or image scripts as release inputs.

The storage acceptance path is: firmware/FDT discovery → selected SD controller → block device → partition table → root filesystem → launchd PID 1. Validate that complete chain on each of the three target boards. Keep the SD controller choice and root-device arguments consistent; do not rely on a stale image or an artifact from a prior run.
