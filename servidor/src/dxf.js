import { altura, area, caixa, cantosDaViga, comprimento, contorno, deduzida, direcao, distancia, espessuras, exigirPronto, facesDeFora, folha, furos, mais, medida, menos, metros, miolo, naParede, paraFora, pedacos, PONTOS, pontosVisiveis, posicao, posicionado, RESSALVAS, vezes, vigas } from './modelo.js'

const LARANJA = 30
const CAMADAS = [
  ['PAREDES', 7], ['PAREDES-DEDUZIDAS', LARANJA, true], ['PORTAS', 3], ['JANELAS', 5], ['VAOS', 8, true],
  ['COTAS', 1], ['COTAS-DEDUZIDAS', LARANJA], ['TEXTOS', 7], ['ELETRICA', 6], ['VIGAS', 4, true],
]

/** Planta de um andar em DXF R12 (AC1009), em metros. O R12 não declara a unidade, então ela vai num texto do desenho. */
export function dxf(projeto, andar) {
  exigirPronto(andar.rooms)
  const comodos = andar.rooms.map(r => posicionado(r) ?? r), esp = espessuras(comodos), limites = []
  const par = (codigo, valor) => `${codigo}\r\n${valor}\r\n`
  const n = v => v.toFixed(6)
  const ponto = (p, i = 0) => par(10 + i, n(p[0])) + par(20 + i, n(p[1])) + par(30 + i, '0.0')
  let corpo = ''
  const linha = (a, b, camada) => {
    if (distancia(a, b) <= 1e-6) return
    limites.push(a, b)
    corpo += par(0, 'LINE') + par(8, camada) + ponto(a) + ponto(b, 1)
  }
  const texto = (s, p, camada, { tamanho = 0.1, angulo = 0, laranja = false } = {}) => {
    // Quebra de linha num nome partiria o arquivo no meio de um grupo.
    corpo += par(0, 'TEXT') + par(8, camada) + (laranja ? par(62, LARANJA) : '') + ponto(p) + par(40, n(tamanho)) + par(1, [...s.replace(/\p{Cc}/gu, ' ')].slice(0, 250).join(''))
      + par(50, n(angulo)) + par(72, '1') + ponto(p, 1) // 72 = 1: centrado no segundo ponto
  }

  for (const r of comodos) {
    const faces = facesDeFora(r, esp), emendadas = contorno(r)
    for (const w of r.walls) {
      const l = comprimento(w)
      if (l <= 1e-6) continue
      const d = direcao(w), fora = paraFora(r, w), dentro = vezes(fora, -1), e = esp.get(w), angulo = leitura(d)
      const camada = w.lengthOrigin === 'deduzido' ? 'PAREDES-DEDUZIDAS' : 'PAREDES', camadaFora = deduzida(e.valor) ? 'PAREDES-DEDUZIDAS' : camada
      for (const p of pedacos(r, w, esp, faces)) {
        linha(...p.dentro, camada)
        linha(...p.fora, camadaFora)
        // Nas ombreiras a parede é cortada; nos cantos ela continua na vizinha.
        if (p.a > 1e-6 || !emendadas.includes(w)) linha(p.dentro[0], p.fora[0], camadaFora)
        if (l - p.b > 1e-6 || !emendadas.includes(w)) linha(p.dentro[1], p.fora[1], camadaFora)
      }
      for (const furo of furos(r, w)) {
        const { vao, a, b } = furo, propria = { porta: 'PORTAS', janela: 'JANELAS', vao: 'VAOS' }[vao.kind]
        linha(naParede(w, a), naParede(w, b), propria)
        if (vao.kind === 'janela') linha(mais(naParede(w, a), vezes(fora, e.desenho)), mais(naParede(w, b), vezes(fora, e.desenho)), propria)
        const f = folha(r, w, furo, esp)
        if (f) {
          linha(f.eixo, f.ponta, propria)
          const graus = p => { const v = menos(p, f.eixo); return (Math.atan2(v[1], v[0]) * 180 / Math.PI + 360) % 360 }
          // O arco do DXF é sempre anti-horário.
          const x = graus(f.ponta), y = graus(f.batente), [de, ate] = (y - x + 360) % 360 < 180 ? [x, y] : [y, x]
          corpo += par(0, 'ARC') + par(8, propria) + ponto(f.eixo) + par(40, n(f.raio)) + par(50, n(de)) + par(51, n(ate))
        }
        const partes = [vao.width, vao.height, ...(vao.kind === 'janela' ? [vao.sill] : [])]
        texto(`${metros(vao.width)} x ${metros(vao.height)}${vao.kind === 'janela' ? ` / ${metros(vao.sill)}` : ''}`,
          mais(naParede(w, (a + b) / 2), vezes(dentro, 0.12)), propria, { tamanho: 0.07, angulo, laranja: partes.some(deduzida) })
      }
      // Cota fora do cômodo, ou só o número por dentro quando há vizinhos.
      const cota = w.lengthOrigin === 'deduzido' ? 'COTAS-DEDUZIDAS' : 'COTAS', valor = metros(medida(l, w.lengthOrigin)), centro = naParede(w, l / 2)
      if (comodos.length > 1) { texto(valor, mais(centro, vezes(dentro, 0.25)), cota, { tamanho: 0.08, angulo }); continue }
      const longe = Math.max(0.35, e.desenho + 0.2)
      linha(mais(w.start, vezes(fora, longe)), mais(w.end, vezes(fora, longe)), cota)
      for (const ponta of [w.start, w.end]) linha(mais(ponta, vezes(fora, e.desenho + 0.05)), mais(ponta, vezes(fora, longe + 0.07)), cota)
      texto(valor, mais(centro, vezes(fora, longe + 0.07)), cota, { angulo })
    }
    for (const v of vigas(r)) {
      const [a, b, c, d] = cantosDaViga(v)
      for (const [p, q] of [[a, b], [b, c], [c, d], [d, a]]) linha(p, q, 'VIGAS')
      texto(`Viga ${metros(v.width)} x ${metros(v.drop)}`, vezes(mais(v.start, v.end), 0.5), 'VIGAS', { tamanho: 0.07, angulo: leitura(direcao(v)), laranja: deduzida(v.width) || deduzida(v.drop) })
    }
    for (const p of pontosVisiveis(r)) {
      const onde = posicao(p, r)
      if (!onde) continue
      corpo += par(0, 'CIRCLE') + par(8, 'ELETRICA') + ponto(onde) + par(40, '0.05')
      texto(`${PONTOS[p.kind]} h ${metros(p.height)}`, mais(onde, [0, 0.08]), 'ELETRICA', { tamanho: 0.07, laranja: deduzida(p.height) })
    }
    const centro = miolo(r).ponto, a = area(r)
    texto(r.name, centro, 'TEXTOS', { tamanho: 0.18 })
    if (a) texto(`A = ${metros(a)} m2`, menos(centro, [0, 0.22]), 'TEXTOS', { laranja: deduzida(a) })
    texto(`PD = ${metros(r.ceilingHeight)} m`, menos(centro, [0, 0.38]), 'TEXTOS', { laranja: deduzida(r.ceilingHeight) })
    const baixas = r.walls.filter(w => w.gap?.answer === 'baixa')
    for (const w of baixas) texto(`Parede baixa, h ${metros(altura(r, w).altura)}`, mais(naParede(w, comprimento(w) / 2), vezes(paraFora(r, w), -0.4)), 'PAREDES-DEDUZIDAS', { tamanho: 0.07, angulo: leitura(direcao(w)) })
  }
  const { baixo, alto } = caixa(limites)
  const notas = [`${projeto.name}. ${andar.name}. Unidade: metro.`, 'Paredes com 0,15 m* para fora da face medida, onde a espessura não foi informada; entre cômodos, o vazio entre as faces.', ...RESSALVAS]
  notas.forEach((nota, i) => texto(nota, [(baixo[0] + alto[0]) / 2, baixo[1] - 0.4 - i * 0.18], 'TEXTOS'))

  const tipo = (nome, bits, soma, traços) => par(0, 'LTYPE') + par(2, nome) + par(70, '0') + par(3, '') + par(72, '65') + par(73, bits) + par(40, soma) + traços
  return paraCp1252(par(0, 'SECTION') + par(2, 'HEADER') + par(9, '$ACADVER') + par(1, 'AC1009') + par(9, '$DWGCODEPAGE') + par(3, 'ANSI_1252')
    + par(9, '$EXTMIN') + ponto(baixo) + par(9, '$EXTMAX') + ponto(alto) + par(0, 'ENDSEC')
    + par(0, 'SECTION') + par(2, 'TABLES') + par(0, 'TABLE') + par(2, 'LTYPE') + par(70, '2')
    + tipo('CONTINUOUS', '0', '0.0', '') + tipo('DASHED', '2', '0.15', par(49, '0.1') + par(49, '-0.05')) + par(0, 'ENDTAB')
    + par(0, 'TABLE') + par(2, 'LAYER') + par(70, CAMADAS.length)
    + CAMADAS.map(([nome, cor, tracejada]) => par(0, 'LAYER') + par(2, nome) + par(70, '0') + par(62, cor) + par(6, tracejada ? 'DASHED' : 'CONTINUOUS')).join('')
    + par(0, 'ENDTAB') + par(0, 'ENDSEC') + par(0, 'SECTION') + par(2, 'ENTITIES') + corpo + par(0, 'ENDSEC') + par(0, 'EOF'))
}

/** Ângulo em graus, sempre legível da esquerda para a direita ou de baixo para cima. */
export function leitura(d) {
  const a = Math.atan2(d[1], d[0]) * 180 / Math.PI
  return a > 90.5 ? a - 180 : a <= -89.5 ? a + 180 : a
}

const EXTRAS = { '€': 0x80, '…': 0x85, '‘': 0x91, '’': 0x92, '“': 0x93, '”': 0x94, '•': 0x95, '–': 0x96, '—': 0x97, '™': 0x99 }
/** Windows-1252. O que não cabe perde o acento, ou vira "?". */
function paraCp1252(s) {
  const bytes = []
  for (const c of s.normalize('NFC')) {
    const v = c.codePointAt(0)
    if (v < 0x80 || (v >= 0xa0 && v <= 0xff)) bytes.push(v)
    else bytes.push(EXTRAS[c] ?? (/^[\x20-\x7e]/.test(c.normalize('NFD')) ? c.normalize('NFD').charCodeAt(0) : 0x3f))
  }
  return Buffer.from(bytes)
}
