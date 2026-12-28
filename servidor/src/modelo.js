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
    stairs: r.stairs?.map(e => ({ ...e, start: leva(e.start), direction: menos(leva(mais(e.start, e.direction)), leva(e.start)) })),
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
 * Corpo de cada parede de um andar, com os cômodos nas mesmas coordenadas: a face medida é a interna, e o resto cresce para fora.
 * Duas faces frente a frente com 5 a 40 cm de vazio são a mesma parede vista dos dois lados: o vazio é a espessura, e cada cômodo desenha metade.
 * É o `wallBodies` do Swift. `trechos`: `fundo` é o que este cômodo desenha, `outra` vai até a outra face, `junto` diz que o vizinho completa o resto.
 */
export function corpos(comodos) {
  // O valor assumido no encaixe só vale enquanto o cômodo está onde o encaixe o pôs. Arrastado, manda o vazio.
  const sabida = (w, vazio) => w.thickness && (w.thickness.origin !== 'deduzido' || Math.abs(w.thickness.value - vazio) < 0.005) ? w.thickness : undefined
  const faces = comodos.flatMap(r => r.walls.filter(w => comprimento(w) > 0.01).map(w => ({ w, d: direcao(w), fora: paraFora(r, w) })))
  const saida = new Map()
  for (const r of comodos) for (const w of r.walls) {
    const l = comprimento(w), so = w.thickness ?? medida(PADRAO, 'deduzido')
    if (l <= 0.01) continue
    const d = direcao(w), fora = paraFora(r, w), atras = []
    for (const o of faces) {
      if (escalar(o.fora, fora) > -TRES_GRAUS) continue
      const s = [o.w.start, o.w.end].map(p => escalar(menos(p, w.start), d)), de = Math.max(0, Math.min(...s)), ate = Math.min(l, Math.max(...s))
      if (ate - de <= 0.1) continue
      const p = naParede(w, (de + ate) / 2), pe = mais(o.w.start, vezes(o.d, escalar(menos(p, o.w.start), o.d))), vazio = escalar(menos(pe, p), fora)
      if (vazio <= 0.05 - 1e-6 || vazio >= 0.4 + 1e-6) continue
      // As paredes laterais do vizinho também encostam nesta: o trecho dividido passa um pouco dele.
      atras.push({ de: Math.max(0, de - PADRAO), ate: Math.min(l, ate + PADRAO), sobra: ate - de, vazio, espessura: sabida(w, vazio) ?? sabida(o.w, vazio) ?? medida(vazio, 'medido') })
    }
    atras.sort((x, y) => x.vazio - y.vazio)
    let coberto = 0
    const trechos = [], cortes = [0, l, ...atras.flatMap(x => [x.de, x.ate])].sort((x, y) => x - y)
    for (let i = 1; i < cortes.length; i++) {
      const [de, ate] = [cortes[i - 1], cortes[i]]
      if (ate - de <= 1e-6) continue
      const outro = atras.find(x => x.de < (de + ate) / 2 && x.ate > (de + ate) / 2), outra = outro ? Math.min(outro.espessura.value, outro.vazio) : so.value
      if (outro) coberto += ate - de
      const t = { de, ate, outra, fundo: outro ? outra / 2 : outra, junto: Boolean(outro) && outro.vazio - outra < 0.005, origem: (outro?.espessura ?? so).origin }, antes = trechos.at(-1)
      if (antes && antes.fundo === t.fundo && antes.outra === t.outra && antes.junto === t.junto && antes.origem === t.origem) antes.ate = ate
      else trechos.push(t)
    }
    // Um vizinho atrás de só um pedaço não diz a espessura da parede inteira.
    saida.set(w, { espessura: coberto > 0.8 * l ? atras.reduce((x, y) => y.sobra > x.sobra ? y : x).espessura : so, fora, trechos })
  }
  for (const r of comodos) for (const w of r.walls) {
    const c = saida.get(w)
    if (!c) continue
    const d = direcao(w)
    /** Encontro das faces externas no canto. Sem vizinha, ou quase em linha com ela, a ponta sai reta.
     *  `linha` é onde a face de fora para de ser vista: quando a vizinha é dividida com outro cômodo, o resto da esquadria fica dentro da parede. */
    const canto = (p, fundo) => {
      const quina = mais(p, vezes(c.fora, fundo)), reta = { p: quina, linha: quina, solta: false }
      const v = r.walls.find(o => o !== w && o.inOutline === w.inOutline && saida.has(o) && Math.min(distancia(o.start, p), distancia(o.end, p)) < 1e-3)
      if (!v) return { ...reta, solta: true }
      const o = saida.get(v), { fundo: dela, junto } = distancia(v.start, p) < 1e-3 ? o.trechos[0] : o.trechos.at(-1), det = cruz(c.fora, o.fora)
      if (Math.abs(det) <= 0.2) return reta
      const x = [(fundo * o.fora[1] - dela * c.fora[1]) / det, (dela * c.fora[0] - fundo * o.fora[0]) / det]
      return Math.hypot(...x) < 3 * Math.max(fundo, dela) ? { p: mais(p, x), linha: junto ? quina : mais(p, x), solta: false } : reta
    }
    c.pontas = [canto(w.start, c.trechos[0].fundo), canto(w.end, c.trechos.at(-1).fundo)]
    const [de, ate] = c.pontas.map(x => escalar(menos(x.p, w.start), d)), l = comprimento(w)
    // Ponta de um pilar estreito: as duas esquadrias se cruzam antes da face externa.
    if (ate - de < 1e-6) c.bico = mais(w.start, vezes(menos(c.pontas[0].p, w.start), l / (de + l - ate)))
    c.planta = contornoDoTrecho(w, c, 0, l)
  }
  return saida
}

