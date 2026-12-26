# Entradas externas fixadas

Este projeto tem um único alvo de produto: PureDarwin 2026 para Raspberry Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+.

As fontes externas do caminho de imagem são:
- PureDarwin/Darwin 25: fonte fixada por branch e commit, usada somente para gerar o kernel base, userland e imagem.
- U-Boot upstream oficial: release `v2026.10`, commit `5508406582f6f7120dce0c4b3059819a41788db2`, com `rpi_arm64_defconfig` e FDT fornecido pelo firmware.
- Firmware oficial Raspberry Pi: commit imutável registrado no script.
- xnu-loader EFI: commit imutável registrado no script e no `flake.lock`.

Cada dependência é somente uma entrada de build. O produto e todas as adaptações de integração Raspberry Pi permanecem em `dbtechnologia/xnu-iokit-pi3`. Não usar forks de bootloader que carreguem comandos de boot antigos ou específicos de outro fluxo.
