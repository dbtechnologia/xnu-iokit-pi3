<!-- cabecalho -->
<p align="center">
  <a href="../README.md"><picture><source media="(max-width: 600px)" srcset="../assets/docs/banner-small.png"><img src="../assets/docs/banner.png" width="100%" alt="Hexley e as sete listras do PureDarwin 2026 para Raspberry Pi 2, 3 e 3B+"></picture></a>
</p>
<p align="center">
  <a href="../README.md"><kbd>Início</kbd></a>
  <a href="catalog.md"><kbd>Catálogo</kbd></a>
  <a href="implementation-audit.md"><kbd>Auditoria</kbd></a>
  <a href="device-support.md"><kbd>Placas</kbd></a>
  <a href="kernel-functions.md"><kbd>Kernel</kbd></a>
  <kbd><b>Testes</b></kbd>
  <a href="../architecture.md"><kbd>Arquitetura</kbd></a>
  <a href="backlog.md"><kbd>Pendências</kbd></a>
</p>
<!-- /cabecalho -->

# Boot em QEMU: evidência, defeitos corrigidos e limites

Data: 28-12-2026, atualizado em 29-12-2026. PureDarwin `bc192982`, xnu-loader `19a56ca`, U-Boot v2026.10, `raspi3b` do QEMU 10.2.

## O que foi comprovado

`tools/qemu_boot_test.py` inicializa a imagem produzida pelo script de build, com U-Boot, loader EFI, Kernel Collection e raiz reais. Ele entra no shell, confere 4 CPUs e o configd, grava 1 MiB no cartão, reinicia e confere a soma do arquivo. A CI o executa com os três DTBs de firmware (Pi 2B, 3B e 3B+). Com o DTB do 3B+, `--test desktop` usa o ambiente gráfico e `--test lan7800` usa a rede.

| Item | Resultado em QEMU |
|---|---|
| XNU 12377 RELEASE BCM2837, console mini-UART | passa |
| 4 Cortex-A53 via spin table, IPI por mailbox QA7 | passa |
| QA7, ARMCTRL em cascata, timer por FIQ | passa |
| Cartão no SDHOST, GPT, raiz ext4 com journal | passa |
| launchd, getty, login, zsh, notifyd, configd | passa |
| DWC2: hub, teclado HID digitando no console HDMI | passa (teste manual) |
| Console no framebuffer (`gopconsole=1`) | passa (teste manual) |
| Desktop Argon em 1920x1080: login, Dock, Terminal, mouse e teclado USB | passa (`--test desktop`) |
| `en0` pelo LAN7800 emulado: link, DHCP, `ping` de 56, 1400 e 462 bytes | passa (`--test ethernet --ethernet lan7800`) |
| `en0` pelo LAN9514 emulado, com o DTB do Pi 2B | passa (`--test ethernet --ethernet lan9514`) |
| Teclado, mouse e rede juntos no mesmo hub, com o desktop aberto | passa (`--test desktop --ethernet lan7800`) |
| Tela com dois quadros: o compositor troca de quadro em vez de copiar | passa, 3B+ e 3B (`--test desktop`) |
| Video Player pela CPU: abrir pelo Terminal, tocar em janela e em tela cheia sobre a barra de menus e o Dock, barra flutuante, voltar, pausar e fechar | passa, 3B+ e 3B (`--test desktop`) |
| Serviço do decodificador sem o chip: espera dormindo, e o vídeo vai para a CPU | passa (`--test desktop`) |
| Compositor derrubado de propósito: relatório de queda, login de volta e desktop completo | passa (`--test desktop`) |
| Relatório automático lido do cartão, nos três modelos | passa |
| `reboot` e `halt` pelo watchdog do BCM2835 | passa |

## O que isto não prova

- O boot físico está registrado à parte, na seção "Primeiro boot físico". O QEMU recebe U-Boot e DTB na linha de comando: `start.elf`, `config.txt` e a escolha do DTB pelo firmware ficam de fora.
- O `raspi3b` modela uma única placa. Passar o DTB do 3B+ ou do 2B testa a seleção de drivers pelo FDT, não o hardware dessas placas.
- O QEMU não tem LAN9514 nem LAN7800. Os chips do teste são modelos nossos (`tools/pi_ethernet_usbredir.py`). No teste de rede o chip fica sozinho na porta raiz, em alta velocidade; no de desktop, em um hub de velocidade plena do QEMU, junto com teclado e mouse. O driver `lan78xx` do Linux oficial do Raspberry Pi obtém DHCP pelo LAN7800 sem erros, o que valida o modelo, não o chip. O modelo do LAN9514 não passou por essa conferência com o Linux.
- Cache, ordenação de memória, DMA e temporização do cartão são idealizados. Defeitos dessas classes só aparecem na placa.
- A velocidade do desktop no emulador não indica a da placa. Não há aceleração por GPU.
- O QEMU não tem PWM: o driver de áudio inicia com registradores em RAM e nada é ouvido.
- O emulador não tem o VideoCore: H.264 pelo chip, camada de vídeo em tela cheia, ponteiro em plano próprio, Wi-Fi, Bluetooth e som pelo HDMI estão na imagem, mas só a placa os confirma. O V3D (3D) não está na imagem.

