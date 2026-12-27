# Fases 2, 3 e 4: o que foi adiantado

Partes que não dependem de aparelho, de modelo treinado nem de decisão em aberto. Os números são pontos de partida, a calibrar com scans reais.

## Fase 2: pontos elétricos

**Pronto**

- Marcar no scan: o usuário mira, escolhe o tipo e o app mede a posição pela profundidade no centro da imagem. Cada marcação guarda a foto, que serve de revisão e de futuro dado de treino.
- Agrupar e posicionar: detecções a até 12 cm viram um ponto, aceito a partir de 3 quadros. Toques do usuário só se juntam a até 4 cm, porque tomadas vizinhas são comuns. O ponto precisa estar a até 20 cm de uma parede, ou perto do teto.
- Revisar: confirmar, corrigir tipo e altura, descartar, acrescentar à mão, anotar circuito e tensão.
- Planta de pontos, com símbolos, alturas, legenda e avisos. Por ora só como prévia no app.

**Definição de acerto:** mesma classe, a até 10 cm do gabarito, cada ponto contado uma vez.

**Falta:** o modelo de detecção, que depende de fotos rotuladas. Ele entra como marcações com origem `detector`; agrupamento, revisão e planta já as aceitam. Falta também conferir os símbolos com um arquiteto ou eletricista: foram desenhados de memória do uso de mercado.

## Fase 3: regressão

**Pronto:** `lidar-replay --suite <pasta> --saida atual.json --base base.json` processa todas as sessões e sai com código 1 se alguma métrica reprovar.

| Métrica | Limite | Piora tolerada |
|---|---|---|
| Erro médio de medida | 2 cm | 2 mm |
| Erro máximo | 5 cm | |
| Precisão e recall elétricos | 90% | |
| Tempo | | 10% e meio segundo |
| Cômodo fechado | | não pode deixar de fechar |

Reprova também se um ambiente ou uma medida some da rodada.

**Falta:** gravar os cinco ambientes com gabarito. Os testes já rodam no GitHub (`.github/workflows/testes.yml`).

## Fase 4: cobertura e orientação

**Pronto**

- Fração vista de cada parede, do teto e do piso, em células de 25 cm. Vãos não contam.
- Parede verificada para pontos elétricos: 80% das células vistas de frente (até 45°), entre 0,5 e 2,3 m.
- Avisos na revisão: cômodo aberto, parede ou teto com menos de 70% visto.
- Minimapa durante o scan, com as pontas soltas em laranja.
- Avisos curtos do RoomPlan e do rastreamento, em português, com vibração.

**Falta**

- Testar no iPhone o botão "Visto", que pinta na câmera o que a profundidade já viu (células de 20 cm).
- Buracos na malha acima de 0,1 m²: a malha do ARKit vem em blocos separados, e as emendas pareceriam buracos. A cobertura por célula já aponta a mesma área que faltou.
- Descontar oclusão por móvel da porcentagem.
