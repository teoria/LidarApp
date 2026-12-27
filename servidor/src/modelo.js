// Contas sobre o projeto. O Swift em LidarKit/Sources/LidarCore é a referência: os nomes seguem os de lá.
import { Erro } from './resposta.js'

export const mais = (a, b) => [a[0] + b[0], a[1] + b[1]]
export const menos = (a, b) => [a[0] - b[0], a[1] - b[1]]
export const vezes = (a, k) => [a[0] * k, a[1] * k]
export const escalar = (a, b) => a[0] * b[0] + a[1] * b[1]
export const cruz = (a, b) => a[0] * b[1] - a[1] * b[0]
export const distancia = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1])
const meio = (a, b) => vezes(mais(a, b), 0.5)

export const comprimento = w => distancia(w.start, w.end)
export const direcao = w => { const l = comprimento(w); return l > 0 ? vezes(menos(w.end, w.start), 1 / l) : [1, 0] }
/** Ponto da face medida a `s` metros do início. */
export const naParede = (w, s) => mais(w.start, vezes(direcao(w), s))

export const medida = (value, origin) => ({ value, origin })
export const deduzida = m => m.origin === 'deduzido'
/** Metros com vírgula. Dado deduzido leva asterisco. */
export const metros = m => typeof m === 'number' ? m.toFixed(2).replace('.', ',') : metros(m.value) + (deduzida(m) ? '*' : '')

export const PONTOS = {
  tomada: 'Tomada', interruptor: 'Interruptor', interruptorComTomada: 'Interruptor com tomada', luzTeto: 'Ponto de luz no teto', arandela: 'Arandela', spot: 'Spot embutido',
  ventilador: 'Ventilador de teto', quadro: 'Quadro de distribuição', arCondicionado: 'Ponto de ar-condicionado', placaCega: 'Placa cega', sensor: 'Sensor de presença', canaleta: 'Canaleta de rodapé',
}

/** A, B, ..., Z, A1: a letra da parede. */
export const letra = i => String.fromCharCode(65 + i % 26) + (i < 26 ? '' : Math.floor(i / 26))
/** P1 para portas, J1 para janelas, V1 para vãos. */
export function numerar(vaos) {
  const n = { porta: 0, janela: 0, vao: 0 }
  return vaos.map(vao => ({ marca: { porta: 'P', janela: 'J', vao: 'V' }[vao.kind] + ++n[vao.kind], vao }))
}

// MARK: Cômodo

/** Paredes do contorno, em ordem anti-horária. */
export const contorno = r => r.isClosed ? r.walls.filter(w => w.inOutline) : []
const origemDe = paredes => paredes.some(w => w.lengthOrigin === 'deduzido') ? 'deduzido' : 'medido'
export function area(r) {
  if (!r.isClosed) return null
  const p = contorno(r).map(w => w.start)
  return medida(Math.abs(p.reduce((s, a, i) => s + cruz(a, p[(i + 1) % p.length]), 0) / 2), origemDe(contorno(r)))
}
export const perimetro = r => r.isClosed ? medida(contorno(r).reduce((s, w) => s + comprimento(w), 0), origemDe(contorno(r))) : null

/** Faixa de altura da parede: inteira, a não ser que o usuário tenha dito que ela é baixa mesmo. */
export function altura(r, w) {
  if (!w.gap) return { base: 0, altura: r.ceilingHeight }
  if (w.gap.answer !== 'baixa') return { base: 0, altura: medida(r.ceilingHeight.value, 'deduzido') }
  return { base: w.gap.below, altura: medida(Math.max(0.05, r.ceilingHeight.value - w.gap.below - w.gap.above), 'deduzido') }
}

