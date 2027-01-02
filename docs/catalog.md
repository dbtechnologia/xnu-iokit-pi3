<!-- cabecalho -->
<p align="center">
  <a href="../README.md"><picture><source media="(max-width: 600px)" srcset="../assets/docs/banner-small.png"><img src="../assets/docs/banner.png" width="100%" alt="Hexley e as sete listras do PureDarwin 2026 para Raspberry Pi 2, 3 e 3B+"></picture></a>
</p>
<p align="center">
  <a href="../README.md"><kbd>Início</kbd></a>
  <kbd><b>Catálogo</b></kbd>
  <a href="implementation-audit.md"><kbd>Auditoria</kbd></a>
  <a href="device-support.md"><kbd>Placas</kbd></a>
  <a href="kernel-functions.md"><kbd>Kernel</kbd></a>
  <a href="qemu-boot-evidence.md"><kbd>Testes</kbd></a>
  <a href="../architecture.md"><kbd>Arquitetura</kbd></a>
  <a href="backlog.md"><kbd>Pendências</kbd></a>
</p>
<!-- /cabecalho -->

# Catálogo do sistema

Ponto de entrada das anotações. Cada parte tem uma etiqueta, usada também na [<kbd>auditoria</kbd>](implementation-audit.md), no [<kbd>issue #5</kbd>](https://github.com/dbtechnologia/PureDarwinXmas2026PI/issues/5) e nos commits. Antes de criar um driver, serviço ou patch, procure a etiqueta aqui: cada função tem um só dono.

- **Problema e solução com fonte:** [<kbd>auditoria</kbd>](implementation-audit.md).
- **Defeitos já resolvidos, numerados:** [<kbd>evidência de boot em QEMU</kbd>](qemu-boot-evidence.md).
- **O que falta, por modelo:** issue #5.
- **O que muda em cada build:** histórico no fim desta página.

## Partes e donos

| Etiqueta | Função | Código | De quem depende | Quem usa | Modelos |
|---|---|---|---|---|---|
| `BOOT` | Firmware, U-Boot, listras, Hexley | `patches/u-boot-boot-screen.patch`, `assets/boot`, script de build | `start.elf`, DTB | `LOADER` | todos |
| `LOADER` | Entrega o DTB da placa e a memória ao XNU | `patches/puredarwin-bcm2837-xnu-loader.patch` | `BOOT` | `KERNEL` | todos |
| `KERNEL` | XNU 12377, cabeçalho de partida, interrupções locais | `patches/puredarwin-bcm2837-xnu-board.patch`, `-xnu-cpuic.patch`, `iokit/BCM2837InterruptController`, `BCM2837LocalIntc` | `LOADER` | todos os drivers | todos |
| `ARMIO` | Nós do DTB, arquivos de firmware, mailbox, DMA | `iokit/BCM2837ArmIO`, `BCM2837Mailbox`, `BCM2837DMA` | `KERNEL` | todos os drivers | todos |
| `SD` | Cartão e raiz | `iokit/BCM2837SDHost` | `ARMIO`, IOStorageFamily | ext4, msdosfs | todos |
| `SDIO` | Barramento do rádio | `iokit/BCM2837SDHCI` | `ARMIO` | `WIFI` | 3B, 3B+ |
| `USB` | Controlador, hubs, conexão com o sistema em uso | `iokit/BCM2837DWC2`, `patches/puredarwin-bcm2837-xnu-usb.patch` | `ARMIO`, IOUSBFamily | teclado, mouse, pendrive, `REDE` | todos |
| `REDE` | Rede por cabo | `iokit/LAN7800Ethernet` (3B+), `iokit/SMSC9514Ethernet` (2B, 3B) | `USB`, IONetworkingFamily | configd | todos |
| `WIFI` | Wi-Fi nos menus | `iokit/BCM43430Wifi`, `patches/puredarwin-bcm2837-xnu-radio.patch` | `SDIO`, IO80211Family | `wifiutil`, menus | 3B, 3B+ |
| `BT` | Bluetooth LE | `iokit/BCM43430Bluetooth`, mesmo patch | `ARMIO` (PL011), PDUSBBluetooth | `pdbluetoothd` | 3B, 3B+ |
| `SOM-P2` | Saída analógica | `iokit/BCM2837PWM`, `BCM2837PWMAudio`, `patches/puredarwin-bcm2837-xnu-audio.patch` | `ARMIO`, IOAudioFamily | `coreaudiod` | todos |
| `SOM-HDMI` | Som pelo monitor | `iokit/BCM2837VCHIQ`, `BCM2837HDMIAudio` | `ARMIO`, IOAudioFamily | `coreaudiod` | todos |
| `DESKTOP` | Compositor, AppKit, Dock, login | PureDarwin, escolhido em `patches/puredarwin-bcm2837-nix-image.patch` | IOGOPFramebuffer | usuário | todos |
| `CACHE` | Cache compartilhado das bibliotecas | `nix/image/shared-cache.sh`, no patch da imagem | dyld | `DESKTOP`, todos os programas | todos |
| `LOG` | Relatório automático na partição FAT | `nix/image/pi-report.sh`, no patch da imagem | `SD`, msdosfs, `pd-dmesg-save` | quem testa | todos |
| `TELA` | Dois quadros trocados pelo chip, ponteiro em plano próprio, desenho direto na tela | `iokit/BCM2837Display`, `patches/puredarwin-bcm2837-video.patch`, `patches/u-boot-video.patch` | `ARMIO` (mailbox), IOGOPFramebuffer | `DESKTOP`, `VIDEO` | todos |
| `VIDEO` | H.264 decodificado pelo chip, tela cheia em camada do chip, codecs pela CPU, aplicativo Video Player | `overlay/video` (`pdmmaldec`, `pdvideotest`, `VideoPlayer`), `iokit/BCM2837VCHIQ` (cliente para programas), `patches/puredarwin-bcm2837-video.patch`; [<kbd>vídeo</kbd>](video-decode.md) | `SOM-HDMI` (VCHIQ), `TELA`, `coreaudiod` | Finder, usuário | todos |
| `RELOGIO` | Velocidade da CPU, temperatura, tensão e tela apagada | `iokit/BCM2837Clock` | `ARMIO` (mailbox) | Settings, `DESKTOP` | todos |
| `HORA` | Última hora conhecida, para placa sem relógio com bateria | `nix/image/pi-clock.sh`, em `patches/puredarwin-kernel-functions.patch` | `SD` | `ntpd`, certificados | todos |
| `ACASO` | Semente dos números aleatórios do kernel | `patches/u-boot-bcm2835-rng.patch` | `BOOT` | `LOADER`, chaves e senhas | todos |
| `DISCOS` | Imagens de disco, volumes de Mac, CDs, aplicativo Disks | `PDDiskImages2`, `hfs`, `apfs`, `cd9660` do PureDarwin, ligados em `patches/puredarwin-kernel-functions.patch` | `SD`, `USB` | `hdiutil`, Disks, instalador | todos |
| `SOM-USB` | Placa de som, fone e câmera USB | `iokit/BCM2837DWC2/BCM2837USBIsoc.cpp`; `PDUSBAudio` e `PDUSBVideo` do PureDarwin | `USB` | `coreaudiod`, CoreMediaIO | todos |
| `BIBLIOTECAS` | Bibliotecas do sistema compiladas para velocidade | `optimizedForPiArm64`, em `patches/puredarwin-kernel-functions.patch` | | todos os programas | todos |
| `CANIVETE` | Tradutor de aplicativos x86_64. Adotado em 28-12-2026 como pacote próprio, para depois desta imagem | PDPolyglot do PureDarwin; [<kbd>avaliação</kbd>](canivete.md) | `KERNEL` | aplicativos só x86_64 | todos |
| `PACOTES` | Gerenciador de programas de terminal. Avaliado, não implementado; em pacote próprio | Receitas Nix e `installer` do PureDarwin; [<kbd>avaliação</kbd>](pacotes.md) | `REDE`, `SD` | quem usa o terminal | todos |
| `DOC` | Cabeçalho comum destas páginas, com Hexley e as telas da imagem | `tools/docs_header.py`, `_layouts/default.html`, `assets/docs` | `TESTE` (capturas) | quem lê | |
| `TESTE` | Partida no emulador e regras do build | `tools/qemu_boot_test.py`, `tools/build_puredarwin2026_rpi3_boot.sh`, CI | | | todos |

`iokit/BCM2837V3D`, `compat/netbt` e `tools/userland_staging` são do XNU 7195 e não entram na imagem. Ficam como registro; não são um segundo caminho. Os testes daquele sistema que já tinham terminado saíram do repositório em 29-12-2026 e continuam no histórico do Git.

## Mapa de testes

Regra: cada recurso entra com o seu teste automático, e o teste seguinte já fica descrito aqui. Teste concluído de versão antiga sai antes da próxima compilação. "Emulador" é `tools/qemu_boot_test.py` na CI; "relatório" é o que a própria placa grava no cartão.

| Etiqueta | Teste automático atual | Próximo teste |
|---|---|---|
| `BOOT` | Emulador rigoroso, em 1360x768: partida com o DTB de cada modelo, dez linhas do cabeçalho preenchidas, mascote presente, log em páginas 1 / 2, 3 / 4 (também em `boot_pages_test.sh`, com o código do kernel); partida reduzida depois de uma que não terminou | Comparar a captura com as listras em tela cheia e as margens |
| `LOADER` | Emulador: banner do XNU, memória e raiz montada; `PARTIDA.TRY` criado na partida e apagado no login | |
| `KERNEL` | Emulador rigoroso: quatro núcleos, terminal e reinício; nenhum acesso que a Cortex-A53 recusa | Relatório: tempo de cada etapa da partida, comparado com a anterior |
| `ARMIO` | Emulador: drivers carregados. CI: DTBs oficiais | |
| `SD` | Emulador: leitura e escrita. CI: divisor de clock (`test_sdhci_divider.sh`) | Relatório: velocidade de leitura do cartão |
| `SDIO`, `WIFI` | Relatório: driver, firmware e número de redes encontradas. CI: as linhas do relatório com rádio simulado (`pi_report_test.sh`) | Relatório: endereço IP e sinal, depois de conectado |
| `BT` | Relatório: driver e número de aparelhos encontrados. CI: idem | Relatório: teclado ou mouse pareado que volta depois de reiniciar |
| `USB` | Emulador: teclado, mouse, pendrive retirado e recolocado | Relatório: aparelhos retirados e recolocados durante o uso |
| `REDE` | Emulador: LAN7800 e LAN9514, DHCP e pacotes de tamanhos diferentes | Relatório: erros de recepção e velocidade do link |
| `SOM-P2` | CI: contas do PWM (`pwm_math_test.c`). Relatório: driver pronto | Tocar um som e conferir o consumo dos buffers |
| `SOM-HDMI` | Relatório: driver pronto | Idem |
| `DESKTOP` | Emulador: login, senha, área de trabalho, Terminal; o compositor é derrubado de propósito e precisa voltar; uma tecla tocada com o compositor suspenso vira uma letra só; todos os programas abrem e ficam abertos, e com eles 78 toques viram 78 letras; 200 linhas copiadas são coladas inteiras; com tudo aberto e ninguém usando, a soma dos programas gasta no máximo meio processador | Colar em campo de senha, na placa |
| `CACHE` | Emulador: tempo até o login e até a área de trabalho, impresso em cada execução | Conferir pelo sistema que o cache foi mapeado e falhar quando o login demorar mais que na versão anterior |
| `LOG` | Emulador: relatório lido do cartão, sem nenhum dado pessoal. CI: `pi_report_test.sh`, com o filtro | |
| `TELA` | CI: contas do driver (`display_math_test.c`). Emulador: os dois quadros são mostrados, sem plano de ponteiro o compositor o desenha. Relatório: trocas de quadro e ponteiro confirmados no chip | Relatório: quadros por segundo ao arrastar uma janela |
| `VIDEO` | CI: motor do Video Player e protocolo do serviço, com uma biblioteca no lugar do chip, e a passagem entre camada e janela (`tools/tests/video/run.sh`); linhas do relatório. Emulador: vídeo aberto pelo Terminal, em janela e em tela cheia, pela CPU. Relatório: três segundos de 720p pelo chip e pela CPU, comparados quadro a quadro e cronometrados, e quantos a camada aceitou | Relatório: 1080p e quadros perdidos com som |
| `RELOGIO` | Emulador: driver carregado e leituras respondendo | Relatório: velocidade, temperatura e avisos de tensão durante o uso |
| `HORA` | Emulador: depois de reiniciar sem rede, a hora não volta atrás | |
| `ACASO` | Emulador: o loader diz que a semente veio do gerador | |
| `DISCOS` | Emulador: criar, abrir, escrever e fechar uma imagem de disco | Pendrive com volume de Mac |
| `SOM-USB` | Emulador rigoroso: uma placa de som USB atrás do hub recebe 1000 períodos de um tom de 1 kHz | Gravação: o emulador não tem microfone USB; conferir na placa |
| `BIBLIOTECAS` | Emulador: tempo até o login e até a área de trabalho | Falhar quando demorar mais que na versão anterior |
| `CANIVETE` | Nenhum na CI. Protótipo conferido à mão | `uname`, `ls` e `sha256` x86_64; depois um teste para cada parte de [<kbd>canivete.md</kbd>](canivete.md) |
| `PACOTES` | Nenhum: avaliado, não implementado | Um teste para cada etapa de [<kbd>pacotes.md</kbd>](pacotes.md) |
| `DOC` | CI: `docs_header.py --check` (menu, imagens e links como botões). Conferido por script local em 11 tamanhos de tela, de 256x144 a 3840x2160, sem nada cortado | Fazer essa conferência de tamanhos na CI |

## O que inicia primeiro

| Etapa | Teclado e mouse | Rede por cabo | Wi-Fi, Bluetooth e som |
|---|---|---|---|
| U-Boot (EFI) | Teclado USB ativo (`usb start`, `stdin=usbkbd`). Mouse não tem uso nessa etapa | Driver presente, sem uso na partida | Não existe driver no U-Boot, e os rádios precisam de firmware lido do cartão |
| Kernel | Assim que o USB é enumerado, antes do launchd | Idem | Drivers sobem com o kernel. O Wi-Fi e o Bluetooth recebem o firmware assim que a raiz é montada, sem esperar o login |
| launchd | | DHCP por `net-hotplug` | Serviço de som, `pdbluetoothd` e reconexão do Wi-Fi |

## Como ler o relatório automático

O sistema grava sozinho na partição FAT do cartão, que abre em qualquer computador. A pasta é `RELATORIO/BOOT0001`, `BOOT0002` e assim por diante, com as cinco últimas partidas.

| Arquivo | Conteúdo |
|---|---|
| `RESUMO.TXT` | Uma linha por parte da placa: OK, PRONTO, FALHOU com o motivo, AUSENTE ou NÃO SE APLICA |
| `KERNEL.TXT` | Log completo do kernel |
| `ANTERIOR.TXT` | Log do kernel da partida anterior, inclusive de uma que travou depois do launchd |
| `SISTEMA.TXT` | Memória, discos, rede, rádio, programas que caíram e logs do desktop e do som |
| `IOREG.TXT`, `PROCESSO.TXT` | Árvore de drivers e programas em execução |

O log do kernel é gravado logo no início da partida. O resumo completo sai assim que a janela de login é desenhada, para não atrasá-la, e de novo depois de 1, 3, 7 e 15 minutos. **Privacidade:** o relatório não guarda nome de rede, endereço IP ou MAC, número de série, nome ou modelo de aparelho ligado, conta de usuário nem nome de volume. O filtro (`hide`, em `pi-report.sh`) passa por todos os arquivos antes de chegarem ao cartão, e `tools/tests/pi_report_test.sh` o confere. As imagens até `464be10` ainda não têm esse filtro: não envie nem publique o relatório delas. `pireport=0` nos boot-args desliga. Uma parada antes do launchd não deixa relatório; nesse caso, vale a foto da tela.

## Histórico de builds

Cada linha compara com a versão anterior. A imagem mais nova fica em cima.

| Versão | O que entrou | O que saiu ou mudou | Emulador | Placa (Pi 3B+) |
|---|---|---|---|---|
| `464be10` ([<kbd>build 878</kbd>](https://github.com/dbtechnologia/PureDarwinXmas2026PI/actions/runs/52485914288)) | Um toque no teclado é uma letra só, mesmo com o compositor ocupado; teste de tecla tocada e de tecla segurada | Repetição de tecla decidida só pelo relógio do aplicativo | todos os testes passam nas builds 877 e 878; um toque com o compositor suspenso: 1 letra, eram 107 | 3B+, 29-12-2026: chegou ao login e à área de trabalho; depois do login o teclado repetia letras e o sistema ia ficando lento |
| `536fd2b` ([<kbd>build 874</kbd>](https://github.com/dbtechnologia/PureDarwinXmas2026PI/actions/runs/52465876705)) | Travas da USB por ordem de chegada; avisos de fim lidos uma única vez; leitura encerrada na hora em aparelho retirado; cinco retiradas seguidas no teste do desktop | Leituras repetidas em aparelho ausente; emulador que enviava por canal USB desligado | passa na build 874; na [<kbd>873</kbd>](https://github.com/dbtechnologia/PureDarwinXmas2026PI/actions/runs/52465870294), do mesmo commit, a área de trabalho não abriu depois da senha (defeito 33); cerca de 45 retiradas seguidas de teclado e mouse no 3B e no 3B+, sem falha | não testada |
| `a9b6e2c` ([<kbd>build 870</kbd>](https://github.com/dbtechnologia/PureDarwinXmas2026PI/actions/runs/52444852256)) | Correção da parada no cabeçalho; hardware mostrado desde o U-Boot; log em páginas 1 / 2, 3 / 4; pânico sempre visível; partida reduzida; emulador rigoroso na CI | Limpeza do cabeçalho com `memset`; rolagem do log durante a partida; mapa EFI repetido | todos os testes passam na CI, os de partida no emulador rigoroso; falha rara ao retirar teclado e mouse juntos (defeito 30, corrigida na versão seguinte) | não testada |
| `288e3b6` ([<kbd>build 859</kbd>](https://github.com/dbtechnologia/PureDarwinXmas2026PI/actions/runs/52425663145)) | Wi-Fi, Bluetooth LE e som HDMI; USB plug and play; cache de bibliotecas no ARM64; relatório automático; tabela de esperas com limites folgados; tela como memória normal; busca de redes e aparelhos no relatório; compositor que volta sozinho | User clients próprios de Wi-Fi e Bluetooth; papéis de parede de 2560x1600; pausa das listras de 1,5 s para 0,5 s; contagem do U-Boot de 1 s para zero; 109 arquivos de testes concluídos do XNU 7195 retirados | três modelos passam em partida, pendrive recolocado e relatório; rede e desktop com cache | parou no cabeçalho, logo no início do kernel (defeito 29) |
| `9abb204` | Tela de partida com listras, Hexley e cabeçalho; som P2; cartão a 50 MHz; drivers com `-O2`; leitura de rede estacionada | Pontes USB duplicadas e o segundo servidor de som | três modelos passam | não testada |
| `8ddecfa` | Desktop Argon; rede LAN7800 | | 3B+ e 3B passam | 1ª partida: tela preta com ponteiro. 2ª: tela de login sem teclado e mouse |
| `76537b3` | Espera por USB que conecta tarde | | passa | console com prompt, teclado e mouse; rede ausente |
| `88ed118` a `70d79f4` | Primeira partida completa, console HDMI, reinício e desligamento | | passa | |
