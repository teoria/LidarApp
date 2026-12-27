import assert from 'node:assert/strict'
import { test } from 'node:test'
import { csv } from '../src/csv.js'
import { dxf } from '../src/dxf.js'
import { comprimir, ifc, texto } from '../src/ifc.js'
import { area, espessuras, folha, furos, niveis, posicionado } from '../src/modelo.js'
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
    ['fora_da_planta', r => { delete r.placement }], ['nada_para_desenhar', (r, p) => { p.floors[0].rooms.forEach(x => { x.walls = [] }); p.floors[1].rooms = [] }],
  ]
  for (const [codigo, estragar] of casos) {
    const p = casa()
    estragar(p.floors[0].rooms[1], p)
    for (const fazer of [() => ifc(p), () => dxf(p, p.floors[0])]) assert.throws(fazer, { status: 409, codigo })
    if (codigo === 'fora_da_planta') csv(p); else assert.throws(() => csv(p), { codigo })
  }
  const so = casa()
  so.floors = [so.floors[1]]
  delete so.floors[0].rooms[0].placement
  ifc(so) // um cômodo só não cai em cima de ninguém
})

test('espessura: padrão, digitada e a do vazio entre cômodos', () => {
  const [sala, quarto] = terreo(casa()), esp = espessuras([sala, quarto])
  const [porta, direita, , esquerda] = sala.walls.map(w => esp.get(w))
  assert.deepEqual(esquerda, { valor: { value: 0.15, origin: 'deduzido' }, desenho: 0.15 })
  assert.deepEqual(direita, { valor: { value: 0.2, origin: 'manual' }, desenho: 0.2 })
  perto(porta.valor.value, 0.15)
  assert.equal(porta.valor.origin, 'deduzido')
  perto(porta.desenho, 0.075)
  perto(esp.get(quarto.walls[0]).desenho, 0.075)
  // O mesmo par com outros vazios. O quarto fica abaixo da sala, então ele desce.
  const afastar = k => { const p = casa(); p.floors[0].rooms[1].placement.translation[1] -= k; const c = terreo(p); return espessuras(c).get(c[0].walls[0]) }
  perto(afastar(0.1).valor.value, 0.25)
  perto(afastar(0.1).desenho, 0.125)
  assert.equal(afastar(0.3).desenho, 0.15, 'longe demais: não é a mesma parede')
  assert.equal(afastar(-0.12).valor.value, 0.15)
  perto(afastar(-0.12).desenho, 0.015)
  // 5 graus não é paralela.
  const torto = casa(); torto.floors[0].rooms[1].placement.yaw += 5 * Math.PI / 180
  const c = terreo(torto), girada = espessuras(c).get(c[0].walls[0])
  assert.equal(girada.desenho, 0.15)
})

test('folha da porta para os quatro lados', () => {
  const [sala] = terreo(casa()), w = sala.walls[0], esp = espessuras([sala])
  const ponta = (hingeAtStart, inward) => { sala.openings[0].swing = { hingeAtStart, inward }; const f = folha(sala, w, furos(sala, w)[0], esp); return [f.eixo, f.ponta].flat() }
  // A porta vai de x = 7,6 a 8,4, na parede de baixo, em y = -2.
  ponta(true, true).forEach((v, i) => perto(v, [7.6, -2, 7.6, -1.2][i]))
  ponta(false, true).forEach((v, i) => perto(v, [8.4, -2, 8.4, -1.2][i]))
  ponta(true, false).forEach((v, i) => perto(v, [7.6, -2.15, 7.6, -2.95][i]))
  delete sala.openings[0].swing
  assert.equal(folha(sala, w, furos(sala, w)[0], esp), null)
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
  assert.equal(linhas.filter(l => l.includes('=IFCBEAM(')).length, 1, 'viga pendente não sai')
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
