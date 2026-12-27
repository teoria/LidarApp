import { Erro, json } from './resposta.js'
import { esquecerVistas } from './vista.js'
import { hash } from './seguranca.js'
import { lerProjeto, LIMITE_BYTES, UUID } from './formato.js'

const MAX_PROJETOS = 200
const iso = ms => new Date(ms).toISOString()

/** Projeto da própria conta. De outra pessoa ou inexistente dá a mesma resposta. */
export function doDono(c) {
  const achado = UUID.test(c.parametros.id) && c.banco.um('SELECT * FROM projetos WHERE conta_id = ? AND id = ?', c.conta.id, c.parametros.id.toUpperCase())
  if (!achado) throw new Erro(404, 'projeto_inexistente', 'Este projeto não existe na sua conta.')
  return achado
}

export function apagarProjeto(c) {
  const { id } = doDono(c)
  c.banco.rodar('DELETE FROM projetos WHERE conta_id = ? AND id = ?', c.conta.id, id)
  c.banco.limparRastros()
  esquecerVistas()
}

const resumo = p => ({ id: p.id, nome: p.nome, etag: p.etag, enviadoEm: iso(p.criado_em), atualizadoEm: iso(p.atualizado_em) })

/**
 * O etag é o hash do conteúdo. Repetir o mesmo envio sempre dá certo e não muda nada.
 * Trocar o que está guardado exige `If-Match` com o etag conhecido, para um aparelho não apagar a mudança do outro.
 */
function enviar(c) {
  c.contar('envio', c.conta.id)
  if (!UUID.test(c.parametros.id)) throw new Erro(422, 'formato_invalido', 'O id do projeto precisa ser um UUID.', { campo: 'id' })
  const { projeto, ignorados } = lerProjeto(c.corpo), id = c.parametros.id.toUpperCase()
  if (projeto.id !== id) throw new Erro(422, 'id_diferente', 'O id do endereço não é o do projeto enviado.', { campo: 'id' })
  const modelo = JSON.stringify(projeto), etag = `"${hash(modelo).slice(0, 32)}"`
  const pedido = c.req.headers['if-match']?.trim()
  const antes = c.banco.um('SELECT * FROM projetos WHERE conta_id = ? AND id = ?', c.conta.id, id)

  if (!antes) {
    // O app achava que o projeto estava aqui: alguém o apagou, e recriar calado desfaria a exclusão.
    if (pedido) throw new Erro(412, 'apagado_no_servidor', 'Este projeto foi apagado do site. Para enviar de novo, confirme o envio como projeto novo.')
    if (c.banco.um('SELECT count(*) AS n FROM projetos WHERE conta_id = ?', c.conta.id).n >= MAX_PROJETOS) throw new Erro(409, 'limite_de_projetos', `A conta já tem ${MAX_PROJETOS} projetos. Apague algum antes de enviar outro.`)
    c.banco.rodar('INSERT INTO projetos (conta_id, id, nome, modelo, etag, criado_em, atualizado_em) VALUES (?, ?, ?, ?, ?, ?, ?)', c.conta.id, id, projeto.name, modelo, etag, c.agora, c.agora)
  } else if (antes.etag !== etag) {
    const atual = { etag: antes.etag, atualizadoEm: iso(antes.atualizado_em) }
    if (!pedido) throw new Erro(428, 'falta_versao', 'Este projeto já está no site com outro conteúdo. Informe em If-Match a versão que será trocada.', atual, { etag: antes.etag })
    if (pedido !== '*' && !pedido.split(',').some(e => e.trim() === antes.etag)) throw new Erro(412, 'versao_mais_nova', 'O projeto no site mudou desde o último envio deste aparelho.', atual, { etag: antes.etag })
    // O etag na condição faz a troca valer só se ninguém chegou antes.
    if (!c.banco.rodar('UPDATE projetos SET nome = ?, modelo = ?, etag = ?, atualizado_em = ? WHERE conta_id = ? AND id = ? AND etag = ?', projeto.name, modelo, etag, c.agora, c.conta.id, id, antes.etag)) {
      throw new Erro(412, 'versao_mais_nova', 'O projeto no site mudou durante o envio. Tente de novo.')
    }
    c.banco.limparRastros()
  }
  return json(antes ? 200 : 201, { ...resumo(doDono(c)), camposIgnorados: ignorados }, { etag })
}

export const rotas = [
  { metodo: 'GET', caminho: '/api/projetos', quem: 'aparelho', fazer: c => json(200, { projetos: c.banco.todos('SELECT id, nome, etag, criado_em, atualizado_em FROM projetos WHERE conta_id = ? ORDER BY atualizado_em DESC', c.conta.id).map(resumo) }) },
  { metodo: 'PUT', caminho: '/api/projetos/:id', quem: 'aparelho', corpo: LIMITE_BYTES, fazer: enviar },
  { metodo: 'GET', caminho: '/api/projetos/:id', quem: 'aparelho', fazer: c => {
    const p = doDono(c)
    return { status: 200, corpo: p.modelo, cabecalhos: { 'content-type': 'application/json; charset=utf-8', etag: p.etag } }
  } },
  { metodo: 'DELETE', caminho: '/api/projetos/:id', quem: 'aparelho', fazer: c => { apagarProjeto(c); return { status: 204 } } },
]
