# Handoff de testes: suíte de regressão do app LiDAR

26 de dez. de 2026 · @teoria

## Objetivo e princípios

A suíte existe para que nenhuma versão nova meça pior, detecte menos pontos elétricos ou gaste mais memória do que a anterior sem que alguém perceba antes do release. Ela é construída com o próprio app: um modo de gravação captura sessões reais, e o mesmo pipeline de processamento roda sobre essas gravações a cada mudança de código.

Quatro princípios orientam o desenho:

1. Captura e processamento ficam separados. Todo o pipeline (malha, textura, detecção, planta, exportação) aceita dados gravados como entrada, sem depender da câmera ao vivo.
2. Cada ambiente de teste tem gabarito medido à mão. Sem gabarito, o teste só detecta mudança, não diz se a mudança foi para melhor.
3. A comparação é por métrica com tolerância, nunca bit a bit. A malha varia um pouco entre execuções e entre versões do iOS.
4. Toda falha encontrada em campo vira um caso permanente da suíte.

## Arquitetura testável: gravação e replay

O pipeline consome uma interface de fonte de quadros com duas implementações: a sessão ARKit ao vivo e um leitor de sessão gravada. Os módulos de processamento não conhecem a diferença.

Cada quadro entregue pela fonte contém imagem RGB, mapa de profundidade, mapa de confiança, pose da câmera, parâmetros intrínsecos da lente, estado de rastreamento e timestamp.

Uma sessão gravada é uma pasta com esta estrutura:

- `manifest.json` com versão do formato, modelo do aparelho, versão do iOS, versão do app, data e identificador do ambiente
- `frames/` com RGB em HEVC ou JPEG, e profundidade e confiança em binário sem perda
- `poses` com uma linha por quadro: timestamp, matriz de pose, intrínsecos e estado de rastreamento
- `mesh/` com as âncoras de malha do ARKit e seus timestamps, para testar os módulos seguintes isoladamente
- `roomplan.json` com o resultado bruto do RoomPlan, quando usado
- `worldmap` com o `ARWorldMap` serializado ao fim da sessão
- `events` com toques, pausas e anotações do usuário

Há dois modos de replay, e cada um cobre uma parte diferente:

1. Offline, no Mac ou no CI. Um executável de linha de comando lê a pasta e roda o pipeline como biblioteca Swift. Cobre tudo o que vem depois da captura: malha, textura, detecção, planta, entregáveis, exportação.
2. No aparelho. O Xcode reproduz uma sessão ARKit gravada pelo Reality Composer, o que exercita o trecho que depende do próprio ARKit, como relocalização e RoomPlan. Esse replay só roda em aparelho físico. Confirme o procedimento atual na documentação da Apple.

O replay offline precisa dar o mesmo resultado, dentro da tolerância, a cada execução. Fixe sementes aleatórias e evite que a ordem de threads altere a saída. Mude a versão do formato no manifesto sempre que a estrutura da pasta mudar, e mantenha um conversor das versões antigas.

## Modo de teste dentro do próprio app

O app é a ferramenta que produz os casos de teste. Um Modo de teste, disponível em builds internos, grava a sessão, coleta o gabarito no local e empacota tudo para a suíte.

O modo tem seis funções:

1. Gravar a sessão bruta. Uma chave antes do scan liga a gravação no formato descrito acima. A tela mostra o espaço livre em disco, porque uma sessão longa ocupa vários gigabytes.
2. Coletar medidas de referência. Depois do scan, o testador toca dois pontos no modelo e digita a medida real tirada com trena a laser. O app guarda o par (medida do app, medida real).
3. Rotular pontos elétricos. O testador confirma ou rejeita cada detecção e adiciona os pontos que o app não viu, com tipo e posição. O resultado serve de gabarito e de dado de treino.
4. Descrever o ambiente. Etiquetas como parede branca, vidro, pouca luz, escada, mobiliado, mais a condição de iluminação.
5. Exportar o pacote de teste. Um arquivo com a sessão e o `gabarito.json`, enviado por AirDrop, Arquivos ou upload para o repositório da suíte.
6. Reproduzir no aparelho. O testador escolhe uma gravação, roda o pipeline da versão instalada e vê as métricas contra o gabarito na tela.

