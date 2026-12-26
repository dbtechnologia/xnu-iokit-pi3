# Entradas externas fixadas

Este projeto tem um único alvo de produto: PureDarwin 2026 para Raspberry Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+.

As únicas fontes externas permitidas no caminho de imagem são as dependências explicitamente fixadas pelo script de build:
- fonte PureDarwin/Darwin 25 usada para gerar a imagem e o Kernel Collection;
- U-Boot ARM64 com suporte às placas BCM2837 alvo;
- firmware oficial Raspberry Pi;
- xnu-loader EFI usado no handoff do FDT.

Cada dependência deve ter URL, ref e commit imutável registrados no script/manifest. O nome do repositório PureDarwin de origem identifica somente a fonte do build; não é um segundo produto e não recebe alterações de integração deste projeto.

Não clonar ou sincronizar árvores antigas de XNU, forks de terceiros ou plataformas paralelas como requisito implícito. Qualquer dependência adicional deve ser justificada por uma necessidade concreta dos três modelos Raspberry Pi e fixada por commit.
