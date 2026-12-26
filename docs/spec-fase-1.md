# Spec da fase 1: protótipo de um cômodo

Cobre só o que a fase 1 usa. Onde este texto diz "escolha minha", é uma proposta do Claude, ainda não confirmada.

## Escopo

Entra: escanear um cômodo com RoomPlan, gravar a sessão bruta, refinar as paredes com a profundidade do LiDAR, revisar e emitir a planta baixa cotada em PDF no aparelho.

Fica fora: pontos elétricos, textura, cobertura, vários cômodos num projeto, retomada de scan, DXF, IFC, site. O que mais o app exporta sem rede continua em aberto no plano.

**Término:** erro médio de até 2 cm entre as medidas da planta e a trena, num cômodo real.

## 1. Modelo de dados

`Projeto → Andar → Cômodo → Parede, Abertura`. Os pontos elétricos e a cobertura do cômodo estão em [spec-fases-2-a-4.md](spec-fases-2-a-4.md).

Unidade: metro. Plano da planta: `x` para a direita, `y` para cima, visto de cima (`y = -z` do ARKit). Cantos em ordem anti-horária.

Toda medida carrega valor e origem:

| Origem | Quando |
|---|---|
| `medido` | Saiu de ajuste sobre pontos do LiDAR com cobertura suficiente |
| `deduzido` | Veio do RoomPlan sem confirmação pela profundidade |
| `manual` | O usuário digitou |

- Comprimento de parede só é `medido` se a parede e as duas vizinhas tiveram ajuste.
- Pé-direito só é `medido` se piso e teto apareceram na profundidade.
- Portas e janelas saem sempre `deduzido` na fase 1, porque o tamanho vem do RoomPlan (escolha minha).
- Espessura de parede não é medida; a planta mostra só a face interna.
- Se as paredes não fecham um polígono, o cômodo fica aberto e sem área. O app não completa a parede que faltou.
- Parede curva é aproximada por reta e gera aviso.

## 2. Pacote do projeto

Pasta `<uuid>.lidarproj`:

- `project.json`, com `formatVersion` (hoje 1). Gravação atômica.
- `sessions/<uuid>.lidarsession/`, uma por scan. Quadros brutos nunca saem do aparelho sem ação do usuário.

Um leitor recusa versão maior que a sua, com erro claro, em vez de abrir pela metade.

## 3. Sessão gravada

| Arquivo | Conteúdo |
|---|---|
| `manifest.json` | versão do formato, aparelho, iOS, app, data, política de gravação |
| `poses.jsonl` | uma linha por quadro: índice, tempo, pose, intrínsecos, rastreamento, tamanhos |
| `frames/NNNNNN.depth` | profundidade Float32 em metros, LZFSE (sem perda) |
| `frames/NNNNNN.conf` | confiança UInt8 (0 a 2), LZFSE |
| `frames/NNNNNN.jpg` | RGB, quando a política pede |
| `mesh/<uuid>.mesh` | âncora de malha do ARKit, regravada quando muda |
| `surfaces.json` | paredes e aberturas do RoomPlan em formato próprio, para ler no Mac |
| `roomplan.json` | `CapturedRoom` original |
| `worldmap` | `ARWorldMap` do fim da sessão |
| `walls/` | foto frontal de cada parede, montada depois do scan |
| `marks.jsonl`, `marks/` | pontos elétricos marcados pelo usuário e a foto de cada um |
| `events.jsonl` | início, avisos, quadros perdidos, fim |
| `gabarito.json` | medida de trena por parede e pontos elétricos confirmados |

Matrizes em ordem de coluna. Intrínsecos na resolução da imagem RGB.

**Recuperação:** os arquivos do quadro são gravados antes da linha em `poses.jsonl`. A linha é a confirmação: o que não tem linha é ignorado, e uma última linha cortada também. `surfaces.json` é regravado durante o scan, então uma sessão interrompida ainda gera planta.

**Política de gravação** (`RecordingPolicy`): quadros por segundo, RGB a cada quantos quadros e retenção (`manter` ou `apagarAposProcessar`). O padrão da fase 1 é 5 por segundo, RGB a cada 2, manter.

## 4. Fonte de quadros

`FrameSource.frames()` devolve uma sequência assíncrona de `Frame`. Há duas implementações: `ARFrameSource` (ao vivo, no app) e `RecordedSession` (no pacote, roda no Mac). O processamento só conhece o protocolo.

Se o consumidor atrasa, a fonte ao vivo descarta quadros e a gravação registra quantos. A gravação lê a mesma fonte.

## 5. Processamento

1. Descartar pixels com confiança 0, abaixo de 0,3 m ou acima de 5 m.
2. Por parede, usar só pontos a até 10 cm do plano do RoomPlan, fora dos 20 cm junto ao piso e ao teto, e fora dos vãos.
3. Achar a distância mais frequente em cada coluna de 5 cm e ajustar uma reta robusta (Theil-Sen) sobre as colunas. Exige 30% das colunas.
4. Unir as pontas das paredes a até 30 cm uma da outra. O canto é a interseção das retas.
5. Pé-direito: picos de altura perto do piso e do teto do RoomPlan.

Os números são pontos de partida, reunidos em `ProcessingParameters`. `depthScale` permite calibrar o sensor.

## 6. Telas e erros

Projetos → Scan → Revisão → PDF. O PDF só é emitido depois da revisão.

| Situação | O que o app faz |
|---|---|
| Sem LiDAR | Explica e não oferece o scan |
| Câmera negada | Explica e abre os Ajustes |
| Menos de 5 GB livres | Avisa antes do scan |
| Profundidade não chega | Avisa no scan; medidas saem como `deduzido` |
| Aparelho quente | Reduz os quadros pela metade; o RoomPlan encerra se passar do limite |
| Scan interrompido | A sessão aparece como recuperável |
| Cômodo não fecha | Revisão e PDF mostram "cômodo aberto", sem área |

## 7. Testes

| Requisito | Teste |
|---|---|
| Erro abaixo de 2 cm | Cômodo sintético com ruído; depois trena, em cômodo real |
| Rodapé não encolhe o cômodo | Sintético com rodapé de 2 cm |
| Sessão interrompida é recuperável | Linha cortada em `poses.jsonl` |
| Ao vivo e gravado dão o mesmo resultado | Mesmos quadros pelas duas vias |
| Planta não sai espelhada | Cômodo em L |
| PDF na escala certa | Reabrir o PDF e conferir textos e tamanho |

## Em aberto, para o usuário

- A versão pública grava sempre a sessão bruta, como diz o handoff de construção, ou só o modo de teste grava, como diz o de testes?
- O que o app exporta sem rede além desta planta.

## A conferir em aparelho

O RoomPlan controla a configuração do ARKit. [Relatos no fórum da Apple](https://developer.apple.com/forums/thread/763400) mostram `sceneDepth` vazio com sessão própria, e reaplicar a configuração depois do início como contorno. O app faz isso e registra o resultado em `events.jsonl`. Não há confirmação de que a malha do ARKit chegue junto.