/** Trechos de vão de uma parede, já cortados nas pontas dela e em ordem. */
export const furos = (r, w) => {
  const l = comprimento(w), prender = v => Math.max(0, Math.min(l, v))
  return r.openings.filter(o => o.wallID === w.id).map(vao => ({ vao, a: prender(vao.center - vao.width.value / 2), b: prender(vao.center + vao.width.value / 2) })).sort((x, y) => x.a - y.a)
}
/** Trechos cheios da parede, entre os vãos. */
export function cheios(r, w) {
  const saida = []
  let de = 0
  for (const { a, b } of furos(r, w)) {
    if (a - de > 1e-6) saida.push([de, a])
    de = Math.max(de, b)
  }
  if (comprimento(w) - de > 1e-6) saida.push([de, comprimento(w)])
  return saida
}

export function posicao(p, r) {
  if (!p.wallID) return p.ceilingPosition
  const w = r.walls.find(w => w.id === p.wallID)
  return w ? naParede(w, p.along) : null
}
export const vigas = r => (r.beams ?? []).filter(b => b.status === 'confirmado' && distancia(b.start, b.end) > 0.01)
export const pontosVisiveis = r => r.electricalPoints.filter(p => p.status !== 'descartado')

/** Normal unitária para fora do cômodo. Num contorno anti-horário é a direita; fora dele, o lado oposto ao resto do cômodo. */
export function paraFora(r, w) {
  const d = direcao(w), n = [d[1], -d[0]]
  if (r.isClosed && w.inOutline) return n
  const centro = vezes(r.walls.reduce((s, x) => mais(s, meio(x.start, x.end)), [0, 0]), 1 / r.walls.length)
  return escalar(menos(centro, w.start), n) > 1e-9 ? vezes(n, -1) : n
}

function contem(poligono, p) {
  let dentro = false
  poligono.forEach((a, i) => {
    const b = poligono[(i + 1) % poligono.length]
    if (a[1] > p[1] !== b[1] > p[1] && p[0] < (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]) dentro = !dentro
  })
  return dentro
}
/** Ponto mais afastado das paredes numa grade, e a folga dele. O centroide cairia fora num cômodo em L. */
export function miolo(r) {
  const p = contorno(r).map(w => w.start)
  if (!p.length) return { ponto: vezes(r.walls.reduce((s, w) => mais(s, meio(w.start, w.end)), [0, 0]), 1 / Math.max(1, r.walls.length)), folga: 0.8 }
  const { baixo, alto } = caixa(p)
  let ponto = p[0], folga = -1
  for (let i = 1; i < 40; i++) for (let j = 1; j < 40; j++) {
    const q = [baixo[0] + (alto[0] - baixo[0]) * i / 40, baixo[1] + (alto[1] - baixo[1]) * j / 40]
    let d = Infinity
    for (let e = 0; e < p.length; e++) {
      const a = p[e], ab = menos(p[(e + 1) % p.length], a), t = Math.min(Math.max(escalar(menos(q, a), ab) / Math.max(escalar(ab, ab), 1e-12), 0), 1)
      d = Math.min(d, distancia(q, mais(a, vezes(ab, t))))
    }
    if (d > folga && contem(p, q)) { ponto = q; folga = d }
  }
  return { ponto, folga: Math.max(folga, 0) }
}
export function caixa(pontos) {
  const baixo = [Infinity, Infinity], alto = [-Infinity, -Infinity]
  for (const p of pontos) for (const i of [0, 1]) { baixo[i] = Math.min(baixo[i], p[i]); alto[i] = Math.max(alto[i], p[i]) }
  return { baixo, alto }
}

// MARK: Andar

/** O cômodo nas coordenadas do projeto, ou nulo se ele ainda não foi posto na planta. */
export function posicionado(r) {
  if (!r.placement) return null
  const { yaw, translation: t } = r.placement, c = Math.cos(yaw), s = Math.sin(yaw)
  const leva = p => [p[0] * c - p[1] * s + t[0], p[0] * s + p[1] * c + t[1]]
  return {
    ...r,
    walls: r.walls.map(w => ({ ...w, start: leva(w.start), end: leva(w.end) })),
    electricalPoints: r.electricalPoints.map(p => p.wallID ? p : { ...p, ceilingPosition: leva(p.ceilingPosition) }),
    beams: r.beams?.map(b => ({ ...b, start: leva(b.start), end: leva(b.end) })),
  }
}

