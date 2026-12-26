# Build BCM2837 — Raspberry Pi 2 v1.2, 3B e 3B+

Este repositório mantém a integração PureDarwin 2026 para três placas ARM64 da família BCM2837: Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+.

## Entrada de build atual

```sh
CROSS_COMPILE=aarch64-linux-gnu- tools/build_puredarwin2026_rpi3_boot.sh
```

O script atual constrói a imagem-base PureDarwin `image-arm64-bcm2837`, adiciona firmware Raspberry Pi e U-Boot ARM64. O control-DTB de U-Boot é `bcm2837-rpi-3-b` (perfil de controle compartilhado); o FDT real fornecido pelo firmware identifica cada placa. Isso não comprova, por si só, boot físico nos três modelos.

A origem do sistema é o upstream oficial `PureDarwin/PureDarwin`, fixado no commit `bc192982c6630fb340769a385f0df447b0c4cb60`. Firmware, U-Boot e xnu-loader também são dependências oficiais fixadas por commit. O único produto é Raspberry Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+; todas as adaptações de hardware pertencem a este repositório.

## Perfil de hardware

| Placa | SoC | Bootloader/DT | Periféricos específicos |
|---|---|---|---|
| Pi 2 Model B v1.2 | BCM2837 | A validar | Sem rádio onboard; LAN9514; áudio PWM1/GPIO45 |
| Pi 3 Model B | BCM2837 | A validar | CYW43438/BCM43430; LAN9514; áudio PWM1/GPIO41 |
| Pi 3 Model B+ | BCM2837B0 | Configuração atual | CYW43455/BCM4345C0; LAN7515/LAN7800 |

Pi 2 v1.0/v1.1 é BCM2836/ARMv7 e não é suportado por este kernel ARM64.

## Regras do boot

- Usar o FDT fornecido pelo firmware da própria placa.
- Passar o FDT de firmware ao `bootefi`; não usar o control FDT do U-Boot como substituto.
- U-Boot v2026.10 passa o FDT de firmware e reserva a primeira página física no mapa EFI com `RPI_EFI_NR_SPIN_PAGES=1`. O FDT BCM2837 marca `0x0–0x1000` como reservado para os stubs de startup; o xnu-loader calcula `g_xnu_window_lo/hi` a partir dos tipos EFI permitidos, exclui `EfiReservedMemoryType` e define `physBase/memSize` dentro desse intervalo. Não depender de o parser FDT interpretar `/memreserve/`.
- Preservar endereços de release SMP e propriedades de clock.
- Não substituir o FDT de firmware por uma árvore estática; os drivers devem consumir os dados reais da placa.
- Não declarar o boot funcional até testar cada uma das três placas fisicamente.

## Limitações atuais

A imagem de bootstrap ainda não é o sistema completo. O build já injeta no bundle `PDArmPlatformExpert` o subconjunto de boot BCM2837 (barramento de plataforma, QA7/ARMCTRL, mailbox e SDHCI). Os demais drivers locais — DWC2/USB, SD/SDIO, Ethernet, Wi-Fi/Bluetooth, PWM/áudio, VCHIQ e V3D — ainda precisam ser integrados ao build/KC e validados. Também faltam a auditoria final de interrupções/IOKit, a confirmação de montagem da raiz e o boot físico em cada placa. Consulte `docs/device-support.md` e `docs/puredarwin-2026-migration.md`.
