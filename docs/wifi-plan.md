# Wi-Fi — Raspberry Pi 3B e 3B+

## Hardware por placa

- **Pi 2 Model B v1.2:** não possui rádio Wi-Fi onboard; o driver não deve exigir nem bloquear o boot por ausência de SDIO Wi-Fi.
- **Pi 3 Model B:** CYW43438 / BCM43430, conectado por SDIO.
- **Pi 3 Model B+:** CYW43455, conectado por SDIO; usa firmware/NVRAM próprios da variante.

## Caminho de integração

1. O FDT descreve o host SDIO e a sequência de alimentação/reset do rádio.
2. O controlador SD detecta o cartão Wi-Fi quando presente.
3. `BCM43430Wifi` identifica o chip por ID e seleciona a sequência de inicialização e firmware correspondente.
4. O driver publica a interface de rede somente depois de firmware, NVRAM, CLM e SDPCM estarem operacionais.
5. A camada de rede Darwin 25 configura interface, associação WPA2 e DHCP.

O boot não pode depender de `wifi=1` nem assumir que todas as placas possuem rádio. A seleção do controlador SD e a montagem da raiz precisam continuar corretas quando o rádio estiver ausente.

## Validação

Testar Pi 3B e Pi 3B+ separadamente: identificação do chip, firmware correto, scan, associação, DHCP, tráfego bidirecional e estabilidade sob carga. Na Pi 2 v1.2, confirmar que a ausência do dispositivo não produz erro fatal nem espera indefinida.
