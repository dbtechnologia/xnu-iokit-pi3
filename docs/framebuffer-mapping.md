# Framebuffer — Raspberry Pi BCM2837

O firmware Raspberry Pi inicializa o framebuffer antes de o XNU assumir o controle. O FDT e o mapa de memória entregues ao EFI loader precisam preservar endereço, tamanho, stride, formato de pixel e região reservada.

## Regras de mapeamento

- Não tratar memória do VideoCore como RAM geral.
- Não mapear a mesma região simultaneamente com atributos de cache incompatíveis.
- Conferir alinhamento, tamanho, stride e limites antes de expor o framebuffer ao IOKit/userland.
- A política de cache deve ser explícita e consistente entre o mapeamento do kernel e o mapeamento de usuário.
- Não assumir resolução ou tamanho fixo para Pi 2 v1.2, Pi 3B e Pi 3B+; usar os valores reais do firmware/FDT.

## Validação por placa

Testar boot com console serial, framebuffer visível, troca de resolução somente quando suportada, escrita sustentada e mapeamento de usuário. Comparar a imagem e os metadados reportados pelo driver em cada um dos três modelos.
