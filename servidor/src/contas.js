import { randomUUID } from 'node:crypto'
import { esquecerVistas } from './vista.js'
import { Erro, ir, json, tela } from './resposta.js'
import { conferirSenha, guardarSenha, hash, novoToken } from './seguranca.js'
import { html } from './html.js'
import { campoCsrf, dia, pagina } from './pagina.js'

const DIA = 86400_000, SESSAO = 14 * DIA, APARELHO = 180 * DIA, FORM = 8 * 1024
export const PLANOS = { gratis: 'grátis', pago: 'pago' }

const lerEmail = v => {
  const e = typeof v === 'string' ? v.trim().toLowerCase() : ''
  if (e.length > 254 || !/^[^\s@<>"']+@[^\s@<>"']+\.[^\s@<>"']+$/.test(e)) throw new Erro(422, 'email_invalido', 'Escreva um e-mail válido.')
  return e
}
const lerSenhaNova = v => {
  if (typeof v !== 'string' || v.length < 10 || v.length > 200) throw new Erro(422, 'senha_invalida', 'A senha precisa ter de 10 a 200 caracteres.')
  return v
}

/** O limite por conta é bem mais alto que o do par conta e endereço, para um estranho não trancar o dono do lado de fora. */
function contarSenha(c, email) {
  c.contar('senhaPorIp', c.ip)
  c.contar('senhaPorPar', `${email} ${c.ip}`)
  c.contar('senhaPorConta', email)
}
function acertou(c, email) {
  c.limites.senhaPorPar.zerar(`${email} ${c.ip}`)
  c.limites.senhaPorConta.zerar(email)
}

/** Confere e-mail e senha com limite de tentativas. */
async function entrar(c) {
  const email = typeof c.corpo?.email === 'string' ? c.corpo.email.trim().toLowerCase().slice(0, 254) : '', senha = c.corpo?.senha
  contarSenha(c, email)
  const conta = c.banco.um('SELECT id, senha, plano FROM contas WHERE email = ?', email)
  if (typeof senha !== 'string' || senha.length > 200 || !await conferirSenha(senha, conta?.senha)) throw new Erro(401, 'acesso_negado', 'E-mail ou senha não conferem.')
  acertou(c, email)
  return conta
}

/** A senha é pedida de novo antes do que não tem volta. */
async function confirmarSenha(c) {
  contarSenha(c, c.conta.email)
  const { senha } = c.banco.um('SELECT senha FROM contas WHERE id = ?', c.conta.id)
  const dada = c.corpo.senha
  if (typeof dada !== 'string' || dada.length > 200 || !await conferirSenha(dada, senha)) throw new Erro(403, 'senha_errada', 'A senha atual não confere.')
  acertou(c, c.conta.email)
}

function criarAcesso(c, contaId, tipo, nome) {
  const token = novoToken(), id = randomUUID()
  c.banco.rodar('INSERT INTO acessos (hash, id, conta_id, tipo, nome, criado_em, usado_em, vence_em) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
    hash(token), id, contaId, tipo, nome, c.agora, c.agora, c.agora + (tipo === 'sessao' ? SESSAO : APARELHO))
  c.banco.rodar('UPDATE contas SET usada_em = ? WHERE id = ?', c.agora, contaId)
  // Fica com os 20 mais recentes de cada tipo.
  c.banco.rodar(`DELETE FROM acessos WHERE conta_id = ? AND tipo = ? AND hash NOT IN
    (SELECT hash FROM acessos WHERE conta_id = ? AND tipo = ? ORDER BY usado_em DESC, criado_em DESC, rowid DESC LIMIT 20)`, contaId, tipo, contaId, tipo)
  return { token, id }
}

const abrirSessao = (c, contaId) => ir('/projetos', c.biscoito(criarAcesso(c, contaId, 'sessao', 'Site').token, SESSAO / 1000))

