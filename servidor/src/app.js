import { createServer } from 'node:http'
import { randomBytes } from 'node:crypto'
import { readFileSync } from 'node:fs'
import { endereco, hash, iguais, Limitador } from './seguranca.js'
import { html } from './html.js'
import { pagina } from './pagina.js'
import { Erro, ir, json, tela } from './resposta.js'
import { rotas as contas } from './contas.js'
import { rotas as projetos } from './projetos.js'
import { rotas as exportacao } from './exportar.js'
import { rotas as links } from './links.js'
import { rotas as dono } from './dono.js'
import { rotas as privacidade } from './privacidade.js'

const estilo = readFileSync(new URL('./estilo.css', import.meta.url))
const MINUTO = 60_000

/**
 * Cada rota: método, caminho, quem pode (`publico`, `site` com cookie ou `aparelho` com token), tamanho do corpo e função.
 * O acesso é obrigatório na tabela: rota sem `quem` não sobe.
 */
const basicas = [
  { metodo: 'GET', caminho: '/', quem: 'publico', fazer: () => ir('/projetos') },
  { metodo: 'GET', caminho: '/saude', quem: 'publico', fazer: c => { c.banco.um('SELECT 1 FROM contas LIMIT 1'); return json(200, { ok: true }) } },
  { metodo: 'GET', caminho: '/estilo.css', quem: 'publico', fazer: () => ({ status: 200, corpo: estilo, cabecalhos: { 'content-type': 'text/css; charset=utf-8', 'cache-control': 'public, max-age=3600' } }) },
]

function compilar(rotas) {
  return rotas.map(r => {
    if (!['publico', 'site', 'aparelho'].includes(r.quem)) throw new Error(`Rota sem dono: ${r.metodo} ${r.caminho}`)
    return { ...r, regra: new RegExp('^' + r.caminho.replace('.', '\\.').replace(/:(\w+)/g, '(?<$1>[^/]+)') + '$') }
  })
}

/**
 * @param {object} o
 * @param {ReturnType<typeof import('./banco.js').abrirBanco>} o.banco
 * @param {string} o.urlPublica
 * @param {() => number} [o.agora] Relógio, trocado nos testes.
 */
