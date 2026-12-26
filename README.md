# PureDarwin 2026 para Raspberry Pi 2, 3 e 3B+

Este repositório tem um único produto: **PureDarwin 2026.12.1 / Darwin 25.5.0 / XNU 12377.121.6 para a família Raspberry Pi BCM2837**, limitado a estes modelos:

- Raspberry Pi 2 Model B **v1.2** (BCM2837, ARM64).
- Raspberry Pi 3 Model B (BCM2837, ARM64).
- Raspberry Pi 3 Model B+ (BCM2837B0, ARM64).

O Raspberry Pi 2 Model B v1.0/v1.1 usa BCM2836/ARMv7 de 32 bits e não pertence a este alvo ARM64. Nenhum outro modelo de Raspberry Pi ou plataforma genérica faz parte do produto.

## Build atual

A origem do sistema é o upstream oficial `PureDarwin/PureDarwin`, fixado por commit no script. O repositório `dbtechnologia/xnu-iokit-pi3` contém apenas a integração e o produto Raspberry Pi. O ponto de entrada de imagem atualmente existente é:

```sh
tools/build_puredarwin2026_rpi3_boot.sh
```

Ele produz um artefato experimental usando `rpi_arm64_defconfig` e o control-DTB `bcm2837-rpi-3-b` compartilhado. O U-Boot entrega ao EFI loader o FDT real fornecido pelo firmware; esse FDT, e não o control-DTB, identifica a placa. Isso não substitui a validação física de cada modelo. A validação física em Pi 2 v1.2, Pi 3B e Pi 3B+ continua obrigatória; não deve ser presumida.

O build atual prepara o boot-chain e a imagem-base do PureDarwin. O patch integra o platform expert upstream aos modelos suportados e inclui no bundle IOKit o bus `arm-io`, os controladores de interrupção e o driver SDHCI; a presença efetiva no Kernel Collection e a montagem da raiz ainda dependem do build e da validação. Os demais drivers locais de `iokit/` ainda não estão todos integrados. Portanto, o artefato ainda não é o sistema completo solicitado.

## Regra de integração

Um kernel BCM2837 comum pode atender aos três modelos, mas diferenças de placa precisam ser resolvidas pelo FDT e pelos drivers: rádio ausente no Pi 2 v1.2, LAN9514 versus LAN7515/LAN7800, rádios diferentes no Pi 3B+, e roteamento PWM/GPIO de áudio. Não duplicar código por placa quando o SoC e o contrato do dispositivo forem iguais; usar dados de FDT para as diferenças reais.

## Estado

Consulte [compatibilidade dos modelos](docs/device-support.md), [arquitetura](architecture.md) e [gates de migração](docs/puredarwin-2026-migration.md). CI estático, compilação, geração da imagem e boot físico são resultados distintos. Nenhum deles deve ser declarado concluído sem evidência específica.
