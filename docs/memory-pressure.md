# Memória e pressão — Raspberry Pi BCM2837

As três placas alvo têm 1 GB de RAM. A quantidade efetivamente disponível ao XNU depende da reserva do VideoCore, do mapa de memória fornecido pelo firmware e do EFI loader.

## Regras

- Não codificar um tamanho de RAM fixo no kernel ou no loader.
- A primeira página física (0x0–0x1000) é reservada pelo firmware para os stubs de startup; U-Boot deve mantê-la como `EFI_RESERVED_MEMORY_TYPE` e `FindXnuWindow` do loader deve excluí-la do intervalo `physBase/memSize` entregue ao XNU.
- Preservar as demais regiões reservadas do FDT e do mapa EFI.
- Conferir que a memória do VideoCore, framebuffer e buffers DMA não entram no allocator geral.
- Validar os limites do allocator e os níveis de pressão com a memória realmente reportada em cada placa.
- A política de jetsam/memorystatus precisa corresponder à configuração Darwin 25 e não pode ser copiada de uma configuração embedded que não corresponda ao produto.

## Validação

Registrar memória física, memória reservada, memória disponível e pressão sob carga. Repetir com framebuffer/GPU ativos e com os drivers opcionais de rede e áudio iniciados.
