# PureDarwin 2026 — Raspberry Pi BCM2837

## Alvo de hardware

Um único sistema ARM64 para três placas:

| Placa | SoC | CPU | Diferenças de placa relevantes |
|---|---|---|---|
| Raspberry Pi 2 Model B v1.2 | BCM2837 | Cortex-A53 | Sem Wi-Fi/Bluetooth integrados; LAN9514; PWM1 de áudio no GPIO45 |
| Raspberry Pi 3 Model B | BCM2837 | Cortex-A53 | LAN9514; CYW43438/BCM43430 para Wi-Fi/Bluetooth; PWM de áudio no GPIO41 |
| Raspberry Pi 3 Model B+ | BCM2837B0 | Cortex-A53 | LAN7515/LAN7800; CYW43455/BCM4345C0; diferenças de clock e GPIO |

Pi 2 Model B v1.0/v1.1 é BCM2836/ARMv7 de 32 bits e não integra este alvo ARM64.

## Caminho de build existente

- Entrada: `tools/build_puredarwin2026_rpi3_boot.sh`.
- Kernel: XNU 12377.121.6, configuração BCM2837 ARM64.
- Imagem Nix de origem: `image-arm64-bcm2837`.
- Origem do sistema: upstream oficial `PureDarwin/PureDarwin`, fixado por commit no script.
- Firmware: firmware oficial Raspberry Pi, fixado por commit.
- Bootloader: U-Boot upstream v2026.10 ARM64; usa o perfil de controle BCM2837 Pi 3B compartilhado, mas o boot exige e passa o FDT real do firmware de cada placa ao EFI loader.
- EFI: xnu-loader ARM64, com FDT de firmware preservado.
- Saída: `build/puredarwin-2026-rpi3-boot/`.

O artefato atual é experimental e usa `rpi_arm64_defconfig` com o control-DTB `bcm2837-rpi-3-b` compartilhado. O firmware deve fornecer o FDT real da Pi 2 v1.2, Pi 3B ou Pi 3B+; a identificação e os drivers devem seguir esse FDT. Cada modelo ainda exige validação física independente. O build atual ainda não incorpora todos os drivers locais `iokit/` ao Kernel Collection XNU 12377; não é o sistema completo.

## Contratos entre camadas

1. **Firmware/boot:** firmware de cada placa, U-Boot, EFI loader, FDT, mapa de memória e Kernel Collection precisam concordar.
2. **XNU:** configuração BCM2837, Cortex-A53, spin table, SMP, timer, QA7 local interrupt, ARMCTRL, DMA e MMIO.
3. **IOKit:** platform expert, personalities e drivers devem corresponder aos nós FDT reais. Cada vetor de interrupção precisa de registro, sincronização, desregistro e rollback simétricos.
4. **Armazenamento:** SDHCI/SD host, bloco, partições, filesystem e montagem da raiz precisam formar um caminho único verificável.
5. **Periféricos:** USB DWC2, hubs, Ethernet, Wi-Fi/Bluetooth opcionais, PWM áudio, VCHIQ e V3D; selecionar pelo hardware detectado, não por suposições de que todas as placas têm os mesmos componentes.
6. **Userland:** ABI Darwin 25, Mach/syscalls, dyld, libSystem, launchd e serviços precisam corresponder ao kernel e à raiz.

## Regras de engenharia

- Reutilizar os contratos genéricos já existentes em XNU/IOKit; adicionar somente o suporte BCM2837 necessário.
- Uma implementação compartilhada para o SoC, com diferenças de placa fornecidas pelo FDT.
- Manter o código de plataforma limitado à família BCM2837/BCM2837B0.
- Fixar fontes externas por commit imutável e verificar origem.
- Conferir API/ABI, inclusão no build, símbolos, matching, ordem de inicialização, interrupções, DMA e interface consumidora.
- Não confundir sucesso de CI com boot físico. Validar separadamente Pi 2 v1.2, Pi 3B e Pi 3B+.
