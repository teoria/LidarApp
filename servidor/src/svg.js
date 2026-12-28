import { area, caixa, cantosDaViga, cheios, comprimento, deduzida, direcao, distancia, corpos, folha, furos, mais, medida, metros, miolo, naParede, nomeDaEscada, notaDaEspessura, numerar, paraFora, passante, pedacos, PONTOS, pontosVisiveis, posicao, posicionado, RESSALVAS, riscosDaEscada, vezes, vigas } from './modelo.js'
import { html } from './html.js'
import { leitura } from './dxf.js'

const TINTA = '#17232b', CINZA = '#55636c', LARANJA = '#b85400'
const cor = m => deduzida(m) ? LARANJA : TINTA
const c1 = v => (Math.round(v * 10) / 10).toString()

/**
 * Planta vista de cima, uma unidade por centímetro. Só atributos, sem estilo nem script, para passar na política de segurança da página.
 * @param {object[]} originais Cômodos de um andar; `juntos` diz se vão pela posição na planta ou nas próprias coordenadas.
 * @param {object} o `eletrica` desenha os pontos no lugar das medidas; `completa` acrescenta quadro e ressalvas e fixa a escala 1:50.
 */
export function svg(originais, { titulo, eletrica = false, completa = false, previa = false }) {
  const comodos = originais.map(r => posicionado(r) ?? r), solidos = corpos(comodos)
  const paredes = comodos.flatMap(r => r.walls)
  // A parede mais longa fica na horizontal.
  const d = direcao(paredes.reduce((a, b) => comprimento(b) > comprimento(a) ? b : a))
  const em = p => [(p[0] * d[0] + p[1] * d[1]) * 100, (p[0] * d[1] - p[1] * d[0]) * 100]
  const rumo = v => { const a = em([0, 0]), b = em(v); return [b[0] - a[0], b[1] - a[1]] } // 1 m vira 100, com o y para baixo
  const p2 = p => em(p).map(c1).join(' '), limites = []

  const linha = (a, b, tinta, grossura, traço) => { limites.push(em(a), em(b)); return html`<path d="M${p2(a)}L${p2(b)}" stroke="${tinta}" stroke-width="${grossura}"${traço && html` stroke-dasharray="${traço}"`}/>` }
  const escrever = (s, [x, y], { tamanho = 13, tinta = TINTA, giro = 0, peso, lado = 'middle' } = {}) =>
    html`<text x="${c1(x)}" y="${c1(y)}" font-size="${c1(tamanho)}" fill="${tinta}" text-anchor="${lado}"${peso && html` font-weight="${peso}"`}${giro !== 0 && html` transform="rotate(${c1(giro)} ${c1(x)} ${c1(y)})"`}>${s}</text>`
  /** Texto ao lado de uma linha, com a base no meio da altura das letras. */
  const aoLado = (s, a, b, longe, o = {}) => {
    const v = rumo(b.map((x, i) => x - a[i])), giro = -leitura([v[0], -v[1]]), t = o.tamanho ?? 13, meioDaLetra = t * 0.35
    const [x, y] = em(mais(vezes(mais(a, b), 0.5), longe)), r = giro * Math.PI / 180
    return escrever(s, [x - Math.sin(r) * meioDaLetra, y + Math.cos(r) * meioDaLetra], { ...o, giro })
  }

  const numeradas = numerar(comodos.flatMap(r => r.openings)), quadro = []
  let proxima = 0
  // Primeiro o corpo de todas as paredes, depois os vãos em branco, para furarem também a metade do vizinho.
  const cheias = [], vazios = []
  for (const r of comodos) for (const w of r.walls) {
    const c = solidos.get(w)
    if (!c) continue
    const forma = (pontos, tinta) => { limites.push(...pontos.map(em)); return html`<path d="M${pontos.map(p2).join('L')}Z" fill="${tinta}"/>` }
    cheias.push(...pedacos(r, w, c).map(p => forma(p.contorno, '#dfe5e8')))
    for (const { a, b } of furos(r, w)) if (b > a) {
      const ate = vezes(c.fora, passante(c, a, b)), [p, q] = [naParede(w, a), naParede(w, b)]
      vazios.push(forma([p, q, mais(q, ate), mais(p, ate)], '#fff'))
    }
  }
  const desenhos = comodos.map(r => {
    const proprias = numeradas.slice(proxima, proxima += r.openings.length), saida = []
    for (const w of r.walls) {
      const c = solidos.get(w)
      if (!c) continue
      const l = comprimento(w), { fora } = c, dentro = vezes(fora, -1), de = medida(l, w.lengthOrigin)
      const vista = !eletrica || (w.electricalCoverage ?? 0) >= 0.8
      for (const p of pedacos(r, w, c)) {
        saida.push(p.externas.map(e => linha(...e.linha, eletrica ? CINZA : e.origem === 'deduzido' ? LARANJA : TINTA, 0.8)), linha(...p.dentro, eletrica ? vista ? CINZA : LARANJA : cor(de), 2.4, !vista && '12 6'))
      }
      for (const furo of furos(r, w)) {
        const { vao, a, b } = furo, longe = vezes(fora, passante(c, a, b)), [p, q] = [naParede(w, a), naParede(w, b)]
        if (b <= a) continue
        saida.push(linha(p, mais(p, longe), TINTA, 1), linha(q, mais(q, longe), TINTA, 1))
        if (vao.kind === 'janela') for (const k of [0.25, 0.75]) saida.push(linha(mais(p, vezes(longe, k)), mais(q, vezes(longe, k)), TINTA, 0.8))
        else saida.push(linha(p, q, CINZA, 0.7, '5 4'))
        const f = folha(r, w, furo, c)
        if (f) {
          const [x, y, z] = [f.eixo, f.ponta, f.batente].map(em), sentido = (y[0] - x[0]) * (z[1] - x[1]) - (y[1] - x[1]) * (z[0] - x[0]) > 0 ? 1 : 0
          limites.push(y)
          saida.push(linha(f.eixo, f.ponta, TINTA, 1.6), html`<path d="M${p2(f.ponta)}A${c1(f.raio * 100)} ${c1(f.raio * 100)} 0 0 ${sentido} ${p2(f.batente)}" stroke="${CINZA}" stroke-width="0.7"/>`)
        }
        const marca = proprias.find(x => x.vao === vao)?.marca
        if (!eletrica && marca) saida.push(aoLado(marca, p, q, vezes(dentro, 0.12), { tamanho: 12, peso: 700 }))
      }
      if (eletrica) continue
      // A medida vai por dentro, no maior trecho sem vão, para não cair no vizinho.
      const trechos = cheios(r, w), maior = trechos.reduce((x, y) => y[1] - y[0] > x[1] - x[0] ? y : x, trechos[0] ?? [0, l]), valor = metros(de)
      if ((maior[1] - maior[0]) * 100 > valor.length * 7.5) saida.push(aoLado(valor, naParede(w, maior[0]), naParede(w, maior[1]), vezes(dentro, 0.14), { tinta: cor(de) }))
    }
    if (!eletrica) for (const e of r.stairs ?? []) {
      saida.push(riscosDaEscada(e).map(([a, b]) => linha(a, b, TINTA, 0.8)), html`<g paint-order="stroke" stroke="#fff" stroke-width="3">${escrever('SOBE', em(mais(e.start, vezes(e.direction, 0.12))), { tamanho: 9 })}</g>`)
    }
    if (!eletrica) for (const v of vigas(r)) {
      const [a, b, c, f] = cantosDaViga(v), dado = deduzida(v.width) || deduzida(v.drop) ? LARANJA : TINTA
      saida.push(linha(a, b, dado, 1, '10 5'), linha(f, c, dado, 1, '10 5'), aoLado(`viga ${metros(v.width)} x ${metros(v.drop)}`, v.start, v.end, [0, 0], { tamanho: Math.min(9, Math.max(6, v.width.value * 60)), tinta: dado }))
    }
    if (eletrica) for (const p of pontosVisiveis(r)) {
      const onde = posicao(p, r)
      if (!onde) continue
      const w = r.walls.find(w => w.id === p.wallID), n = w ? vezes(paraFora(r, w), -1) : [0, 0], [x, y] = em(onde), v = w ? rumo(n).map(k => k / 100) : [0, -1], longe = w ? 34 : 22
      limites.push([x + v[0] * 40, y + v[1] * 40])
      const tinta = p.status === 'confirmado' ? TINTA : LARANJA
      saida.push(simbolo(p.kind, p.height.value, x, y, v, tinta), escrever(`h ${metros(p.height)}`, [x + v[0] * longe, y + v[1] * longe + 4], { tamanho: 10, tinta: tinta === LARANJA ? LARANJA : cor(p.height), lado: v[0] > 0.5 ? 'start' : v[0] < -0.5 ? 'end' : 'middle' }))
    }
    const { ponto, folga } = miolo(r), [x, y] = em(ponto), cabe = (s, max) => Math.min(max, Math.max(8, folga * 200 / (s.length * 0.58))), a = area(r), tamanho = cabe(r.name, 20)
    // Com viga no meio ou poucos centímetros, o nome ganha um fundo branco.
    saida.push(html`<g paint-order="stroke" stroke="#fff" stroke-width="4">${escrever(r.name, [x, y], { tamanho, peso: 700 })}${!eletrica && [
      escrever(a ? `A = ${metros(a)} m²` : 'aberto, sem área', [x, y + 17], { tamanho: cabe('A = 00,00* m²', 13), tinta: a ? cor(a) : LARANJA }),
      escrever(`PD = ${metros(r.ceilingHeight)} m`, [x, y + 33], { tamanho: cabe('PD = 0,00* m', 13), tinta: cor(r.ceilingHeight) })]}</g>`)
    quadro.push(...proprias.map(({ marca, vao: o }) => [`${marca}  ${metros(o.width)} x ${metros(o.height)}${o.kind === 'janela' ? ` / ${metros(o.sill)}` : ''}`, [o.width, o.height].some(deduzida) || (o.kind === 'janela' && deduzida(o.sill))]))
    return saida
  })

  let { baixo, alto } = caixa(limites)
  baixo = baixo.map(v => v - 25); alto = alto.map(v => v + 25)
  const rodape = []
  if (completa) {
    let y = alto[1] + 20
    const x = baixo[0] + 10, dizer = (s, o) => { rodape.push(escrever(s, [x, y], { lado: 'start', tamanho: 11, ...o })); y += 17 }
    dizer(titulo, { tamanho: 15, peso: 700 })
    dizer(`Escala 1:50. ${eletrica ? 'Alturas' : 'Medidas'} em metros. Norte não medido.`)
    if (eletrica) {
      for (const [tipo, nome, n] of legenda(comodos)) { y += 10; rodape.push(simbolo(tipo, 0.3, x + 10, y, [0, -1], TINTA)); rodape.push(escrever(`${n}  ${nome}`, [x + 32, y - 4], { lado: 'start', tamanho: 11 })); y += 24 }
      dizer('Triângulo vazio: até 0,80 m. Meio cheio: até 1,60 m. Cheio: acima disso.')
      dizer('Parede em laranja tracejado: não verificada, pode ter pontos que o app não viu.', { tinta: LARANJA })
      dizer('Não use este desenho para decidir onde furar, cortar ou demolir.')
    } else {
      for (const e of comodos.flatMap(r => r.stairs ?? [])) dizer(`${nomeDaEscada(e)}, largura ${metros(e.width)}`)
      if (quadro.length) dizer('Vãos: largura x altura / peitoril', { peso: 700 })
      for (const [s, laranja] of quadro) dizer(s, { tinta: laranja ? LARANJA : TINTA })
      dizer(notaDaEspessura(solidos))
    }
    for (const s of RESSALVAS) dizer(s, { tinta: CINZA })
    alto = [Math.max(alto[0], baixo[0] + 560), y]
  }
  const [largura, altura] = [alto[0] - baixo[0], alto[1] - baixo[1]]
  // 1:50 é 0,2 mm no papel para cada centímetro.
  const medidas = completa && html` width="${c1(largura / 5)}mm" height="${c1(altura / 5)}mm"`
  return html`<svg xmlns="http://www.w3.org/2000/svg" viewBox="${[...baixo, largura, altura].map(c1).join(' ')}"${medidas} role="img" aria-label="${titulo}" fill="none" font-family="Helvetica, Arial, sans-serif"><title>${titulo}</title>${completa && html`<rect x="${c1(baixo[0])}" y="${c1(baixo[1])}" width="${c1(largura)}" height="${c1(altura)}" fill="#fff"/>`}${cheias}${vazios}${desenhos}${rodape}${previa && escrever('PRÉVIA, NÃO REVISADA', [baixo[0] + 8, baixo[1] + 18], { lado: 'start', peso: 700, tinta: LARANJA })}</svg>`
}

