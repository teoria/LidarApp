import { html } from './html.js'

/** Moldura de todas as páginas. `conta` mostra o menu do dono. */
export function pagina({ titulo, corpo, conta, csrf }) {
  return html`<!DOCTYPE html>
<html lang="pt-BR">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow">
<title>${titulo} · LidarApp</title>
<link rel="stylesheet" href="/estilo.css">
</head>
<body>
<a class="pular" href="#conteudo">Ir para o conteúdo</a>
${conta && html`<header><nav aria-label="Principal"><a href="/projetos">Projetos</a><a href="/conta">Conta</a>
<form method="post" action="/sair">${campoCsrf(csrf)}<button class="discreto">Sair</button></form></nav></header>`}
<main id="conteudo">${corpo}</main>
<footer><a href="/privacidade">Privacidade e dados</a></footer>
</body>
</html>`
}

export const campoCsrf = csrf => html`<input type="hidden" name="csrf" value="${csrf}">`
const DIA = new Intl.DateTimeFormat('pt-BR', { dateStyle: 'short', timeZone: 'America/Sao_Paulo' })
export const dia = ms => DIA.format(ms)
