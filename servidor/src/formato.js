// Formato de project.json: o mesmo que `Project` em LidarKit/Sources/LidarCore/Model.swift.
// Só passa o que está descrito aqui. Campo desconhecido é descartado e devolvido na resposta do envio.
import { Erro } from './resposta.js'

export const LIMITE_BYTES = 2 * 1024 * 1024
/** Por projeto. Seguram o custo dos desenhos, que cresce com o quadrado das paredes. */
const TOTAIS = { rooms: 200, walls: 2000, openings: 2000, electricalPoints: 5000, beams: 500 }

const errar = (onde, motivo) => { throw new Erro(422, 'formato_invalido', `O projeto tem um dado inválido em ${onde || 'project'}: ${motivo}.`, { campo: onde }) }

const num = (min, max) => (v, onde) => typeof v === 'number' && v >= min && v <= max ? v : errar(onde, `precisa ser um número de ${min} a ${max}`)
const int = (min, max) => (v, onde) => Number.isInteger(num(min, max)(v, onde)) ? v : errar(onde, 'precisa ser um número inteiro')
const bool = (v, onde) => typeof v === 'boolean' ? v : errar(onde, 'precisa ser verdadeiro ou falso')
const texto = max => (v, onde) => typeof v !== 'string' ? errar(onde, 'precisa ser um texto') : v.length > max ? errar(onde, `passa de ${max} caracteres`) : v.toWellFormed()
const um = (...opcoes) => (v, onde) => opcoes.includes(v) ? v : errar(onde, `precisa ser um destes valores: ${opcoes.join(', ')}`)
const data = (v, onde) => typeof v === 'string' && /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/.test(v) && !Number.isNaN(Date.parse(v)) ? v : errar(onde, 'precisa ser uma data ISO 8601 em UTC, sem fração de segundo')
export const UUID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i
const uuid = (v, onde) => typeof v === 'string' && UUID.test(v) ? v.toUpperCase() : errar(onde, 'precisa ser um UUID')
const vetor = (n, item) => (v, onde, x) => Array.isArray(v) && v.length === n ? v.map((e, i) => item(e, `${onde}[${i}]`, x)) : errar(onde, `precisa ser uma lista de ${n} números`)
const lista = (max, item, min = 0) => (v, onde, x) => Array.isArray(v) && v.length >= min && v.length <= max ? v.map((e, i) => item(e, `${onde}[${i}]`, x)) : errar(onde, `precisa ser uma lista de ${min} a ${max} itens`)
/** Campo opcional: o Swift não escreve os vazios. */
const op = f => Object.assign((v, onde, x) => f(v, onde, x), { opcional: true })
const obj = campos => (v, onde, x) => {
  if (v === null || typeof v !== 'object' || Array.isArray(v)) errar(onde, 'precisa ser um objeto')
  const saida = {}
  for (const [nome, ler] of Object.entries(campos)) {
    const aqui = onde ? `${onde}.${nome}` : nome, dado = Object.hasOwn(v, nome) ? v[nome] : undefined
    if (dado === undefined || dado === null) { if (ler.opcional) continue; errar(aqui, 'falta este campo') }
    saida[nome] = ler(dado, aqui, x)
  }
  for (const nome of Object.keys(v)) if (!Object.hasOwn(campos, nome) && x.ignorados.size < 50) x.ignorados.add(`${onde ? onde.replace(/\[\d+\]/g, '[]') + '.' : ''}${nome.slice(0, 60).toWellFormed()}`)
  return saida
}

const origem = um('medido', 'deduzido', 'manual')
const medida = (min, max) => obj({ value: num(min, max), origin: origem })
const ponto = vetor(2, num(-5000, 5000)), fracao = num(0, 1), nota = texto(200)
const situacao = um('pendente', 'confirmado', 'descartado')