## A parada depois de `MCFG: not found in ACPI`

`MCFG` não era a causa. O loader terminava o trabalho, chamava `ExitBootServices` com sucesso e saltava para o XNU. O kernel morria antes de ter console, por isso nada aparecia. Os defeitos 1 e 2 abaixo bastam para explicar a captura do Pi 3B+, pois não dependem do emulador; o boot físico de 28-12-2026 passou desse ponto.

## Defeitos encontrados, na ordem em que apareciam

| # | Sintoma | Causa | Correção |
|---|---|---|---|
| 1 | Kernel mudo após o salto; salto para `0x219cf0` | A Kernel Collection era ligada fora de `ARM64_KC_BASE`. `arm_init` não achava o cabeçalho e não aplicava nenhum dos cerca de 86 mil fixups | `-kc-base fffffff006000000`, como as outras placas de 4 KiB |
| 2 | Panic `gDramBase/gDramSize not initialized` | O pmap tratava DRAM em endereço físico 0 como não inicializada | Testar só `gDramSize` |
| 3 | Laço infinito em `IODTMapOneInterrupt` | O patch do loader pulava a herança de `interrupt-parent` | Gravar a propriedade herdada |
| 4 | `com.apple.kpi.bsd not found` | KPIs procurados num diretório vazio | Usar a árvore do XNU, como `kc-arm64.nix` |
| 5 | Panic em `OSMetaClass::postModLoad` | `kc-builder` resolve só símbolos de kexts anteriores; `PDArmPlatformExpert` vinha antes de `IOStorageFamily` | Ordem corrigida e verificada no build |
| 6 | Nenhum periférico com registradores | `DefaultCompare` subtraía `UInt32`; em barramento de uma célula o resultado nunca era negativo | Alargar para 64 bits antes de subtrair |
| 7 | `Volumes found: none` | O cartão está no SDHOST (`mmc@7e202000`), fora do build | `BCM2837SDHost` incluído e dono padrão do cartão |
| 8 | CPUs 1 a 3 paradas | `IOMemoryDescriptor` trata o endereço físico 0 como inválido | Mapear a spin table com `ml_io_map` |
| 9 | Panic aleatório com 4 CPUs | A identificação da placa tomava uma trava bloqueante dentro de interrupção | Guardar a resposta na primeira chamada |
| 10 | Panic ao carregar o kext USB | Herança de `IOUSBHubPolicyMaker`, declarada e não implementada na família fixada | Classe removida; o build recusa superclasse não resolvida |
| 11 | Erro de pipe a cada segundo com teclado parado | NAK de endpoint de interrupção virava erro | Esperar dados, abort ou fechamento, como o xHCI upstream |
| 12 | Panic `pmap_recycle_page` ao usar o shell | Sem `/peripheral-base`, `PDBcm2835IC` escrevia em `0x2000b000` (BCM2835), que aqui é RAM | O loader publica `0x3f000000` |
| 13 | Nada digitável no login | `serial=1` é só saída | `serial=3 gopconsole=1 serial_video_mirror=1` |
| 14 | `reboot` travava | O Pi não tem PSCI | Watchdog do BCM2835, partição 63 para desligar |

Os itens 2 e 6 são defeitos do XNU do PureDarwin que valem ser enviados ao projeto.

## Primeiro boot físico: Pi 3B+, 28-12-2026

Evidência: uma foto do monitor HDMI, enviada pelo responsável pelo projeto. Só o fim do log está visível.

| Observado | Conclusão |
|---|---|
| `Darwin/arm64 (localhost) (console)` e prompt `#` | Firmware, U-Boot, loader, XNU, raiz ext4, launchd e getty funcionam na placa |
| Texto no monitor | Console HDMI funciona |
| `Got boot device = .../sdhci@7E300000/BCM2837SDHCI` | A raiz veio do Arasan, o caminho reserva. O SDHOST não assumiu o cartão; **o motivo ficou acima da área visível** |
| `hub at address 2 has 3 ports`, `enumeration complete, 2 device(s)` | Os dois hubs do LAN7515 enumeram; a função LAN7800 não apareceu |

