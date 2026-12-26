# Handoff de construção: app de levantamento 3D com LiDAR

26 de dez. de 2026 · @teoria

## Visão do produto e escopo

O app roda em iPhone e iPad Pro com LiDAR, escaneia ambientes internos e entrega, ainda na obra, o levantamento cadastral pronto para o arquiteto: planta cotada, elevações de parede com textura real, planta de pontos elétricos e planilha de quantitativos.

O público é quem levanta imóveis existentes para reforma: arquitetos, designers de interiores, engenheiros e empreiteiros. O ganho que o produto promete é eliminar o redesenho em CAD depois da visita.

Dentro do escopo:

- malha 3D texturizada de paredes, piso e teto
- vários cômodos e andares no mesmo projeto, com escadas
- detecção automática de tomadas, interruptores, pontos de luz e quadro de distribuição
- retomada de um scan em outra sessão, completando áreas que faltaram
- exportação para CAD, BIM, nuvem de pontos e PDF em prancha

Fora do escopo:

- fiação, eletrodutos e tubulação embutidos, que nenhum sensor do iPhone enxerga
- associação automática de pontos a circuitos e disjuntores (entrada manual)
- projeto elétrico completo; o entregável é a planta de pontos existentes
- precisão de levantamento topográfico; o erro esperado é de 1 a 2 cm
- escaneamento de objetos pequenos por fotogrametria
- Android na primeira versão (ver Questões em aberto)

## Referências comerciais

Nenhum app atual entrega planta de pontos elétricos nem elevações automáticas de parede. Os recursos abaixo são os que vale reproduzir, com o limite conhecido de cada um.

