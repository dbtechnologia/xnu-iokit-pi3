# Áudio PWM — Raspberry Pi BCM2837

O áudio analógico usa os dois canais do bloco PWM BCM2835/2837, alimentados por DMA.

## Roteamento por placa

| Placa | PWM0 | PWM1 |
|---|---:|---:|
| Pi 2 Model B v1.2 | GPIO40 | GPIO45 |
| Pi 3 Model B | GPIO40 | GPIO41 |
| Pi 3 Model B+ | GPIO40 | GPIO41 |

O driver deve ler o compatible da raiz FDT e configurar somente o par de pinos correspondente. O Pi 2 v1.2 usa o compatible `raspberrypi,2-model-b-rev2`; as Pi 3 usam `raspberrypi,3-model-b` e `raspberrypi,3-model-b-plus`. Não inferir o roteamento apenas pelo SoC, pois os três compartilham BCM2837/BCM2837B0. <Cite refs={["turn429200search5","turn429200search1","turn659463search0"]}/>

## Integração

- `BCM2837PWM`: mapeia os registradores, configura o clock e muxa os GPIOs.
- `BCM2837DMA`: transfere amostras para o FIFO PWM.
- `BCM2837PWMAudioDevice`: expõe o dispositivo pela API IOAudioFamily.
- `BCM2837GPIO`: serializa atualizações de GPFSEL para evitar perda de bits entre drivers.

## Validação necessária

Em cada placa, confirmar GPIO/PWM, clock efetivo, frequência de amostragem, DMA, canais esquerdo/direito, mute e parada limpa. A compilação do driver não prova saída física de áudio. O Pi 2 v1.2 deve ser testado separadamente para garantir que PWM1 esteja no GPIO45.
