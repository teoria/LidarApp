import assert from 'node:assert/strict'
import { test } from 'node:test'
import { csv } from '../src/csv.js'
import { dxf } from '../src/dxf.js'
import { comprimir, ifc, texto } from '../src/ifc.js'
import { lerProjeto } from '../src/formato.js'
import { abertura, area, corpos, degraus, folha, furos, niveis, posicionado } from '../src/modelo.js'
import { svg } from '../src/svg.js'
import { casa, subir } from './apoio.js'

const perto = (a, b) => assert.ok(Math.abs(a - b) < 1e-6, `${a}, esperado ${b}`)
const terreo = p => p.floors[0].rooms.map(posicionado)

test('exportar pede plano pago, dono e andar', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), b = await s.conta('bia@exemplo.com.br'), p = casa()
  await a.enviar(p)
  const caminho = `/projetos/${p.id}/exportar/`
  const negado = await a.api('GET', `/api${caminho}ifc`)
  assert.equal(negado.status, 402)
  assert.equal((await negado.json()).erro, 'plano_pago')
  assert.equal((await a.site.abrir(`${caminho}csv`)).status, 402)
  s.banco.rodar(`UPDATE contas SET plano = 'pago'`)
  assert.equal((await b.api('GET', `/api${caminho}ifc`)).status, 404, 'pagar não abre o projeto dos outros')
  assert.equal((await s.pedir(`/api${caminho}ifc`)).status, 401)
  const modelo = await a.site.abrir(`${caminho}ifc`)
  assert.equal(modelo.status, 200)
  assert.match(modelo.texto, /^ISO-10303-21;/)
  assert.equal(modelo.cabecalhos.get('content-disposition'), 'attachment; filename="casa-d-avila-n-1.ifc"')
  const semAndar = await a.api('GET', `/api${caminho}dxf`)
  assert.equal(semAndar.status, 422)
  const { andares } = await semAndar.json()
  for (const f of ['dxf', 'svg', 'svg-eletrica']) assert.equal((await a.api('GET', `/api${caminho}${f}?andar=${andares[1].id}`)).status, 200, f)
  assert.equal((await a.api('GET', `/api${caminho}dxf?andar=x`)).status, 404)
  for (const f of ['exe', 'constructor', '__proto__']) assert.equal((await a.api('GET', `/api${caminho}${f}`)).status, 404)
})

test('os dados crus saem no plano grátis', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), b = await s.conta('bia@exemplo.com.br'), p = casa()
  await a.enviar(p)
  assert.deepEqual(JSON.parse((await a.site.abrir(`/projetos/${p.id}/dados`)).texto), p)
  assert.equal((await b.site.abrir(`/projetos/${p.id}/dados`)).status, 404)
})

test('sem revisão, com ponto pendente ou fora da planta não há arquivo', () => {
  const casos = [
    ['nao_revisado', r => { delete r.reviewedAt }], ['pontos_pendentes', r => { r.electricalPoints[0].status = 'pendente' }],
    ['vigas_pendentes', r => { r.beams = casa().floors[0].rooms[0].beams; r.beams[1].status = 'pendente' }],
    ['fora_da_planta', r => { delete r.placement }], ['nada_para_desenhar', (r, p) => { p.floors[0].rooms.forEach(x => { x.walls = [] }); p.floors[1].rooms = [] }],
  ]
  for (const [codigo, estragar] of casos) {
    const p = casa()
    estragar(p.floors[0].rooms[1], p)
    for (const fazer of [() => ifc(p), () => dxf(p, p.floors[0])]) assert.throws(fazer, { status: 409, codigo })
    if (['fora_da_planta', 'vigas_pendentes'].includes(codigo)) csv(p); else assert.throws(() => csv(p), { codigo })
  }
  const so = casa()
  so.floors = [so.floors[1]]
  delete so.floors[0].rooms[0].placement
  ifc(so) // um cômodo só não cai em cima de ninguém
})

