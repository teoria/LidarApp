import assert from 'node:assert/strict'
import { request } from 'node:http'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { lerProjeto, LIMITE_BYTES } from '../src/formato.js'
import { apagarVencidos } from '../src/retencao.js'
import { casa, SENHA, subir } from './apoio.js'

test('envia, repete, lê, atualiza e apaga', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), p = casa()
  const novo = await a.enviar(p), etag = novo.headers.get('etag')
  assert.equal(novo.status, 201)
  assert.deepEqual((await novo.json()).camposIgnorados, [])
  assert.equal((await a.enviar(p)).status, 200, 'repetir o mesmo envio dá certo')
  const lido = await a.api('GET', `/api/projetos/${p.id.toLowerCase()}`)
  assert.equal(lido.headers.get('etag'), etag)
  assert.deepEqual(await lido.json(), p, 'nada do formato conhecido se perde')

  const mudado = { ...p, name: 'Casa nova' }
  const semVersao = await a.enviar(mudado)
  assert.equal(semVersao.status, 428)
  assert.equal((await semVersao.json()).etag, etag)
  assert.equal((await a.enviar(mudado, { 'if-match': '"velho"' })).status, 412)
  const trocado = await a.enviar(mudado, { 'if-match': etag })
  assert.equal(trocado.status, 200)
  assert.equal((await a.enviar(p, { 'if-match': etag })).status, 412, 'o etag antigo não serve mais')
  assert.equal((await a.enviar(mudado, { 'if-match': etag })).status, 200, 'resposta perdida: repetir ainda dá certo')
  assert.equal((await a.enviar(p, { 'if-match': '*' })).status, 200, 'o usuário mandou trocar assim mesmo')
  assert.equal((await (await a.api('GET', '/api/projetos')).json()).projetos.length, 1)

  assert.equal((await a.api('DELETE', `/api/projetos/${p.id}`)).status, 204)
  assert.equal((await a.api('GET', `/api/projetos/${p.id}`)).status, 404)
  const apagado = await a.enviar(p, { 'if-match': etag })
  assert.equal(apagado.status, 412)
  assert.equal((await apagado.json()).erro, 'apagado_no_servidor')
  assert.equal((await a.enviar(p)).status, 201)
})

test('uma conta não alcança o projeto da outra, nem com o mesmo id', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), b = await s.conta('bia@exemplo.com.br'), p = casa()
  await a.enviar(p)
  for (const metodo of ['GET', 'DELETE']) assert.equal((await b.api(metodo, `/api/projetos/${p.id}`)).status, 404)
  assert.equal((await b.enviar({ ...p, name: 'De Bia' })).status, 201, 'o mesmo id em outra conta é outro projeto')
  assert.equal((await (await a.api('GET', `/api/projetos/${p.id}`)).json()).name, p.name)
  await b.api('DELETE', `/api/projetos/${p.id}`)
  assert.equal((await a.api('GET', `/api/projetos/${p.id}`)).status, 200)
  for (const [m, c] of [['GET', '/api/projetos'], ['GET', `/api/projetos/${p.id}`], ['DELETE', `/api/projetos/${p.id}`], ['PUT', `/api/projetos/${p.id}`]]) assert.equal((await s.pedir(c, { method: m })).status, 401)
})

test('recusa formato errado e diz onde', () => {
  const casos = [
    [p => { p.formatVersion = 2 }, 'versao_nova'],
    [p => { delete p.name }, 'name'],
    [p => { p.name = 'x'.repeat(201) }, 'name'],
    [p => { p.floors = [] }, 'floors'],
    [p => { p.floors[0].rooms[0].walls[0].start[0] = Infinity }, 'floors[0].rooms[0].walls[0].start[0]'],
    [p => { p.floors[0].rooms[0].walls[0].start = [1, 2, 3] }, 'floors[0].rooms[0].walls[0].start'],
    [p => { p.floors[0].rooms[0].ceilingHeight.value = -1 }, 'floors[0].rooms[0].ceilingHeight.value'],
    [p => { p.floors[0].rooms[0].ceilingHeight.origin = 'chute' }, 'floors[0].rooms[0].ceilingHeight.origin'],
    [p => { p.floors[0].rooms[0].openings[0].id = '../x' }, 'floors[0].rooms[0].openings[0].id'],
    [p => { p.floors[0].rooms[0].reviewedAt = 'ontem' }, 'floors[0].rooms[0].reviewedAt'],
    [p => { p.floors[0].rooms[1].id = p.floors[0].rooms[0].id }, 'rooms'],
    [p => { const r = p.floors[0].rooms[0]; p.floors[0].rooms = Array.from({ length: 9 }, (_, i) => ({ ...r, id: r.id.slice(0, -1) + i, walls: Array(400).fill(r.walls[0]) })) }, 'walls'],
  ]
  for (const [estragar, onde] of casos) {
    const p = casa()
    estragar(p)
    assert.throws(() => lerProjeto(p), e => e.status === 422 && (e.extra.campo === onde || e.codigo === onde), onde)
  }
  for (const v of [null, [], 'x', 1, {}]) assert.throws(() => lerProjeto(v), { status: 422 })
})