| App | O que aproveitar | Limite observado |
| --- | --- | --- |
| [Polycam](https://learn.poly.cam/hc/en-us/articles/36655587097620-How-to-Use-Space-Mode) | Space Mode com vários andares numa sessão, [ferramenta Extend](https://learn.poly.cam/hc/en-us/articles/36635635851924-How-to-Use-the-Extend-Tool-in-Space-Mode) para retomar um scan salvo, planta 2D e 3D geradas do scan, DXF em camadas, processamento local com opção de nuvem | Usuários reclamam de falta de instruções e orientação; plantas só no plano Business |
| Scaniverse | Captura em um toque, processamento no aparelho, gaussian splats para visualização fotorrealista | Sem planta baixa nem saída CAD |
| 3D Scanner App | Malha texturizada com reprocessamento em resolução maior depois do scan | Queixas de textura falhando e objetos pequenos |
| [magicplan](https://help.magicplan.app/auto-scan-your-floor-plan) | Projeto organizado por andares, Auto-Scan sobre o RoomPlan, objeto de escada ligando níveis, relatórios e orçamento | Sem malha texturizada; escadas e ambientes abertos pedem correção manual |
| [Canvas](https://apps.apple.com/us/app/canvas-lidar-3d-measurements/id1169235377) | Saída para Revit, SketchUp, Archicad, Vectorworks, AutoCAD e PDF | A conversão para CAD é um serviço com prazo, não sai na hora |
| [SiteScape](https://apps.apple.com/app/id1524700432) | Nuvem de pontos colorida, exportação E57, foco em obra | Sem textura contínua nem planta |
| [Dot3D](https://apps.apple.com/app/id1641016966) | Fechamento de loop para corrigir deriva, alvos de referência, tudo processado no aparelho | Voltado a nuvem de pontos, curva de aprendizado maior |
| [Metaroom](https://apps.apple.com/app/metaroom/id1637077163) | Notas, fotos e anotações durante o scan; detecção de portas, janelas e móveis | Exportação depende de assinatura do workspace |
| KIRI Engine | Combinação de LiDAR com fotogrametria para superfícies de pouca textura | Foco em objetos |

Notas na App Store em maio de 2026, como indicador de satisfação geral: Scaniverse 4,8 (11 mil avaliações), Polycam 4,6 (5 mil), 3d Scanner App 4,5 (15 mil), segundo o [levantamento da AppsHunter](https://appshunter.io/ios/topics/3d-photo-scanning). Não existe ranking independente de usabilidade. Uma [análise da Engineering.com](https://www.engineering.com/?p=46266) rebaixou um app por não mostrar a malha pintada confirmando o que já foi escaneado, o que reforça o item de cobertura visual deste handoff.

As descrições de recursos vêm, em parte, das páginas dos próprios fabricantes. Antes de copiar um comportamento, teste o app.

## Arquitetura técnica e SDKs

O app inteiro pode ser construído com os SDKs nativos da Apple. O único custo obrigatório é o Apple Developer Program (US$ 99 por ano). Servidor com GPU só entra se houver processamento em nuvem.

| Módulo | Responsabilidade | Base |
| --- | --- | --- |
| Captura | Sessão AR, quadros RGB, profundidade, confiança e pose | ARKit com `sceneDepth` e reconstrução de cena |
| Gravação | Persistência incremental da sessão bruta em disco | Formato próprio, descrito no handoff de testes |
| Geometria | Malha, classificação de superfícies, planos de parede, buracos | `ARMeshAnchor` e código próprio |
| Cômodos | Paredes, portas, janelas e aberturas paramétricas | RoomPlan |
| Textura | Seleção de quadros, projeção sobre a malha, atlas | Código próprio com Metal |
| Detecção | Pontos elétricos nos quadros RGB | Core ML e Vision |
| Alinhamento | Relocalização, refinamento por ICP, andares | `ARWorldMap` e código próprio |
| Cobertura | Grade de voxels e mapa de qualidade por parede | Código próprio |
| Entregáveis | Planta, elevações, cortes, quantitativos, relatório | Código próprio e PDFKit |
| Exportação | OBJ, USDZ, PLY e STL; DXF, IFC e E57 | Model I/O para os quatro primeiros; os demais por escrita própria ou biblioteca aberta |

Regra estrutural: todo módulo depois da Captura recebe uma fonte de quadros abstrata, que pode ser a sessão ao vivo ou uma sessão gravada. Sem isso a suíte de regressão não funciona.

O que a Apple não entrega e precisa ser escrito:

- textura, porque a malha do ARKit vem sem cor
- correção de deriva em áreas grandes, porque o ARKit não faz fechamento de loop global
- alinhamento entre andares
- planta baixa a partir da malha, nos casos em que o RoomPlan não fecha o cômodo

Bibliotecas abertas como Open3D e PCL economizam tempo em nuvem de pontos e ICP. Confira a licença de cada uma antes do uso comercial.

Aparelhos suportados: iPhone 12 Pro ou mais novo da linha Pro, e iPad Pro de 2020 em diante. O app verifica o LiDAR em tempo de execução e explica a limitação em aparelhos sem o sensor.

Os nomes de API citados aqui vêm de conhecimento geral do ARKit e do RoomPlan. Confirme assinaturas e disponibilidade na documentação da Apple para a versão de iOS alvo antes de implementar.

## Pipeline de captura

A captura roda em sete passos, os seis primeiros em tempo real e o último ao finalizar o scan.

1. Rastrear a pose do aparelho com a odometria visual-inercial do ARKit.
2. Ler profundidade e confiança de cada quadro e descartar os pixels de baixa confiança.
3. Fundir os quadros na malha e classificar as superfícies em parede, piso, teto, porta e janela.
4. Guardar quadros-chave RGB para a textura, escolhidos por nitidez, ângulo e área nova coberta.
5. Rodar a detecção de pontos elétricos nos quadros-chave.
6. Atualizar o mapa de cobertura e o retorno visual ao usuário.
7. Ao finalizar, ajustar os planos de parede, texturizar, gerar a planta e os entregáveis.

A sessão bruta é gravada em disco de forma incremental desde o primeiro quadro. Um scan interrompido por falta de memória, ligação ou bateria precisa ser recuperável.

### Paredes e rodapé

Ao ajustar o plano de cada parede, ignore os 15 a 20 cm acima do piso e a faixa equivalente junto ao teto. O rodapé avança de 1 a 2 cm e, se entrar no ajuste, encolhe o cômodo em até 4 cm somando os dois lados. Sancas e rodatetos causam o mesmo efeito em cima.

O rodapé não é mapeado como objeto. A metragem linear sai do perímetro das paredes menos os vãos de porta. Tipo, altura e material ficam como atributos opcionais do cômodo, preenchidos pelo usuário.

### Teto

O teto é capturado como superfície real da malha. O RoomPlan só fornece o pé-direito e assume teto plano, o que perde forro rebaixado, sanca, viga aparente e teto inclinado. A planta de forro combina as paredes do RoomPlan com a malha classificada como teto.

Teto branco e liso prejudica o rastreamento quando ocupa o quadro inteiro. A interface orienta o usuário a manter um trecho de parede visível enquanto aponta para cima.

### Escadas e andares

A escada é escaneada como qualquer superfície e é ela que liga fisicamente os andares no modelo. Os riscos são a deriva vertical, os degraus repetitivos que confundem o rastreamento e a oclusão entre degraus.

O fluxo guiado para dois andares segue esta ordem:

1. Começar pelo térreo e concluir quase todo o andar.
2. Escanear bem o pé da escada e o entorno, criando uma âncora.
3. Subir devagar, de frente, pegando degraus e paredes no mesmo quadro.
4. Parar no meio e girar para capturar laterais e o teto sobre a escada.
5. Escanear o patamar superior antes de seguir para os cômodos.

Cada andar é uma entidade do projeto, com cota de nível própria e um `ARWorldMap` próprio. Depois do scan, o app confere a altura piso a piso e avisa se os andares ficaram desalinhados.

### Textura

A textura vem das fotos projetadas sobre a malha. A resolução da malha é de centímetros, então a nitidez depende da seleção de quadros. Paredes lisas e brancas tendem a sair borradas ou com emendas; iluminação uniforme e movimento lento reduzem o problema.

### Limites do sensor

O alcance útil é de cerca de 5 m e o mapa de profundidade tem 256 por 192 pixels. Vidro, espelho, superfícies pretas ou brilhantes e sol direto geram buracos ou geometria falsa. O app trata essas regiões como incerteza declarada, sem inventar superfície.

## Cobertura e relocalização

O ARKit não informa quando um ambiente está completo. O app calcula a cobertura combinando cinco sinais.

1. Malha pintada em tempo real sobre a imagem da câmera. O que está colorido foi capturado.
2. Fechamento do cômodo. As paredes formam um polígono fechado com piso associado; paredes abertas aparecem destacadas.
3. Buracos na malha. Arestas que pertencem a um único triângulo formam o contorno de um buraco; os maiores que 0,1 m² são sinalizados.
4. Grade de voxels de 5 a 10 cm, com cada célula marcada como ocupada, livre ou desconhecida. Células desconhecidas vizinhas de células livres indicam para onde o usuário ainda precisa apontar, e a proporção delas vira a porcentagem de progresso.
5. Qualidade por região: número de observações, menor distância, ângulo de visada e confiança da profundidade. O resultado é um mapa de calor em três níveis.

O teto e a faixa inferior das paredes entram no cálculo. Áreas atrás e embaixo de móveis são oclusão esperada e não contam como falha. A porcentagem exibida é sempre relativa ao que era observável.

Para a parte elétrica existe um critério adicional: cada trecho de parede precisa ter sido visto de frente, a 1 ou 2 m. Paredes que não atingem isso ficam marcadas como não verificadas para pontos elétricos.

### Retomar um scan

O usuário pode voltar a um ambiente já escaneado e completar o que faltou. O mecanismo é a relocalização do ARKit.

1. Ao fim de cada sessão, o app salva o `ARWorldMap` junto com a malha.
2. Na retomada, o app carrega o mapa e mostra uma foto do ponto onde o scan anterior terminou, pedindo que o usuário aponte para lá.
3. A captura só é liberada depois que o ARKit confirma a relocalização.
4. Um ICP entre a malha nova e a antiga, na região de sobreposição, corrige os centímetros de erro da emenda.
5. A malha antiga aparece já colorida, com os buracos destacados.

Quando a relocalização não acontece em alguns segundos, o app oferece alinhamento manual por dois ou três pontos em comum, ou um scan separado para registrar depois.

Em áreas repetidas, o dado de melhor qualidade substitui o anterior. Somar os dois gera superfícies duplicadas.

A relocalização falha com iluminação diferente, móveis movidos, paredes sem textura e cômodos idênticos. O app avisa o usuário para manter as mesmas luzes acesas. Os pontos elétricos já detectados continuam no lugar depois do alinhamento, e um segundo scan apenas confirma os existentes e acrescenta os novos.

## Planta de pontos elétricos

A detecção é feita pela câmera. O LiDAR não distingue tomadas e interruptores, que ficam quase rentes à parede, e o RoomPlan não tem essa categoria. O LiDAR entra depois, para posicionar no espaço o que a câmera encontrou.

O fluxo tem cinco etapas:

1. Um modelo de detecção de objetos em Core ML roda nos quadros-chave.
2. O centro de cada detecção é projetado para o 3D pelo mapa de profundidade ou por raycast do ARKit.
3. O ponto é associado à parede ou ao teto mais próximo, com altura do piso e distância até os cantos.
4. Detecções próximas da mesma classe são agrupadas num único ponto, que só é aceito depois de aparecer em vários quadros.
5. Cada ponto é desenhado na planta e nas elevações com a simbologia brasileira.

Classes iniciais do modelo: tomada, interruptor, conjunto tomada e interruptor, ponto de luz no teto, arandela, spot embutido, ventilador de teto, quadro de distribuição, ponto de ar-condicionado, placa cega, sensor de presença e canaleta de rodapé.

O modelo é treinado com fotos de instalações brasileiras: padrão NBR 14136, placas 4x2 e 4x4, marcas vendidas no país. Modelos treinados com tomadas de outros padrões erram bastante aqui.

O app não determina sozinho três coisas, e a interface deixa isso explícito:

- o caminho de eletrodutos e fiação dentro da parede
- a qual circuito e disjuntor cada ponto pertence
- tensão, corrente e bitola

Para essas informações há campos de preenchimento manual por ponto.

Antes de fechar a planta, o usuário passa por uma tela de revisão que lista cada detecção com a foto recortada, para confirmar, corrigir o tipo ou descartar. Placas cegas, sensores e ganchos geram falsos positivos frequentes. Pontos escondidos por móveis são adicionados à mão, tocando na parede em AR.

Tomadas baixas ficam a cerca de 30 cm do piso, na faixa mais mal capturada. O fluxo de captura inclui uma passada com o aparelho inclinado para baixo ao longo das paredes e outra apontando para o teto, que as pessoas tendem a esquecer. Luminárias acesas estouram a imagem, então a exposição precisa ser tratada nessa passada.

## Interface e usabilidade

A reclamação mais comum nos apps atuais é a falta de orientação durante a captura. A interface deste app conduz o usuário do início do scan até o PDF emitido.

### Antes do scan

- Criar o projeto com nome, endereço e andares previstos.
- Mostrar uma lista curta de preparo: acender as luzes, abrir as portas internas, afastar o que cobre tomadas.
- Avisar quando o aparelho não tem LiDAR, está com pouco espaço em disco ou com bateria baixa.

### Durante o scan

- Malha pintada sobre a câmera, com cor diferente para área de baixa qualidade.
- Avisos curtos e um de cada vez: mova mais devagar, afaste-se, aproxime-se, rastreamento perdido, volte para uma área já escaneada.
- Minimapa em planta que cresce conforme o usuário anda, com as paredes abertas em destaque.
- Marcadores sobre cada ponto elétrico detectado, para o usuário ver na hora o que o app encontrou.
- Botão único para foto com nota de voz, ancorada no local onde foi tirada. A fala é transcrita.
- Nomear o cômodo ao entrar nele, com sugestões prontas (sala, cozinha, quarto, banheiro).
- Pausar e retomar sem perder a sessão.
- Indicador de progresso por cômodo, incluindo teto e faixa inferior das paredes.
- Passos guiados na escada, conforme o fluxo da seção de captura.

### Depois do scan

- Tela de pendências antes de sair do local: paredes não verificadas, buracos, cômodos abertos, andares desalinhados.
- Revisão dos pontos elétricos com foto recortada.
- Edição manual de paredes, portas e janelas detectadas errado, direto na planta.
- Medição entre dois pontos no modelo e marcação de cotas a confirmar com trena.
- Calibração opcional com uma medida de referência digitada pelo usuário.
- Prévia de cada entregável antes de emitir.

### Entrega

- Emissão do PDF no próprio aparelho, sem depender de rede.
- Modelo de prancha do escritório configurado uma vez: carimbo, logotipo, escala, camadas.
- Link de compartilhamento que abre o modelo no navegador do cliente.

### Regras gerais

- O app funciona offline. Obra costuma ter sinal ruim.
- Texto em português do Brasil, unidades métricas.
- Operação com uma mão, com os controles principais ao alcance do polegar.
- Todo dado medido e todo dado deduzido aparecem com estilos diferentes nas telas e nos entregáveis.
- Retorno tátil e sonoro para eventos que o usuário não está olhando, como perda de rastreamento.

## Entregáveis automáticos e exportação

O arquiteto sai da obra com os entregáveis emitidos. Cada um é gerado do modelo, passa por uma prévia e pode ser corrigido antes da emissão.

| Entregável | Conteúdo | Saída |
| --- | --- | --- |
| Planta baixa cotada | Paredes, portas, janelas, cotas, níveis, nomes e áreas dos cômodos, em prancha com carimbo, escala e norte | PDF, DXF/DWG em camadas |
| Elevações internas | Vista ortogonal de cada parede com a textura real, cotas de vãos e peitoris, pontos elétricos marcados | PDF, DXF, imagem |
| Cortes | Seção gerada a partir de uma linha traçada na planta | PDF, DXF |
| Planta de forro | Contorno do teto, rebaixos, pontos de luz | PDF, DXF |
| Planta de pontos elétricos | Posição, tipo e altura de cada ponto, com legenda | PDF, DXF, planilha |
| Quadro de áreas e quantitativos | Piso, parede descontando vãos, forro, rodapé linear, contagem de portas, janelas e pontos | XLSX, CSV |
| Relatório de vistoria | Fotos e notas por cômodo, com planta de localização | PDF |
| Modelo BIM | Paredes, portas e janelas como elementos editáveis | IFC |
| Malha texturizada | Modelo 3D para visualização e referência | OBJ, USDZ, GLB |
| Nuvem de pontos | Pontos coloridos para sobrepor ao projeto | E57, PLY |
| Link para o cliente | Modelo navegável no navegador, com medidas e comentários | URL |

A elevação automática de cada parede é o entregável de maior economia de tempo e o que os apps atuais atendem pior. Ela e a planta de pontos elétricos são o diferencial do produto.

Regras de exportação:

- Os arquivos abrem limpos no AutoCAD, no Revit e no SketchUp, com unidades em metros ou milímetros declaradas e camadas nomeadas de forma consistente.
- A representação gráfica segue a NBR 6492, e a simbologia elétrica segue o padrão usado no mercado brasileiro.
- Toda cota emitida vem do modelo revisado. Cotas marcadas como a confirmar em campo aparecem com estilo distinto.
- O modelo de prancha do escritório é configurado uma vez e aplicado a todos os projetos.
- Com dois scans alinhados do mesmo imóvel, o app gera a comparação entre visitas para acompanhar a obra.

## Guard-rails

Estas regras valem para todo o código e para toda a interface. Uma mudança que viole alguma delas precisa de decisão explícita, não entra por omissão.

### Precisão e honestidade do dado

- O app nunca promete precisão de levantamento profissional. O erro declarado é de 1 a 2 cm, e a tela de exportação informa isso.
- Dado medido e dado deduzido são distinguidos em todas as telas e arquivos. O pé-direito vindo do RoomPlan, a parede atrás de um armário e o teto assumido plano são deduções.
- O app não inventa superfície onde o sensor não viu. Buracos por vidro, espelho ou oclusão ficam como buracos sinalizados.
- Parede sem detecção não significa parede sem tomada. Sem cobertura adequada, a parede sai como não verificada.
- Nenhum entregável é emitido sem passar pela tela de revisão.
- Medidas críticas para marcenaria e esquadrias recebem o aviso de conferência com trena.

### Segurança elétrica

- A planta mostra pontos visíveis. O app declara, na tela e no PDF, que não representa fiação embutida, circuitos nem carga.
- O app não sugere que é seguro furar, cortar ou demolir um trecho de parede com base no scan.
- Tensão, corrente e circuito só aparecem quando o usuário preencheu.

### Responsabilidade profissional

- A responsabilidade técnica pelo levantamento é do profissional que assina. O app é a ferramenta de medição.
- Sugestões de patologia geradas por IA, como possível infiltração ou fissura, aparecem como hipótese a confirmar e nunca como laudo.
- O app não declara conformidade com norma. Ele segue a representação da norma, e a verificação é do profissional.

### Privacidade e dados

- Scans de interiores registram pessoas, documentos, telas e a rotina de uma casa. O processamento é local por padrão.
- O envio para a nuvem exige consentimento explícito e informa o que sobe.
- O link de compartilhamento tem expiração e pode ser revogado.
- O tratamento de dados segue a LGPD, com exclusão do projeto disponível ao usuário.
- Sessões só viram caso de teste com autorização.

### Estabilidade em campo

- A sessão é gravada em disco de forma incremental. Nenhuma falha pode apagar mais do que os últimos segundos de scan.
- O app monitora memória e estado térmico e reduz a carga (menos quadros-chave, detecção mais espaçada) antes que o sistema o encerre.
- O app trata todos os estados de rastreamento do ARKit e orienta a relocalização.
- Tudo o que é necessário para escanear e emitir o PDF funciona sem rede.
- O aparelho mais antigo suportado, o iPhone 12 Pro, é o alvo de desempenho.

### Arquitetura

- Nenhum módulo de processamento depende da sessão ao vivo. Todos aceitam uma sessão gravada.
- Nenhuma mudança no pipeline entra sem rodar a suíte de regressão descrita no handoff de testes.
- Um modelo de detecção novo só substitui o anterior depois de comparado no conjunto de teste fixo.
- Bibliotecas de terceiros entram com a licença verificada para uso comercial.

## Fases de entrega

A ordem abaixo coloca primeiro o que valida a ideia com menos código próprio. Cada fase termina com um critério verificável.

1. Protótipo de um cômodo. RoomPlan para a geometria, malha do ARKit, gravação da sessão bruta e exportação da planta em PDF. Termina quando um cômodo escaneado gera planta cotada com erro médio de até 2 cm contra a trena.
2. Pontos elétricos. Modelo de detecção, projeção para o 3D, agrupamento, tela de revisão e planta de pontos. Termina quando a detecção atinge precisão e recall de 90% nos ambientes de referência.
3. Suíte de regressão. Modo de teste, replay offline, primeiros cinco ambientes com gabarito e execução no CI. A partir daqui nenhuma fase avança sem a suíte verde.
4. Cobertura e orientação. Malha pintada, minimapa, mapa de qualidade, avisos de captura e tela de pendências.
5. Textura e elevações. Seleção de quadros, projeção, atlas e elevação automática de cada parede com os pontos elétricos.
6. Vários cômodos, andares e retomada. Projeto com andares, fluxo guiado de escada, `ARWorldMap` por andar, relocalização e refinamento por ICP.
7. Entregáveis completos. Cortes, forro, quantitativos, relatório de vistoria, prancha configurável, DXF e IFC.
8. Compartilhamento. Link para o cliente e, se houver demanda, processamento em nuvem.

Antes de fechar o escopo da fase 7, acompanhe três ou quatro arquitetos num levantamento real e cronometre onde o tempo vai. A prioridade entre entregáveis varia entre quem faz residencial, comercial e laudo.

## Questões em aberto

- Android. Não há equivalente de mercado ao LiDAR dos iPhones Pro. Alguns aparelhos tiveram sensor ToF, e a [Depth API do ARCore](https://developers.google.com/ar/devices) estima profundidade por movimento na maioria dos aparelhos ativos, com precisão menor. Também não existe um equivalente nativo ao RoomPlan. Falta decidir se haverá uma versão Android com escopo reduzido e quais modelos atuais ainda trazem ToF.
- Normas. A NBR 5444, de símbolos gráficos para instalações elétricas prediais, é a referência de simbologia usada no mercado, mas consta como cancelada pela ABNT. Confirme a situação dela e os requisitos da NBR 6492 e da NBR 16280 com um arquiteto e um engenheiro eletricista antes de citar normas no produto.
- Dados de treino. Falta definir a origem das fotos de instalações brasileiras para o modelo de detecção e quem rotula.
- Formatos proprietários. DWG e RVT não têm especificação aberta. Falta decidir entre gerar DXF e IFC, que os programas importam, ou licenciar uma biblioteca.
- Processamento em nuvem. Falta decidir se entra no produto, com o custo de GPU e as implicações de privacidade.
- Modelo de negócio. Os concorrentes cobram por assinatura e restringem a exportação ao plano pago. Falta definir o que fica gratuito.
- APIs da Apple. Os recursos de ARKit e RoomPlan citados precisam ser conferidos na documentação da versão de iOS alvo, incluindo a detecção de escadas e o suporte a vários andares do RoomPlan.
- Limites de aprovação. Os números de erro e de detecção deste handoff e do handoff de testes são propostas iniciais, a calibrar com as primeiras medições reais.