const formulario = ({ titulo, acao, erro, email = '', nova, depois }) => pagina({ titulo, corpo: html`<div class="estreito"><h1>${titulo}</h1>
${erro && html`<p class="erro" role="alert">${erro}</p>`}
<form method="post" action="${acao}">
<label>E-mail<input type="email" name="email" value="${email}" autocomplete="username" maxlength="254" required></label>
<label>Senha<input type="password" name="senha" autocomplete="${nova ? 'new-password' : 'current-password'}" ${nova && html`minlength="10" aria-describedby="regra"`} maxlength="200" required></label>
${nova && html`<p id="regra" class="nota">Use pelo menos 10 caracteres.</p>
<label class="linha"><input type="checkbox" name="ciente" value="sim" required><span>Li a página de <a href="/privacidade">privacidade e dados</a> e sei o que é enviado e guardado.</span></label>`}
<button>${titulo}</button></form>${depois}</div>` })

const telaEntrar = o => formulario({ titulo: 'Entrar', acao: '/entrar', depois: html`<p>Ainda não tem conta? <a href="/criar-conta">Criar conta</a></p>`, ...o })
const telaCriar = o => formulario({ titulo: 'Criar conta', acao: '/criar-conta', nova: true, depois: html`<p>Já tem conta? <a href="/entrar">Entrar</a></p>`, ...o })
const comErro = (montar, c, e) => {
  if (!(e instanceof Erro)) throw e
  return tela(e.status, montar({ erro: e.message, email: c.corpo.email }), e.cabecalhos)
}