const parede = obj({
  id: uuid, start: ponto, end: ponto, lengthOrigin: origem, inOutline: bool,
  coverage: op(fracao), electricalCoverage: op(fracao), tapeLength: op(num(0, 1000)),
  gap: op(obj({ below: num(-50, 50), above: num(-50, 50), answer: op(um('completar', 'baixa')) })),
  opposite: op(obj({ wallID: uuid, angle: num(-360, 360), drift: num(-1000, 1000), adjusted: bool })),
  visits: op(obj({ count: int(0, 1e6), spread: num(0, 1000) })),
  thickness: op(medida(0.01, 3)),
})
const vao = obj({
  id: uuid, wallID: uuid, kind: um('porta', 'janela', 'vao'), center: num(-1000, 1000),
  width: medida(0, 100), height: medida(0, 50), sill: medida(-5, 50),
  swing: op(obj({ hingeAtStart: bool, inward: bool })),
})
const pontoEletrico = obj({
  id: uuid, kind: um('tomada', 'interruptor', 'interruptorComTomada', 'luzTeto', 'arandela', 'spot', 'ventilador', 'quadro', 'arCondicionado', 'placaCega', 'sensor', 'canaleta'),
  wallID: op(uuid), along: num(-1000, 1000), ceilingPosition: ponto, height: medida(-5, 50), status: situacao,
  observations: int(0, 1e6), photo: op(texto(300)), circuit: nota, voltage: nota,
})
const comodo = obj({
  id: uuid, name: nota, sessionID: op(uuid), walls: lista(500, parede), openings: lista(500, vao),
  ceilingHeight: medida(0.1, 50), hasPlasterCeiling: op(bool), plasterDrop: op(num(0, 20)), mouldingHeight: op(num(0, 20)),
  isClosed: bool, warnings: lista(200, texto(1000)), electricalPoints: lista(1000, pontoEletrico),
  floorLevel: num(-5000, 5000), ceilingCoverage: op(fracao), floorCoverage: op(fracao), reviewedAt: op(data),
  placement: op(obj({ yaw: num(-1000, 1000), translation: vetor(3, num(-10000, 10000)) })),
  notes: op(texto(10000)),
  beams: op(lista(200, obj({ id: uuid, start: ponto, end: ponto, width: medida(0.01, 20), drop: medida(0, 20), status: situacao }))),
  stairs: op(lista(20, obj({
    id: uuid, start: ponto, direction: vetor(2, num(-1.001, 1.001)), width: medida(0.1, 20), tread: medida(0.05, 5), rise: medida(0.01, 5),
    risers: int(2, 60), shape: um('reta', 'L', 'U'), firstRisers: int(0, 60), turnsLeft: bool,
  }))),
  dismissedOpenings: op(lista(1000, ponto)),
})
const projeto = obj({
  formatVersion: int(1, 1), id: uuid, name: nota, address: texto(500), createdAt: data,
  floors: lista(50, obj({ id: uuid, name: nota, rooms: lista(200, comodo), level: op(medida(-2000, 2000)) }), 1),
  sheet: op(obj({ paper: um('A4', 'A3', 'A2', 'A1'), scale: op(int(1, 100000)), client: nota, author: nota, registry: nota, number: nota, revision: nota })),
})

/** Confere o projeto e devolve uma cópia só com o que é conhecido. */
export function lerProjeto(v) {
  if (Number.isInteger(v?.formatVersion) && v.formatVersion > 1) {
    throw new Erro(422, 'versao_nova', `O projeto foi salvo no formato ${v.formatVersion}, e este servidor só conhece o 1.`)
  }
  const x = { ignorados: new Set() }, limpo = projeto(v, '', x)
  const comodos = limpo.floors.flatMap(f => f.rooms)
  for (const [nome, max] of Object.entries(TOTAIS)) {
    const n = nome === 'rooms' ? comodos.length : comodos.reduce((s, r) => s + (r[nome]?.length ?? 0), 0)
    if (n > max) errar(nome, `o projeto tem ${n} itens, e o limite é ${max}`)
  }
  for (const [nome, itens] of [['floors', limpo.floors], ['rooms', comodos]]) {
    if (new Set(itens.map(i => i.id)).size < itens.length) errar(nome, 'há identificadores repetidos')
  }
  return { projeto: limpo, ignorados: [...x.ignorados] }
}
