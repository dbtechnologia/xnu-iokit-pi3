# V3D bring-up — Raspberry Pi BCM2837

Este roteiro cobre o bloco VideoCore IV/V3D compartilhado por Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+.

## Sequência

1. Confirmar no FDT o nó V3D, endereço MMIO, tamanho, clock e interrupção.
2. Confirmar que a região de memória reservada ao VideoCore não é entregue ao allocator XNU.
3. Mapear registradores com atributos corretos e validar reset/identificação.
4. Instalar e tratar a interrupção sem bloquear no contexto primário.
5. Validar alocação, alinhamento, cache maintenance e vida útil dos buffers.
6. Confirmar que a interface user client rejeita comandos inválidos e não permite DMA fora das regiões autorizadas.
7. Validar a integração V3D somente pelas APIs Darwin/IOKit e pelo caminho gráfico oficial AppKit/WindowServer disponível no PureDarwin ARM64; registrar APIs ausentes como pendência, sem substituir a pilha por Mesa/DRM.

## Critério de aceitação

Cada uma das três placas precisa executar testes físicos de inicialização, submissão e sincronização. QEMU ou renderização por software não comprovam funcionamento do V3D real.
