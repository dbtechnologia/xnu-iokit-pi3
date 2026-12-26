# Memória e pressão — Raspberry Pi BCM2837

As três placas alvo têm 1 GB de RAM. A quantidade efetivamente disponível ao XNU depende da reserva do VideoCore, do mapa de memória fornecido pelo firmware e do EFI loader.

## Regras

- Não codificar um tamanho de RAM fixo no kernel ou no loader.
- Preservar as regiões reservadas do FDT e do mapa EFI.
- Conferir que a memória do VideoCore, framebuffer e buffers DMA não entram no allocator geral.
- Validar os limites do allocator e os níveis de pressão com a memória realmente reportada em cada placa.
- A política de jetsam/memorystatus precisa corresponder à configuração Darwin 25 e não pode ser copiada de uma configuração embedded que não corresponda ao produto.

## Validação

Registrar memória física, memória reservada, memória disponível e pressão sob carga. Repetir com framebuffer/GPU ativos e com os drivers opcionais de rede e áudio iniciados.
