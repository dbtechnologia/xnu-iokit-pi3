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
  <a href="qemu-boot-evidence.md"><kbd>Testes</kbd></a>
  <a href="../architecture.md"><kbd>Arquitetura</kbd></a>
  <a href="backlog.md"><kbd>Pendências</kbd></a>
</p>
<!-- /cabecalho -->

# Pacotes: programas de terminal

O comando `pacote` baixa, instala, atualiza e remove programas de terminal já compilados para o Raspberry Pi 2B v1.2, 3B e 3B+. Etiqueta no [<kbd>catálogo</kbd>](catalog.md): `PACOTES`. **Situação: implementado.** O que foi testado, e onde, está em [<kbd>Testes</kbd>](#testes); em uma placa, ainda nada.

## Como usar

No Terminal, com a rede ligada. Nenhum comando precisa da tecla `|`. Ao instalar, atualizar ou remover, o comando pede a senha de administrador por conta própria.

| Comando | O que faz |
|---|---|
| `pacote buscar` | Mostra todos os programas |
| `pacote buscar editor` | Procura por uma palavra |
| `pacote info vim` | Tamanho, licença e versão |
| `pacote instalar git` | Baixa e instala o git e o que ele usa |
| `pacote atualizar` | Traz a lista nova e as versões novas |
| `pacote remover git` | Apaga o programa |
| `pacote listar` | Mostra os instalados |

Os nomes em inglês também valem: `search`, `info`, `install`, `update`, `remove` e `list`.

**Sem internet:** copie um arquivo `.pkg` da [<kbd>página de downloads</kbd>](https://github.com/dbtechnologia/PureDarwinXmas2026PI/releases/tag/pacotes) para um pendrive e use `pacote instalar` com o caminho dele. Vale se for um dos arquivos da lista da imagem.

## Programas

| Programa | Versão | Para baixar | No cartão | Observação |
|---|---|---|---|---|
| curl | 8.21.0 | 1,9 MB | 7,9 MB | Baixa e envia arquivos pela internet |
| git | 2.54.0 | 5,2 MB | 46,5 MB | Instala junto o less e o nano |
| htop | 3.5.1 | 0,2 MB | 0,8 MB | Monitor de processos, memória e processador |
| less | 692 | 0,2 MB | 0,7 MB | Leitor de textos longos, página a página |
| linux | 2.39 | 2,1 MB | 8,3 MB | Ver [<kbd>Programas de Linux</kbd>](#programas-de-linux) |
| nano | 9.1 | 0,4 MB | 1,6 MB | Editor de texto simples |
| openssh | 10.4p1 | 4,5 MB | 63,0 MB | Só o cliente: `ssh`, `scp`, `sftp` |
| python | 3.13.14 | 13,5 MB | 83,2 MB | Com `pip` |
| vim | 9.2.0389 | 5,7 MB | 26,8 MB | Editor de texto avançado |

Um só conjunto serve às três placas, porque todas têm o processador Cortex-A53 de 64 bits. Tudo fica em `/opt/puredarwin`, separado do sistema.

## Programas de Linux

`pacote instalar linux` traz o `elftrans` do PureDarwin, que abre programas de Linux para arm64 sem recompilar, com a glibc e as bibliotecas mais comuns do Ubuntu 24.04. Para abrir um: `linux ./programa`.

- Serve para programas de terminal de **arm64 (64 bits)**. Os de 32 bits e os de PC não abrem.
- Não instala arquivos `.deb`: o programa precisa estar extraído, e bibliotecas que faltarem vão em `/opt/puredarwin/linux/lib`.
- Nem toda chamada do Linux existe no Darwin. Um programa pode parar por isso.
- Programas do FreeBSD não abrem: precisam ser recompilados.

Três correções foram necessárias: o carregador procura as bibliotecas na pasta própria; programas de endereço fixo (`0x400000`, como o `busybox-static`) são reabertos sem endereços sorteados; e o kernel deixou de escrever uma linha no console a cada chamada de sistema deles.

## A partição cresce sozinha

A imagem tem uma partição de sistema de cerca de 1,8 GB. Na primeira partida, o carregador EFI a aumenta até o fim do cartão, antes de o kernel abrir o cartão. São poucas centenas de setores, então a partida não espera por isso.

- **Queda de energia:** em qualquer ponto, a partida seguinte termina o serviço. A tabela nova só vale depois de inteira no cartão, e o sistema de arquivos só passa a usar o espaço novo no último passo.
- **Cartão maior depois:** copiar a imagem para um cartão maior faz crescer de novo.
- **Sobra:** até 128 MB no fim do cartão ficam sem uso.
- **Imagens antigas:** as gravadas antes desta versão não crescem, porque o sistema de arquivos delas tem outro formato.

## Como funciona

| Peça | Onde | O que faz |
|---|---|---|
| Receitas | [<kbd>programas.nix</kbd>](../pacotes/programas.nix), [<kbd>pacotes.json</kbd>](../pacotes/pacotes.json) | As do PureDarwin, com a pasta final `/opt/puredarwin` |
| Pacotes e lista | [<kbd>fazer.sh</kbd>](../pacotes/fazer.sh), [<kbd>empacotar.py</kbd>](../pacotes/empacotar.py) | `.pkg` do formato que o `installer` do sistema já entende |
| Publicação | [<kbd>pacotes.yml</kbd>](../.github/workflows/pacotes.yml) | Compila, testa e publica na release `pacotes`, com os códigos-fonte que as licenças pedem |
| Assinatura | [<kbd>assinar.py</kbd>](../pacotes/assinar.py) | Ed25519, com a chave tirada do segredo `PACOTE_CHAVE` do repositório |
| Comando | [<kbd>pacote.c</kbd>](../pacotes/pacote.c) | Usa o `installer` e os recibos do sistema |
| Na imagem | `patches/puredarwin-packages.patch` | O comando, a lista do dia, o `PATH` e o ext4 que cresce |
| Crescimento | `patches/puredarwin-packages-xnu-loader.patch` | `grow.c` no carregador EFI |

- **Segurança:** a lista traz o SHA-256 de cada arquivo. A da imagem vale por si; uma baixada só vale com a assinatura certa e se não for mais velha. Arquivo que não confere não é instalado.
- **Sem a chave:** enquanto o segredo não existir, a imagem usa só a lista que veio com ela. Os downloads funcionam, mas programas novos exigem imagem nova.
- **Queda no meio:** o que estava sendo feito fica anotado, e o próximo `pacote` termina.
- **Privacidade:** nada sobre a placa ou a pessoa é enviado. O servidor vê o que vê em qualquer download.
- **Versão nova de um programa:** aumente a `revisao` em `pacotes.json` ou troque a receita. Um arquivo publicado nunca é trocado. Depois da CI, copie `indice` (e `chave.pub`) da release para `pacotes/publicado/`, de onde a imagem os tira.

## Limites de cada modelo

| | Pi 2B v1.2 | Pi 3B | Pi 3B+ |
|---|---|---|---|
| Processador | Cortex-A53, 900 MHz | Cortex-A53, 1,2 GHz | Cortex-A53, 1,4 GHz |
| Memória | 1 GB | 1 GB | 1 GB |
| Rede com fio | 100 Mb/s | 100 Mb/s | até 300 Mb/s (via USB 2.0) |
| Wi-Fi da placa | Não tem | 2,4 GHz | 2,4 e 5 GHz |
| Efeito nos pacotes | Precisa de cabo ou do cartão; o mais lento | Os mesmos pacotes | Os mesmos pacotes; o mais rápido |


- **openssh:** só o lado de quem conecta. Para aceitar conexões, a placa precisaria de um servidor ligado, o que é uma decisão à parte.
- **python:** o que for instalado pelo `pip` continua na pasta depois de remover o Python. Pacotes que precisam de compilador não instalam.
- **Pi 2B v1.0 e v1.1:** fora, porque são de 32 bits.

## Testes

RESULTADOS

## Opções comparadas

| Opção | A favor | Contra | Decisão |
|---|---|---|---|
| **Gerenciador próprio, com `.pkg`** | Usa receitas, instalador e registro que já existem; leve na placa | Precisa ser mantido aqui | **Adotada** |
| **Nix na placa** | Volta à versão anterior; o `pd-update` do PureDarwin já o usa | O PureDarwin só inclui o Nix nas imagens x86_64: não está no conjunto ARM64 nem na nossa imagem, que teria de passar a usar `/nix/store` | Rever quando houver Nix ARM64 no PureDarwin |
| **pkgsrc** | Mais de 25 mil programas no acervo e gerenciador pronto (`pkgin`) | Os binários ARM64 são para macOS 15.5 ou mais novo. O próprio pkgsrc diz não ser claro se funciona em Darwin sem macOS, e a compilação cruzada só funciona para NetBSD | Fonte de correções |
| **MacPorts** | Acervo grande | Os instaladores são para macOS. Para compilar, pode pedir as ferramentas da Apple | Fonte de correções |

**Binários prontos de macOS não servem como base.** Os compiladores para Mac com chip Apple usam instruções que o Cortex-A53 não tem. No Python 3.13 para macOS do cache do Nix há mais de mil delas (`casal`, `ldadd` e outras), e o programa pararia ao chegar a uma. As receitas do PureDarwin compilam para um processador mais antigo (`-mcpu=apple-a10`); nos executáveis principais dos oito programas não encontrei nenhuma.

## Referências

- PureDarwin, commit `bc192982c6630fb340769a385f0df447b0c4cb60`: `nix/pd/packages/`, `nix/pkgs/toolchain/toolchain.nix`, `nix/pkgs/base/pd-update/`, `src/Userspace/Argon/AppInstall/` e `src/Tools/elftrans/`.
- pkgsrc: [<kbd>binários para macOS</kbd>](https://pkgsrc.smartos.org/install-on-macos), [<kbd>Darwin e macOS</kbd>](https://wiki.netbsd.org/pkgsrc/macos_porting_notes/) e [<kbd>compilação cruzada</kbd>](https://ftp.netbsd.org/pub/pkgsrc/current/pkgsrc/doc/HOWTO-use-crosscompile).
- MacPorts: [<kbd>instalação</kbd>](https://www.macports.org/install.php).
- GitHub: [<kbd>limites de Releases</kbd>](https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases) e [<kbd>limites do Pages</kbd>](https://docs.github.com/en/pages/getting-started-with-github-pages/github-pages-limits).
- Raspberry Pi: [<kbd>2 Model B</kbd>](https://www.raspberrypi.com/products/raspberry-pi-2-model-b/), [<kbd>3 Model B+</kbd>](https://www.raspberrypi.com/products/raspberry-pi-3-model-b-plus/) e [<kbd>documentação das placas</kbd>](https://www.raspberrypi.com/documentation/computers/sbcs.html).
- Ubuntu 24.04 ARM64: `hello` 2.10-3build1, `tree` 2.1.1-2ubuntu3 e `busybox-static` 1:1.36.1-6ubuntu3.
