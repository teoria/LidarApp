import assert from 'node:assert/strict'
import { test } from 'node:test'
import { endereco } from '../src/seguranca.js'
import { SENHA, subir } from './apoio.js'

test('cria a conta, entra, troca a senha e sai', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br')
  assert.match((await a.site.abrir('/conta')).texto, /iPhone de teste/)
  const troca = await a.site.mandar('/conta/senha', { senha: SENHA, nova: 'outra senha comprida' })
  assert.equal(troca.status, 303)
  assert.equal((await a.api('GET', '/api/conta')).status, 401, 'trocar a senha desliga os aparelhos')
  assert.equal((await a.site.abrir('/conta')).status, 200, 'quem trocou continua dentro')
  const velho = a.site.cookie
  assert.equal((await a.site.mandar('/sair')).para, '/entrar')
  assert.equal((await s.pedir('/conta', { headers: { cookie: velho } })).headers.get('location'), '/entrar', 'o cookie antigo morre no servidor')
  const outro = s.navegador()
  assert.equal((await outro.mandar('/entrar', { email: 'ana@exemplo.com.br', senha: SENHA })).status, 401)
  assert.equal((await outro.mandar('/entrar', { email: ' ANA@exemplo.com.br ', senha: 'outra senha comprida' })).status, 303)
})

test('recusa cadastro ruim e não diz que o e-mail já existe', async t => {
  const s = await subir(t), n = s.navegador()
  await s.conta('ana@exemplo.com.br')
  const cadastro = o => n.mandar('/criar-conta', { email: 'b@exemplo.com.br', senha: SENHA, ciente: 'sim', ...o })
  assert.equal((await cadastro({ email: 'sem arroba' })).status, 422)
  assert.equal((await cadastro({ senha: 'curta' })).status, 422)
  assert.equal((await cadastro({ ciente: '' })).status, 422)
  const repetido = await cadastro({ email: 'ana@exemplo.com.br' })
  assert.equal(repetido.status, 409)
  assert.match(repetido.texto, /Não foi possível criar a conta com esses dados/)
  const fechado = await subir(t, { cadastroAberto: false })
  assert.equal((await fechado.navegador().mandar('/criar-conta', { email: 'b@exemplo.com.br', senha: SENHA, ciente: 'sim' })).status, 403)
})

test('segredos ficam só como hash no banco', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br')
  const tudo = JSON.stringify([s.banco.todos('SELECT * FROM contas'), s.banco.todos('SELECT * FROM acessos')])
  for (const segredo of [SENHA, a.token, a.site.cookie.split('=')[1]]) assert.ok(!tudo.includes(segredo))
})

test('freia a adivinhação de senha', async t => {
  const s = await subir(t)
  await s.conta('ana@exemplo.com.br')
  const tentar = senha => s.pedir('/api/aparelhos', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ email: 'ana@exemplo.com.br', senha }) })
  for (let i = 0; i < 10; i++) assert.equal((await tentar('errada')).status, 401)
  const parado = await tentar(SENHA)
  assert.equal(parado.status, 429)
  assert.ok(parado.headers.get('retry-after'))
  s.relogio.agora += 16 * 60_000
  assert.equal((await tentar(SENHA)).status, 201)
})

test('formulário de outro site ou sem o código não vale', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br')
  assert.equal((await a.site.mandar('/conta/excluir', { senha: SENHA }, { origin: 'https://malvado.example' })).status, 403)
  assert.equal((await a.site.mandar('/conta/excluir', { senha: SENHA }, { origin: 'null' })).status, 403)
  assert.equal((await a.site.mandar('/conta/excluir', { senha: SENHA, csrf: 'x' })).status, 403)
  assert.equal((await a.site.mandar('/conta/excluir', { senha: 'errada' })).status, 403)
  assert.equal((await a.site.abrir('/conta')).status, 200)
  // O cookie não abre a API, e o token não abre o site.
  assert.equal((await s.pedir('/api/conta', { headers: { cookie: a.site.cookie } })).status, 401)
  assert.equal((await s.pedir('/conta', { headers: { authorization: `Bearer ${a.token}` } })).status, 303)
})

