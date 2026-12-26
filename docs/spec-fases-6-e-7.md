# Fases 6 e 7: o que foi adiantado

Só cálculo, testado no Mac com cômodos simulados. Nada disto aparece no app ainda.

## Fase 6: emenda de scans e andares

- `ScanAligner` refina a emenda entre dois scans por ICP ponto a plano. Resolve giro no eixo vertical e translação; a vertical vem da gravidade do ARKit. Parte de um alinhamento próximo (até uns 30 cm), que deve vir da relocalização.
- Recusa em vez de chutar: pouca área em comum, área que não define a posição (uma parede só) ou ajuste que não estabiliza.
- `FloorStack` calcula a altura piso a piso e avisa se a distância entre o teto de baixo e o piso de cima sair de 5 a 80 cm (faixa larga, escolha minha).
- No teste, um desalinhamento de mais de 10 cm entre malhas parcialmente sobrepostas cai para menos de 1 cm.

**Falta:** relocalização por `ARWorldMap`, fluxo guiado de escada, substituir a área repetida pelo dado melhor. Dependem do aparelho.

## Fase 7: quantitativos e DXF

- `Quantities`: piso, forro, parede bruta e líquida, rodapé, contagem de vãos e pontos, cada um com a origem. Cômodo aberto não gera quantitativo. O forro sai sempre como deduzido, porque assume teto plano. Há saída em CSV.
- `DXF`: planta em R12, em metros, com camadas separadas para o que é deduzido. Exige revisão, como o PDF. Conferido com a biblioteca ezdxf; falta abrir no AutoCAD, no Revit e no SketchUp. O R12 não declara a unidade no arquivo, só num texto do desenho.

**Em aberto:** se o app oferece DXF e quantitativos sem rede. O plano também prevê escrever DXF no servidor; se ele não rodar Swift, este código serve de referência, e não de peça pronta.

**Falta:** cortes, planta de forro, relatório de vistoria, prancha configurável e IFC.
