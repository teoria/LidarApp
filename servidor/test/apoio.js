import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { abrirBanco } from '../src/banco.js'
import { criarApp } from '../src/app.js'

export const casa = () => JSON.parse(readFileSync(new URL('./casa.json', import.meta.url)))
export const SENHA = 'uma senha de teste'

/** Servidor de verdade em porta livre, com banco num diretório temporário e relógio que o teste adianta. */
export async function subir(t, opcoes = {}) {
  const pasta = mkdtempSync(join(tmpdir(), 'lidarapp-')), arquivo = join(pasta, 'teste.db'), banco = abrirBanco(arquivo)
  const relogio = { agora: Date.UTC(2027, 0, 1) }, registros = []
  const app = criarApp({ banco, urlPublica: 'http://teste.local', agora: () => relogio.agora, registrar: l => registros.push(l), ...opcoes })
  await new Promise(certo => app.listen(0, '127.0.0.1', certo))
  const base = `http://127.0.0.1:${app.address().port}`
  t.after(async () => { app.closeAllConnections(); await new Promise(certo => app.close(certo)); banco.fechar(); rmSync(pasta, { recursive: true }) })

  const pedir = (caminho, o = {}) => fetch(base + caminho, { redirect: 'manual', ...o })
  /** Navegador mínimo: guarda o cookie e manda o Origin e o csrf nos formulários. */
  function navegador() {
    let cookie = '', csrf = ''
    const lembrar = async r => {
      const novo = r.headers.get('set-cookie')
      if (novo) cookie = novo.split(';')[0]
      const texto = await r.text()
      csrf = /name="csrf" value="(\w+)"/.exec(texto)?.[1] ?? csrf
      return { status: r.status, texto, para: r.headers.get('location'), cabecalhos: r.headers }
    }
    return {
      abrir: async caminho => lembrar(await pedir(caminho, { headers: { cookie } })),
      mandar: async (caminho, campos = {}, cabecalhos = {}) => lembrar(await pedir(caminho, { method: 'POST', headers: { cookie, origin: 'http://teste.local', ...cabecalhos }, body: new URLSearchParams({ csrf, ...campos }) })),
      get cookie() { return cookie },
    }
  }
  async function conta(email) {
    const site = navegador()
    const r = await site.mandar('/criar-conta', { email, senha: SENHA, ciente: 'sim' })
    if (r.status !== 303) throw new Error(`conta não criada: ${r.status}`)
    await site.abrir('/conta')
    const { token } = await (await pedir('/api/aparelhos', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ email, senha: SENHA, nome: 'iPhone de teste' }) })).json()
    const api = (metodo, caminho, corpo, cabecalhos = {}) => pedir(caminho, { method: metodo, headers: { authorization: `Bearer ${token}`, ...(corpo && { 'content-type': 'application/json' }), ...cabecalhos }, body: corpo && JSON.stringify(corpo) })
    return { site, token, api, enviar: (p, h) => api('PUT', `/api/projetos/${p.id}`, p, h) }
  }
  return { base, app, arquivo, banco, relogio, registros, pedir, navegador, conta }
}
