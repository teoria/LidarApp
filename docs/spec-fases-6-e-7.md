# Fases 6 e 7: o que foi adiantado

Só cálculo, testado no Mac com cômodos simulados. Nada disto aparece no app ainda.

## Fase 6: emenda de scans e andares

- `ScanAligner` refina a emenda entre dois scans por ICP ponto a plano. Resolve giro no eixo vertical e translação; a vertical vem da gravidade do ARKit. Parte de um alinhamento próximo (até uns 30 cm), que deve vir da relocalização.
- Recusa em vez de chutar: pouca área em comum, área que não define a posição (uma parede só) ou ajuste que não estabiliza.
- `FloorStack` calcula a altura piso a piso e avisa se a distância entre o teto de baixo e o piso de cima sair de 5 a 80 cm (faixa larga, escolha minha).
- No teste, um desalinhamento de mais de 10 cm entre malhas parcialmente sobrepostas cai para menos de 1 cm.

- Cada cômodo guarda `placement`, a posição dele no projeto. Há dois jeitos de obtê-la: escanear partindo de um cômodo pronto, ou encaixar pela porta na planta do andar.
- Ao assumir a sessão, o RoomPlan zera a posição do aparelho e mantém a direção. Medido num iPhone 15 Pro. `OriginTracker` mede o salto, e `SessionManifest.origin` o guarda.
- Se a posição do aparelho falhar numa continuação, `placements(in:)` propõe encaixes pelos cantos das paredes e o ICP escolhe. Sem encaixe, a gravação não é juntada.
- `adjustedToTape` põe a parede medida com trena no comprimento digitado e reparte a diferença entre as outras, sem mudar os ângulos.
- `Wall.gap` marca a parede que saiu mais baixa que as outras. A revisão sugere completar; o usuário pode dizer que ela é baixa mesmo.
- Tentado e descartado: corrigir a deriva dentro de uma gravação por ICP, trecho por trecho. Os trechos ficavam mais coerentes entre si e mais longe das paredes do RoomPlan, com desvios de até 20 cm.
- Andares com altura do piso medida, digitada ou deduzida (teto de baixo mais 15 cm, com asterisco).
- `Stair`: escada reta, em L ou em U, digitada na revisão, porque o RoomPlan não a entrega de forma confiável. Sai na planta (também na do andar de cima, com DESCE), no DXF, no IFC, na planilha e no site. Curva ou em leque não são desenhadas.
- `Floor.repeats` acha dois scans do mesmo lugar (mais de 60% do maior em comum) e sugere o melhor: fechado, mais visto, com menos paredes deduzidas e menos desacordo entre passagens. O outro fica guardado, fora da planta, dos documentos e do site.

**Falta:** testar no aparelho o scan partindo de outro cômodo e pela escada; calibrar os pesos de `ScanQuality` com scans repetidos de verdade.

## Fase 7: quantitativos e DXF

- `Quantities`: piso, forro, parede bruta e líquida, rodapé, contagem de vãos e pontos, cada um com a origem. Cômodo aberto não gera quantitativo. O forro sai sempre como deduzido, porque assume teto plano. Há saída em CSV.
- `DXF`: planta em R12, em metros, com camadas separadas para o que é deduzido. Exige revisão, como o PDF. Conferido com a biblioteca ezdxf; falta abrir no AutoCAD, no Revit e no SketchUp. O R12 não declara a unidade no arquivo, só num texto do desenho.

**Em aberto:** se o app oferece DXF e quantitativos sem rede. O plano também prevê escrever DXF no servidor; se ele não rodar Swift, este código serve de referência, e não de peça pronta.

- Corte por um plano móvel, planta de forro, relatório de vistoria, prancha com papel, escala e carimbo.
- `IFC`: IFC4 com andares, ambientes, paredes, portas, janelas e pontos elétricos. Paredes com 7,5 cm para fora da face medida: a espessura é assumida, e o arquivo diz isso.

**Falta:** abrir o IFC no Revit e no Archicad; link para o cliente, que depende de um servidor.