export const rotas = [
  { metodo: 'GET', caminho: '/entrar', quem: 'publico', fazer: () => tela(200, telaEntrar()) },
  { metodo: 'POST', caminho: '/entrar', quem: 'publico', corpo: FORM, fazer: async c => {
    try { return abrirSessao(c, (await entrar(c)).id) } catch (e) { return comErro(telaEntrar, c, e) }
  } },
  { metodo: 'GET', caminho: '/criar-conta', quem: 'publico', fazer: () => tela(200, telaCriar()) },
  { metodo: 'POST', caminho: '/criar-conta', quem: 'publico', corpo: FORM, fazer: async c => {
    try {
      if (!c.cadastroAberto) throw new Erro(403, 'cadastro_fechado', 'A criação de contas está fechada no momento.')
      const email = lerEmail(c.corpo.email), senha = lerSenhaNova(c.corpo.senha)
      if (c.corpo.ciente !== 'sim') throw new Erro(422, 'falta_ciencia', 'Leia a página de privacidade e marque a caixa.')
      c.contar('cadastro', c.ip)
      const id = randomUUID()
      const criou = c.banco.rodar('INSERT INTO contas (id, email, senha, criada_em, usada_em) VALUES (?, ?, ?, ?, ?) ON CONFLICT (email) DO NOTHING', id, email, await guardarSenha(senha), c.agora, c.agora)
      // Não diz que o e-mail já tem conta. Sem envio de e-mail, é o máximo que dá para esconder.
      if (!criou) throw new Erro(409, 'conta_nao_criada', 'Não foi possível criar a conta com esses dados. Se você já tem conta, entre.')
      return abrirSessao(c, id)
    } catch (e) { return comErro(telaCriar, c, e) }
  } },
  { metodo: 'POST', caminho: '/sair', quem: 'site', corpo: FORM, fazer: c => {
    c.banco.rodar('DELETE FROM acessos WHERE hash = ?', c.acesso.hash)
    return ir('/entrar', c.biscoito('', 0))
  } },
  { metodo: 'GET', caminho: '/conta', quem: 'site', fazer: c => {
    const aparelhos = c.banco.todos(`SELECT id, nome, criado_em, usado_em FROM acessos WHERE conta_id = ? AND tipo = 'aparelho' AND vence_em > ? ORDER BY usado_em DESC`, c.conta.id, c.agora)
    return tela(200, pagina({ titulo: 'Conta', conta: c.conta, csrf: c.csrf, corpo: html`<h1>Conta</h1>
<p>${c.conta.email}. Plano ${PLANOS[c.conta.plano]}.</p>
${c.conta.plano === 'gratis' && html`<p>No plano grátis você envia, vê e compartilha os projetos. Baixar DXF, IFC, planilha e plantas em SVG faz parte do plano pago.</p>
${c.retencaoDias > 0 && html`<p>Conta grátis sem uso por ${c.retencaoDias} dias é apagada com os projetos dela. Os originais continuam no seu aparelho.</p>`}`}
<h2>Aparelhos</h2>
${aparelhos.length ? html`<ul class="lista">${aparelhos.map(a => html`<li><span><strong>${a.nome}</strong><br><span class="nota">Ligado em ${dia(a.criado_em)}, usado em ${dia(a.usado_em)}</span></span>
<form method="post" action="/conta/aparelhos/${a.id}/desligar">${campoCsrf(c.csrf)}<button class="discreto" aria-label="Desligar ${a.nome}">Desligar</button></form></li>`)}</ul>`
    : html`<p>Nenhum aparelho ligado. Entre com este e-mail no app para enviar projetos.</p>`}
<h2>Trocar a senha</h2>
<form method="post" action="/conta/senha">${campoCsrf(c.csrf)}
<label>Senha atual<input type="password" name="senha" autocomplete="current-password" maxlength="200" required></label>
<label>Senha nova<input type="password" name="nova" autocomplete="new-password" minlength="10" maxlength="200" required></label>
<p class="nota">Os aparelhos e as outras sessões saem da conta.</p><button>Trocar a senha</button></form>
<h2>Excluir a conta</h2>
<p>Apaga a conta, os projetos, os links e os aparelhos ligados. Não tem volta. O que está no seu iPhone não muda.</p>
<form method="post" action="/conta/excluir">${campoCsrf(c.csrf)}
<label>Senha atual<input type="password" name="senha" autocomplete="current-password" maxlength="200" required></label>
<button class="perigo">Excluir a conta e tudo dela</button></form>` }))
  } },
  { metodo: 'POST', caminho: '/conta/aparelhos/:id/desligar', quem: 'site', corpo: FORM, fazer: c => {
    if (!c.banco.rodar(`DELETE FROM acessos WHERE id = ? AND conta_id = ? AND tipo = 'aparelho'`, c.parametros.id, c.conta.id)) throw new Erro(404, 'nao_encontrado', 'Este aparelho não está ligado à sua conta.')
    return ir('/conta')
  } },
  { metodo: 'POST', caminho: '/conta/senha', quem: 'site', corpo: FORM, fazer: async c => {
    const nova = lerSenhaNova(c.corpo.nova)
    await confirmarSenha(c)
    c.banco.rodar('UPDATE contas SET senha = ? WHERE id = ?', await guardarSenha(nova), c.conta.id)
    c.banco.rodar('DELETE FROM acessos WHERE conta_id = ?', c.conta.id)
    return abrirSessao(c, c.conta.id)
  } },
  { metodo: 'POST', caminho: '/conta/excluir', quem: 'site', corpo: FORM, fazer: async c => {
    await confirmarSenha(c)
    c.banco.rodar('DELETE FROM contas WHERE id = ?', c.conta.id)
    c.banco.limparRastros()
    esquecerVistas()
    return tela(200, pagina({ titulo: 'Conta excluída', corpo: html`<h1>Conta excluída</h1><p>A conta, os projetos, os links e os aparelhos ligados foram apagados deste servidor. As cópias de segurança vencem no prazo dito na página de privacidade.</p>` }), c.biscoito('', 0))
  } },

  { metodo: 'POST', caminho: '/api/aparelhos', quem: 'publico', corpo: FORM, fazer: async c => {
    const conta = await entrar(c)
    const nome = typeof c.corpo.nome === 'string' && c.corpo.nome.trim() ? c.corpo.nome.trim().slice(0, 60) : 'Aparelho'
    const { token, id } = criarAcesso(c, conta.id, 'aparelho', nome)
    return json(201, { token, id, plano: conta.plano })
  } },
  { metodo: 'DELETE', caminho: '/api/aparelhos/atual', quem: 'aparelho', fazer: c => {
    c.banco.rodar('DELETE FROM acessos WHERE hash = ?', c.acesso.hash)
    return { status: 204 }
  } },
  { metodo: 'GET', caminho: '/api/conta', quem: 'aparelho', fazer: c => json(200, { email: c.conta.email, plano: c.conta.plano }) },
]