Defeito 15: cada porta de hub era lida uma única vez, 100 ms depois de energizada. Um dispositivo que conecta mais tarde nunca era visto. Em QEMU, um teclado ligado 0,4 s depois das portas reproduz as mesmas linhas da foto. Agora as portas são relidas por 1 s, ou por até 5 s no hub interno do LAN7515, e o log mostra o estado delas se o LAN7800 não surgir. A correção passou em QEMU; **falta confirmar na placa que essa era a causa.**

Dispositivos USB ligados depois do boot continuam sem ser detectados.

## Segundo e terceiro testes físicos: Pi 3B+, imagem #842

Evidência: vídeos e fotos do monitor HDMI.

| Observado | Conclusão |
|---|---|
| Raiz montada pelo SDHOST | O driver principal do cartão funciona na placa |
| Teclado e mouse USB: um digitando, o outro enumerado | DWC2, hub e HID funcionam |
| Quatro CPUs | SMP funciona |
| LAN7800 (0424:7800) enumera, mas não há `en0` | A correção do defeito 15 estava certa; o driver de rede parava depois (defeito 16) |
| O teclado não produz a barra vertical | Defeito 17; roteiros de teste não devem usar pipes |

## Quarto teste físico: Pi 3B+, imagem `288e3b6`, 29-12-2026

Evidência: três fotos do monitor HDMI, em 1360x768.

| Observado | Conclusão |
|---|---|
| Listras, Hexley e cabeçalho aparecem | Firmware, U-Boot e tela funcionam na placa |
| O log do carregador chega a `DT: empty static TrustCache` | O carregador terminou e saltou para o kernel |
| Em seguida a área do log fica vazia, só com o cursor | O kernel começou, assumiu a tela e parou ao redesenhar o cabeçalho (defeito 29) |
| Cabeçalho com "..." | Os dados só chegavam com o kernel. Agora o U-Boot os preenche |

Wi-Fi, Bluetooth, som e USB desta imagem não chegaram a ser testados na placa.

## Defeitos seguintes, corrigidos para a imagem com desktop

