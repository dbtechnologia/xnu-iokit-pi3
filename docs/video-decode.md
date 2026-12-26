# VideoCore services — Raspberry Pi BCM2837

O caminho de vídeo acelerado depende do firmware VideoCore e do serviço VCHIQ. Esse caminho é compartilhado pelos três alvos ARM64: Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+.

## Contrato de hardware

- O FDT de firmware precisa descrever o nó VCHIQ, o mailbox e as regiões de memória reservadas.
- O driver precisa coordenar slots compartilhados, doorbells, interrupções, pagelists e DMA entre ARM e VideoCore.
- A memória de vídeo/framebuffer não pode entrar no allocator geral do XNU.
- O tratamento de cache e o tamanho das linhas devem ser derivados do contrato real do SoC/firmware, não de suposições importadas de Linux.
- A ausência de serviço/firmware opcional não pode bloquear o boot do sistema.

## Estado da integração

Os fontes locais de `iokit/BCM2837VCHIQ/` são material de portabilidade. O caminho de build atual ainda não os registra como extensão no XNU 12377 nem os inclui no Kernel Collection. Portanto, o VCHIQ e a decodificação por hardware **não estão validados no PureDarwin desta branch**.

## Trabalho necessário

1. Confirmar FDT, mailbox, vetor de interrupção e endereços físicos no boot EFI.
2. Auditar o layout de memória compartilhada, DMA, cache maintenance e alinhamento de pagelists.
3. Integrar o driver e o user client aos contratos IOKit/XNU 12377.
4. Garantir teardown, sincronização e controle de acesso aos serviços de firmware.
5. Validar em cada placa com um cliente MMAL mínimo, sem depender de um player ou compositor específico.

Não reutilizar imagens HFS/bootxnu, aplicações de terceiros ou medições de outro sistema como prova de suporte. Um teste de software ou de emulador não comprova decodificação VideoCore em hardware.
