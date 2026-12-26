# Userland necessário ao PureDarwin Raspberry Pi

Este documento substitui o antigo inventário genérico de daemons. O userland deve ser compatível com Darwin 25/XNU 12377 e funcionar nos três modelos BCM2837 suportados. Não manter uma matriz de plataformas não relacionadas.

A ordem é determinada pelo boot e pelas dependências:
1. launchd como PID 1 e montagem da raiz.
2. dyld, libSystem e interfaces Mach/syscall usadas pelos processos essenciais.
3. serviços de console, logging, device discovery e permissões.
4. configd e serviços de rede, respeitando a presença/ausência dos dispositivos por placa.
5. serviços de áudio, Bluetooth e interface gráfica somente depois de seus drivers e frameworks estarem integrados.

Cada serviço precisa ser reconstruído ou validado contra a ABI Darwin 25. Um teste de userland em emulador não comprova a operação de periféricos físicos.