| # | Sintoma | Causa | Correção |
|---|---|---|---|
| 16 | Sem `en0` na placa | `IOUSBDevice::FindNextInterface` era um stub na família USB fixada, e o driver não achava a interface | Implementado no patch USB |
| 17 | Barra vertical não digitável | `PDHIDEventQueue` não traduzia o usage 0x64, a tecla extra dos teclados ISO | O usage 0x64 passa a equivaler ao 0x31; falta confirmar neste teclado |
| 18 | Leituras e escritas bulk com tamanho e prazo errados | A família fixada ignora `reqCount` e os prazos; RX bloqueava 5 s por consulta e o pacote de tamanho zero virava o buffer inteiro | `Read`/`Write` síncronos no controlador, consulta de 4 ms, ZLP real |
| 19 | Panic ao ativar a `en0` | O kext era compilado sem `__PRIVATE_SPI__`. Os slots 2 a 5 da vtable de `IONetworkController` ficavam sem método e `IONetworkInterface::notifyDriver` chamava um deles. **Também ocorreria na placa** | Definição adicionada; o build recusa métodos de rede não resolvidos |
| 20 | Link anunciado como 100 Mb/s por um instante | Uma leitura de PHY que falhava era tratada como zero | A consulta é descartada e repetida |
| 21 | O kernel ignora o cache de bibliotecas: `vnode is not SIP-protected` | O XNU só mapeia um cache com `SF_RESTRICTED`, que o ext4 não trazia | O gerador da imagem grava o atributo |
| 22 | Em seguida, `mapping #4/6 is not code-signed` | O cache tinha um mapeamento de tamanho zero, e `ubc_cs_is_range_codesigned` recusa tamanho zero | O construtor deixa essa região fora; o build confere |
| 23 | Pendrive recolocado aparece sem conteúdo | O driver desistia no primeiro `READ CAPACITY`, recusado por `UNIT ATTENTION`. **Também ocorreria na placa** | `TEST UNIT READY` e `REQUEST SENSE` antes da leitura |
| 24 | `lock-panic` com o emulador sobrecarregado | O limite de 0,5 s para um spinlock vence quando o computador não executa a CPU virtual que o segura | Boot-arg `ml-timeout-lock-panic-scale=4` |
| 25 | O relatório automático não gravava | `df` mostra `root_device` em vez do disco | O número do disco vem do log do kernel. O log é gravado logo no início, antes da coleta mais demorada |
| 26 | Uma linha `triggered unnest` por programa, com o cache ativo | Sem TPRO, o `dyld` de cada programa escreve em dados constantes do cache ao iniciar | O aviso fica desligado no BCM2837. `vm.shared_region_unnest_logging=1` liga |
| 27 | Tela parada depois que o compositor cai | O `argon-session` terminava com sucesso e o `launchd` não o reiniciava | O `argon-session` repassa o erro. O teste de desktop derruba o `neuswc` e exige o login de volta |
| 28 | O compositor cai com `SIGBUS` em `memmove`, ao copiar a imagem para a tela (builds 851 a 853). **Também pode ocorrer na placa** | A memória do vídeo fica acima da extensão que o firmware declara (`0x3C000000`; tela em `0x3C100000`). O XNU a tratava como registrador de dispositivo, em que um acesso desalinhado é uma falha | O loader informa em `dram-size` a SDRAM inteira, até `0x3F000000`. A tela passa a ser memória normal com escrita combinada |
| 29 | Pi 3B+ para com o cabeçalho na tela e só o cursor abaixo dele (`288e3b6`) | `memset` com zeros na tela, mapeada como memória de dispositivo: `DC ZVA` é uma falha na Cortex-A53. O texto do pânico esperava pela trava do console | Tela mapeada com escrita combinada e pânico que não espera pela trava. Os testes passam a usar `tools/qemu-strict`. Detalhes na [<kbd>auditoria, 9.12</kbd>](implementation-audit.md) |
| 30 | Teclado e mouse retirados juntos (Pi 3B emulado, `a9b6e2c`): uma ou as duas retiradas nunca terminavam, e nada mais era reconhecido na USB. Apareceu em 2 de cerca de 65 rodadas | A memória do emulador mostrou a thread de plug and play parada em `controlTransfer`, à espera da trava do canal 0. As leituras do teclado e do mouse já retirados, de 2 s cada, passavam a trava uma para a outra, porque `IOLock` não garante ordem de chegada | `DWC2FairLock`: a trava do canal e a das pontas atendem por ordem de chegada. Um aparelho já retirado não recebe mais leituras (`deviceLeaving`). O teste do desktop faz cinco retiradas seguidas. Com o defeito 31 também corrigido, cada retirada é reconhecida em menos de 1 s no emulador, em vez de 10 a 20 s |
| 31 | Só no emulador: pedidos ao chip de rede recusados ao acaso, e silêncio de 2 s em vez de erro quando o aparelho já foi retirado | O modelo do DWC2 no QEMU continuava atendendo um canal que o driver já tinha desligado, com os registradores da transferência seguinte. E não respondia nada quando o endereço não existia, enquanto a placa desliga o canal com erro de transação | `tools/qemu-strict/dwc2-channel-halt.patch`: desligar o canal cancela o que estava pendente, e um endereço sem aparelho termina com `XACTERR`, como na placa |
| 32 | Leitura de registrador do chip de rede falhava ao acaso (`read of reg ... failed`). Uma vez, a rede do 3B+ emulado não subiu. **Vale também para a placa** | Falha do driver. A interrupção e a thread que espera liam o mesmo aviso de fim em CPUs diferentes, e a mais lenta o registrava de novo depois da transferência terminada. A seguinte começava com esse aviso antigo e era dada como concluída ou recusada antes da hora | `collectHcInt` lê, confirma e registra em um só passo, e `clearHcInt` esvazia os avisos antes de ligar o canal. O teste reprova qualquer leitura recusada |
| 33 | Build 873 (`536fd2b`), 3B+ emulado em um computador de CI mais lento: depois das duas senhas da primeira partida, a área de trabalho não apareceu. A build 874, do mesmo commit, passou. **Vale também para a placa** | No Wayland, quem repete uma tecla apertada é o aplicativo, pelo próprio relógio. Com o compositor ocupado desenhando por mais de 0,5 s, o aviso de tecla solta chega tarde e um toque vira várias letras. As duas senhas ficam diferentes e a tela pede de novo | `rpc_wayland.c`: antes de repetir, o aplicativo pergunta ao compositor (`wl_display_sync`, duas vezes) se a tecla continua apertada. O teste do desktop suspende o compositor por 3 s com uma tecla tocada uma vez e conta as letras: 107 na imagem `536fd2b`, 1 com a correção. O mesmo teste confere que uma tecla segurada continua repetindo |
| 34 | Teste físico da `464be10` no 3B+: teclas repetidas depois do login, pior com mais janelas. **Só na placa**: o hub do emulador era lento como o teclado e não usava *split* | O driver terminava cada leitura do teclado em uma thread. Com a CPU ocupada ela chegava depois do prazo do hub, e o aviso de tecla solta se perdia | As duas metades da leitura são feitas na interrupção. `tools/qemu-strict/usb-split.patch` faz do hub do emulador um hub rápido, com os prazos do USB 2.0, e acusa cada leitura perdida |
| 35 | A mesma placa ficava lenta cerca de um minuto depois de ligada | O firmware baixa a CPU para 600 MHz quando nenhum driver pede velocidade | `BCM2837Clock` (auditoria, 9.16) |
| 36 | Área de trabalho lenta em todos os modelos | libSystem, CoreFoundation, CoreGraphics e outras estavam compiladas sem otimização | Compiladas com `-O2` para esta imagem (auditoria, 9.16) |
| 37 | Encontrado na revisão do kernel: semente de números aleatórios quase igual em toda partida | O U-Boot não tinha driver para o gerador do BCM2837, e o loader usava o contador | `patches/u-boot-bcm2835-rng.patch` (auditoria, 9.17) |

