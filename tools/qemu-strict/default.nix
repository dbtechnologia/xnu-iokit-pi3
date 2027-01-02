# QEMU for the boot tests, with the two checks of memory types that the
# Cortex-A53 makes and stock QEMU leaves out: DC ZVA on Device memory, and
# exclusive accesses outside write-back memory. The Pi 3B+ stopped at the first
# one while the emulator went on (docs/implementation-audit.md, 9.12).
#
# It also corrects the USB controller model: a channel the driver had halted kept
# sending, and an address without a device got silence instead of an error
# (docs/qemu-boot-evidence.md, defect 31).
#
#   nix build -f tools/qemu-strict -o qemu-strict
{ pkgs ? import (fetchTarball {
    url = "https://github.com/NixOS/nixpkgs/archive/505a3d0ea1cff0c36bfe65abd7497257969d9071.tar.gz";
  }) { } }:
(pkgs.qemu.override {
  hostCpuTargets = [ "aarch64-softmmu" ];
  minimal = true;
  usbredirSupport = true; # the Ethernet chips of the tests
  enableBlobs = true;
  pluginsSupport = false;
}).overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [ ./memory-types.patch ./dwc2-channel-halt.patch ./usb-split.patch ];
  # the network behind them
  buildInputs = old.buildInputs ++ [ pkgs.libslirp ];
  configureFlags = old.configureFlags ++ [ "--enable-slirp" ];
  doCheck = false;
})
