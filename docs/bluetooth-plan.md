# Bluetooth — Raspberry Pi 3B e 3B+

## Hardware por placa

- **Pi 2 Model B v1.2:** sem Bluetooth onboard; o serviço deve permanecer ausente sem bloquear o boot.
- **Pi 3 Model B:** BCM43430A1 / CYW43438.
- **Pi 3 Model B+:** BCM4345C0 / CYW43455; RTS/CTS utiliza GPIO30/31.

## Transporte e driver

`BCM43430Bluetooth` usa PL011 e o sinal BT_ON do expander de firmware. O FDT deve fornecer o nó `bt-uart`; a personality não deve ser instanciada se o nó não existir. O driver identifica o LMP subversion antes de escolher o patch HCD. Na Pi 3B+ deve configurar o fluxo RTS/CTS conforme o FDT/compatible da placa.

## Integração do host stack

O transporte HCI é específico do rádio, mas o host stack deve usar uma única implementação Darwin 25 para as placas. HCI, L2CAP, SDP, RFCOMM, HID e BLE precisam ter interfaces coerentes com IOKit e com os serviços userland.

## Validação

Pi 3B e Pi 3B+: power-cycle, identificação ROM, patch correto, baud rate, fluxo UART, HCI reset, scan e tráfego. Validar teclado/mouse e pareamento separadamente. Pi 2 v1.2: ausência do nó Bluetooth deve ser tratada como hardware opcional ausente.