export function criarApp({ banco, urlPublica, atrasDeProxy = false, cadastroAberto = true, contato = '', local = '', retencaoDias = 730,
  agora = Date.now, registrar = linha => console.log(linha) }) {
  const origem = new URL(urlPublica).origin, seguro = origem.startsWith('https:')
  const rotas = compilar([...basicas, ...contas, ...projetos, ...exportacao, ...links, ...dono, ...privacidade])
  const limites = {
    geral: new Limitador(300, MINUTO), senhaPorIp: new Limitador(30, 15 * MINUTO), senhaPorPar: new Limitador(10, 15 * MINUTO), senhaPorConta: new Limitador(100, 15 * MINUTO),
    cadastro: new Limitador(10, 60 * MINUTO), envio: new Limitador(60, MINUTO), arquivo: new Limitador(30, MINUTO), desenho: new Limitador(20, MINUTO),
  }
  const nomeDoCookie = seguro ? '__Host-sessao' : 'sessao'

  const biscoito = (valor, segundos) => ({ 'set-cookie': `${nomeDoCookie}=${valor}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${segundos}${seguro ? '; Secure' : ''}` })

  function autenticar(req, tipo) {
    const token = tipo === 'aparelho'
      ? /^Bearer ([\w-]{43})$/.exec(req.headers.authorization ?? '')?.[1]
      : (req.headers.cookie ?? '').split(/;\s*/).find(p => p.startsWith(nomeDoCookie + '='))?.slice(nomeDoCookie.length + 1)
    if (!token) return null
    const t = agora()
    const achado = banco.um(`SELECT a.hash, a.id AS acesso_id, a.usado_em, c.id, c.email, c.plano, c.usada_em FROM acessos a JOIN contas c ON c.id = a.conta_id
      WHERE a.hash = ? AND a.tipo = ? AND a.vence_em > ?`, hash(token), tipo, t)
    if (!achado) return null
    if (t - achado.usado_em > 3600_000) {
      // O token do aparelho se renova com o uso; a sessão do site vence na data marcada.
      banco.rodar(`UPDATE acessos SET usado_em = ?, vence_em = CASE tipo WHEN 'aparelho' THEN ? ELSE vence_em END WHERE hash = ?`, t, t + 180 * 86400_000, achado.hash)
      banco.rodar('UPDATE contas SET usada_em = ? WHERE id = ?', t, achado.id)
    }
    return { conta: { id: achado.id, email: achado.email, plano: achado.plano }, acesso: { hash: achado.hash, id: achado.acesso_id }, csrf: hash('csrf:' + token) }
  }

  async function atender(req) {
    const url = URL.canParse(req.url, 'http://x') ? new URL(req.url, 'http://x') : null
    if (!url || !req.url.startsWith('/')) throw new Erro(400, 'pedido_invalido', 'O endereço pedido não é válido.')
    const metodo = req.method === 'HEAD' ? 'GET' : req.method
    const noCaminho = rotas.filter(r => r.regra.test(url.pathname))
    const rota = noCaminho.find(r => r.metodo === metodo)
    if (!rota) {
      if (noCaminho.length) throw new Erro(405, 'metodo_invalido', 'Este endereço não aceita esse tipo de pedido.', {}, { allow: noCaminho.map(r => r.metodo).join(', ') })
      throw new Erro(404, 'nao_encontrado', 'Não encontramos o que você procura.')
    }
    req.rota = `${rota.metodo} ${rota.caminho}`
    const t = agora(), ip = endereco(req, atrasDeProxy)
    const frear = (limite, chave) => {
      if (limites[limite].excedeu(chave, t)) throw new Erro(429, 'muitas_tentativas', 'Foram muitas tentativas. Espere alguns minutos e tente de novo.', {}, { 'retry-after': '900' })
    }
    const contar = (limite, chave) => { frear(limite, chave); limites[limite].somar(chave, t) }
    if (rota.caminho !== '/saude') contar('geral', ip)

    const peloSite = !url.pathname.startsWith('/api/')
    // Formulário só vale quando sai do próprio site. Os navegadores mandam Origin em todo POST.
    if (peloSite && metodo !== 'GET' && req.headers.origin !== origem) throw new Erro(403, 'origem_invalida', 'Abra a página de novo e repita a ação.')

    let quem = null
    if (rota.quem !== 'publico') {
      quem = autenticar(req, rota.quem === 'site' ? 'sessao' : 'aparelho')
      if (!quem && rota.quem === 'aparelho') throw new Erro(401, 'sem_acesso', 'Entre na sua conta de novo neste aparelho.', {}, { 'www-authenticate': 'Bearer' })
      if (!quem) return ir('/entrar')
    }
    let corpo
    if (rota.corpo) {
      const bytes = await lerCorpo(req, rota.corpo)
      corpo = rota.metodo === 'POST' && peloSite ? lerFormulario(req, bytes) : lerJSON(req, bytes)
    } else req.resume()
    if (quem && peloSite && metodo !== 'GET' && !iguais(corpo?.csrf ?? '', quem.csrf)) throw new Erro(403, 'formulario_vencido', 'O formulário venceu. Abra a página de novo e repita a ação.')

    return rota.fazer({
      banco, corpo, ip, frear, contar, limites, biscoito, origem, cadastroAberto, contato, local, retencaoDias, req, agora: t,
      parametros: url.pathname.match(rota.regra).groups ?? {}, busca: url.searchParams, conta: quem?.conta, acesso: quem?.acesso, csrf: quem?.csrf,
    })
  }

  const servidor = createServer(async (req, res) => {
    const inicio = performance.now()
    let r
    try { r = await atender(req) } catch (e) {
      let erro = e
      if (!(e instanceof Erro)) {
        const numero = randomBytes(4).toString('hex')
        // Só o nome e as linhas de código: a mensagem pode trazer dado de alguém.
        registrar(JSON.stringify({ nivel: 'erro', numero, tipo: e?.name, codigo: e?.code, pilha: String(e?.stack).split('\n').filter(l => /^\s+at /.test(l)).slice(0, 8) }))
        erro = new Erro(500, 'erro_interno', `Algo deu errado do nosso lado. Se precisar de ajuda, informe o número ${numero}.`)
      }
      r = (req.url ?? '').startsWith('/api/')
        ? json(erro.status, { erro: erro.codigo, mensagem: erro.message, ...erro.extra }, erro.cabecalhos)
        : tela(erro.status, pagina({ titulo: erro.status === 404 ? 'Página não encontrada' : 'Não deu certo', corpo: html`<h1>Não deu certo</h1><p>${erro.message}</p><p><a href="/projetos">Ir para os meus projetos</a></p>` }), erro.cabecalhos)
    }
    if (res.destroyed) return
    // Corpo que não foi lido até o fim: responde, descarta o resto e fecha.
    if (!req.complete && (req.headers['transfer-encoding'] || Number(req.headers['content-length']) > 0)) { req.resume(); res.setHeader('connection', 'close') }
    res.writeHead(r.status, {
      'cache-control': 'private, no-store',
      'content-security-policy': "default-src 'none'; style-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'",
      'x-content-type-options': 'nosniff',
      'x-frame-options': 'DENY',
      // O endereço do link do cliente é secreto: não pode vazar para outros sites. `no-referrer` apagaria o Origin dos formulários.
      'referrer-policy': 'same-origin',
      'cross-origin-opener-policy': 'same-origin',
      'cross-origin-resource-policy': 'same-origin',
      'permissions-policy': 'camera=(), microphone=(), geolocation=()',
      'x-robots-tag': 'noindex, nofollow',
      ...(seguro && { 'strict-transport-security': 'max-age=31536000' }),
      ...r.cabecalhos,
    })
    res.end(r.corpo)
    // Sem endereço de rede, conta, id nem token: o caminho sai como está na tabela de rotas.
    registrar(JSON.stringify({ quando: new Date().toISOString(), rota: req.rota ?? 'desconhecida', status: r.status, ms: Math.round(performance.now() - inicio) }))
  })
  servidor.headersTimeout = 10_000
  servidor.requestTimeout = 60_000
  servidor.maxConnections = 1000
  const faxina = setInterval(() => { for (const l of Object.values(limites)) l.limpar(agora()) }, MINUTO).unref()
  servidor.on('close', () => clearInterval(faxina))
  return servidor
}