/** Área de um contorno; em sentido horário também sai positiva. */
const areaDe = p => Math.abs(p.reduce((s, a, i) => { const b = p[(i + 1) % p.length]; return s + a[0] * b[1] - b[0] * a[1] }, 0) / 2)
/** Cômodo a partir dos cantos, em ordem anti-horária. */
const comodo = (cantos, espessura) => ({ ...casa().floors[0].rooms[0], beams: [], openings: [], electricalPoints: [], walls: cantos.map((p, i) => ({ id: String(i), start: p, end: cantos[(i + 1) % cantos.length], lengthOrigin: 'medido', inOutline: true, ...(espessura && { thickness: espessura }) })) })

test('espessura: padrão, digitada e a do vazio entre cômodos', () => {
  const [sala, quarto] = terreo(casa()), c = corpos([sala, quarto]), [porta, direita, , esquerda] = sala.walls.map(w => c.get(w))
  assert.deepEqual(esquerda.espessura, { value: 0.15, origin: 'deduzido' })
  assert.deepEqual(direita.espessura, { value: 0.2, origin: 'manual' })
  // O quarto cobre a sala até 2 m; mais 15 cm da parede lateral dele, o trecho é dividido. O resto é inteiro.
  // O quarto cobre metade da parede da sala: ela inteira não foi medida.
  assert.equal(porta.espessura.origin, 'deduzido')
  const frente = [comodo([[0, 0], [3, 0], [3, 2], [0, 2]]), comodo([[0, 2.2], [3, 2.2], [3, 4], [0, 4]])]
  assert.deepEqual(corpos(frente).get(frente[0].walls[2]).espessura.origin, 'medido')
  assert.deepEqual(porta.trechos.map(t => [t.de, t.ate, t.fundo, t.junto, t.origem].map(v => typeof v === 'number' ? Number(v.toFixed(4)) : v)), [[0, 2.15, 0.075, true, 'medido'], [2.15, 4, 0.15, false, 'deduzido']])
  perto(areaDe(porta.planta), 2.15 * 0.075 + 0.15 * 0.075 / 2 + 1.85 * 0.15 + 0.2 * 0.15 / 2)
  const afastar = (k, giro = 0) => { const p = casa(), r = p.floors[0].rooms[1]; r.placement.translation[1] -= k; r.placement.yaw += giro; const x = terreo(p); return corpos(x).get(x[0].walls[0]) }
  perto(afastar(0.1).trechos[0].outra, 0.25)
  perto(afastar(0.1).trechos[0].fundo, 0.125)
  for (const longe of [afastar(0.3), afastar(-0.12), afastar(0, 5 * Math.PI / 180)]) assert.deepEqual(longe.trechos.map(t => t.fundo), [0.15], 'longe, colado ou torto: não é a mesma parede')
  // Encaixe com o valor padrão chega do app como dedução e continua sendo.
  sala.walls[0].thickness = { value: 0.15, origin: 'deduzido' }
  assert.equal(corpos([sala, quarto]).get(sala.walls[0]).espessura.origin, 'deduzido')
  // Arrastado depois do encaixe, o valor assumido deixa de valer: manda o vazio.
  const longe = casa()
  longe.floors[0].rooms[0].walls[0].thickness = { value: 0.15, origin: 'deduzido' }
  longe.floors[0].rooms[1].placement.translation[1] -= 0.1
  const y = terreo(longe)
  perto(corpos(y).get(y[0].walls[0]).trechos[0].outra, 0.25)
})

test('cantos em esquadria, cômodo em L e pilar', () => {
  const l = comodo([[0, 0], [4, 0], [4, 1.5], [2, 1.5], [2, 3], [0, 3]]), soma = r => [...corpos([r]).values()].reduce((s, c) => s + areaDe(c.planta), 0)
  // Perímetro de 14 m, cinco cantos para fora e um para dentro: sobram quatro quadradinhos.
  perto(soma(l), 14 * 0.15 + 4 * 0.15 ** 2)
  perto(soma(comodo([[0, 0], [2, 0], [2, 2], [0, 2]], { value: 0.3, origin: 'manual' })), 8 * 0.3 + 4 * 0.3 ** 2)
  const pilar = comodo([[0, 0], [1, 0], [1, 0.5], [1.2, 0.5], [1.2, 0], [3, 0], [3, 2], [0, 2]]), c = [...corpos([pilar]).values()]
  perto(c[1].espessura.value, 0.2)
  assert.equal(c[2].planta.length, 3, 'a ponta do pilar não vira do avesso')
  const aberto = { ...l, isClosed: false }
  for (const p of [dxf, (x, f) => svg(f.rooms, { titulo: 'x' }).toString()]) for (const r of [aberto, pilar]) assert.ok(!String(p({ name: 'x' }, { name: 'y', rooms: [r] })).includes('NaN'))
})

