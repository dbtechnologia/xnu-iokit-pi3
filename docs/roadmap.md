# Plano de trabalho — Raspberry Pi BCM2837

O trabalho ativo é exclusivamente a migração PureDarwin 2026 para Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+. Não usar listas de tarefas herdadas de outros projetos ou de plataformas que não fazem parte deste alvo.

Ordem de execução:

1. **Base de build:** fixar fontes, aplicar patches limpos, gerar configuração XNU e compilar kernel/KC.
2. **Boot:** firmware, U-Boot, FDT, EFI loader, mapa de memória, UART e SD.
3. **Kernel/IOKit:** CPUIC, QA7/ARMCTRL, timer/FIQ, IPI, SMP, MMIO e DMA.
4. **Armazenamento:** SDHCI/SD host, filesystem e montagem da raiz.
5. **Periféricos comuns:** USB/DWC2, hubs, Ethernet e áudio.
6. **Periféricos opcionais/por placa:** CYW43438 no Pi 3B; CYW43455 e BCM4345C0 no Pi 3B+; ausência de rádio no Pi 2 v1.2; LAN9514 versus LAN7515/LAN7800; PWM/GPIO.
7. **Userland:** ABI Darwin 25, dyld, libSystem, launchd e serviços necessários.
8. **Aceitação:** build limpo e boot físico individual em cada um dos três modelos.

Cada etapa deve fechar as correlações entre fonte, header, configuração, build manifest, símbolos, FDT, provider IOKit e consumidor antes de avançar. Não repetir builds integrais para falhas estáticas já conhecidas.