/** Altura do piso de cada andar. Sem medida nem número digitado, sai deduzida: o andar de baixo, o teto dele e 15 cm. */
export function niveis(projeto) {
  const saida = []
  projeto.floors.forEach((f, i) => saida.push(i === 0 ? medida(0, 'medido') : f.level
    ?? medida(saida[i - 1].value + (projeto.floors[i - 1].rooms.length ? Math.max(...projeto.floors[i - 1].rooms.map(r => r.ceilingHeight.value)) : 2.7) + 0.15, 'deduzido')))
  return saida
}

const PADRAO = 0.15, TRES_GRAUS = Math.cos(3 * Math.PI / 180)
/**
 * Espessura de cada parede de um andar, com os cômodos já em coordenadas do projeto.
 * `valor` é a espessura da parede; `desenho` é quanto este cômodo desenha dela.
 */
// ponytail: a parede inteira leva a espessura do trecho mais estreito; dividir em trechos quando uma parede longa der para dois vizinhos diferentes.
export function espessuras(comodos) {
  const todas = comodos.flatMap(r => r.walls.filter(w => comprimento(w) > 0.01).map(w => ({ r, w, n: paraFora(r, w), d: direcao(w), l: comprimento(w) })))
  const saida = new Map(comodos.flatMap(r => r.walls.map(w => [w, { valor: w.thickness ?? medida(PADRAO, 'deduzido'), desenho: w.thickness?.value ?? PADRAO }])))
  for (const p of todas) {
    let vazio = Infinity
    for (const q of todas) {
      if (q.r === p.r || escalar(p.n, q.n) > -TRES_GRAUS) continue
      // Onde a outra parede cai ao longo desta (s) e para fora dela (h).
      const pontas = [q.w.start, q.w.end].map(e => menos(e, p.w.start)).map(e => ({ s: escalar(e, p.d), h: escalar(e, p.n) })).sort((x, y) => x.s - y.s)
      const de = Math.max(0, pontas[0].s), ate = Math.min(p.l, pontas[1].s)
      if (ate - de < 0.1) continue
      const h = pontas[0].h + (pontas[1].h - pontas[0].h) * ((de + ate) / 2 - pontas[0].s) / (pontas[1].s - pontas[0].s)
      if (h >= 0) vazio = Math.min(vazio, h)
    }
    if (vazio >= 0.4) continue
    const e = saida.get(p.w)
    // A posição de um cômodo em relação ao outro pode ter vindo de um encaixe, então o vazio entra como dedução.
    if (vazio >= 0.05 && !p.w.thickness) e.valor = medida(vazio, 'deduzido')
    // Abaixo de 5 cm não é parede, é erro de posição: só não deixa um cômodo cobrir o outro.
    e.desenho = Math.min(vazio >= 0.05 ? Infinity : e.desenho, Math.max(vazio / 2, 0.005))
  }
  return saida
}

/** Pontas da face de fora de cada parede, com os cantos do contorno emendados. */
export function facesDeFora(r, esp) {
  const linha = new Map(r.walls.map(w => [w, { d: direcao(w), n: vezes(paraFora(r, w), esp.get(w).desenho) }])), ordem = contorno(r)
  const canto = (a, b, reserva) => {
    if (!a || !b || distancia(a.end, b.start) > 0.02) return reserva
    const x = linha.get(a), y = linha.get(b), sen = cruz(x.d, y.d)
    if (Math.abs(sen) < 0.1) return reserva
    const p = mais(a.start, x.n), q = mais(b.start, y.n), c = mais(p, vezes(x.d, cruz(menos(q, p), y.d) / sen))
    return distancia(c, b.start) < 1 ? c : reserva
  }
  return new Map(r.walls.map(w => {
    const { d, n } = linha.get(w), i = ordem.indexOf(w), reto = [mais(w.start, n), mais(w.end, n)]
    const faces = i < 0 ? reto : [canto(ordem.at(i - 1), w, reto[0]), canto(w, ordem[(i + 1) % ordem.length], reto[1])]
    return [w, escalar(menos(faces[1], faces[0]), d) > 0.001 ? faces : reto]
  }))
}