/** Tipos presentes, com nome e contagem. */
export const legenda = comodos => Object.keys(PONTOS).map(k => [k, PONTOS[k], comodos.flatMap(pontosVisiveis).filter(p => p.kind === k).length]).filter(([, , n]) => n > 0)

/** Símbolos usuais do mercado brasileiro, iguais aos da prancha do app. `v` aponta da parede para o cômodo. */
export function simbolo(tipo, altura, x, y, v, tinta) {
  const giro = Math.atan2(v[1], v[0]) * 180 / Math.PI + 90, letras = []
  // No desenho girado, o y negativo entra no cômodo.
  const triangulo = cx => html`<path d="M${cx} 0V-6M${cx - 7} -6H${cx + 7}L${cx} -19Z"/>${altura >= 0.8 && html`<path fill="${tinta}" d="${altura >= 1.6 ? `M${cx - 7} -6H${cx + 7}L${cx} -19Z` : `M${cx - 7} -6H${cx}V-19Z`}"/>`}`
  const escrito = (s, cx, cy) => {
    const r = giro * Math.PI / 180
    letras.push(html`<text x="${c1(x + cx * Math.cos(r) - cy * Math.sin(r))}" y="${c1(y + cx * Math.sin(r) + cy * Math.cos(r) + 3)}" font-size="8" fill="${tinta}" text-anchor="middle">${s}</text>`)
  }
  const circulo = (cx, cy, r, s) => { if (s) escrito(s, cx, cy); return html`<circle cx="${cx}" cy="${cy}" r="${r}"/>` }
  const caixinha = s => { escrito(s, 0, -10); return html`<rect x="-9" y="-18" width="18" height="15"/>` }
  const forma = {
    tomada: () => triangulo(0), interruptor: () => circulo(0, -10, 7, 'S'), interruptorComTomada: () => [triangulo(-8), circulo(8, -10, 7, 'S')],
    luzTeto: () => [circulo(0, 0, 10), html`<path d="M-10 0H10"/>`], arandela: () => [circulo(0, -13, 7), html`<path d="M0 0V-6M-7 -13H7"/>`],
    spot: () => [circulo(0, 0, 6), html`<circle r="2" fill="${tinta}"/>`], ventilador: () => circulo(0, 0, 10, 'V'),
    quadro: () => html`<rect x="-13" y="-12" width="26" height="10"/><rect x="-13" y="-12" width="13" height="10" fill="${tinta}"/>`,
    arCondicionado: () => caixinha('AC'), placaCega: () => caixinha('PC'), sensor: () => circulo(0, -10, 7, 'SP'), canaleta: () => caixinha('CN'),
  }[tipo]()
  return html`<g stroke="${tinta}" stroke-width="1.2" transform="translate(${c1(x)} ${c1(y)}) rotate(${c1(giro)})">${forma}</g>${letras}`
}
