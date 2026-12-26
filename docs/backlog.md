# Pendências ativas — Raspberry Pi BCM2837

Somente pendências que afetam o PureDarwin 2026 nos modelos Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+ pertencem a este backlog.

- [ ] Corrigir e validar aplicação dos patches XNU/IOKit na árvore XNU 12377.
- [ ] Fechar registro, dispatch, desregistro e rollback de interrupções CPUIC.
- [ ] Auditar QA7, ARMCTRL, timer/FIQ, IPI, SMP e afinidade CPU.
- [ ] Confirmar que a página 0 reservada pelo U-Boot para o spin table é excluída pelo `FindXnuWindow` do xnu-loader e não entra em `physBase/memSize` do XNU.
- [ ] Auditar FDT, demais reservas de memória, mapa EFI, spin table e endereços MMIO.
- [ ] Corrigir tradução bus-to-physical e parsing de propriedades `reg`.
- [ ] Confirmar no build real que o único platform expert ativo é o upstream `PDArmPlatformExpert`, com match exclusivo para Pi 2 v1.2, Pi 3B e Pi 3B+.
- [ ] Confirmar que `BCM2837ArmIO`, QA7 LocalIntc, ARMCTRL e SDHCI são compilados, registrados via CMake/Info.plist e incluídos no Kernel Collection consumido pela imagem.
- [ ] Integrar individualmente os drivers BCM2837 restantes necessários (USB, DMA, Ethernet, Wi-Fi/Bluetooth, GPIO/PWM e V3D) com dependências e personalities verificadas; não usar registry runtime paralelo ao pipeline oficial de kexts.
- [ ] Validar o caminho completo de armazenamento: FDT → arm-io → SDHCI → IOBlockStorageDevice → IOStorageFamily → partição → filesystem → montagem da raiz.
- [ ] Validar SD, filesystem e montagem da raiz.
- [ ] Tratar diferenças de LAN9514/LAN7515-LAN7800, rádios e GPIO/PWM por FDT.
- [ ] Construir imagem limpa e verificar artefatos/checksums.
- [ ] Testar fisicamente Pi 2 v1.2, Pi 3B e Pi 3B+ separadamente.
- [ ] Validar ABI Darwin 25, dyld e launchd na imagem final.
- [ ] Fechar a integração AppKit no alvo BCM2837: o upstream PureDarwin pinado contém `src/Frameworks/AppKit`, `nix/pkgs/apple/appkit.nix` e stubs de ABI ARM64, mas a imagem Pi atual não instala o framework. A única derivação AppKit ARM64 encontrada em `nix/arm64.nix` é `appkitMsmArm64Build`, acoplada ao QuartzCore/Mesa MSM; não reutilizar sem separar dependências específicas de SoC. Criar uma derivação ARM64 adequada ao BCM2837, integrar as dependências reais (CoreGraphics, CoreText, QuartzCore, WindowServer, ApplicationServices, CoreServices/Carbon e OpenGL conforme o backend), instalar AppKit no rootfs e validar ABI/launch e desenho sobre o framebuffer GOP.

