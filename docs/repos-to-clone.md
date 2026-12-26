# Entradas externas fixadas

Este repositório tem um único produto: PureDarwin 2026 ARM64 para Raspberry Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+.

## Fonte do sistema

- Repositório oficial: `https://github.com/PureDarwin/PureDarwin.git`.
- Ref: `main`.
- Commit imutável: `bc192982c6630fb340769a385f0df447b0c4cb60`.
- Release: PureDarwin 2026.12.1 / Darwin 25.5.0 / XNU 12377.121.6.
- Uso: imagem-base BCM2837, kernel, Kernel Collection e userland Darwin. Não é um alvo alternativo; a adaptação das três placas pertence a este repositório.

## Boot e firmware

- U-Boot upstream oficial: release `v2026.10`, commit `5508406582f6f7120dce0c4b3059819a41788db2`, `rpi_arm64_defconfig`, control-DTB BCM2837 compartilhado e FDT real fornecido pelo firmware.
- Firmware oficial Raspberry Pi: commit imutável registrado no script.
- xnu-loader EFI upstream oficial: repositório `PureDarwin/xnu-loader`, commit `19a56ca33705887a1eadf74b2a63bbb2d5c83d4e`, base auditada para os patches BCM2837 de FDT/IRQ. O commit upstream presente no `flake.lock` é verificado separadamente; o build substitui explicitamente essa entrada pela revisão compatível e fixada acima.

Toda dependência deve ser declarada com URL, ref e commit imutável. Nenhuma fonte pode ser atualizada implicitamente durante o build. Nenhum projeto paralelo ou fork de produto deve ser usado como origem do sistema.
