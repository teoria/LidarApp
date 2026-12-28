# Decisões do app

Escolhas feitas entre 26 e 27 de dezembro de 2026, sem você por perto. Cada linha diz o que ficou, o que mais dava para fazer e como voltar atrás. As do servidor estão em [decisoes-servidor.md](decisoes-servidor.md).

## Para você rever primeiro

1. **Nada disto rodou num iPhone ainda.** O que existe são testes automáticos, o Simulador e uma gravação sua reprocessada no Mac, com parte dos quadros. O teste que vale é escanear de novo e conferir com a trena.
2. **Sua frase "quando uma parede for vista pelo sensor outra vez" veio sem o fim.** Entendi assim: a segunda vista confere a primeira, e a diferença serve para corrigir a posição. O app não apaga a medida antiga nem fica só com a nova.
3. **Viga sem resposta impede a entrega.** O app acha a viga e você confirma ou descarta. Até lá não sai planta final, DXF nem IFC.
4. **Porta e janela agora podem sair como medidas,** sem asterisco, quando o LiDAR vê bem as duas bordas. Antes saíam sempre como deduzidas. Confira algumas com a trena antes de confiar nelas para esquadria.
5. **O vídeo dentro do app não tem voz.** A voz do Mac é licenciada só para uso pessoal, e o app pode ser distribuído. A versão narrada fica só com você.
6. **No servidor,** veja a lista no alto de [decisoes-servidor.md](decisoes-servidor.md): prazo de guarda, senha esquecida, pagamento e revisão por advogado.

## Mapeamento

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| Cada passagem do sensor por uma parede é guardada em separado. Quatro segundos sem ver a parede começam outra | Somar tudo, como antes | Somadas, duas passagens deslocadas viravam uma parede no lugar errado | `visitGap` em `ProcessingParameters` |
| A posição final é a mediana das passagens, com peso igual | Ficar com a mais nova, ou com a de mais pontos | Ficar parado diante de uma parede não a torna mais certa | `WallFitter.fit` |
| As paredes revistas corrigem o caminho do iPhone, em intervalos de 2 segundos | Só avisar | Numa gravação sua, o erro mediano em trechos que não entraram na conta caiu de 2,0 para 1,1 cm | `correctsDrift = false` |
| As tomadas marcadas e as fotos das paredes recebem a mesma correção | Corrigir só as paredes | Senão, a tomada ficaria fora do lugar na parede corrigida. Vale para marcações feitas a partir desta versão | `DriftCorrection.apply` |
| Correção acima de 25 cm é descartada | Aplicar sempre | Diferença desse tamanho é mapa quebrado, e corrigir pioraria | `RoomProcessor.drift` |
| Acima de 4 cm entre passagens, o app diz em quais paredes | Mostrar sempre | Abaixo disso é o erro comum do sensor | `moved`, em `RoomProcessor` |
| O app pede para voltar ao começo quando você finaliza a mais de 2 m dele | Impedir de finalizar | Rever as primeiras paredes é o que permite a correção. Às vezes não dá para voltar, então é só um pedido | `isFarFromStart`, em `ScanController` |

## Esquadro, paralelismo e cantos

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| Parede é endireitada só se a ponta andar até 2,5 cm e o giro for menor que 3 graus | Pôr tudo em esquadro | Parede torta existe. Escondê-la faria um armário não caber | `Squaring.limit` e `base` |
| Toda parede é comparada com a oposta. Acima de 3 cm na ponta, vira aviso | Forçar o paralelismo | O mesmo motivo. O aviso manda conferir as diagonais com a trena | `RoomProcessor`, avisos |
| A oposta é a parede de frente mais próxima, a mais de 50 cm | A mais longa | Em cômodo em L, a mais longa pode nem estar de frente | `Squaring.opposite` |
| Pontas a até 30 cm se unem no cruzamento das duas retas | Ligar os pontos direto | O cruzamento usa a parede inteira, e não a ponta, onde o sensor erra mais | `cornerGap` |
| Trechos seguidos a menos de 3 cm ficam na mesma reta. Acima disso, vira ressalto | Sempre alinhar | Abaixo de 3 cm não dá para separar pilar de erro | `Squaring.flush` e `jog` |
| Abertura de até 1,5 m é fechada com uma parede deduzida, em laranja | Deixar aberto | É a ponta típica de corredor. O laranja manda conferir | `maxClosing` |

## Espessura das paredes

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| 15 cm para fora da face medida, marcada como deduzida | Só a linha da face | Foi o seu pedido. O sensor não vê espessura, então ela não pode parecer medida | Campo "Espessura" na revisão |
| Entre dois cômodos encaixados, vale a distância entre as faces | 15 cm também ali | Dois cômodos medidos dizem a espessura real | Digitar a espessura |
| O vizinho precisa cobrir 80% da parede para a espessura dela contar como medida | Bastar um pedaço | Medir um metro não diz a espessura dos outros três. Na planta do andar, o pedaço coberto usa a distância medida | `wallBodies` |