Em produção existe uma versão reduzida: o botão Reportar problema. Com consentimento explícito do usuário, ele envia a sessão do scan que deu errado para virar caso de teste.

Cuidados deste modo:

- Gravações mostram o interior de imóveis reais. Use ambientes próprios ou com autorização por escrito, e trate os arquivos conforme a LGPD.
- O Modo de teste completo não vai para a build da App Store. Controle por flag de compilação.
- A gravação não pode alterar o comportamento do scan. Meça o custo de memória e de temperatura com a gravação ligada e desligada.

## Ambientes de referência e gabarito

A suíte parte de 10 a 20 ambientes reais, escolhidos para cobrir as condições em que o app costuma errar.

| Ambiente | O que exercita |
| --- | --- |
| Quarto pequeno mobiliado | Caso base, oclusão por móveis |
| Sala ampla integrada à cozinha | Alcance do sensor, cômodo sem fechamento claro |
| Corredor longo | Deriva, pouca textura |
| Escada entre dois andares | Deriva vertical, alinhamento de níveis |
| Banheiro com espelho e box de vidro | Superfícies reflexivas e transparentes |
| Cômodo vazio de paredes brancas | Rastreamento e textura |
| Ambiente com pouca luz | Rastreamento e detecção |
| Cozinha com muitos pontos elétricos | Detecção densa, pontos sobre bancada |
| Escritório com canaleta de rodapé | Classes específicas de detecção |
| Sala com forro rebaixado, sanca e spots | Teto e pontos de luz |
| Percurso em circuito fechado | Deriva acumulada |
| Mesmo ambiente em duas sessões, manhã e noite, com um móvel movido | Relocalização |

Cada ambiente tem um `gabarito.json` versionado com:

- comprimento de cada parede, pé-direito e vãos de portas e janelas, medidos com trena a laser
- área de cada cômodo
- tipo e posição de cada ponto elétrico: parede ou teto, altura do piso, distância até o canto
- altura piso a piso entre andares, e altura e profundidade de três degraus
- incerteza do instrumento usado na medição

Grave cada ambiente em pelo menos dois aparelhos, o mais antigo suportado e o mais recente. Quando possível, peça a duas pessoas diferentes que façam o scan, porque o jeito de andar e de apontar muda o resultado.

Gravações e gabaritos ficam versionados junto com o código, em armazenamento de arquivos grandes como Git LFS ou um bucket com manifesto de hashes.

## Métricas e limites de aprovação

Cada métrica tem dois portões: um limite absoluto e uma tolerância de piora em relação à versão anterior. Os valores abaixo são pontos de partida propostos. Calibre-os depois da primeira rodada completa, quando houver uma linha de base real.

| Métrica | Como medir | Limite inicial proposto |
| --- | --- | --- |
| Erro de medida linear | Diferença entre a medida do app e o gabarito | Média até 2 cm, máximo até 5 cm |
| Erro de área por cômodo | Diferença percentual contra o gabarito | Até 2% |
| Deriva em circuito fechado | Distância entre o ponto inicial e o final | Até 5 cm a cada 30 m de percurso |
| Altura piso a piso | Diferença contra o gabarito | Até 3 cm |
| Cobertura | Parcela da superfície observável capturada | Pelo menos 95%, sem buraco acima de 0,1 m² em parede |
| Detecção elétrica | Precisão e recall por classe | Pelo menos 90% em cada um |
| Posição dos pontos elétricos | Distância entre o ponto detectado e o real | Até 10 cm |
| Relocalização | Taxa de sucesso e tempo até reconhecer | Pelo menos 90% com a mesma iluminação, em até 10 s |
| Memória | Pico durante um scan de 10 minutos | Abaixo do teto do aparelho mais antigo, com 20% de margem |
| Tempo de processamento | Do fim do scan até a planta pronta | Piora de no máximo 10% entre versões |
| Estado térmico | Leitura do sistema ao longo de 10 minutos | Não atingir o nível sério |
| Exportação | Reabrir o arquivo e conferir dimensões | Unidades e escala corretas, diferença de até 1 mm para o modelo |

Registre também, sem portão, o tamanho dos arquivos gerados e o consumo de bateria por scan. Eles servem para acompanhar tendência.

O relatório de cada rodada mostra as métricas por ambiente e por aparelho, e não apenas a média geral. Uma melhora em oito ambientes pode esconder uma piora grave em dois.

