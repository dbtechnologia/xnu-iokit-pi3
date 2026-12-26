# Ethernet USB — LAN9514 e LAN7800

## Hardware por placa

- **Pi 2 Model B v1.2 e Pi 3 Model B:** LAN9514, com hub USB e função Ethernet SMSC9514 (USB 0424:ec00).
- **Pi 3 Model B+:** LAN7515 com função Ethernet LAN7800 (USB 0424:7800).

O DWC2 é o controlador USB comum. As duas funções Ethernet têm mapas de registradores e transportes distintos; não compartilhar a lógica específica do chip. A enumeração USB deve publicar o dispositivo correto antes de a personality Ethernet correspondente iniciar.

## Risco de transferência LAN9514

O caminho LAN9514 teve falhas históricas de transferência bulk sob carga. A investigação deve observar ZLP, NAK, estado do endpoint, recuperação STALL e contadores TX/RX. Não assumir que um teste curto de DHCP cobre transferências longas.

## Validação

- Pi 2 v1.2 e Pi 3B: enumeração LAN9514, link, DHCP, tráfego bidirecional e transferência longa repetida.
- Pi 3B+: enumeração LAN7800, PHY, link, duplex, pause flow control e transferência longa.
- Em todas: hot-unplug/recovery quando aplicável e ausência de bloqueio do boot se o cabo não estiver conectado.

O código-fonte presente não comprova que as duas personalities estejam incluídas no Kernel Collection Darwin 25 nem que tenham sido testadas em hardware.
