# SD boot path — PureDarwin 2026 BCM2837

O caminho de boot da imagem atual é:

`Raspberry Pi firmware → U-Boot ARM64 → EFI xnu-loader (firmware FDT) → XNU Kernel Collection → Darwin root filesystem`.

O perfil U-Boot atual é o da Pi 3B+. Pi 2 Model B v1.2 e Pi 3 Model B precisam de seleção/validação de boot e FDT próprios antes de declarar suporte.

O caminho de armazenamento a validar é: descoberta FDT → controlador SD → dispositivo de bloco → tabela de partições → filesystem raiz → launchd PID 1. Validar a cadeia completa em cada um dos três modelos. A escolha do controlador SD e os argumentos do dispositivo raiz devem permanecer consistentes.
