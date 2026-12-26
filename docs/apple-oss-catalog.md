# Proveniência de fontes Darwin 25

O kernel e o userland deste produto devem corresponder a PureDarwin 2026.12.1 / Darwin 25.5.0 / XNU 12377.121.6.

Inventários antigos de Apple OSS, forks e bibliotecas associados a kernels anteriores não são uma fonte de verdade para esta migração. Antes de portar qualquer componente, confirmar a versão Darwin 25, o header/API correspondente, a ABI ARM64 e a inclusão efetiva no build utilizado pela imagem.

As únicas dependências externas de boot são as registradas no script de build e no manifest da imagem. O suporte de hardware é limitado a Pi 2 Model B v1.2, Pi 3 Model B e Pi 3 Model B+.
