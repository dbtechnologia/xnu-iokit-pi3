<!-- cabecalho -->
<p align="center">
  <a href="../README.md"><picture><source media="(max-width: 600px)" srcset="../assets/docs/banner-small.png"><img src="../assets/docs/banner.png" width="100%" alt="Hexley e as sete listras do PureDarwin 2026 para Raspberry Pi 2, 3 e 3B+"></picture></a>
</p>
<p align="center">
  <a href="../README.md"><kbd>Início</kbd></a>
  <a href="catalog.md"><kbd>Catálogo</kbd></a>
  <a href="implementation-audit.md"><kbd>Auditoria</kbd></a>
  <kbd><b>Placas</b></kbd>
  <a href="kernel-functions.md"><kbd>Kernel</kbd></a>
  <a href="qemu-boot-evidence.md"><kbd>Testes</kbd></a>
  <a href="../architecture.md"><kbd>Arquitetura</kbd></a>
  <a href="backlog.md"><kbd>Pendências</kbd></a>
</p>
<!-- /cabecalho -->

# Compatibilidade de placas Raspberry Pi

## Escopo oficial

O produto cobre somente Raspberry Pi 2 Model B ARM64 (v1.2/v1.3), Pi 3 Model B e Pi 3 Model B+. Há duas arquiteturas de CPU no histórico do Pi 2 Model B; o produto precisa manter imagens separadas quando necessário:

| Placa | SoC | Estado do alvo |
|---|---|---|
| Raspberry Pi 2 Model B v1.1 | BCM2836 / Cortex-A7 / ARMv7 | Exige kernel/toolchain/loader 32-bit dedicado; não coberto pelo ARM64 atual |
| Raspberry Pi 2 Model B v1.2 | BCM2837A1 / Cortex-A53 / ARM64 | Alvo obrigatório; boot e periféricos ainda precisam de validação específica |
| Raspberry Pi 2 Model B v1.3 | BCM2837B0 / Cortex-A53 / ARM64 | Alvo obrigatório; compartilha o DTB Pi 2B e exige teste específico de clock/thermal |
| Raspberry Pi 3 Model B | BCM2837 ou BCM2837B0 / Cortex-A53 | Alvo obrigatório; diferenças de lote, rádio e GPIO devem ser detectadas |
| Raspberry Pi 3 Model B+ | BCM2837B0 / Cortex-A53 | Alvo obrigatório; imagem experimental atual usa esta configuração |

**Não presumir compatibilidade entre placas apenas porque compartilham o SoC.** O kernel e os drivers podem ser compartilhados quando o hardware e o contrato forem iguais; diferenças reais devem vir do FDT e da revisão da placa.

## Diferenças que precisam ser tratadas

- **Pi 2 v1.2/v1.3:** não possui Wi-Fi/Bluetooth onboard; usa LAN9514; o canal PWM1 do conector de áudio usa GPIO45, ao contrário do GPIO41 usado nas Pi 3.
- **Pi 3 Model B:** LAN9514 e rádio CYW43438/BCM43430.
- **Pi 3 Model B+:** LAN7515/LAN7800 e rádio CYW43455/BCM4345C0; requer seleção correta de firmware e tratamento das diferenças de clock/GPIO.
- **Todas:** BCM2837/BCM2837B0, quatro Cortex-A53, controladores locais QA7 e ARMCTRL; validar FDT, interrupções, timer, SMP, DMA, SD e USB por placa.

## Critérios de aceitação por placa

1. Firmware carrega o DTB correspondente (Pi 2B, Pi 3B ou Pi 3B+) e entrega o FDT da própria placa.
2. EFI loader preserva FDT e mapa de memória.
3. XNU inicia UART, timer, interrupções e os quatro núcleos.
4. SD monta a raiz sem depender de um periférico opcional.
5. USB e Ethernet correspondem ao chip efetivamente presente.
6. Wi-Fi/Bluetooth são opcionais e só iniciam quando o FDT e o hardware os oferecem.
7. Áudio usa GPIO/PWM correto para a revisão da placa.
8. O boot completo e os periféricos principais são testados fisicamente em cada uma das três placas.

Até que cada etapa seja comprovada, o status daquela placa ou periférico permanece **não validado**. O suporte a Pi 2 v1.1 exige build ARMv7 separado; não é fornecido pelo kernel ARM64.

## Estado de integração (não confundir alvo com suporte validado)

A imagem inicializa até o shell root em QEMU `raspi3b`, com os três DTBs de firmware; veja [<kbd>evidência de boot em QEMU</kbd>](qemu-boot-evidence.md). O **Pi 3B+ físico chegou ao prompt de root em 28-12-2026**, com console HDMI, raiz no SDHOST, quatro CPUs, teclado e mouse USB. Em 29-12-2026, com a imagem `464be10`, ele chegou ao **login e à área de trabalho**; depois do login o teclado repetia letras e o sistema ia ficando lento, causas e correções na [<kbd>auditoria</kbd>](implementation-audit.md), item 9.16. Pi 2B e Pi 3B seguem sem teste físico.

- **Em execução no QEMU:** QA7/ARMCTRL, quatro CPUs, mailbox, cartão no SDHOST, DWC2/USB com teclado e mouse, console HDMI e serial, reboot, desktop Argon (AppKit, desenhado pela CPU) e as duas Ethernet, LAN7800 e LAN9514, em modelos nossos dos chips, com DHCP e ping.
- **Na imagem, sem prova na placa:** áudio P2 (no QEMU os registradores são simulados) e a correção de USB que mantém teclado e mouse vivos junto com a rede.
- **Na imagem, sem como exercitar no QEMU:** Wi-Fi e Bluetooth do 3B e do 3B+, som pelo HDMI e H.264 pelo chip e a camada de vídeo em tela cheia (VCHIQ), e a troca de quadros e o ponteiro pelo VideoCore. O emulador só mostra que carregam e que a ausência do hardware não atrapalha.
- **Na imagem seguinte:** 3D pelo chip (V3D).

O cartão SD fica no SDHOST (`mmc@7e202000`), como no FDT oficial; o controlador Arasan (`mmcnr@7e300000`) é o do rádio. Ele só entra em modo SDIO quando o DTB tem o nó `wifi`. `wifi=0` e `bt=0` nos boot-args desligam os rádios. O desktop está descrito em [<kbd>framebuffer</kbd>](framebuffer-mapping.md). Consulte [<kbd>auditoria integral</kbd>](implementation-audit.md) para a matriz por camada e [<kbd>funções do kernel</kbd>](kernel-functions.md) para o estado de cada função em cada modelo.

## Device Trees de firmware

A imagem deve conter os três DTBs oficiais pinados no mesmo commit de firmware: `bcm2710-rpi-2-b.dtb`, `bcm2710-rpi-3-b.dtb` e `bcm2710-rpi-3-b-plus.dtb`. O `start.elf` seleciona a árvore de acordo com a revisão/board ID; o U-Boot deve passar esse FDT por `fdt_addr`, não substituir pelo control-DTB compilado.
