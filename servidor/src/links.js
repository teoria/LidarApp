import { randomUUID } from 'node:crypto'
import { html } from './html.js'
import { exigirPronto } from './modelo.js'
import { campoCsrf, dia, pagina } from './pagina.js'
import { doDono } from './projetos.js'
import { Erro, ir, tela } from './resposta.js'
import { hash, novoToken } from './seguranca.js'
import { vistaPronta } from './vista.js'

const DIA = 86400_000, MAX_LINKS = 20
export const PRAZOS = [7, 30, 90]

export const linksDo = c => c.banco.todos('SELECT id, criado_em, vence_em FROM links WHERE conta_id = ? AND projeto_id = ? AND vence_em > ? ORDER BY criado_em DESC', c.conta.id, c.parametros.id.toUpperCase(), c.agora)

export const quadroDeLinks = (c, projeto) => html`<h2 id="links">Link para o cliente</h2>
<p>Quem tiver o link vê as plantas e as medidas, sem entrar em conta. O endereço, as observações e os dados da prancha não aparecem.</p>
${linksDo(c).length > 0 && html`<ul class="lista">${linksDo(c).map(l => html`<li><span>Criado em ${dia(l.criado_em)}, vale até ${dia(l.vence_em)}</span>
<form method="post" action="/projetos/${projeto.id}/links/${l.id}/revogar">${campoCsrf(c.csrf)}<button class="discreto" aria-label="Revogar o link criado em ${dia(l.criado_em)}">Revogar</button></form></li>`)}</ul>`}
<form method="post" action="/projetos/${projeto.id}/links">${campoCsrf(c.csrf)}
<label>Validade<select name="dias">${PRAZOS.map(d => html`<option value="${d}"${d === 30 && html` selected`}>${d} dias</option>`)}</select></label><button>Criar link</button></form>`

function criar(c) {
  const guardado = doDono(c), dias = Number(c.corpo.dias)
  if (!PRAZOS.includes(dias)) throw new Erro(422, 'prazo_invalido', 'Escolha uma das validades da lista.')
  // O link também é uma entrega: só sai depois da revisão, como a prancha.
  exigirPronto(JSON.parse(guardado.modelo).floors.flatMap(f => f.rooms), { juntos: false })
  if (linksDo(c).length >= MAX_LINKS) throw new Erro(409, 'limite_de_links', `Este projeto já tem ${MAX_LINKS} links válidos. Revogue algum antes de criar outro.`)
  const token = novoToken(), vence = c.agora + dias * DIA, endereco = `${c.origem}/c/${token}`
  c.banco.rodar('INSERT INTO links (hash, id, conta_id, projeto_id, criado_em, vence_em) VALUES (?, ?, ?, ?, ?, ?)', hash(token), randomUUID(), c.conta.id, guardado.id, c.agora, vence)
  return tela(201, pagina({ titulo: 'Link criado', conta: c.conta, csrf: c.csrf, corpo: html`<h1>Link criado</h1>
<p class="certo" role="status">Copie agora. Por segurança, o servidor não guarda o endereço e não consegue mostrá-lo de novo.</p>
<label>Link de ${guardado.nome}, válido até ${dia(vence)}<input readonly value="${endereco}"></label>
<p><a href="${endereco}">Abrir como o cliente vê</a></p><p><a href="/projetos/${guardado.id}">Voltar ao projeto</a></p>` }))
}

export const rotas = [
  { metodo: 'POST', caminho: '/projetos/:id/links', quem: 'site', corpo: 1024, fazer: criar },
  { metodo: 'POST', caminho: '/projetos/:id/links/:link/revogar', quem: 'site', corpo: 1024, fazer: c => {
    const { id } = doDono(c)
    if (!c.banco.rodar('DELETE FROM links WHERE id = ? AND conta_id = ? AND projeto_id = ?', c.parametros.link, c.conta.id, id)) throw new Erro(404, 'nao_encontrado', 'Este link não existe ou já foi revogado.')
    return ir(`/projetos/${id}#links`)
  } },
  // Vencido, revogado e inventado têm a mesma resposta.
  { metodo: 'GET', caminho: '/c/:token', quem: 'publico', fazer: c => {
    const p = c.banco.um('SELECT p.conta_id, p.id, p.etag, p.modelo, p.atualizado_em, l.vence_em FROM links l JOIN projetos p ON p.conta_id = l.conta_id AND p.id = l.projeto_id WHERE l.hash = ? AND l.vence_em > ?', hash(c.parametros.token), c.agora)
    if (!p) throw new Erro(404, 'link_invalido', 'Este link não existe, venceu ou foi revogado. Peça outro a quem enviou.')
    const projeto = JSON.parse(p.modelo)
    return tela(200, pagina({ titulo: projeto.name, corpo: html`<h1>${projeto.name}</h1><p class="nota">Levantamento atualizado em ${dia(p.atualizado_em)}. Link válido até ${dia(p.vence_em)}.</p>${vistaPronta(c, p)}` }))
  } },
]