async function lerCorpo(req, limite) {
  const grande = () => new Erro(413, 'grande_demais', `O envio passa do limite de ${Math.round(limite / 1024)} KB.`, { limite })
  if (Number(req.headers['content-length'] ?? 0) > limite) throw grande()
  if (req.headers['content-encoding']) throw new Erro(415, 'tipo_invalido', 'Envie o conteúdo sem compactação.')
  const partes = []
  let total = 0
  return new Promise((certo, errado) => {
    req.on('data', p => {
      total += p.length
      if (total > limite) { req.removeAllListeners('data'); errado(grande()) } else partes.push(p)
    })
    req.on('end', () => certo(Buffer.concat(partes)))
    req.on('error', () => errado(new Erro(400, 'envio_interrompido', 'O envio foi interrompido.')))
  })
}

const tipo = req => (req.headers['content-type'] ?? '').split(';')[0].trim().toLowerCase()

function lerJSON(req, bytes) {
  if (tipo(req) !== 'application/json') throw new Erro(415, 'tipo_invalido', 'Envie o conteúdo como application/json.')
  try { return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)) } catch { throw new Erro(400, 'json_invalido', 'O conteúdo enviado não é um JSON válido.') }
}

function lerFormulario(req, bytes) {
  if (tipo(req) !== 'application/x-www-form-urlencoded') throw new Erro(415, 'tipo_invalido', 'Envie o formulário pela página.')
  return Object.fromEntries(new URLSearchParams(bytes.toString('utf8')))
}
