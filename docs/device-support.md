# Compatibilidade de placas Raspberry Pi

## Escopo oficial

O produto é um PureDarwin ARM64 para somente estas placas BCM2837:

| Placa | SoC | Estado do alvo |
|---|---|---|
| Raspberry Pi 2 Model B v1.2 | BCM2837 / Cortex-A53 | Alvo obrigatório; boot e periféricos ainda precisam de validação específica |
| Raspberry Pi 3 Model B | BCM2837 / Cortex-A53 | Alvo obrigatório; diferenças de rádio e GPIO devem ser detectadas |
| Raspberry Pi 3 Model B+ | BCM2837B0 / Cortex-A53 | Alvo obrigatório; imagem experimental atual usa esta configuração |

**Não presumir compatibilidade entre placas apenas porque compartilham o SoC.** O kernel e os drivers podem ser compartilhados quando o hardware e o contrato forem iguais; diferenças reais devem vir do FDT e da revisão da placa.

## Diferenças que precisam ser tratadas

- **Pi 2 v1.2:** não possui Wi-Fi/Bluetooth onboard; usa LAN9514; o canal PWM1 do conector de áudio usa GPIO45, ao contrário do GPIO41 usado nas Pi 3.
- **Pi 3 Model B:** LAN9514 e rádio CYW43438/BCM43430.
- **Pi 3 Model B+:** LAN7515/LAN7800 e rádio CYW43455/BCM4345C0; requer seleção correta de firmware e tratamento das diferenças de clock/GPIO.
- **Todas:** BCM2837/BCM2837B0, quatro Cortex-A53, controladores locais QA7 e ARMCTRL; validar FDT, interrupções, timer, SMP, DMA, SD e USB por placa.

## Fora do escopo

- Raspberry Pi 2 Model B v1.0/v1.1: BCM2836/ARMv7 de 32 bits, incompatível com o kernel ARM64 deste produto.
- Pi 3 Model A/A+, Zero/Zero 2, Compute Modules, Pi 4, Pi 5 e demais placas: não são alvos deste produto.
- Não manter tarefas de suporte a x86, ACPI, QEMU virt, Allwinner ou outras plataformas.

## Critérios de aceitação por placa

1. Firmware inicia o U-Boot correto e entrega o FDT da própria placa.
2. EFI loader preserva FDT e mapa de memória.
3. XNU inicia UART, timer, interrupções e os quatro núcleos.
4. SD monta a raiz sem depender de um periférico opcional.
5. USB e Ethernet correspondem ao chip efetivamente presente.
6. Wi-Fi/Bluetooth são opcionais e só iniciam quando o FDT e o hardware os oferecem.
7. Áudio usa GPIO/PWM correto para a revisão da placa.
8. O boot completo e os periféricos principais são testados fisicamente em cada uma das três placas.

Até que cada etapa seja comprovada, o status daquela placa ou periférico permanece **não validado**.
