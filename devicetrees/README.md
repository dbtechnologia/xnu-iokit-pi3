# Device trees Raspberry Pi BCM2837

O produto usa o FDT fornecido pelo firmware Raspberry Pi e entregue pelo U-Boot ao EFI xnu-loader. Esse é o caminho autoritativo do boot atual.

Os arquivos `rpi3*.dts` são árvores antigas de desenvolvimento/bring-up e variantes de teste; não substituem o FDT de firmware no boot EFI. Não instalar esses DTBs como se fossem uma configuração universal das três placas.

Placas alvo:
- Pi 2 Model B v1.2 (BCM2837)
- Pi 3 Model B (BCM2837)
- Pi 3 Model B+ (BCM2837B0)

As diferenças de placa devem ser obtidas do FDT e da revisão de hardware. Não criar um segundo device tree completo por placa se uma única descrição SoC mais propriedades específicas resolver o caso. Validar separadamente rádio ausente/presente, Ethernet, GPIO/PWM, memória, clock e interrupt routing.