/** Contorno em planta do trecho de `a` a `b`: a face medida, na ida, e a de fora, na volta. */
export function contornoDoTrecho(w, c, a, b) {
  const l = comprimento(w), d = direcao(w)
  if (c.bico) return a > 1e-6 || l - b > 1e-6 ? [naParede(w, a), naParede(w, b)] : [w.start, w.end, c.bico]
  const [de, ate] = c.pontas.map(x => escalar(menos(x.p, w.start), d)), volta = []
  const ponto = (s, fundo) => s < 1e-6 ? c.pontas[0].p : l - s < 1e-6 ? c.pontas[1].p : mais(naParede(w, s), vezes(c.fora, fundo))
  for (const t of c.trechos) {
    const x = Math.max(a, t.de), y = Math.min(b, t.ate)
    if (y - x <= 1e-6) continue
    // A quebra entre dois trechos some quando cai dentro da esquadria.
    if (x === a || (x > de && x < ate)) volta.push(ponto(x, t.fundo))
    if (y === b || (y > de && y < ate)) volta.push(ponto(y, t.fundo))
  }
  return [naParede(w, a), naParede(w, b), ...volta.reverse()]
}

/** Até a outra face, no trecho inteiro de um vão. */
export const passante = (c, a, b) => Math.max(...c.trechos.filter(t => t.de < b && t.ate > a).map(t => t.outra), 0) || c.trechos[0].outra

/** Pedaços cheios da parede, com o contorno e as linhas da face de fora. Onde o vizinho completa a parede não há linha no meio dela. */
export function pedacos(r, w, c) {
  const l = comprimento(w), ponto = (s, fundo) => s < 1e-6 ? c.pontas[0].linha : l - s < 1e-6 ? c.pontas[1].linha : mais(naParede(w, s), vezes(c.fora, fundo))
  return cheios(r, w).map(([a, b]) => {
    const externas = c.bico ? [] : c.trechos.filter(t => !t.junto && Math.min(b, t.ate) - Math.max(a, t.de) > 1e-6).map(t => ({ linha: [ponto(Math.max(a, t.de), t.fundo), ponto(Math.min(b, t.ate), t.fundo)], origem: t.origem }))
    if (a < 1e-6 && c.pontas[0].solta) externas.push({ linha: [w.start, c.pontas[0].p], origem: c.trechos[0].origem })
    if (l - b < 1e-6 && c.pontas[1].solta) externas.push({ linha: [w.end, c.pontas[1].p], origem: c.trechos.at(-1).origem })
    return { dentro: [naParede(w, a), naParede(w, b)], contorno: contornoDoTrecho(w, c, a, b), externas }
  })
}

/** Folha e arco da porta, quando o usuário informou para onde ela abre. A que abre para fora tem a dobradiça na outra face. */
export function folha(r, w, { vao, a, b }, c) {
  if (vao.kind !== 'porta' || !vao.swing || b - a < 0.05) return null
  const base = vezes(c.fora, vao.swing.inward ? 0 : passante(c, a, b)), raio = b - a
  const eixo = mais(naParede(w, vao.swing.hingeAtStart ? a : b), base), batente = mais(naParede(w, vao.swing.hingeAtStart ? b : a), base)
  return { eixo, batente, ponta: mais(eixo, vezes(c.fora, vao.swing.inward ? -raio : raio)), raio }
}
/** Como quem está dentro do cômodo, de frente para a porta, a vê. */
export function abertura(r, w, vao) {
  if (!vao.swing) return 'Não informada'
  const inicioADireita = cruz(direcao(w), paraFora(r, w)) < 0
  return `${vao.swing.inward ? 'Para dentro' : 'Para fora'}, dobradiça à ${vao.swing.hingeAtStart === inicioADireita ? 'direita' : 'esquerda'}`
}

export function cantosDaViga(b) {
  const l = distancia(b.start, b.end), d = vezes(menos(b.end, b.start), 1 / l), n = [-d[1] * b.width.value / 2, d[0] * b.width.value / 2]
  return [menos(b.start, n), menos(b.end, n), mais(b.end, n), mais(b.start, n)]
}

