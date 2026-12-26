# GPU e OpenGL — VideoCore IV / V3D

As três placas alvo usam a família VideoCore IV/V3D do BCM2837. A integração deve compartilhar o caminho do SoC e obter endereços, interrupções e memória reservada do FDT.

## Camadas

1. Driver IOKit `BCM2837V3D` e gerenciamento seguro de MMIO/IRQ.
2. Alocação e mapeamento de buffers com atributos de cache coerentes.
3. Interface user client e ABI Darwin 25.
4. `libdrm`/Mesa e driver VC4/V3D para OpenGL ES e OpenGL.
5. Compositor/Xorg ou cliente gráfico usando o dispositivo efetivamente publicado.

## Regras

- Não assumir que o driver compila porque seus fontes estão na árvore.
- Verificar inclusão no Kernel Collection, matching da personality, IRQ, DMA, buffers e mapeamentos.
- Não duplicar implementação por Pi 2 v1.2, Pi 3B e Pi 3B+ se o bloco V3D for idêntico.
- Respeitar a memória reservada ao VideoCore e o framebuffer fornecido pelo firmware.

## Validação

Em cada placa, validar inicialização do V3D, criação de contexto, submissão de command lists, sincronização, renderização e encerramento. Separar renderização por software de aceleração real no hardware.