/** Pedaços da parede vista de cima, já sem os vãos: quatro cantos, dois na face medida e dois na de fora. */
export function pedacos(r, w, esp, faces) {
  const l = comprimento(w), n = vezes(paraFora(r, w), esp.get(w).desenho), [de, ate] = faces.get(w)
  return cheios(r, w).map(([a, b]) => ({
    a, b, dentro: [naParede(w, a), naParede(w, b)], fora: [a < 1e-6 ? de : mais(naParede(w, a), n), l - b < 1e-6 ? ate : mais(naParede(w, b), n)],
  }))
}

/** Folha e arco da porta, quando o usuário informou para onde ela abre. */
export function folha(r, w, { vao, a, b }, esp) {
  if (vao.kind !== 'porta' || !vao.swing || b - a < 0.05) return null
  const n = paraFora(r, w), base = vao.swing.inward ? [0, 0] : vezes(n, esp.get(w).desenho), raio = b - a
  const eixo = mais(naParede(w, vao.swing.hingeAtStart ? a : b), base), batente = mais(naParede(w, vao.swing.hingeAtStart ? b : a), base)
  return { eixo, batente, ponta: mais(eixo, vezes(n, vao.swing.inward ? -raio : raio)), raio }
}

export function cantosDaViga(b) {
  const l = distancia(b.start, b.end), d = vezes(menos(b.end, b.start), 1 / l), n = [-d[1] * b.width.value / 2, d[0] * b.width.value / 2]
  return [menos(b.start, n), menos(b.end, n), mais(b.end, n), mais(b.start, n)]
}

// MARK: Entrega

/** O que ainda impede uma entrega, na mesma ordem do Swift. Vazio quando pode. */
export function pendencia(comodos, { juntos = true } = {}) {
  if (!comodos.some(r => r.walls.some(w => comprimento(w) > 0.01))) return ['nada_para_desenhar', 'Não há paredes para desenhar.']
  const nomes = lista => lista.slice(0, 5).map(r => r.name).join(', ') + (lista.length > 5 ? ` e mais ${lista.length - 5}` : '')
  const semRevisao = comodos.filter(r => !r.reviewedAt), comPontos = comodos.filter(r => r.electricalPoints.some(p => p.status === 'pendente')), soltos = comodos.filter(r => !r.placement)
  if (semRevisao.length) return ['nao_revisado', `Revise no app antes de emitir: ${nomes(semRevisao)}.`]
  if (comPontos.length) return ['pontos_pendentes', `Há pontos elétricos a confirmar em: ${nomes(comPontos)}. Confirme ou descarte cada um na revisão, no app.`]
  if (juntos && comodos.length > 1 && soltos.length) return ['fora_da_planta', `Posicione na planta do andar, no app: ${nomes(soltos)}.`]
  return null
}
export function exigirPronto(comodos, opcoes) {
  const falta = pendencia(comodos, opcoes)
  if (falta) throw new Erro(409, ...falta)
}

export const RESSALVAS = [
  'Erro esperado de 1 a 2 cm dentro de cada cômodo; entre cômodos pode ser maior.',
  'O asterisco e o laranja marcam o que foi deduzido: confira em campo.',
  'Não representa fiação, tubulação nem estrutura embutida.',
  'A responsabilidade técnica é do profissional que assina.',
]
