import { FORMATOS } from './exportar.js'
import { html } from './html.js'
import { quadroDeLinks } from './links.js'
import { pendencia } from './modelo.js'
import { campoCsrf, dia, pagina } from './pagina.js'
import { apagarProjeto, doDono } from './projetos.js'
import { Erro, ir, tela } from './resposta.js'
import { vistaPronta } from './vista.js'

function lista(c) {
  const projetos = c.banco.todos('SELECT id, nome, atualizado_em FROM projetos WHERE conta_id = ? ORDER BY atualizado_em DESC', c.conta.id)
  return tela(200, pagina({ titulo: 'Projetos', conta: c.conta, csrf: c.csrf, corpo: html`<h1>Projetos</h1>
${projetos.length ? html`<ul class="lista">${projetos.map(p => html`<li><a href="/projetos/${p.id}">${p.nome || 'Sem nome'}</a><span class="nota">Atualizado em ${dia(p.atualizado_em)}</span></li>`)}</ul>`
    : html`<p>Nenhum projeto aqui ainda. No app, entre com o e-mail desta conta e envie um projeto.</p>`}` }))
}

function baixar(c, projeto) {
  const falta = pendencia(projeto.floors.flatMap(f => f.rooms)), pago = c.conta.plano === 'pago'
  const botao = (formato, nome, andar) => html`<a class="botao discreto" href="/projetos/${projeto.id}/exportar/${formato}${andar && `?andar=${andar.id}`}" download>${nome}${andar && projeto.floors.length > 1 && `, ${andar.name}`}</a>`
  return html`<h2>Baixar</h2>
${!pago && html`<p>DXF, IFC, planilha e plantas em SVG fazem parte do plano pago.</p>`}
${pago && falta && html`<p class="aviso">${falta[1]} Depois, envie o projeto de novo. Até lá, parte dos arquivos não sai.</p>`}
${pago && html`<div class="acoes">${Object.entries(FORMATOS).map(([k, f]) => f.porAndar ? projeto.floors.filter(a => a.rooms.length).map(a => botao(k, f.nome, a)) : botao(k, f.nome))}</div>`}
<p><a href="/projetos/${projeto.id}/dados" download>Baixar os dados do projeto (JSON)</a>, em qualquer plano.</p>`
}

function ver(c) {
  const p = doDono(c), projeto = JSON.parse(p.modelo)
  return tela(200, pagina({ titulo: projeto.name, conta: c.conta, csrf: c.csrf, corpo: html`<h1>${projeto.name || 'Sem nome'}</h1>
<p class="nota">${projeto.address && `${projeto.address}. `}Atualizado em ${dia(p.atualizado_em)}.</p>
${vistaPronta(c, p)}${baixar(c, projeto)}${quadroDeLinks(c, projeto)}
<h2>Apagar</h2><p>Tira o projeto e os links deste site, sem volta. O que está no seu aparelho não muda.</p>
<form method="post" action="/projetos/${p.id}/apagar">${campoCsrf(c.csrf)}
<label class="linha"><input type="checkbox" name="certeza" value="sim" required><span>Quero apagar este projeto do site.</span></label><button class="perigo">Apagar o projeto</button></form>` }))
}

export const rotas = [
  { metodo: 'GET', caminho: '/projetos', quem: 'site', fazer: lista },
  { metodo: 'GET', caminho: '/projetos/:id', quem: 'site', fazer: ver },
  { metodo: 'POST', caminho: '/projetos/:id/apagar', quem: 'site', corpo: 1024, fazer: c => {
    doDono(c)
    if (c.corpo.certeza !== 'sim') throw new Erro(422, 'falta_certeza', 'Marque a caixa para confirmar a exclusão.')
    apagarProjeto(c)
    return ir('/projetos')
  } },
]
