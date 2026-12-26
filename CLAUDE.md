# Instruções do projeto

## Produto e escopo

Este repositório contém exclusivamente **PureDarwin 2026.12.1 / Darwin 25.5.0 / XNU 12377.121.6 para Raspberry Pi 2 Model B v1.2, Raspberry Pi 3 Model B e Raspberry Pi 3 Model B+**. Os três usam a família BCM2837/BCM2837B0 e ARM64.

O Pi 2 Model B v1.0/v1.1 (BCM2836/ARMv7 de 32 bits) está fora do alvo ARM64; a revisão v1.2 é a versão compatível.

## Repositório e segurança

- Repositório de integração: `dbtechnologia/xnu-iokit-pi3`.
- Branch autorizada: `gpt/puredarwin-2026-migration`.
- Preservar `master` e `main`; não fazer merge sem autorização explícita.
- A única origem upstream do sistema é `PureDarwin/PureDarwin`, fixada por commit no script de build. Ela fornece a base Darwin/XNU; não é um segundo alvo de produto nem local para alterações de integração Raspberry Pi. Toda integração específica das três placas pertence a este repositório.
- Entrada de imagem atual: `tools/build_puredarwin2026_rpi3_boot.sh`.
- CI: `.github/workflows/puredarwin-2026-boot.yml`.
- Contratos e matriz de placas: `architecture.md`, `docs/device-support.md` e `docs/puredarwin-2026-migration.md`.

## Padrão de integração Kernel/IOKit

Rastrear cada dependência de ponta a ponta: API/ABI XNU 12377; inclusão no build e no Kernel Collection; símbolos; provider matching e personalities; ordem de inicialização; FDT; interrupções e sincronização; DMA/MMIO; armazenamento e montagem da raiz; boot arguments; ABI Mach/syscall; dyld e launchd.

Para diferenças entre as três placas, preferir propriedades FDT e dados de board revision a condicionais duplicadas. Não introduzir um novo caminho genérico ou uma nova camada se o XNU/IOKit já oferece o contrato correto.

Um arquivo presente ou compilado isoladamente não comprova integração. Verificar o artefato realmente consumido pela etapa seguinte. Para interface gráfica, manter os contratos Darwin de Foundation/Objective-C/AppKit do upstream PureDarwin; não introduzir uma substituição paralela de AppKit.

## Fontes e ABI

Toda fonte, header, objeto e binário precisa ser verificado contra Darwin 25/XNU 12377. Não reutilizar artefatos de builds anteriores.

## Disciplina de verificação

1. Confirmar repositório, branch, HEAD e pins.
2. Auditar conjuntamente fontes, headers, manifests, configuração gerada e interfaces consumidoras.
3. Implementar um conjunto coerente de correções.
4. Executar primeiro contratos estáticos e depois o build completo.
5. Diagnosticar o primeiro comando que falha; não repetir testes sem corrigir a causa.
6. Distinguir validação estática, compilação, imagem, emulador e boot físico em cada um dos três modelos.
7. Não declarar suporte de placa ou periférico sem evidência específica.

Nunca alterar `master` nem fazer merge do PR sem autorização explícita.
