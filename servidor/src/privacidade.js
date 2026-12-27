import { html } from './html.js'
import { pagina } from './pagina.js'
import { tela } from './resposta.js'

export const rotas = [
  { metodo: 'GET', caminho: '/privacidade', quem: 'publico', fazer: c => tela(200, pagina({ titulo: 'Privacidade e dados', corpo: html`<h1>Privacidade e dados</h1>
<h2>O que chega aqui</h2>
<p>Só o que você manda pelo app, projeto por projeto, depois de confirmar: nome e endereço do projeto, cômodos, medidas, vãos, vigas, pontos elétricos, observações e os dados da prancha. As gravações do sensor, os vídeos e as fotos não são enviados.</p>
<p>Da sua conta ficam o e-mail, a senha em forma embaralhada, o plano, o nome dos aparelhos ligados e as datas de uso.</p>
<h2>Para que serve</h2>
<p>Para guardar seus projetos, mostrar a planta, gerar os arquivos e abrir o link que você cria para o cliente. Não há anúncio, venda de dados nem rastreador de terceiros. O único cookie é o da sua sessão.</p>
<h2>Quem vê</h2>
<p>Você e quem tiver um link que você criou. O link mostra a planta, as áreas, os vãos e os pontos. Não mostra o endereço, as observações nem os dados da prancha. Ele vence na data escolhida e você pode revogar antes.</p>
<h2>Por quanto tempo</h2>
<ul><li>Projeto apagado sai na hora, com os links dele.</li>
<li>Conta excluída sai na hora, com tudo dela.</li>
<li>As cópias de segurança são apagadas em até 30 dias.</li>
${c.retencaoDias > 0 && html`<li>Conta grátis sem uso por ${c.retencaoDias} dias é apagada.</li>`}
<li>Os registros do servidor não guardam nome, e-mail, endereço de rede nem conteúdo dos projetos.</li></ul>
<h2>Onde fica</h2>
<p>${c.local ? html`Os dados ficam em: ${c.local}.` : 'O local de hospedagem ainda não foi informado por quem mantém este servidor.'}</p>
<h2>Seus direitos</h2>
<p>Você pode ver, corrigir, baixar e apagar os seus dados. Os projetos podem ser baixados como dados em qualquer plano, na página de cada um. A exclusão da conta fica em <a href="/conta">Conta</a>.</p>
<p>${c.contato ? html`Para outros pedidos sobre dados pessoais, escreva para ${c.contato}.` : 'O contato para pedidos sobre dados pessoais ainda não foi informado por quem mantém este servidor.'}</p>` })) },
]