test('campo desconhecido é descartado e avisado', () => {
  const p = casa()
  p.floors[0].rooms[0].cor = 'azul'
  p.segredo = 1
  const r = lerProjeto(JSON.parse(JSON.stringify(p).replace('"segredo":1', '"segredo":1,"__proto__":{"plano":"pago"}')))
  assert.deepEqual(r.ignorados, ['floors[].rooms[].cor', 'segredo', '__proto__'])
  assert.deepEqual(r.projeto, casa())
  assert.equal({}.plano, undefined)
})

test('corpo malformado, gigante ou do tipo errado', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), p = casa(), caminho = `/api/projetos/${p.id}`
  const mandar = (body, tipo = 'application/json') => s.pedir(caminho, { method: 'PUT', headers: { authorization: `Bearer ${a.token}`, 'content-type': tipo }, body })
  assert.equal((await mandar('{"formatVersion":')).status, 400)
  assert.equal((await mandar(Buffer.from([0x22, 0xff, 0x22]))).status, 400)
  assert.equal((await mandar('['.repeat(200_000))).status, 400)
  assert.equal((await mandar(JSON.stringify(p), 'text/plain')).status, 415)
  assert.equal((await a.enviar({ ...p, id: '11111111-1111-4111-8111-111111111111' }, {})).status, 201)
  assert.equal((await a.api('PUT', caminho, { ...p, id: '11111111-1111-4111-8111-111111111111' })).status, 422)
  // Com o tamanho declarado, e depois em pedaços sem declarar nada.
  const cru = (cabecalhos, escrever) => new Promise((certo, errado) => {
    const r = request(s.base + caminho, { method: 'PUT', headers: { authorization: `Bearer ${a.token}`, 'content-type': 'application/json', ...cabecalhos } }, x => { x.resume(); certo(x) })
    r.on('error', errado)
    escrever(r)
  })
  const declarado = await cru({ 'content-length': LIMITE_BYTES + 1 }, r => r.write('{'))
  assert.equal(declarado.statusCode, 413)
  assert.equal(declarado.headers.connection, 'close')
  assert.equal((await cru({ 'transfer-encoding': 'chunked' }, r => { for (let i = 0; i < 40; i++) r.write(' '.repeat(65536)) })).statusCode, 413)
  assert.equal((await s.pedir('/saude')).status, 200)
})

test('apagar tira o conteúdo do arquivo do banco', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), p = { ...casa(), name: 'MARCADOR-DO-PROJETO' }
  await a.enviar(p)
  const contem = marca => ['', '-wal'].some(f => { try { return readFileSync(s.arquivo + f).includes(marca) } catch { return false } })
  assert.ok(contem('MARCADOR-DO-PROJETO'))
  await a.api('DELETE', `/api/projetos/${p.id}`)
  assert.ok(!contem('MARCADOR-DO-PROJETO'))
  await a.enviar(p)
  assert.equal((await a.site.mandar('/conta/excluir', { senha: SENHA })).status, 200)
  assert.ok(!contem('MARCADOR-DO-PROJETO') && !contem('ana@exemplo.com.br'))
  for (const tabela of ['contas', 'acessos', 'projetos', 'links']) assert.equal(s.banco.um(`SELECT count(*) AS n FROM ${tabela}`).n, 0, tabela)
  assert.equal((await a.api('GET', '/api/projetos')).status, 401)
})

test('a retenção apaga só o que venceu', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br')
  await s.conta('bia@exemplo.com.br')
  await s.conta('caio@exemplo.com.br')
  s.banco.rodar(`UPDATE contas SET plano = 'pago' WHERE email = 'bia@exemplo.com.br'`)
  s.relogio.agora += 100 * 86400_000
  await a.enviar(casa())
  s.relogio.agora += 650 * 86400_000
  assert.equal(apagarVencidos(s.banco, { agora: s.relogio.agora, retencaoDias: 730 }).contas, 1)
  assert.deepEqual(s.banco.todos('SELECT email FROM contas ORDER BY email').map(c => c.email), ['ana@exemplo.com.br', 'bia@exemplo.com.br'])
  assert.equal(s.banco.um('SELECT count(*) AS n FROM projetos').n, 1)
  assert.equal(apagarVencidos(s.banco, { agora: s.relogio.agora * 2, retencaoDias: 0 }).contas, 0)
})
