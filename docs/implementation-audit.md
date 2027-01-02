<!-- cabecalho -->
<p align="center">
  <a href="../README.md"><picture><source media="(max-width: 600px)" srcset="../assets/docs/banner-small.png"><img src="../assets/docs/banner.png" width="100%" alt="Hexley e as sete listras do PureDarwin 2026 para Raspberry Pi 2, 3 e 3B+"></picture></a>
</p>
<p align="center">
  <a href="../README.md"><kbd>Início</kbd></a>
  <a href="catalog.md"><kbd>Catálogo</kbd></a>
  <kbd><b>Auditoria</b></kbd>
  <a href="device-support.md"><kbd>Placas</kbd></a>
  <a href="kernel-functions.md"><kbd>Kernel</kbd></a>
  <a href="qemu-boot-evidence.md"><kbd>Testes</kbd></a>
  <a href="../architecture.md"><kbd>Arquitetura</kbd></a>
  <a href="backlog.md"><kbd>Pendências</kbd></a>
</p>
<!-- /cabecalho -->

# Auditoria: Raspberry Pi 2B v1.2, 3B e 3B+

Data: 28-12-2026. Base: PureDarwin `bc192982` (XNU 12377.121.6, Darwin 25.5), U-Boot v2026.10, firmware `9e4cd259`.

As etiquetas e os donos de cada parte estão no [<kbd>catálogo</kbd>](catalog.md). Cada linha traz o problema, a solução e a referência. O estado usa quatro níveis, que não se substituem:

- **Placa**: visto no Pi 3B+ físico.
- **Emulador**: passou em `tools/qemu_boot_test.py`.
- **Compila**: está na imagem, sem teste de execução.
- **Fora**: não está na imagem.

Só o Pi 3B+ foi testado fisicamente. O Pi 2B v1.2 e o Pi 3B têm apenas evidência de emulador, com o DTB de cada um.

## 1. Tela e partida