/** Pisos de baixo para cima, patamar incluído, e o caminho de quem sobe. É o `Stair.steps` e o `Stair.path` do Swift. */
export function degraus(s) {
  const u = s.direction, lado = s.turnsLeft ? 1 : -1, v = [-u[1] * lado, u[0] * lado], w = s.width.value, t = s.tread.value
  const caixote = (p, d, fundo, largura) => { const n = [-d[1] * largura / 2, d[0] * largura / 2], q = mais(p, vezes(d, fundo)); return [menos(p, n), menos(q, n), mais(q, n), mais(p, n)] }
  const lance = (p, d, n) => Array.from({ length: Math.max(0, n) }, (_, i) => caixote(mais(p, vezes(d, i * t)), d, t, w))
  if (s.shape === 'reta') return { pisos: lance(s.start, u, s.risers - 1), caminho: [s.start, mais(s.start, vezes(u, (s.risers - 1) * t))] }
  const antes = Math.min(Math.max(s.firstRisers, 1), s.risers - 1), canto = mais(s.start, vezes(u, (antes - 1) * t)), resto = s.risers - 1 - antes, virada = mais(canto, vezes(u, w / 2))
  if (s.shape === 'L') return { pisos: [...lance(s.start, u, antes - 1), caixote(canto, u, w, w), ...lance(mais(virada, vezes(v, w / 2)), v, resto)], caminho: [s.start, virada, mais(virada, vezes(v, w / 2 + resto * t))] }
  const volta = mais(virada, vezes(v, w))
  return { pisos: [...lance(s.start, u, antes - 1), caixote(mais(canto, vezes(v, w / 2)), u, w, 2 * w), ...lance(mais(canto, vezes(v, w)), vezes(u, -1), resto)], caminho: [s.start, virada, volta, menos(volta, vezes(u, w / 2 + resto * t))] }
}
export const nomeDaEscada = s => `Escada ${s.risers} x ${metros(s.rise)}, piso ${metros(s.tread)}`
/** Os dois riscos da ponta da seta, com `t` metros. */
export function seta(caminho, t = 0.12) {
  const [a, b] = caminho.slice(-2), d = vezes(menos(b, a), 1 / distancia(a, b)), n = [-d[1] * t / 2, d[0] * t / 2], q = menos(b, vezes(d, t))
  return [[b, mais(q, n)], [b, menos(q, n)]]
}
const pares = p => p.slice(1).map((q, i) => [p[i], q])
/** Todos os riscos da escada: pisos, caminho e seta. */
export const riscosDaEscada = s => { const { pisos, caminho } = degraus(s); return [...pisos.flatMap(p => pares([...p, p[0]])), ...pares(caminho), ...seta(caminho)] }

// MARK: Entrega

/** O que ainda impede uma entrega, na mesma ordem do Swift. Vazio quando pode. */
export function pendencia(comodos, { juntos = true, comVigas: olharVigas = true } = {}) {
  if (!comodos.some(r => r.walls.some(w => comprimento(w) > 0.01))) return ['nada_para_desenhar', 'Não há paredes para desenhar.']
  const nomes = lista => lista.slice(0, 5).map(r => r.name).join(', ') + (lista.length > 5 ? ` e mais ${lista.length - 5}` : '')
  const semRevisao = comodos.filter(r => !r.reviewedAt), comPontos = comodos.filter(r => r.electricalPoints.some(p => p.status === 'pendente')), comVigas = comodos.filter(r => r.beams?.some(b => b.status === 'pendente')), soltos = comodos.filter(r => !r.placement)
  if (semRevisao.length) return ['nao_revisado', `Revise no app antes de emitir: ${nomes(semRevisao)}.`]
  if (comPontos.length) return ['pontos_pendentes', `Há pontos elétricos a confirmar em: ${nomes(comPontos)}. Confirme ou descarte cada um na revisão, no app.`]
  if (olharVigas && comVigas.length) return ['vigas_pendentes', `Há vigas a confirmar em: ${nomes(comVigas)}. Confirme ou descarte cada uma na revisão, no app.`]
  if (juntos && comodos.length > 1 && soltos.length) return ['fora_da_planta', `Posicione na planta do andar, no app: ${nomes(soltos)}.`]
  return null
}
export function exigirPronto(comodos, opcoes) {
  const falta = pendencia(comodos, opcoes)
  if (falta) throw new Erro(409, ...falta)
}

export const notaDaEspessura = solidos => [...solidos.values()].some(c => c.trechos.some(t => t.origem === 'deduzido'))
  ? 'Cotas da face interna. Espessura de 0,15 m* assumida onde não foi medida.' : 'Cotas da face interna. Espessura das paredes medida ou digitada.'

export const RESSALVAS = [
  'Erro esperado de 1 a 2 cm dentro de cada cômodo; entre cômodos pode ser maior.',
  'O asterisco e o laranja marcam o que foi deduzido: confira em campo.',
  'Não representa fiação, tubulação nem estrutura embutida.',
  'A responsabilidade técnica é do profissional que assina.',
]