test('folha da porta para os quatro lados', () => {
  const [sala] = terreo(casa()), w = sala.walls[0], c = corpos([sala]).get(w), furo = furos(sala, w)[0]
  const abrir = (hingeAtStart, inward) => { furo.vao.swing = { hingeAtStart, inward }; const f = folha(sala, w, furo, c); return [f.eixo, f.ponta].flat() }
  // A porta vai de x = 7,6 a 8,4, na parede de baixo, em y = -2. De dentro, o início da parede fica à direita.
  for (const [inicio, dentro, esperado, nome] of [
    [true, true, [7.6, -2, 7.6, -1.2], 'Para dentro, dobradiça à direita'], [false, true, [8.4, -2, 8.4, -1.2], 'Para dentro, dobradiça à esquerda'],
    [true, false, [7.6, -2.15, 7.6, -2.95], 'Para fora, dobradiça à direita'], [false, false, [8.4, -2.15, 8.4, -2.95], 'Para fora, dobradiça à esquerda'],
  ]) {
    abrir(inicio, dentro).forEach((v, i) => perto(v, esperado[i]))
    assert.equal(abertura(sala, w, furo.vao), nome)
    const p = casa()
    p.floors[0].rooms[0].openings[0].swing = { hingeAtStart: inicio, inward: dentro }
    const [, de, ate] = /ARC\r\n8\r\nPORTAS[\s\S]*?\r\n50\r\n([-\d.]+)\r\n51\r\n([-\d.]+)/.exec(dxf(p, p.floors[0]).toString('latin1'))
    perto((ate - de + 360) % 360, 90)
  }
  delete furo.vao.swing
  assert.equal(folha(sala, w, furo, c), null)
})

test('áreas, níveis e quantitativos', () => {
  const p = casa()
  perto(area(p.floors[0].rooms[0]).value, 12)
  perto(niveis(p)[1].value, 2.9)
  delete p.floors[1].level
  assert.deepEqual([niveis(p)[1].value.toFixed(2), niveis(p)[1].origin], ['2.85', 'deduzido'])
  p.floors[0].rooms[0].name = '=HYPERLINK("x")'
  p.floors[0].rooms[1].isClosed = false
  const s = csv(p)
  assert.ok(s.startsWith('\uFEFFCômodo;Item;Quantidade;Unidade;Origem\r\n'))
  assert.ok(s.includes(`"'=HYPERLINK(""x"")";Parede bruta;37,80;m²;medido`))
  assert.ok(s.includes('"Quarto";Cômodo aberto, sem quantitativos;;;'))
  assert.ok(s.includes(`"'=HYPERLINK(""x"")";Vigas;1;un;`))
  // A suíte tem uma parede de 3 m que só vai até 1,10 m: 14 x 2,7 menos 3 x 1,6.
  assert.ok(s.includes('"Suíte";Parede bruta;33,00;m²;deduzido'))
})