| Problema | Solução | Referência | Estado |
|---|---|---|---|
| O firmware mostra um quadrado de arco-íris | `disable_splash=1` | [<kbd>config.txt, boot options</kbd>](https://github.com/raspberrypi/documentation/tree/master/documentation/asciidoc/computers/config_txt) | Compila: só a placa executa o `start.elf` |
| O U-Boot mostra o próprio logotipo | Sete listras em tela cheia, depois o Hexley (`patches/u-boot-boot-screen.patch`) | U-Boot `drivers/video/video-uclass.c` | Emulador |
| Vermelho e azul trocados | O framebuffer do VideoCore é pedido em BGR | [<kbd>interface de propriedades do mailbox</kbd>](https://github.com/raspberrypi/firmware/wiki/Mailbox-property-interface) | Emulador |
| Faltava saber o que está rodando | Cabeçalho fixo com dados de `uname -a` e do boot. U-Boot e XNU usam o mesmo desenho; o log rola abaixo dele | XNU `osfmk/console/video_console.c`, U-Boot `vidconsole-uclass.c` | Emulador |
| Texto colado nas bordas | Margem de 32 pixels nos dois consoles; `ws_col` e `ws_row` do terminal acompanham | XNU `bsd/dev/arm/km.c` | Emulador |

O cabeçalho exige 1024x600 e 32 bits por pixel. Abaixo disso o Hexley fica centralizado e o console usa a tela inteira. `pdheader=0` nos boot-args desliga o cabeçalho no XNU.

## 2. Detecção do modelo

Não há imagem por placa nem escolha manual. A cadeia é esta:

1. O `start.elf` lê o código de revisão e carrega o DTB da placa ([<kbd>códigos de revisão</kbd>](https://github.com/raspberrypi/documentation/blob/master/documentation/asciidoc/computers/raspberry-pi/revision-codes.adoc)).
2. O U-Boot repassa esse DTB ao loader por `${fdt_addr}`, sem usar o seu próprio.
3. O `xnu-loader` importa os nós ligados (`status` ausente ou `okay`) para a árvore do XNU.
4. O IOKit escolhe os drivers por `compatible` (barramento do SoC) e por VID/PID (USB).

| Diferença | Pi 2B v1.2 | Pi 3B | Pi 3B+ | Como é resolvida |
|---|---|---|---|---|
| Ethernet | LAN9514, `0424:ec00` | LAN9514, `0424:ec00` | LAN7515, `0424:7800` | Personality USB por VID/PID |
| Segundo canal de áudio | GPIO45 | GPIO41 | GPIO41 | `compatible` da raiz do DTB |
| Rádio | não tem | BCM43430 | BCM43455 | Nós `wifi` e `bluetooth` do DTB, depois o número do chip lido no SDIO e a versão da ROM lida pela UART |

O Pi 2B v1.0 e v1.1 usam BCM2836, de 32 bits, e não podem executar este kernel.

## 3. USB, teclado e mouse

| Problema | Solução | Referência | Estado |
|---|---|---|---|
| **Login aparece e nada responde.** O chip de rede respondia NAK a cada leitura vazia (`BIR` ligado), e o driver desabilitava o canal à força a cada 4 ms. Esse desligamento repetido pode travar o DWC2 inteiro, com teclado e mouse juntos | A leitura de rede fica estacionada em um canal, sem ser cancelada, e o chip devolve um pacote vazio (`BIR` desligado) | [<kbd>U-Boot `af15946aa081`</kbd>](https://src.whiteboxsystems.nl/Whitebox/u-boot/commit/af15946aa081dbcd0bec7d507a2b2db4e6b6cda5) descreve o travamento; Linux `dwc2/hcd.c` deixa o bulk IN no canal | Emulador. **Causa provável, não confirmada na placa** |
| Rajada configurada para o tamanho errado de pacote | `BURST_CAP` calculado pela velocidade do dispositivo | FreeBSD `if_muge.c`, Linux `lan78xx.c` e `smsc95xx.c` | Emulador |
| O LAN9514 usava um caminho próprio, construído por dentro do DWC2 | Virou driver IOKit comum, igual ao LAN7800 | `IOUSBDevice` do PureDarwin | Emulador |
| Duas pontes para o IOUSBFamily no repositório | `BCM2837USBHostController` e `SMSC9514USBTransport`, sem uso, removidos | Contrato síncrono de `IOUSBController` no upstream | Compila |
| Pendrive nunca testado | `IOUSBMassStorageClass` já vem no IOUSBFamily; o teste lê um pendrive inteiro e confere a soma | PureDarwin `IOUSBFamily` | Emulador |

Aparelhos ligados ou retirados depois da partida: seção 9.5.

## 4. Kernel e IOKit

| Problema | Solução | Referência | Estado |
|---|---|---|---|
| **Todos os drivers eram compilados sem otimização.** O CMake dos kexts não define tipo de build e não passava nenhum `-O`; o kernel ao lado usa `-O2` | `-O2 -fno-strict-aliasing -fno-builtin -mno-implicit-float` nos kexts da imagem do Pi | XNU `cmake/MakeInc.def.in`, `CFLAGS_RELEASEARM64` | Emulador |
| O cartão SD ficava em 25 MHz | O driver pede o modo High Speed (CMD6) e passa a 50 MHz. Se uma leitura ou escrita falhar, volta a 25 MHz e tenta de novo | Linux `mmc_sd_switch_hs()` e `bcm2835-sdhost.c` | Emulador, que não simula a velocidade do cartão |
| Uma partida do emulador parou em `Ticket spinlock timeout`: o kernel desiste após 0,125 s de espera por um lock, e o computador do teste pode pausar uma CPU virtual por mais tempo que isso | `slto_us=4000000` e `ml-timeout-lock-panic-scale=4` nos boot-args: 2 s para cada tipo de lock. Um travamento real ainda gera panic | XNU `ml_init_lock_timeout()`, que já faz o mesmo na placa virtual do upstream (`vti`) | Emulador: 3 de 3 partidas com rede. A pausa da CPU é a causa provável, não comprovada |
| Cabeçalho precisava de dados dos drivers | `vc_boot_header_set()`, exportada só para kexts privados. Cartão, USB e rede informam a própria linha | `Private.arm64.exports` | Emulador |
| Tela de panic desenhada por cima do cabeçalho | O panic assume a tela inteira, com margens | `vc_panic_takeover()` | Compila |

Os defeitos 1 a 20, de boot, SMP, cartão e reinício, estão em [<kbd>evidência de boot em QEMU</kbd>](qemu-boot-evidence.md).

## 5. Tela preta antes do login

No primeiro boot físico a tela ficou preta, só com o ponteiro. No segundo apareceu o login.

O ponteiro prova que o compositor já estava ativo e que faltava a janela de login. No emulador esse intervalo existe sempre e é longo. A amostragem do processador nesse período mostrou três custos:

1. O driver do cartão em espera ativa, com cada leitura de registrador passando por código sem otimização. Tratado na seção 4, com `-O2` e 50 MHz.
2. O `dyld` carregando e ligando centenas de bibliotecas a cada programa. Tratado na seção 9.4.
3. O papel de parede de 2560x1600 decodificado e desfocado antes do primeiro desenho (`LWFrosted`, em `loginwindow`). Seção 9.4.

O travamento de USB da seção 3 também atrasaria essa etapa. Não há registro do boot que falhou, portanto não dá para afirmar qual dos dois ocorreu na placa.

## 6. Áudio, vídeo e rádio

| Item | Situação | Solução ou motivo | Referência | Estado |
|---|---|---|---|---|
| Saída P2 | Os drivers PWM e DMA estavam fora da imagem, e o DTB do firmware traz o PWM desligado | Novo kext `BCM2837Audio`, sobre o IOAudioFamily; a cópia do DTB na imagem liga o nó `pwm@7e20c000` | DTS do Raspberry Pi (`pwm0_gpio40`, `pwm1_gpio41`, `pwm1_gpio45`); FreeBSD `bcm2835_audio.c` e `bcm2835_pwm.c` | Emulador, com registradores simulados: **som não foi ouvido** |
| Servidor de som | Havia um segundo `coreaudiod` em `coreaudio/`, fora da imagem | Diretório removido; vale o do PureDarwin | `src/Userspace/Daemons/coreaudiod` | Emulador |
| Primeiro som | O driver do P2 chamava `_disable_preemption`, que o kernel ARM64 não exporta. O gerador do Kernel Collection troca o símbolo ausente por `panic()`: o sistema cairia na primeira nota | Símbolos exportados em `Private.arm64.exports`, como já é no x86. O build agora falha com qualquer símbolo não resolvido que não esteja em uma lista curta | XNU `Libkern.x86_64.exports` | Compila |
| Som pelo HDMI | Faltavam o canal com o firmware e o cliente de áudio | Seção 9.3 | Linux `bcm2835-audio` | Compila: o emulador não tem VideoCore |
| Aceleração gráfica (V3D) | Não entregue | Seções 9.7 e 9.19 | Linux `drm/vc4` | Imagem seguinte |
| Wi-Fi (3B e 3B+) | Driver fora do build e sem ligação com os menus | Seção 9.1 | Linux `brcmfmac` | Compila: o emulador não tem rádio |
| Bluetooth (3B e 3B+) | Driver fora do build e com pilha própria | Seção 9.2 | Linux `btbcm` e `hci_bcm` | Compila: o emulador não tem rádio |

## 7. AppKit e área de trabalho

A área de trabalho é a do PureDarwin: compositor `neuswc`, AppKit, Dock, Finder, Terminal e Ajustes. Este repositório não substitui nenhuma parte dela, como manda o contrato do projeto. O perfil do Pi usa composição pela CPU, o mesmo caminho do pacote Tegra X1 do upstream.

## 8. Resultados desta versão

Tudo nesta seção veio do emulador (`raspi3b` do QEMU) com o DTB de cada placa. Nada aqui foi visto no hardware.

| Teste | 3B+ | 3B | 2B v1.2 |
|---|---|---|---|
| Partida, login no console, gravação que sobrevive ao reinício | passa | passa | passa |
| Pendrive lido por inteiro, retirado, recolocado e lido de novo | passa | passa | passa |
| Relatório automático na partição FAT, com o modelo certo e o log da partida anterior | passa | passa | passa |
| Rede: DHCP e ping | passa (LAN7800) | passa no teste do desktop (LAN9514) | passa (LAN9514) |
| Desktop: login gráfico, mouse, teclado com a rede ativa, servidor de som | passa (LAN7800) | passa (LAN9514) | não rodado |
| Teclado e mouse retirados e recolocados com o desktop aberto | passa | passa | não rodado |
| Wi-Fi, Bluetooth e som HDMI | só a carga do driver, sem hardware | só a carga do driver, sem hardware | rádio não existe; HDMI só a carga |

A CI repete todos os testes da tabela na imagem publicada. O comparativo entre versões está no [<kbd>histórico de builds</kbd>](catalog.md#histórico-de-builds).

Som: o driver da saída P2 iniciou com registradores simulados e o `coreaudiod` ficou ativo. Nenhum som foi ouvido.

## 9. Partes que faltavam e como foram feitas

O emulador não tem rádio nem VideoCore. Em 9.1, 9.2 e 9.3 ele só prova que o driver carrega, que a ausência do hardware não atrapalha a partida e que o restante do sistema continua funcionando. O funcionamento depende da placa.

### 9.1 Wi-Fi: 3B+ e 3B

No 3B este driver já entrou em uma rede WPA2 na placa, com o XNU anterior (commit `bca2b94`). No 3B+ nunca foi executado.

| Faltava | Solução | Referência |
|---|---|---|
| Compilar e carregar | Kext `BCM43430Wifi`, com `BCM2837SDIODevice` como provider, no Kernel Collection | `add_kext_bundle` do PureDarwin |
| Aparecer nos menus e reconectar | O driver é um `IO80211Controller` e responde aos pedidos Apple80211 (busca, conexão, estado, sinal). O user client próprio saiu | `IO80211Family` e `wifiutil/pdwifi.c` do PureDarwin |
| Firmware, NVRAM e CLM | `brcmfmac43455-sdio` (3B+) e `brcmfmac43430-sdio` (3B) em `/Library/Firmware/brcm`, fixados por commit e SHA-256. O kernel lê depois de montar a raiz e escolhe pelo número do chip | Linux `brcmfmac/firmware.c`; RPi-Distro `firmware-nonfree` |
| Alimentação e relógio | `WL_ON` desligado e religado pelo mailbox; 32 kHz no GPIO43 | DTS do Raspberry Pi: `wifi_pwrseq`, `bt_pins` |
| Não tocar no Pi 2B | O controlador Arasan só entra em modo SDIO se o DTB tiver o nó `wifi`. `wifi=0` desliga | DTB do firmware |

### 9.2 Bluetooth: 3B+ e 3B

No 3B o controlador recebeu o patch e fez busca na placa, com o XNU anterior. No 3B+ nunca foi executado.

| Faltava | Solução | Referência |
|---|---|---|
| Compilar e carregar | Kext `BCM43430Bluetooth` sobre o nó da PL011. Só inicia se o DTB tiver o nó `bluetooth`. `bt=0` desliga | Linux `hci_bcm.c` |
| Patch do controlador | `BCM4345C0.hcd` com RTS/CTS (3B+) ou `BCM43430A1.hcd` sem controle de fluxo (3B), pela versão lida da ROM (`0x6119` ou `0x2209`) | Linux `btbcm.c`; RPi-Distro `bluez-firmware` |
| Pareamento pelos menus | O driver é uma subclasse de `PDUSBBluetooth` e oferece a interface HCI que o `pdbluetoothd` já usa. A pilha NetBSD paralela saiu do kernel | `PDBluetoothHCI.h` do PureDarwin |

Limite: a pilha do PureDarwin é só Bluetooth LE. Aparelhos apenas clássicos não vão parear.

### 9.3 Som pelo HDMI

Igual nos três modelos. O firmware controla o HDMI, então o som passa por ele.

| Faltava | Solução | Referência |
|---|---|---|
| Canal com o firmware | `BCM2837VCHIQ` no kext de áudio. A conexão usa uma thread própria: um firmware que não responde não segura a partida | Linux `vchiq_arm.c` |
| Cliente de áudio | `BCM2837HDMIAudio`, saída do IOAudioFamily sobre o serviço `AUDS`, com destino HDMI, ao lado da saída P2 | Linux `bcm2835-audio/bcm2835-vchiq.c` |

### 9.4 Tela preta antes do login

O desktop é desenhado pela CPU, e cada programa ligava centenas de bibliotecas a cada partida.

| Faltava | Solução | Referência |
|---|---|---|
| Cache de bibliotecas do `dyld` no ARM64 | O construtor do PureDarwin gera `/System/Library/dyld/dyld_shared_cache_arm64`, com AppKit. As bibliotecas do cache são ligadas com `-add_split_seg_info` | `dyld-1335`, `cache_builder` |
| O kernel só aceita um cache protegido pelo SIP | O arquivo recebe `SF_RESTRICTED` na imagem ext4 (`trusted.bsdflags`) | XNU `vm_unix.c`, `VNOP_GETATTR` |
| O kernel recusava o cache inteiro por um mapeamento de tamanho zero: `mapping #4/6 is not code-signed` | O construtor deixa fora a região vazia. O build falha se o mapa do cache trouxer outra | XNU `ubc_cs_is_range_codesigned`; `SubCache::writeCacheHeaderMappings` |
| Papel de parede de 2560x1600 decodificado e desfocado antes do primeiro desenho | Imagens em 1920x1200 | `LWFrosted` do `loginwindow` |

| Tempo no emulador | Sem cache | Com cache |
|---|---|---|
| Do shell até a janela de login | 213 a 217 s | 123 s |
| Da senha até o desktop | 50 a 56 s | 19 s |

Uma medição com a imagem atual, só um teste por vez; o valor varia com a carga do computador. O emulador traduz cada instrução, por isso esses tempos não preveem os da placa. A tela preta ficou mais curta, mas não desapareceu.

### 9.5 USB ligado ou retirado depois da partida

Vale para as portas dos hubs internos do LAN9514 (Pi 2B e 3B) e do LAN7515 (3B+), e para hubs externos.

| Faltava | Solução | Referência |
|---|---|---|
| As portas eram lidas uma única vez | Uma thread lê o estado das portas quatro vezes por segundo, retira o que saiu e enumera o que entrou. O endereço só volta a ser usado quando não resta nada do aparelho antigo | USB 2.0, seção 11.24; FreeBSD `usb_hub.c` |
| O driver de pendrive não largava a interface, e o aparelho retirado nunca terminava | `IOUSBMassStorageClass::didTerminate()` fecha a interface e recusa novos comandos | `PDUSBHIDDevice` do PureDarwin, que já faz isso |

### 9.6 Registro automático dos testes

| Faltava | Solução | Referência |
|---|---|---|
| Todo diagnóstico dependia de foto da tela e de comandos digitados | `pi-report` avalia cada parte da placa e grava o resultado e os logs na partição FAT, sem comando nenhum. Formato em [<kbd>catálogo</kbd>](catalog.md) | `msdosfs` e `launchd` do PureDarwin |
| O log de uma partida que travou era sobrescrito em 2 s pela partida seguinte | O serviço que salva o log guarda antes a cópia anterior | `pd-dmesg-save` do PureDarwin |
| O relatório dizia que um programa caiu, mas não o motivo: `pdcrashes` precisa do Python, que a imagem não tem | `SISTEMA.TXT` traz inteiros os cinco registros `.ips` mais novos. Quando falha, o teste os mostra no log da CI | `crashreporterd` do PureDarwin |

### 9.7 Aceleração gráfica: fora por falta de quem a use

`iokit/BCM2837V3D` existe, mas o desktop do PureDarwin para ARM64 não tem uma interface gráfica capaz de usá-lo nesta placa. As opções conhecidas passam por Mesa e DRM, que `docs/gpu-opengl-plan.md` proíbe como substitutos. O desktop continua desenhado pela CPU.

Atualização de 2027-01-02: esta conclusão mudou. Veja a linha `3D` da seção 9.19.

### 9.8 Esperas

Regra: toda espera termina assim que a condição é reconhecida. O limite só existe para o caso de falha e tem folga. Aumentar um limite não atrasa a partida normal.

| Etiqueta | Espera | Termina quando | Limite anterior | Limite atual |
|---|---|---|---|---|
| `BOOT` | Contagem do U-Boot | não há contagem | 1 s fixo | 0 |
| `BOOT` | Listras na tela | pausa fixa, para que sejam vistas | 1,5 s | 0,5 s |
| `SD` | Resposta de um comando | o controlador responde ou acusa erro | 1 s | 1 s |
| `SD` | Próxima palavra de dados | a palavra chega | 0,5 s | 5 s |
| `SD` | Fim da gravação no cartão | o cartão volta a `tran` | 1 s | 10 s |
| `SD` | Cartão pronto na partida (ACMD41) | o cartão avisa | 1 s | 5 s |
| `ARMIO` | Resposta do firmware (mailbox) | a resposta chega | 0,1 s | 1 s |
| `USB` | Hub da placa conectado | a porta acusa conexão | 1 s | 5 s |
| `USB` | Porta do hub depois do reset | o hub avisa o fim | 0,2 s | 1 s |
| `USB` | Chip de rede no hub da placa | o chip é enumerado | 5 s | 10 s |
| `USB` | Pendrive pronto | o pendrive aceita comandos | não havia | 30 s |
| `USB` | Comando do pendrive | a resposta chega | 5 s | 30 s |
| `WIFI` | Resposta do rádio a um comando | a resposta chega | 2 s | 10 s |
| `BT` | Resposta do rádio a um comando | a resposta chega | 2 s | 10 s |
| `SOM-HDMI` | Resposta do firmware de áudio | a resposta chega | 2 s | 10 s |
| `WIFI`, `BT` | Raiz montada, para ler o firmware do rádio | a raiz aparece | não havia | 180 s |
| `DESKTOP` | Compositor pronto | o soquete aparece, consultado a cada 0,1 s | 60 s | 3 min |
| `TESTE` | Cada etapa do teste no emulador | o resultado aparece | pausas fixas de 5 a 30 s | 15 min |

Ficam fixos só os tempos que o padrão ou o fabricante do chip exige e que não têm sinal de fim: 100 ms de estabilização e o reset da especificação USB 2.0 (7.1.7.3 e 7.1.7.5), 20 ms depois de ligar o controlador do cartão, 150 ms do `WL_ON` e 50 a 250 ms do carregamento do firmware Bluetooth (Linux `btbcm.c`).

### 9.9 Pendrive recolocado

Um pendrive recém-ligado recusa o primeiro comando para avisar que acabou de ser energizado (`UNIT ATTENTION`), e um disco pode responder "ainda não estou pronto". O driver desistia no primeiro `READ CAPACITY` e publicava um disco de tamanho zero. Agora ele pergunta com `TEST UNIT READY`, lê o motivo com `REQUEST SENSE` e segue assim que o disco aceita. Um leitor sem cartão é reconhecido e não espera. Referências: SPC-4, FreeBSD `scsi_da.c`.

Limite: um cartão colocado depois em um leitor USB que já estava ligado não é percebido. É preciso religar o leitor.

### 9.10 Tela parada quando o compositor cai

| Problema | Solução | Referência |
|---|---|---|
| Se o `neuswc` caía, o `loginwindow` não percebia e continuava aberto. O `argon-session` esperava por ele e depois terminava com sucesso, e o `launchd` só reinicia quem falha. Ficava a última imagem, com o ponteiro, sem teclado nem mouse | O `argon-session` espera pelo compositor. Quando ele termina, encerra o `loginwindow` e repassa o código de saída. O `launchd` abre os dois de novo | `org.puredarwin.argon.plist` (`KeepAlive`, `SuccessfulExit`); `loginwindow/main.m`, que encerra a sessão anterior ao abrir |

O sintoma é igual ao das duas partidas do Pi 3B+ com a versão `8ddecfa`. Não há registro daquelas partidas, por isso a ligação é provável, não confirmada.

### 9.11 Por que o compositor caía

| Problema | Solução | Referência |
|---|---|---|
| O `neuswc` caía com `SIGBUS` (falha de alinhamento) em `_platform_memmove`, chamado por `framebuffer_present`. O `pmap` só mapeia com escrita combinada o que está dentro de `dram-base` e `dram-size`; o resto vira memória de dispositivo. O loader calculava essa extensão pelo mapa EFI, que não inclui a parte do VideoCore, e a tela fica ali | O loader informa a SDRAM até o início dos periféricos (`0x3F000000`), igual nos três modelos. A memória que o XNU pode usar não muda: ela vem de `memSize` | `osfmk/arm/pmap/pmap.c` (`wimg_to_pte`, `VM_WIMG_WCOMB`); `osfmk/arm/arm_init.c` (`dram-size`); Arm ARM, acesso desalinhado a memória Device; log da build 853 |

A Cortex-A53 da placa segue a mesma regra. É uma causa plausível da tela preta com ponteiro no 3B+ com a versão `8ddecfa`, ainda não confirmada na placa.

### 9.12 Partida que parava no cabeçalho

No Pi 3B+, a imagem `288e3b6` parou com o cabeçalho na tela e só o cursor abaixo dele (fotos de 29-12-2026). Os três modelos usam o mesmo caminho do kernel, portanto a falha vale para todos.

| Etiqueta | Problema | Solução | Referência |
|---|---|---|---|
| `KERNEL` | **Causa da parada.** O kernel limpava a faixa do cabeçalho com `memset`. A tela estava mapeada como memória de dispositivo, e nela a instrução `DC ZVA`, usada pelo `memset` com zeros a partir de 128 bytes, é uma falha de alinhamento | O console mapeia a tela com `VM_WIMG_WCOMB`, que é memória normal sem cache, como o `IOGOPFramebuffer` já fazia. O `memset` do cabeçalho saiu | `osfmk/console/video_console.c`; `osfmk/arm64/bzero.s`; Arm ARM, `DC ZVA` |
| `KERNEL` | A falha acontecia com a trava do console fechada. O texto do pânico esperava pela mesma trava, e nada aparecia | Durante um pânico, a escrita na tela tenta a trava e segue sem ela. Se o console ainda não assumiu a tela, o pânico o liga | `vc_draw_char`, `vc_panic_takeover` |
| `TESTE` | O QEMU comum não gera essa falha, e o próprio código dele avisa disso. Por isso a imagem passou na CI | `tools/qemu-strict`: o mesmo QEMU com duas conferências da Cortex-A53, `DC ZVA` em memória de dispositivo e acesso exclusivo fora de memória com cache. Qualquer ocorrência reprova o teste | `target/arm/tcg/helper-a64.c`; `tools/qemu-strict/memory-types.patch` |
| `BOOT` | O cabeçalho aparecia com "..." até o kernel detectar cada parte | O U-Boot preenche as dez linhas pelo DTB do firmware e pelo cartão. O kernel só troca a linha quando tem um dado melhor | `drivers/video/vidconsole-uclass.c`; tabela abaixo |
| `LOADER` | A imagem da tela podia ficar no cache do processador na passagem para o kernel | O carregador grava a faixa da tela na memória antes do salto | `src/main.c`, `arm64_clean_to_poc` |
| `LOADER` | O mapa EFI era impresso a cada leitura e empurrava as linhas úteis para fora da tela | Só a primeira leitura é impressa | `src/app.c` |
| `BOOT`, `LOG` | Uma parada causada por rádio ou som se repetia a cada tentativa | **Partida reduzida.** O carregador cria `PARTIDA.TRY` na partição FAT, e o relatório apaga o arquivo quando a janela de login aparece. Se ele ainda existe na partida seguinte, Wi-Fi, Bluetooth e som ficam desligados só naquela vez (o cartão continua no SDHOST), e o cabeçalho mostra `reduced start` | `boot_retry_apply` em `src/main.c`; `nix/image/pi-report.sh` |

#### Log da partida em páginas

| Etiqueta | Comportamento | Onde |
|---|---|---|
| `BOOT` | Abaixo do cabeçalho o log usa duas metades, como um livro aberto: 1 / 2, depois 3 / 4, 5 / 6 e assim por diante, sempre da esquerda para a direita | `gc_page_turn` em `osfmk/console/video_console.c` |
| `BOOT` | O número fica no canto direito de cada metade: cheio na página que está sendo escrita, com contorno na outra. As cores seguem as listras | `gc_page_number` |
| `BOOT` | Quando começa um novo par, o texto antigo das duas metades fica apagado e é coberto linha a linha. Uma linha colorida separa o novo do antigo | `gc_page_spread`, `gc_page_row` |
| `BOOT` | Uma linha comprida continua abaixo, com recuo e sem cortar palavras | `gc_page_wrap` |
| `BOOT` | As páginas terminam quando um programa move o cursor, como a linha de comando. O terminal passa a usar a largura toda | `gc_page_end` |

Não há rolagem durante a partida: as últimas linhas antes de uma parada continuam na tela, com a página anterior ao lado. `tools/tests/boot_pages_test.sh` compila esse mesmo código do kernel e confere 12 páginas em cinco tamanhos de tela.

A causa foi reproduzida: a própria imagem `288e3b6`, no emulador rigoroso, para no mesmo ponto da foto com `DC ZVA on Device memory` e `Unaligned kernel data abort`.

O que o U-Boot reconhece em cada modelo, antes do kernel:

| Linha | Pi 2B v1.2 | Pi 3B | Pi 3B+ | De onde vem |
|---|---|---|---|---|
| `CPU` | BCM2837, 4 núcleos | BCM2837, 4 núcleos | BCM2837B0, 4 núcleos | modelo no DTB |
| `USB` e `Network` | LAN9514 | LAN9514 e BCM43438 | LAN7800 e CYW43455 | nós `usb424,ec00`, `usb424,7800` e `brcm,bcm4329-fmac` |
| `Memory`, `Display`, `SD card` | medido | medido | medido | U-Boot: memória, tela HDMI e cartão |

### 9.13 USB: a vez de cada um no canal 0

Vale para os três modelos, que usam o mesmo controlador DWC2.

| Etiqueta | Problema | Solução | Referência |
|---|---|---|---|
| `USB` | Teclado e mouse retirados juntos: as leituras pendentes passavam a trava do canal 0 uma para a outra, e a thread de plug and play nunca recebia a vez | `DWC2FairLock` atende por ordem de chegada, no canal e na tabela de pontas | `BCM2837DWC2.h`; [<kbd>defeito 30</kbd>](qemu-boot-evidence.md) |
| `USB` | O driver continuava lendo um aparelho já retirado até a retirada terminar | `deviceLeaving`: a leitura termina na hora com `kIOReturnNoDevice` | `BCM2837USBController::transferSync` |
| `USB`, `REDE` | O aviso de fim de uma transferência podia ser contado de novo na seguinte, e leituras do chip de rede falhavam ao acaso | `collectHcInt` e `clearHcInt`: ler, confirmar e registrar em um só passo, e começar cada transferência sem avisos antigos | `BCM2837DWC2.cpp`; [<kbd>defeito 32</kbd>](qemu-boot-evidence.md) |
| `TESTE` | O QEMU atendia um canal já desligado e ficava em silêncio quando o aparelho não existia | `dwc2-channel-halt.patch` no emulador dos testes: cancela o pendente e responde com erro, como a placa | `hw/usb/hcd-dwc2.c`; [<kbd>defeito 31</kbd>](qemu-boot-evidence.md) |

Nada disso foi medido na placa ainda.

### 9.14 Teclado: um toque é uma letra

Vale para os três modelos. A área de trabalho é desenhada pela CPU, e um quadro demorado atrasa os avisos do teclado.

| Etiqueta | Problema | Solução | Referência |
|---|---|---|---|
| `DESKTOP` | Com o compositor ocupado, o aviso de tecla solta chegava depois do prazo de repetição (500 ms), e um toque virava várias letras. Na senha, que não mostra o texto, só se vê que ela não confere | A repetição só começa depois de o compositor responder duas vezes que não há tecla solta à espera (`keyRepeatDue`). Uma tecla realmente apertada continua repetindo | `src/Frameworks/WindowServer/rpc_wayland.c`, em `patches/puredarwin-bcm2837-nix-image.patch`; protocolo Wayland, `wl_keyboard.repeat_info` e `wl_display.sync`; [<kbd>defeito 33</kbd>](qemu-boot-evidence.md) |

### 9.15 Privacidade: o diagnóstico é da placa, não da pessoa

Vale para qualquer Raspberry Pi 2B v1.2, 3B e 3B+.

| Etiqueta | Problema | Solução | Referência |
|---|---|---|---|
| `LOG` | O relatório do cartão guardava nome da rede, endereços, números de série e nomes de aparelhos | Todo arquivo passa por `hide` antes de ir para o cartão. A lista de processos traz só o nome do programa. O resumo diz se há endereço IP, não qual | `nix/image/pi-report.sh`, no patch da imagem; `tools/tests/pi_report_test.sh` |
| `WIFI`, `BT`, `REDE`, `ARMIO` | Os drivers escreviam o nome da rede, o endereço MAC e o número de série da placa na tela e no log | Os drivers dizem apenas que o dado foi lido e de onde | `BCM43430Wifi`, `BCM43430Bluetooth`, `LAN7800Ethernet`, `SMSC9514Ethernet`, `BCM2837Mailbox` |

Dois testes automáticos conferem isso em toda build: `pi_report_test.sh`, com dados inventados, e a partida no emulador, que lê o relatório gravado no cartão e reprova qualquer endereço ou nome dos aparelhos ligados.

### 9.16 Leveza: por que a área de trabalho ficava lenta depois do login

Teste físico da `464be10` no 3B+: teclado normal na tela de login, teclas repetidas depois dela, lentidão que crescia com janelas e menus abertos, e senha colada muito devagar. São cinco causas, em todos os modelos. Nenhuma função foi retirada para resolvê-las.

| Etiqueta | Problema | Solução | Referência |
|---|---|---|---|
| `RELOGIO` | O firmware só usa a velocidade cheia no primeiro minuto (`initial_turbo`), até um driver pedir outra. Ninguém pedia, e a CPU ficava em 600 MHz em vez de 900 (2B v1.2), 1200 (3B) ou 1400 MHz (3B+) | `BCM2837Clock` pede a velocidade máxima que a própria placa informa, lê temperatura e tensão, e repete o pedido se o firmware baixar o relógio por calor ou tensão | `iokit/BCM2837Clock`; `bcm2835_cpufreq.c` do FreeBSD |
| `BIBLIOTECAS` | As receitas do PureDarwin não davam nível de otimização ao compilador (`-O0`) para libSystem, CoreFoundation, CoreGraphics, CoreText, QuartzCore, ICU, WindowServer, launchd e os comandos: cada variável passava pela memória | As mesmas fontes, compiladas com `-O2` somente para a imagem das três placas. A libSystem usa também `-fno-builtin`, para o compilador não trocar o laço de `memset` por uma chamada a `memset` | `optimizedForPiArm64`, em `nix/arm64.nix` |
| `USB` | Teclado e mouse são lentos e ficam atrás de um hub rápido. O hub guarda cada leitura por menos de 1 ms (USB 2.0, 11.20). Com a CPU ocupada, a busca chegava tarde e o aviso de tecla solta se perdia: a tecla parecia continuar apertada | A leitura em duas metades (*split*) é toda feita na interrupção, em três canais próprios, sem esperar por nenhuma thread | `BCM2837DWC2`; `dwc_otg.c` do FreeBSD |
| `DESKTOP` | O desfoque atrás de janelas e menus era refeito em cada quadro, na resolução da tela | Desfoque em células de 4 x 4 pontos, guardado até algo mudar embaixo | `patches/puredarwin-desktop-light.patch` |
| `DESKTOP` | Cada tecla num campo de senha redesenhava a janela inteira, e a repetição guardada na fila crescia mais rápido do que era atendida. Colar passava por cada letra | O programa atende tudo o que chegou antes de desenhar, guarda no máximo uma repetição, redesenha só o campo, e Command-V cola de uma vez | idem |

O emulador rigoroso agora imita as duas metades e conta cada leitura que o driver não buscou a tempo (`split:`). O teste reprova qualquer uma.

### 9.17 Funções do kernel ligadas ao sistema

Os programas da imagem já pediam estas funções, e o kernel não respondia. O kernel continua sendo o do Darwin 2026; do FreeBSD vêm as regras de cada chip, adaptadas ao IOKit. A lista completa, por modelo, está em [<kbd>funções do kernel</kbd>](kernel-functions.md).

| Etiqueta | Problema | Solução | Referência |
|---|---|---|---|
| `DISCOS` | `hdiutil`, Disks e o instalador de pacotes não abriam imagem de disco. Volumes de Mac e CDs não montavam | `PDDiskImages2`, `PDLifs`, `hfs`, `apfs` e `cd9660` entram no kernel. A imagem é lida do arquivo conforme o uso, sem copiar tudo para a memória. Disks verifica, apaga, particiona e cria imagens, com senha de administrador | `patches/puredarwin-kernel-functions.patch` |
| `USB` | Placa de som, fone com microfone e câmera USB não tinham transferência isócrona no controlador | `BCM2837USBIsoc.cpp`, a partir do `dwc_otg.c` do FreeBSD: um canal para tocar e outro para gravar, com um terceiro sempre livre para teclado e mouse. `PDUSBAudio` e `PDUSBVideo` do PureDarwin usam esse caminho | USB 2.0, 5.12 e 11.21 |
| `REDE` | Adaptador de rede USB sem driver | `PDUSBNCM` do PureDarwin | |
| `ACASO` | O gerador de números aleatórios do BCM2837 ficava parado. A semente do kernel vinha de um contador quase igual em toda partida, o que enfraquece chaves e senhas | O U-Boot 2026.10 só conhecia o gerador do Pi 4. Agora tem o driver do BCM2835, e o loader já pede a semente a ele por `EFI_RNG_PROTOCOL` | `patches/u-boot-bcm2835-rng.patch`; `bcm2835_rng.c` do FreeBSD |
| `HORA` | Sem relógio com bateria, a placa partia em 1970: certificados recusados e arquivos novos com data antiga até a rede responder | `pi-clock` guarda a última hora conhecida no cartão, a cada dez minutos, e parte dela, como o `inittodr(9)` do FreeBSD. A hora certa vem do `ntpd` | `nix/image/pi-clock.sh` |
| `TELA` | A tela nunca apagava | `kern.pd_soc.display_blank` desliga a saída HDMI pelo firmware. O compositor usa isso depois do tempo escolhido em Settings e pelo menu do sistema. A tecla que acorda a tela não chega a nenhum programa | `BCM2837Clock`, `seat-darwin.c` |

Ainda sem prova física. No emulador não existem relógio variável, HDMI nem câmera.

### 9.18 Tela e vídeo pelo VideoCore

Nos três modelos. O detalhe do caminho está em [<kbd>vídeo</kbd>](video-decode.md).

| Etiqueta | Problema | Solução | Referência |
|---|---|---|---|
| `TELA` | O compositor desenhava em memória comum e copiava para a tela; a imagem podia aparecer cortada | `BCM2837Display` oferece dois quadros na memória da tela. O compositor desenha no que está escondido, e o firmware troca no retraço | `iokit/BCM2837Display`; tags `SET_VIRTUAL_OFFSET` e `SET_PLANE` do firmware |
| `TELA` | Cada movimento do mouse redesenhava o que estava embaixo do ponteiro | O ponteiro é um plano do chip. Sem resposta do firmware, o compositor volta a desenhá-lo | idem |
| `TELA` | `pixman` compilada sem otimização | Compilada com otimização | `nix/pkgs/x11/xvfb-pixman.nix`, no patch de vídeo |
| `RELOGIO` | O relógio da CPU podia ficar baixo antes de o sistema subir | `force_turbo=1`, sem aumento de tensão. O relógio central fica fixo por placa (250 MHz no Pi 2, 400 no Pi 3), porque a serial e o cartão dependem dele | `config.txt`; documentação do Raspberry Pi |
| `VIDEO` | Nenhum programa abria vídeo, e o VCHIQ só servia ao som | Cliente do driver para programas, serviço `pdmmaldec`, FFmpeg e Video Player | `overlay/video` |
| `VIDEO` | O chip pode falhar ou não existir | O Video Player passa para a CPU sem parar o vídeo | `PDMovie.m`; `tools/tests/video/run.sh` |
| `VIDEO` | 1080p em tela cheia com cópia fica aquém no Pi 3 real (142 de 300 quadros) | Em tela cheia, os quadros vão do decodificador para uma camada do próprio chip, e a barra do Video Player para outra acima dela. Se a camada falhar, o vídeo volta para a janela | `backend_mmal.c`, `pdvideod_layer.h`, `PDMovie.m`; histórico do Git, `09e658c` |
| `VIDEO` | No fim do arquivo, o serviço esperava os últimos quadros (até 28) sem devolver os que já tinha. O chip ficava sem espaço e eles se perdiam | O fim é pedido em etapas, e cada etapa entrega o que há | `backend_mmal.c`, `be_drain` |
| `TELA` | Em tela cheia, a barra de menus e o Dock ficavam por cima do vídeo. O compositor só punha acima deles as janelas do X11 | A janela em tela cheia dos aplicativos do sistema cobre a barra e o Dock enquanto está em uso, e volta ao lugar quando outra janela passa a ser usada. O teste confere a imagem nas duas faixas | `neuswc`, `libswc/xdg_shell.c` e `window.c`, no patch de vídeo |
| `TESTE` | O script de montagem deixava a cópia do PureDarwin alterada depois de um erro, e a montagem seguinte parava | A limpeza devolve os patches na ordem inversa com o índice do Git em dia | `tools/build_puredarwin2026_rpi3_boot.sh` |
| `VIDEO` | `pdvideotest` exigia quadros idênticos aos da CPU. O chip de um Pi 3 real difere em 1 em alguns pontos, e a placa boa seria dada como defeituosa | Diferença de até 1 é aceita, e quadros perdidos no fim são contados à parte | Histórico do Git, `29d995c`, `hwdec_compare.c` |
| `TESTE` | O teste de partida esperava na serial do kernel uma linha que o carregador escreve na outra serial, e não terminava | A linha é lida na saída do carregador | `tools/qemu_boot_test.py` |

Ainda sem prova física: troca no retraço, plano do ponteiro, H.264 pelo chip e camada em tela cheia não existem no emulador.

### 9.19 Releitura de 2027-01-02: manuais que não abriam antes e o sistema antigo

Pedidos, anotações, links e o histórico do sistema antigo (XNU 7195), que rodou em uma placa real, foram relidos e comparados com o código atual.

| Etiqueta | O que a releitura mostrou | Solução | Referência |
|---|---|---|---|
| `USB` | A Broadcom mudou os bits [4:1] do registrador `GAHBCFG`. O driver escrevia o valor comum de outros chips, que aqui quer dizer rajada de 1 palavra, a mais lenta, e fim de transferência avisado sem esperar os dados chegarem à memória. Uma tecla podia ser lida antes de chegar. O emulador não imita isso | Rajada de 4 e bit 4 ligado (`0x10`), como faz o Linux | BCM2835 ARM Peripherals, 15.2; `dwc2_set_bcm_params` |
| `USB` | A fila de recepção tinha 532 palavras | 774, como no Linux, das 4096 que o chip tem | BCM2835 ARM Peripherals, 15.1 |
| `SOM` | No sistema antigo o som falhava até a thread que toca entrar na classe de tempo real. A solução não tinha vindo para este sistema | `coreaudiod` usa `THREAD_TIME_CONSTRAINT_POLICY`. Ele, a sessão gráfica e o Bluetooth são `Interactive` no launchd | commit `c823d6f` |
| `SOM` | Com nada tocando, o servidor de som acordava 100 vezes por segundo para cada saída | Sem programa conectado, a thread dorme até um se conectar | `coreaudiod.c` |
| `REDE` | O manual do LAN7800 confirma: `BIR` em 0 responde com pacote vazio e em 1 com NAK; o limite de rajada precisa ser maior que o maior quadro | O driver já segue as duas regras | LAN7800, DS00001992H, 5.3.3 e 15.1.22 |
| `BIBLIOTECAS` | Com `-O2`, a CommonCrypto devolvia uma tabela vazia: a função que a prepara está declarada `__pure__`, e o compilador apagava a preparação. A criação da senha voltava ao início e a rede reiniciava sem parar. A Security leva uma cópia própria da mesma biblioteca | A declaração sai nas duas cópias | `digestTableFix`, em `nix/arm64.nix` |
| `TESTE` | Um programa podia cair e ser reiniciado sem reprovar o teste | `no_crashes` reprova se houver qualquer relatório de queda | `tools/qemu_boot_test.py` |
| `3D` | O sistema antigo desenhou OpenGL 2.1 e OpenGL ES 2.0 pelo V3D em um Pi 3 real. A seção 9.7 tratava isso como fora do projeto | O 3D está decidido para a imagem seguinte, a partir desse trabalho | commits `a01c638` e `8ed16f8` |

Já estavam no código atual: relógio e DMA do som no conector (`37b2e1e`), recuperação da rede do LAN9514 (`ab27da0`, `e6e254f`, `ed1e29b`, `00c8d4d`) e descanso do primeiro núcleo (`2310534`).

Nenhuma dessas correções tem prova física ainda.

## Fontes que não puderam ser abertas

O databook do DWC2 é da Synopsys e não é público. Em 2027-01-02, estas páginas recusaram a leitura automática: `raspberrypi.com/documentation` e as páginas de produto do Pi 2B e do Pi 3B+ (erro 403; os mesmos textos foram lidos no repositório `raspberrypi/documentation`), o guia de segurança da Apple (erro 429) e o commit do U-Boot em `src.whiteboxsystems.nl` (erro 502).

## Próximos passos

1. Confirmar no Pi 3B+, depois no Pi 3B e no Pi 2B v1.2: a tabela da seção 8 é só de emulador.