## Vigas

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| Procurar no LiDAR faixas planas de 8 a 85 cm abaixo do teto | Só marcação à mão | O RoomPlan não entrega viga | `BeamFinder` |
| Faixa com até 25 cm de largura e de altura, colada na parede, é moldura | Tratar como viga | O seu teto tem moldura de uns 15 cm, que apareceria como viga em toda parede | `hugging`, em `BeamFinder` |
| Mais larga que 80 cm é teto rebaixado, e vira aviso | Viga larga | Rebaixo de gesso é comum em corredor e banheiro | `wide > 0.8` |
| Vigas que se cruzam são separadas em faixas retas. O que não vira faixa gera aviso | Descartar | Um erro calado sairia na planta | `BeamFinder.strips` |
| Toda viga achada espera confirmação | Aceitar direto | Armário alto e luminária enganam o sensor | `beamsAreConfirmed` |
| Dá para acrescentar uma viga à mão | Nenhuma | O sensor pode não ver uma viga escura ou alta | "Acrescentar viga" |

## Portas e janelas

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| A borda vem do ponto em que a parede cheia dá lugar ao vão, até 12 cm de onde o RoomPlan disse | Só o RoomPlan | O RoomPlan arredonda vãos | `WallGrid.edge` |
| Na janela, borda mais de 5 cm para dentro do que o RoomPlan disse não vale: fica o RoomPlan, com asterisco | Medir o miolo | O caixilho rente à parede faz parte da janela. Num banheiro real, a altura caiu de 1,07 para 0,89 m, e a trena deu 1,06 | `RoomProcessor.refined` |
| Sem contraste claro, vale o RoomPlan, com asterisco | Medir assim mesmo | Porta fechada na mesma face da parede não tem borda visível | A mesma função |
| Passagem que só o LiDAR viu entra como vão, com aviso | Ignorar | Vão sem porta é o que o RoomPlan mais esquece | `WallGrid.passages` |
| Vão que você apagou não volta ao medir de novo, e vão ou viga que você editou não some | Refazer tudo | A resposta de quem está no local vale mais que o sensor | `keepingEdits` |
| Medir de novo refaz o ajuste pela trena nas paredes que já estavam ajustadas | Desfazer o ajuste | A trena vale mais que o sensor, e perder o ajuste sem aviso confunde | `keepingTapeFit` |
| O sentido de abertura é informado por você | Adivinhar | O sensor não vê a dobradiça | "Abre", na revisão |

## Ajuda, vídeo e refazer

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| A ajuda fica dentro do app e funciona sem internet | Página na web | Obra costuma não ter sinal | `App/` |
| "Refazer uma parte" começa pelo problema que você vê | Manual por função | Quem precisa dela já está com o problema na tela | O texto completo está em [guia-de-uso.md](guia-de-uso.md) |
| O vídeo é gerado por script, com telas do app e desenhos | Gravar alguém escaneando | Eu não tenho como filmar um scan. Quando a tela mudar, o script refaz o vídeo | `scripts/tutorial/gerar.py` |

## Visual e navegação (versão 0.2)

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| O ícone é a planta de um cômodo com o LiDAR varrendo a partir da porta, em versões clara, escura e tingida | Trena, casa, letra L | Diz o que o app faz e continua legível pequeno | `scripts/icone.swift` desenha de novo |
| Cor única petróleo (#0C6C78), e laranja só para o que pede atenção | O azul padrão do iOS | Com uma cor só, o laranja chama o olho para o que falta | `AccentColor`, em `App/Assets.xcassets` |
| A revisão abre num índice de partes, cada uma com o resumo e o que falta | Um formulário só, comprido | Era preciso rolar por tudo para achar uma porta ou uma viga | `part(...)`, em `App/ReviewView.swift` |
| O projeto mostra o próximo passo | Deixar a pessoa descobrir | Escanear, revisar, juntar e entregar têm ordem | `next(_:)`, em `App/ProjectsView.swift` |
| O que foi digitado é salvo ao sair de cada parte | Botão Salvar | Na obra, ninguém lembra de fechar o teclado | `save()`, na revisão |
| O 3D é montado das medidas já revisadas (`Solids.swift`), com o SceneKit do iOS | Mostrar o modelo cru do RoomPlan | Assim o 3D bate com a planta e com o que você corrigiu | "Ver em 3D", em `App/ModelView.swift` |
| A miniatura da planta na revisão sai sem o carimbo | A folha inteira | As cotas ficam legíveis. Ao tocar, abre a folha completa | `drawingOnly` |

## Como o trabalho foi feito

- Quatro cópias de trabalho separadas (`git worktree`): mapeamento, desenhos, ajuda e servidor. No fim, tudo foi juntado e testado de novo.
- Um commit por assunto. Para desfazer um deles: `git revert <commit>`.

## O que ficou de fora

- Achar tomadas sozinho pela câmera.
- Pagamento, e-mail e hospedagem do servidor. Dependem de contas e contratos seus.
- Abrir os arquivos no Revit, no Archicad e no AutoCAD. Eles passaram só em `ifcopenshell` e `ezdxf`.
