# Entradas externas fixadas

Este projeto tem um único alvo de produto: PureDarwin 2026 para Raspberry Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+.

As fontes externas do caminho de imagem são:
- PureDarwin/Darwin 25: fonte fixada por branch e commit, usada somente para gerar o kernel base, userland e imagem.
- U-Boot upstream oficial: release `v2026.10`, commit `5508406582f6f7120dce0c4b3059819a41788db2`, com `rpi_arm64_defconfig` e FDT fornecido pelo firmware.
- Firmware oficial Raspberry Pi: commit imutável registrado no script.
- xnu-loader EFI: commit imutável registrado no script e no `flake.lock`.

Cada dependência deve ser declarada no script/manifest com URL, ref e commit imutável. Nenhuma fonte pode ser atualizada implicitamente durante o build.