## Camadas de teste

A suíte tem seis camadas, da mais rápida à mais cara.

1. Testes unitários das funções puras de geometria: fechar polígono de cômodo, ajustar plano de parede ignorando a faixa do rodapé, projetar ponto 2D para 3D, agrupar detecções duplicadas, achar bordas de buraco, calcular área e perímetro. Rodam a cada commit.
2. Testes sintéticos. Um gerador cria cômodos virtuais com medidas conhecidas e simula profundidade e poses. O gabarito é exato, e o gerador injeta ruído, deriva e buracos controlados para verificar como cada módulo degrada.
3. Regressão com sessões gravadas. O executável de replay processa todas as gravações, calcula as métricas contra o gabarito e compara com a versão anterior. A rodada falha se alguma métrica passar do limite ou piorar além da tolerância.
4. Testes de exportação. Para cada formato (DXF, IFC, OBJ, USDZ, PLY, E57, PDF), um script reabre o arquivo com uma biblioteca independente e confere escala, unidades, camadas e contagem de elementos. No PDF, confere a presença do carimbo, da escala e das cotas.
5. Testes de interface automatizados para os fluxos que não dependem da câmera: criar projeto, revisar pontos elétricos, editar parede, emitir entregável a partir de um projeto de exemplo.
6. Testes de campo. Antes de cada release, uma pessoa escaneia dois ou três ambientes de referência em aparelhos diferentes, com o Modo de teste ligado. O replay não cobre aquecimento real nem comportamento do usuário.

Casos específicos que precisam existir desde o início:

- parede com rodapé alto, verificando que a medida do cômodo não encolhe
- escada, verificando a altura piso a piso e o alinhamento dos andares
- retomada de scan, verificando que a emenda não duplica superfícies e que os pontos elétricos anteriores continuam no lugar
- cômodo com espelho, verificando que o app não cria um cômodo fantasma atrás dele
- sessão interrompida no meio, verificando que o projeto é recuperado
- parede vista só de longe, verificando que ela sai marcada como não verificada para pontos elétricos

Usabilidade não se automatiza. A cada versão com mudança de interface, observe dois ou três arquitetos escaneando sem instrução e anote onde travam.

## Automação e CI

A suíte roda em três frequências.

| Quando | O que roda | Duração alvo |
| --- | --- | --- |
| A cada commit ou pull request | Unitários, sintéticos e um subconjunto de três sessões gravadas curtas | Menos de 10 minutos |
| Toda noite | Regressão completa com todas as sessões, exportação e testes de interface | Sem limite rígido |
| Antes de cada release | Tudo acima, mais o replay no aparelho e os testes de campo | Meio dia de trabalho |

O executável de replay recebe a pasta da sessão e o gabarito e devolve um JSON de métricas. Um segundo script compara esse JSON com o da última versão aprovada e decide se a rodada passa.

A linha de base é o JSON de métricas da última versão publicada, guardado no repositório. Ela só é atualizada por um commit explícito, revisado por outra pessoa, com a justificativa da mudança.

Cada rodada noturna gera um relatório com:

- as métricas por ambiente e por aparelho, com a diferença para a linha de base
- a evolução de cada métrica nas últimas versões
- imagens lado a lado da planta e de duas elevações, versão anterior e atual, para inspeção visual rápida
- a lista de ambientes que pioraram, mesmo dentro da tolerância

Uma rodada que falha bloqueia a fusão do código. Quando a piora é esperada e aceita, por exemplo trocar precisão por velocidade, a decisão fica registrada no commit que atualiza a linha de base.

O replay no aparelho roda em dispositivos físicos ligados a um Mac do time. Mantenha pelo menos o iPhone 12 Pro e o modelo Pro mais recente.

## Testes do modelo de detecção

O modelo de pontos elétricos é testado em dois níveis, porque um modelo bom em imagens soltas pode falhar dentro do pipeline.

No nível de imagem, um conjunto de teste fixo, que nunca entra no treino, mede precisão e recall por classe. A separação entre treino e teste é feita por imóvel, e não por foto, para que o modelo não seja avaliado em paredes que já viu.

No nível de pipeline, as sessões gravadas medem o que chega à planta: pontos encontrados, pontos duplicados, pontos falsos e erro de posição. É esse número que entra no portão de aprovação.

