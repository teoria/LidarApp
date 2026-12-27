import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { mkdtempSync, rmSync, statSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { abrirBanco } from '../src/banco.js'

const src = nome => new URL(`../src/${nome}`, import.meta.url).pathname

test('liga, responde, encerra limpo e aceita os comandos de manutenção', async t => {
  const pasta = mkdtempSync(join(tmpdir(), 'lidarapp-')), env = { PATH: process.env.PATH, BANCO: join(pasta, 'b.db'), PORTA: '0' }
  t.after(() => rmSync(pasta, { recursive: true }))
  const p = spawn(process.execPath, [src('servidor.js')], { env, cwd: pasta })
  t.after(() => p.kill('SIGKILL'))
  let saida = ''
  const porta = await new Promise((certo, errado) => {
    p.stdout.on('data', d => { saida += d; const m = /"port":(\d+)/.exec(saida); if (m) certo(m[1]) })
    p.on('exit', () => errado(new Error('o servidor não ligou')))
  })
  assert.deepEqual(await (await fetch(`http://127.0.0.1:${porta}/saude`)).json(), { ok: true })
  assert.equal(statSync(env.BANCO).mode & 0o077, 0, 'só o dono lê o banco')

  const banco = abrirBanco(env.BANCO)
  banco.rodar(`INSERT INTO contas (id, email, senha, criada_em, usada_em) VALUES ('1', 'ana@exemplo.com.br', 'x', 0, ?)`, Date.now())
  const admin = (...a) => spawnSync(process.execPath, [src('admin.js'), ...a], { env, cwd: pasta, encoding: 'utf8' })
  assert.equal(admin('plano', 'Ana@exemplo.com.br', 'pago').status, 0)
  assert.equal(banco.um('SELECT plano FROM contas').plano, 'pago')
  assert.equal(admin('plano', 'nao@exemplo.com.br', 'pago').status, 1)
  assert.equal(admin('plano', 'ana@exemplo.com.br', 'ouro').status, 2)
  assert.match(admin('senha', 'ana@exemplo.com.br').stdout, /Senha provisória: [\w-]{20}/)
  assert.equal(admin('copia', join(pasta, 'copia.db')).status, 0)
  const copia = abrirBanco(join(pasta, 'copia.db'))
  assert.equal(copia.um('SELECT count(*) AS n FROM contas').n, 1)
  copia.fechar()
  assert.equal(admin('excluir', 'ana@exemplo.com.br', 'sim').status, 0)
  assert.equal(banco.um('SELECT count(*) AS n FROM contas').n, 0)
  banco.fechar()

  p.removeAllListeners('exit')
  const fim = new Promise(certo => p.on('exit', codigo => certo(codigo)))
  p.kill('SIGTERM')
  assert.equal(await fim, 0)
  assert.match(saida, /"encerrado":"SIGTERM"/)
})

test('não vai ao ar com https sem contato e local dos dados', () => {
  const pasta = mkdtempSync(join(tmpdir(), 'lidarapp-'))
  const r = spawnSync(process.execPath, [src('servidor.js')], { env: { PATH: process.env.PATH, URL_PUBLICA: 'https://exemplo.com.br', PORTA: '0' }, cwd: pasta, encoding: 'utf8', timeout: 5000 })
  rmSync(pasta, { recursive: true })
  assert.notEqual(r.status, 0)
  assert.match(r.stderr, /CONTATO_PRIVACIDADE/)
})