test('IFC: referências, identificadores e texto', () => {
  const s = ifc(casa()), linhas = s.split('\n').filter(l => l.startsWith('#')), vistos = new Set()
  for (const l of linhas) {
    const id = l.slice(0, l.indexOf('='))
    assert.ok(!vistos.has(id))
    for (const ref of l.slice(id.length).replace(/'(?:[^']|'')*'/g, '').match(/#\d+/g) ?? []) assert.ok(vistos.has(ref), l)
    vistos.add(id)
  }
  assert.ok(/^[\x20-\x7e\n]*$/.test(s))
  assert.ok(s.includes("Casa d''\\X2\\00C1\\X0\\vila; n\\X2\\00BA\\X0\\ 1"))
  assert.equal(texto("a'\\\n😀"), "'a''\\\\ \\X2\\D83DDE00\\X0\\'")
  assert.equal(comprimir('FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF'), '3' + '$'.repeat(21))
  assert.equal(linhas.filter(l => l.includes('=IFCBEAM(')).length, 1, 'viga descartada não sai')
})

test('nome com quebra de linha ou letra de fora não quebra o DXF nem o SVG', () => {
  const p = casa()
  p.name = 'A\r\n  0\r\nEOF\u0085😀 ő – ç'
  p.floors[0].rooms[0].name = '<script>&"\u0001'
  const d = dxf(p, p.floors[0]).toString('latin1')
  assert.equal(d.match(/\r\nEOF\r\n/g).length, 1)
  assert.ok(d.includes('A    0  EOF ? o \x96 \xe7'))
  assert.equal(d.split('\r\n').length % 2, 1, 'os grupos vêm em pares')
  const v = svg(p.floors[0].rooms, { titulo: p.name, completa: true }).toString()
  assert.ok(v.includes('&lt;script&gt;&amp;&quot; ') && !v.includes('<script>'))
})

test('o projeto no limite de tamanho ainda sai rápido', () => {
  const p = casa(), modelo = p.floors[0].rooms[0]
  p.floors[0].rooms = Array.from({ length: 200 }, (_, i) => ({ ...structuredClone(modelo), placement: { yaw: 0, translation: [(i % 20) * 4.2, Math.floor(i / 20) * 3.2, 0] }, walls: Array.from({ length: 10 }, (_, k) => modelo.walls[k % 4]) }))
  const inicio = performance.now()
  ifc(p); dxf(p, p.floors[0]); svg(p.floors[0].rooms, { titulo: 'x' })
  assert.ok(performance.now() - inicio < 10_000)
})

test('escada em L e em U sai nos quatro formatos', () => {
  const p = casa(), r = p.floors[0].rooms[0], medida = value => ({ value, origin: 'manual' })
  const escada = { id: '6A5C7C43-9A3B-4B51-8C0B-3E1B0C0F7A11', start: [1, 1], direction: [1, 0], width: medida(0.8), tread: medida(0.25), rise: medida(0.18), risers: 9, shape: 'U', firstRisers: 5, turnsLeft: true }
  const area = q => q.reduce((s, a, i) => { const b = q[(i + 1) % q.length]; return s + (a[0] * b[1] - a[1] * b[0]) / 2 }, 0)
  for (const [shape, patamar] of [['reta', 0.25 * 0.8], ['L', 0.64], ['U', 1.28]]) {
    const { pisos } = degraus({ ...escada, shape })
    assert.equal(pisos.length, 8)
    perto(pisos.reduce((s, q) => s + area(q), 0), 7 * 0.2 + patamar)
  }
  // Sobe 4 pisos de 25 cm, vira 80 cm à esquerda no patamar e volta outros 3.
  const fim = degraus(escada).caminho.at(-1)
  perto(fim[0], 1.25); perto(fim[1], 1.8)
  r.stairs = [escada]
  assert.deepEqual(lerProjeto(p).ignorados, [])
  assert.throws(() => lerProjeto({ ...p, floors: [{ ...p.floors[0], rooms: [{ ...r, stairs: [{ ...escada, risers: 1e9 }] }] }] }), { codigo: 'formato_invalido' })
  assert.ok(dxf(p, p.floors[0]).toString('latin1').includes('SOBE Escada 9 x 0,18'))
  assert.ok(svg(p.floors[0].rooms, { titulo: 'x', completa: true }).toString().includes('SOBE'))
  assert.equal(ifc(p).split('=IFCSTAIR(').length, 2)
  assert.ok(csv(p).includes('Degraus da escada (0,18 x 0,25);9;un;manual'))
})