Regras para trocar de modelo:

- Um modelo novo só substitui o anterior se não piorar nenhuma classe além da tolerância, nos dois níveis.
- O arquivo do modelo tem versão, e o manifesto de cada rodada registra qual versão foi usada.
- Toda detecção corrigida pelo usuário na tela de revisão, com consentimento, vira candidata a dado de treino. Toda falha vista em campo vira caso do conjunto de teste.
- O conjunto de teste cobre de propósito os casos difíceis: placa da mesma cor da parede, tomada parcialmente coberta, pouca luz, ângulo rasante, placas cegas e objetos parecidos.
- A conversão para Core ML é testada à parte, comparando as saídas do modelo convertido com as do original nas mesmas imagens.

## Manutenção da suíte e guard-rails

Uma suíte de regressão envelhece. Estas regras mantêm os resultados confiáveis ao longo das versões.

- Não compare malhas, texturas ou arquivos bit a bit. Compare métricas com tolerância.
- Não afrouxe um limite para fazer uma rodada passar. Mudança de limite é um commit separado, com justificativa e revisão.
- Não apague um caso de teste porque ele falha. Se o ambiente deixou de ser válido, marque-o como aposentado, com o motivo.
- Regrave os ambientes de referência quando sair uma versão principal do iOS ou um iPhone Pro novo. O ARKit muda, e uma gravação antiga não revela regressões causadas pelo sistema. Mantenha as gravações antigas para comparar.
- Confira o gabarito antes de culpar o código. Parte das falhas vem de medida anotada errada. Ambientes reformados perdem a validade.
- Um teste que falha de forma intermitente é investigado e corrigido, não repetido até passar. A causa costuma ser falta de determinismo no pipeline.
- A suíte mede o que o usuário recebe. Sempre que possível, a métrica sai do entregável final (a cota na planta, o ponto na elevação) e não de um valor intermediário.
- Cada bug corrigido entra com um teste que falhava antes da correção.
- As gravações são dados pessoais de terceiros. Acesso restrito ao time, sem uso em material de divulgação sem autorização.
- O custo da suíte é acompanhado. Se a rodada noturna passar de algumas horas, divida por aparelho ou reduza a resolução das sessões de menor valor.

A suíte não cobre tudo. Ficam de fora o comportamento do usuário durante a captura, o aquecimento real do aparelho, a qualidade percebida da textura e a clareza da interface. Esses itens dependem dos testes de campo e da observação de usuários.

## Checklist de release e primeiros passos

Antes de publicar uma versão:

- [ ] Unitários e sintéticos passando
- [ ] Regressão completa passando em todos os ambientes e nos dois aparelhos
- [ ] Nenhuma métrica pior que a linha de base além da tolerância, ou piora justificada em commit
- [ ] Arquivos exportados reabertos e conferidos em todos os formatos
- [ ] Modelo de detecção comparado com o anterior, por classe
- [ ] Replay no aparelho executado no iPhone 12 Pro e no modelo Pro mais recente
- [ ] Dois ou três ambientes escaneados em campo com a build candidata
- [ ] Scan de 10 minutos sem encerramento por memória e sem atingir estado térmico sério
- [ ] Retomada de scan testada num ambiente gravado em outro dia
- [ ] Planta e duas elevações inspecionadas visualmente no relatório
- [ ] Linha de base atualizada depois da publicação

A ordem de construção da suíte, começando pelo mínimo que já protege o produto:

1. Definir a interface de fonte de quadros e gravar a sessão bruta no app.
2. Escrever o executável de replay offline, com saída das métricas em JSON.
3. Gravar cinco ambientes com gabarito medido: quarto, sala ampla, corredor, escada e cozinha.
4. Implementar as duas primeiras métricas, erro de medida linear e recall de pontos elétricos, e o script de comparação com a linha de base.
5. Ligar unitários e o subconjunto curto no CI de cada pull request.
6. Acrescentar a rodada noturna e o relatório.
7. Incluir o Modo de teste completo no app, com coleta de gabarito e rotulagem.
8. Ampliar para os demais ambientes, métricas e formatos de exportação.

Os quatro primeiros passos já impedem a maior parte das regressões silenciosas de medida e de detecção.