Um console que ninguém lê bloqueia a CPU virtual que escreve nele e, com ela, os comandos do monitor (`device_add`, `screendump`). Isso parecia travamento do sistema. O teste agora lê o console em uma thread própria e copia a tela com `pmemsave`.

No QEMU 8.2 uma leitura de registrador falha de vez em quando com STALL. `hw/usb/hcd-dwc2.c` não cancela o pacote em andamento quando o canal é desabilitado, e a conclusão atrasada cai na transferência seguinte. É uma limitação do emulador.

O defeito 28 só aparece em emulador que confere o alinhamento em memória de dispositivo. O QEMU 10.2 da CI confere; o 8.2.2, usado antes nos testes locais, não. Os testes locais passaram para o 10.2.

## Roteiro do próximo teste físico (Pi 3B+)

1. Gravar `puredarwin-rpi3.img` num cartão SDHC/SDXC (o driver SDHOST não aceita SDSC, até 2 GB).
2. Ligar HDMI, teclado, mouse e cabo de rede **antes** de energizar a placa.
3. Esperar a tela de login. Depois do texto do boot a tela pode ficar preta por um tempo.
4. Escolher uma senha para `User`, digitada duas vezes.
5. Abrir o Terminal e fotografar a saída de `ifconfig en0` e de `ping -c 3 1.1.1.1`.
6. Se parar, a última linha na tela indica a etapa; `cpus=1` no `EFI/BOOT/boot-args.txt` separa problemas de SMP, e `wifi=0` devolve o cartão ao controlador Arasan.

## Como repetir

```sh
nix build -f tools/qemu-strict -o qemu-strict
python3 tools/qemu_boot_test.py --qemu qemu-strict/bin/qemu-system-aarch64 \
  --image build/puredarwin-2026-rpi3-boot/puredarwin-rpi3.img \
  --uboot build/puredarwin-2026-rpi3-boot/u-boot.bin \
  --dtb build/puredarwin-2026-rpi3-boot/dtb/bcm2710-rpi-3-b.dtb
```

Para os outros modos, use `bcm2710-rpi-3-b-plus.dtb` com `--test desktop --screenshots DIR` ou `--test ethernet --ethernet lan7800`.

## Referências usadas

- Fontes fixadas do PureDarwin 2026.12.1: `arm_init.c`, `MakeInc.def.in`, `IODeviceTreeSupport.cpp`, `kc-arm64.nix`, `boards.nix`, `PDBcm2835IC.cpp`, `RavynXHCIUSBBus.cpp`.
- `kc-tools` `05e5ed6a`: ordem de ligação em `kc_builder.c`.
- `IONetworkController.h` e `IOVirtIONet/CMakeLists.txt` (contrato `__PRIVATE_SPI__`), `neuswc`, `argon-session` e o pacote do Tegra X1 (`tx1DesktopArm64Bundle`), que também compõe pela CPU.
- FreeBSD `if_muge.c` e Linux `lan78xx.c`: sequência de inicialização, formato dos pacotes e ZLP do LAN7800.
- QEMU 8.2.2 `hw/usb/hcd-dwc2.c`.
- FreeBSD r362489, [<kbd>reboot do Raspberry Pi pelo watchdog</kbd>](https://lists.freebsd.org/pipermail/svn-src-all/2020-June/199181.html), e NetBSD [<kbd>`bcm2835_pmwdog.c`</kbd>](https://nxr.netbsd.org/xref/src/sys/arch/arm/broadcom/bcm2835_pmwdog.c): registradores PM_RSTC, PM_RSTS e PM_WDOG.
- DTBs oficiais do Raspberry Pi no commit de firmware `9e4cd259`.
