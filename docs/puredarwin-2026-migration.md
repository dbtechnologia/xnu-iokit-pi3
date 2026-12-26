# Migração PureDarwin 2026 — Raspberry Pi BCM2837

## Produto

- PureDarwin: 2026.12.1
- Darwin: 25.5.0
- XNU: 12377.121.6
- Arquitetura: ARM64
- Placas obrigatórias: Raspberry Pi 2 Model B v1.2, Raspberry Pi 3 Model B e Raspberry Pi 3 Model B+.
- SoCs: BCM2837 e BCM2837B0.

Pi 2 Model B v1.0/v1.1 (BCM2836/ARMv7) e qualquer modelo fora dos três acima não fazem parte deste produto.

## Repositório e branch

- Integração: `dbtechnologia/xnu-iokit-pi3`.
- Branch autorizada: `gpt/puredarwin-2026-migration`.
- Preservar `master`; não fazer merge antes de fechar os gates.

A única origem do sistema é o repositório oficial `PureDarwin/PureDarwin`, fixado no commit `bc192982c6630fb340769a385f0df447b0c4cb60`. Ele fornece a base Darwin 25/XNU 12377, a imagem BCM2837 e o userland. Toda adaptação de hardware, boot, FDT, IOKit e configuração para Raspberry Pi permanece neste repositório. Não criar uma segunda distribuição nem manter um fork de produto como origem paralela. As referências ativas de arquitetura e hardware são `architecture.md` e `docs/device-support.md`.

O código BCM2837 compartilhado deve atender aos três modelos por dados FDT. Evitar três forks de driver ou caminhos separados quando o hardware é o mesmo. Manter diferenças explícitas apenas para rádio, Ethernet, áudio/GPIO, memória e bootloader.

## Gates de migração

### A — Fonte e build
- Fixar e verificar todos os commits de origem.
- Gerar configuração XNU ARM64 BCM2837 e compilar kernel/KC RELEASE.
- Garantir que os patches sejam aplicados em ordem e contra os blobs corretos.
- Construir imagem, EFI loader e U-Boot.
- Produzir manifest com revisões, arquitetura, artefatos e checksums.
- Não reutilizar kernel, KC, EFI ou imagem de builds anteriores.

### B — Boot/FDT
- Firmware fornece o FDT correto para cada uma das três placas.
- U-Boot passa o FDT de firmware ao EFI loader; não substituir pelo control FDT.
- U-Boot deve usar o FDT de firmware e reservar a primeira página física para o spin table: `CONFIG_RPI_EFI_NR_SPIN_PAGES=1` no mapa EFI. O FDT BCM2837 reserva `0x0–0x1000`; o xnu-loader usa a lista permitida de tipos EFI em `FindXnuWindow` para excluir `EfiReservedMemoryType` e limitar `physBase/memSize` ao maior intervalo contínuo de RAM. Confirmar que a página 0 fica fora do intervalo gerenciado pelo XNU.
- Preservar os endereços de release SMP e as propriedades de clock.
- Validar UART, SD, endereços de periféricos, aliases e interrupt parents.
- Usar o perfil U-Boot ARM64 compartilhado `rpi_arm64_defconfig`/`bcm2837-rpi-3-b` nas três placas; exigir que o firmware forneça o FDT real de cada modelo e que o EFI loader preserve esse FDT. O control-DTB do U-Boot não identifica nem substitui o FDT da placa.

### C — Kernel e IOKit
- Auditar em conjunto XNU, headers, config MASTER, conf/files, CMakeLists, Info.plist e Kernel Collection.
- Fechar ciclo de vida dos vetores CPUIC: registro, dispatch, sincronização, desregistro e rollback.
- Confirmar QA7 local interrupts, ARMCTRL cascata, timer/FIQ, IPI, afinidade CPU e spin table.
- Confirmar MMIO bus-to-physical translation, DMA e cache maintenance.
- Integrar platform expert e drivers somente quando forem realmente selecionados pelo FDT.
- SD, USB, Ethernet, Wi-Fi/Bluetooth opcionais, áudio, VCHIQ e V3D precisam de contratos e validação por hardware.

### D — Diferenças entre placas
- Pi 2 v1.2: rádio ausente, LAN9514, PWM1/GPIO45.
- Pi 3B: LAN9514, CYW43438/BCM43430, PWM1/GPIO41.
- Pi 3B+: LAN7515/LAN7800, CYW43455/BCM4345C0, diferenças de clock/GPIO.
- Usar detecção de hardware/FDT. Não criar código ou configurações duplicadas sem diferença técnica comprovada.

### E — Userland e raiz
- Verificar ABI Mach/syscall, dyld, libSystem e launchd contra Darwin 25.
- Montar filesystem raiz de forma consistente com o controlador SD escolhido.
- Incluir apenas firmware e serviços necessários ao produto Raspberry Pi.
- Conferir que kernel, KC, loader e userland vieram do mesmo build.

### F — Testes e release
- Separar testes estáticos, compilação, imagem, emulador e hardware.
- Testar boot físico em Pi 2 v1.2, Pi 3B e Pi 3B+ individualmente.
- Testar SD, USB, Ethernet, áudio e rádios presentes em cada placa.
- Não publicar como completo nem declarar suporte de hardware sem evidência específica.

## Estado atual

A automação atual gera uma imagem experimental BCM2837 a partir da origem oficial PureDarwin e usa o perfil de controle U-Boot BCM2837 Pi 3B, passando ao EFI loader o FDT real fornecido pelo firmware de cada placa. O teste estático pode passar sem que o build de imagem tenha terminado. O caminho ainda não comprova boot físico nos três modelos e ainda não integra todos os drivers locais ao Kernel Collection. O sistema completo e o boot físico permanecem pendentes.

A integração IOKit segue o pipeline oficial de kext do PureDarwin: `PDArmPlatformExpert` é o único platform expert e suas personalities em `Info.plist` são limitadas aos três `compatible` suportados. O nó sintético `arm-io` usa `BCM2837ArmIO`; o nó firmware `soc` é `simple-bus` e já tem seus filhos publicados por `PDArmPlatformExpert::publishSocNubs()`, portanto não recebe uma segunda personality de bus. QA7, ARMCTRL e SDHCI são compilados no bundle do platform expert e registrados no mesmo `Info.plist`; a presença deles no Kernel Collection ainda precisa ser confirmada pelo build.
