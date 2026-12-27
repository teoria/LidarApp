import assert from 'node:assert/strict'
import { test } from 'node:test'
import { casa, subir } from './apoio.js'

const criar = async (a, p, dias = 30) => {
  const r = await a.site.mandar(`/projetos/${p.id}/links`, { dias })
  return { ...r, caminho: /value="http:\/\/teste\.local(\/c\/[\w-]{43})"/.exec(r.texto)?.[1] }
}

test('o cliente vê a planta sem conta, e nada além dela', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), p = casa()
  Object.assign(p, { address: 'RUA-SECRETA' })
  Object.assign(p.floors[0].rooms[0], { notes: 'NOTA-SECRETA' })
  Object.assign(p.floors[0].rooms[0].electricalPoints[0], { circuit: 'CIRCUITO-SECRETO', voltage: 'TENSAO-SECRETA' })
  await a.enviar(p)
  const { caminho, status } = await criar(a, p)
  assert.equal(status, 201)
  const r = await s.pedir(caminho), texto = await r.text()
  assert.equal(r.status, 200)
  assert.match(r.headers.get('x-robots-tag'), /noindex/)
  assert.equal(r.headers.get('referrer-policy'), 'same-origin')
  for (const x of ['lang="pt-BR"', 'name="robots" content="noindex', 'Sala', 'Suíte', '12,00 m²', 'Planta baixa: Térreo', 'Pontos elétricos: Superior', 'class="deduzido">0,80*</span>', 'Tomada', 'responsabilidade técnica', 'Suíte, parede B', 'viga 0,20 x 0,30*']) assert.ok(texto.includes(x), x)
  for (const x of ['SECRET', 'Infiltração', 'Ana Souza', 'CAU A', 'ana@', '<form', '<script', 'style=']) assert.ok(!texto.includes(x), x)
  assert.ok(!JSON.stringify(s.banco.todos('SELECT * FROM links')).includes(caminho.slice(3)), 'o segredo não fica no banco')
  assert.ok(!s.registros.join('').includes(caminho.slice(3)), 'nem nos registros')
  // Só leitura.
  for (const method of ['POST', 'PUT', 'DELETE']) assert.equal((await s.pedir(caminho, { method })).status, 405)
})

test('link vencido, revogado, de projeto apagado ou inventado dá a mesma resposta', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), b = await s.conta('bia@exemplo.com.br'), p = casa()
  await a.enviar(p)
  const abrir = async c => { const r = await s.pedir(c); return [r.status, await r.text()] }
  const inventado = await abrir('/c/' + 'a'.repeat(43)), curto = await criar(a, p, 7), longo = await criar(a, p, 90)
  assert.equal(inventado[0], 404)
  s.relogio.agora += 7 * 86400_000 - 1
  assert.equal((await abrir(curto.caminho))[0], 200)
  s.relogio.agora += 1
  assert.deepEqual(await abrir(curto.caminho), inventado)
  const id = /links\/([\w-]+)\/revogar/.exec((await a.site.abrir(`/projetos/${p.id}`)).texto)[1]
  await b.enviar(p)
  assert.equal((await b.site.mandar(`/projetos/${p.id}/links/${id}/revogar`)).status, 404, 'o mesmo projeto em outra conta não alcança o link')
  assert.equal((await abrir(longo.caminho))[0], 200)
  assert.equal((await a.site.mandar(`/projetos/${p.id}/links/${id}/revogar`)).status, 303)
  assert.deepEqual(await abrir(longo.caminho), inventado)
  const outro = await criar(a, p)
  await a.api('DELETE', `/api/projetos/${p.id}`)
  await a.enviar(p)
  assert.deepEqual(await abrir(outro.caminho), inventado, 'reenviar o projeto não ressuscita o link')
})

test('criar link pede dono, prazo da lista e revisão', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), b = await s.conta('bia@exemplo.com.br'), p = casa()
  const { etag } = await (await a.enviar(p)).json()
  assert.equal((await criar(b, p)).status, 404)
  for (const dias of ['0', '365', 'x', '']) assert.equal((await criar(a, p, dias)).status, 422)
  const { caminho } = await criar(a, p)
  delete p.floors[0].rooms[0].reviewedAt
  await a.enviar(p, { 'if-match': etag })
  assert.equal((await criar(a, p)).status, 409)
  const previa = await (await s.pedir(caminho)).text()
  assert.ok(previa.includes('Prévia, não revisada') && previa.includes('PRÉVIA, NÃO REVISADA'), 'o link antigo avisa que a versão nova não foi revisada')
})

