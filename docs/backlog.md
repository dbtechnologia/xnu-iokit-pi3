# Pendências ativas — Raspberry Pi BCM2837

Somente pendências que afetam o PureDarwin 2026 nos modelos Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+ pertencem a este backlog.

- [ ] Corrigir e validar aplicação dos patches XNU/IOKit na árvore XNU 12377.
- [ ] Fechar registro, dispatch, desregistro e rollback de interrupções CPUIC.
- [ ] Auditar QA7, ARMCTRL, timer/FIQ, IPI, SMP e afinidade CPU.
- [ ] Confirmar que a página 0 reservada pelo U-Boot para o spin table é excluída pelo `FindXnuWindow` do xnu-loader e não entra em `physBase/memSize` do XNU.
- [ ] Auditar FDT, demais reservas de memória, mapa EFI, spin table e endereços MMIO.
- [ ] Corrigir tradução bus-to-physical e parsing de propriedades `reg`.
- [ ] Integrar platform expert, personalities e drivers no Kernel Collection real.
- [ ] Ligar `BCM2837RegisterBuiltinPersonalities` a um ponto de entrada executado uma única vez e condicionado ao FDT BCM2837; confirmar correspondência entre os nomes normalizados pelo loader e os `IONameMatch`.
- [ ] Registrar cada driver necessário em CMake/Info.plist e incluí-lo no Kernel Collection consumido pela imagem; arquivo-fonte isolado ou personalidade não chamada não conta como integração.
- [ ] Validar SD, filesystem e montagem da raiz.
- [ ] Tratar diferenças de LAN9514/LAN7515-LAN7800, rádios e GPIO/PWM por FDT.
- [ ] Construir imagem limpa e verificar artefatos/checksums.
- [ ] Testar fisicamente Pi 2 v1.2, Pi 3B e Pi 3B+ separadamente.
- [ ] Validar ABI Darwin 25, dyld e launchd na imagem final.
- [ ] Confirmar disponibilidade e ABI de Foundation, Objective-C runtime e AppKit oficiais no userland PureDarwin ARM64; não apresentar GNUstep GUI/libgnustep-gui como Apple AppKit nem incluí-lo no build de produção como substituto. Scripts GNUstep/X11 existentes são experimentais e ficam fora da imagem-base até decisão de integração compatível.

