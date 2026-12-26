# Fase 5: elevações, o que foi adiantado

Testado no Mac com um cômodo simulado. Com foto real ainda não foi testado.

- `WallPhotographer` monta a foto frontal de cada parede do contorno, a 5 mm por pixel. Cada célula de 10 cm usa o quadro que a viu mais de frente, mais de perto e com o aparelho mais parado.
- O que está a mais de 15 cm da parede conta como obstáculo. O trecho escondido fica cinza, em vez de mostrar o móvel distorcido.
- As fotos ficam em `walls/` dentro da sessão e sobrevivem à exclusão dos quadros brutos.
- A folha tem uma página por parede, todas na mesma escala, com pé-direito, comprimento, cadeia de vãos, peitoril e pontos elétricos numerados. A vista é de dentro do cômodo.
- A emissão exige revisão, como a planta. No app as elevações aparecem só como prévia.

**Falta:** suavizar emendas e diferenças de exposição entre quadros, ajustar em cima de scan real; malha texturizada; elevação em DXF; paredes fora do contorno fechado.

**Em aberto:** se o app exporta as elevações sem rede.
