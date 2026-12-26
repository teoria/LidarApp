# Plano da spec: app de levantamento 3D com LiDAR

26 de dezembro de 2026

Versão em texto do Whiteboard "Plano da spec". Os dois handoffs que este plano toma como base estão nesta mesma pasta: `handoff-construcao.md` e `handoff-testes.md`.

## Formato

Uma spec-mestre curta e estável, mais uma spec por fase, escrita logo antes de cada fase começar.

Primeiro só o app: ele coleta, processa, visualiza e exporta artefatos pequenos. O site, que guardará os projetos na conta do usuário e fará a exportação completa, vem depois e ganha spec própria.

## Ordem de escrita

1. Decisões fechadas (feito em 26/12/2026).
2. Spec-mestre do app (próximo passo).
3. Specs das fases 1 e 3, protótipo de um cômodo e suíte de regressão. São escritas juntas porque dividem o formato de gravação.
4. Spec da fase 2, pontos elétricos.
5. Specs das fases 4 a 8, uma por vez, calibradas pelas anteriores.
6. Depois do app: spec do site.

## Decisões fechadas

| Decisão | Fechado |
|---|---|
| Versão mínima de iOS | iOS 18 |
| CAD e BIM | DXF e IFC próprios, sem licença de DWG/RVT |
| Processamento | Pesado no aparelho; exportação completa no site, sem GPU |
| Simbologia elétrica | Símbolos da NBR 5444 com legenda, sem citar a norma (cancelada pela ABNT em 2014) |
| Dados de treino | Fotos próprias, a tirar e rotular; primeira versão com dataset público |
| Plano grátis | Scan grátis, exportação paga |
| O que o app envia ao site | Só o modelo processado; quadros brutos ficam no aparelho |
| Quando o app envia | Envio manual, com confirmação do que sobe |
| O que se constrói primeiro | Só o app; o site vem depois |

## Decisão em aberto

Quais artefatos o app exporta sozinho, sem rede. Opções levantadas:

- Mínimo: planta baixa cotada em PDF.
- Com o diferencial: planta baixa, planta de pontos elétricos e elevações em PDF.
- Com CAD: os anteriores mais DXF.

IFC, nuvem de pontos, quantitativos e relatório de vistoria esperam o site em qualquer uma das três.

## A spec-mestre do app contém

- Modelo de dados: Projeto → Andar → Cômodo → Parede, Abertura, Ponto elétrico, com a origem de cada campo (medido, deduzido ou manual).
- Pacote do modelo: formato em que o app salva o projeto. O site vai recebê-lo depois, então nasce versionado.
- Sessão gravada: formato em disco e fonte de quadros, ao vivo ou gravada.
- Contratos entre os módulos do app: entrada, saída e erros.
- Requisitos não funcionais: iPhone 12 Pro como alvo, memória, estado térmico, offline.
- Guard-rails numerados, cada um testável.
- Rastreabilidade: requisito → teste.

Fora desta spec: contas, envio e site.

## Cada spec de fase contém

- Escopo e o que fica de fora
- Telas, estados e erros
- Algoritmos com parâmetros iniciais
- Critério de aceite numérico
- Casos de teste e ambientes de referência

## Lacunas do handoff de construção a cobrir

- Não há modelo de dados nem formato de arquivo do projeto.
- "Precisão e recall de 90%" não diz a tolerância de posição nem o que conta como acerto.
- As fases 4 a 8 não têm critério numérico de término.
- As telas estão listadas sem estados nem tratamento de erro.

## O que a divisão app e site muda no handoff de construção

O handoff foi escrito com tudo no aparelho e ainda não foi atualizado.

- Guard-rail de offline: "emitir o PDF sem rede" vale só para os artefatos que o app exporta.
- Privacidade: o modelo texturizado e as fotos anexadas mostram o interior do imóvel mesmo sem os quadros brutos. A spec do site precisa de retenção, exclusão nos dois lados e local de hospedagem (LGPD).
- Exportação paga: o bloqueio fica no site.
- DXF e IFC: passam a ser escritos no servidor.
- Link para o cliente: vira função do site.

## A decidir na spec do site

- Linguagem e hospedagem do servidor.
- Se o site também edita o modelo ou só exporta.

## Pontos a conferir

- Detecção de escadas no RoomPlan: há relatos no fórum da Apple de escadas que deixaram de aparecer na versão 2 do framework.
- Dataset público para a primeira versão da detecção: ainda não foi escolhido. Precisa de licença para uso comercial, e o critério de 90% deve ser medido num conjunto de teste só com fotos brasileiras.