test('sessão e aparelho vencem; aparelho usado se renova', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br')
  s.relogio.agora += 15 * 86400_000
  assert.equal((await a.site.abrir('/conta')).status, 303)
  assert.equal((await a.api('GET', '/api/conta')).status, 200)
  s.relogio.agora += 179 * 86400_000
  assert.equal((await a.api('GET', '/api/conta')).status, 200)
  s.relogio.agora += 181 * 86400_000
  assert.equal((await a.api('GET', '/api/conta')).status, 401)
})

test('desliga o aparelho pelo site e pelo app, mas não o de outra pessoa', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br'), b = await s.conta('bia@exemplo.com.br')
  const id = /aparelhos\/([\w-]+)\/desligar/.exec((await a.site.abrir('/conta')).texto)[1]
  assert.equal((await b.site.mandar(`/conta/aparelhos/${id}/desligar`)).status, 404)
  assert.equal((await a.api('GET', '/api/conta')).status, 200)
  await a.site.mandar(`/conta/aparelhos/${id}/desligar`)
  assert.equal((await a.api('GET', '/api/conta')).status, 401)
  assert.equal((await b.api('DELETE', '/api/aparelhos/atual')).status, 204)
  assert.equal((await b.api('GET', '/api/conta')).status, 401)
})

test('cabeçalhos, caminhos estranhos e erros sem detalhe', async t => {
  const s = await subir(t), r = await s.pedir('/entrar')
  assert.match(r.headers.get('content-security-policy'), /default-src 'none'/)
  for (const [nome, valor] of [['x-content-type-options', 'nosniff'], ['x-frame-options', 'DENY'], ['referrer-policy', 'same-origin'], ['cache-control', 'private, no-store']]) assert.equal(r.headers.get(nome), valor)
  assert.equal((await s.pedir('/saude')).status, 200)
  for (const caminho of ['/..%2f..%2fetc/passwd', '/../src/app.js', '/estilo.css/../../package.json', '/%', '//']) assert.ok([400, 404].includes((await s.pedir(caminho)).status), caminho)
  assert.equal((await s.pedir('/saude', { method: 'DELETE' })).status, 405)
  assert.equal((await s.pedir('/api/conta', { method: 'POST' })).status, 405)
  s.banco.um = () => { throw new Error('segredo do banco') }
  const quebrado = await s.pedir('/saude'), texto = await quebrado.text()
  assert.equal(quebrado.status, 500)
  assert.ok(!texto.includes('segredo') && !s.registros.join('').includes('segredo do banco'))
})

test('cookie com https exige conexão segura', async t => {
  const s = await subir(t, { urlPublica: 'https://teste.local' })
  const r = await s.pedir('/criar-conta', { method: 'POST', headers: { origin: 'https://teste.local' }, body: new URLSearchParams({ email: 'a@exemplo.com.br', senha: SENHA, ciente: 'sim' }) })
  assert.match(r.headers.get('set-cookie'), /^__Host-sessao=[\w-]{43}; Path=\/; HttpOnly; SameSite=Lax; Max-Age=\d+; Secure$/)
  assert.ok(r.headers.get('strict-transport-security'))
})

test('endereço de rede atrás de proxy usa o valor que o proxy escreveu', () => {
  const req = (remoteAddress, x) => ({ socket: { remoteAddress }, headers: { 'x-forwarded-for': x } })
  assert.equal(endereco(req('10.0.0.1', '1.1.1.1, 2.2.2.2'), true), '2.2.2.2')
  assert.equal(endereco(req('::ffff:10.0.0.1', '1.1.1.1'), false), '10.0.0.1')
  assert.equal(endereco(req('2001:db8::1'), false), endereco(req('2001:db8:0:0:ffff::2'), false))
})

test('os registros não identificam ninguém', async t => {
  const s = await subir(t), a = await s.conta('ana@exemplo.com.br')
  await a.site.mandar('/conta/aparelhos/11111111-1111-4111-8111-111111111111/desligar')
  const tudo = s.registros.join('\n')
  assert.match(tudo, /"rota":"POST \/conta\/aparelhos\/:id\/desligar"/)
  for (const x of ['ana@', '127.0.0.1', '11111111', a.token]) assert.ok(!tudo.includes(x), x)
})