test('nome com HTML sai como texto em todas as páginas', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), p = casa(), ruim = `"><script>alert(1)</script><img src=x onerror=alert(1)>'`
  p.name = p.address = p.floors[0].name = p.floors[0].rooms[0].name = ruim
  s.banco.rodar(`UPDATE contas SET plano = 'pago'`)
  await a.enviar(p)
  const { caminho, texto } = await criar(a, p)
  const paginas = [texto, (await a.site.abrir('/projetos')).texto, (await a.site.abrir(`/projetos/${p.id}`)).texto, await (await s.pedir(caminho)).text(), (await a.site.abrir(`/projetos/${p.id}/exportar/svg?andar=${p.floors[0].id}`)).texto]
  for (const x of paginas) assert.ok(x.includes('&lt;script&gt;') && !/<script|<img/.test(x))
  const baixado = await a.site.abrir(`/projetos/${p.id}/exportar/ifc`)
  assert.match(baixado.cabecalhos.get('content-disposition'), /^attachment; filename="[a-z0-9-]+\.ifc"$/)
})

test('o dono vê, baixa e apaga; outra pessoa não', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), b = await s.conta('bia@exemplo.com.br'), p = casa()
  await a.enviar(p)
  const gratis = await a.site.abrir(`/projetos/${p.id}`)
  assert.ok(gratis.texto.includes('plano pago') && !gratis.texto.includes('/exportar/'))
  s.banco.rodar(`UPDATE contas SET plano = 'pago'`)
  const pago = (await a.site.abrir(`/projetos/${p.id}`)).texto
  for (const [, caminho] of pago.matchAll(/href="(\/projetos\/[^"]+\/exportar\/[^"]+)"/g)) assert.equal((await a.site.abrir(caminho)).status, 200, caminho)
  assert.equal((await b.site.abrir(`/projetos/${p.id}`)).status, 404)
  assert.equal((await b.site.mandar(`/projetos/${p.id}/apagar`, { certeza: 'sim' })).status, 404)
  assert.equal((await a.site.mandar(`/projetos/${p.id}/apagar`)).status, 422)
  assert.equal((await a.site.mandar(`/projetos/${p.id}/apagar`, { certeza: 'sim' })).para, '/projetos')
  assert.equal((await a.site.abrir(`/projetos/${p.id}`)).status, 404)
})

test('projetos incompletos ainda abrem', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), p = casa()
  const [sala, quarto] = p.floors[0].rooms
  delete quarto.placement
  sala.walls = []
  sala.isClosed = false
  p.floors[1].rooms = []
  await a.enviar(p)
  const r = await a.site.abrir(`/projetos/${p.id}`)
  assert.equal(r.status, 200)
  assert.ok(r.texto.includes('Ainda sem posição na planta') && r.texto.includes('aberto, sem área') && !r.texto.includes('NaN'))
  await a.enviar({ ...p, id: '11111111-1111-4111-8111-111111111111', floors: [{ ...p.floors[1] }] })
  assert.match((await a.site.abrir('/projetos/11111111-1111-4111-8111-111111111111')).texto, /ainda não tem cômodos/)
})

test('desenhar de novo tem limite por conta, e abrir o que já está pronto não gasta', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), p = casa()
  let { etag } = await (await a.enviar(p)).json()
  const { caminho } = await criar(a, p)
  for (let i = 0; i < 25; i++) assert.equal((await s.pedir(caminho)).status, 200)
  const vistos = []
  for (let i = 0; i < 21; i++) {
    p.name = `Casa ${i}`;
    ({ etag } = await (await a.enviar(p, { 'if-match': etag })).json())
    const r = await s.pedir(caminho)
    vistos.push(r.status)
    if (r.status === 200) assert.ok((await r.text()).includes(`Casa ${i}`))
  }
  assert.equal(vistos[0], 200)
  assert.equal(vistos.at(-1), 429)
})
