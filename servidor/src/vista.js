import { altura, area, comprimento, deduzida, letra, metros, niveis, numerar, pendencia, RESSALVAS } from './modelo.js'
import { html } from './html.js'
import { legenda, svg } from './svg.js'

const valor = (m, unidade) => html`<span${deduzida(m) && html` class="deduzido"`}>${metros(m)}${unidade && ` ${unidade}`}</span>`
const tabela = (titulo, colunas, linhas) => linhas.length > 0 && html`<div class="tabela" tabindex="0" role="region" aria-label="${titulo}"><table><caption>${titulo}</caption><thead><tr>${colunas.map(c => html`<th scope="col">${c}</th>`)}</tr></thead>
<tbody>${linhas.map(([nome, ...resto]) => html`<tr><th scope="row">${nome}</th>${resto.map(v => html`<td>${v}</td>`)}</tr>`)}</tbody></table></div>`
const TIPOS = { porta: 'Porta', janela: 'Janela', vao: 'Vão' }

const desenhar = (comodos, titulo, previa, eletrica = false) => comodos.some(r => r.walls.some(w => comprimento(w) > 0.01))
  && html`<div class="planta" tabindex="0" role="region" aria-label="${titulo}">${svg(comodos, { titulo, previa, eletrica })}</div>`

/**
 * Plantas, tabelas e avisos de um projeto, para o dono e para quem abre o link.
 * Não entram endereço, observações, circuito, tensão nem dados da prancha: o link pode ser repassado.
 */
export function vista(projeto) {
  const alturas = niveis(projeto), todos = projeto.floors.flatMap(f => f.rooms), falta = todos.length > 0 && pendencia(todos, { juntos: false })
  return html`${falta && html`<p class="aviso" role="note"><strong>Prévia, não revisada.</strong> Parte deste levantamento ainda não foi conferida por quem mediu. Não use as medidas.</p>`}
${todos.length === 0 && html`<p>Este projeto ainda não tem cômodos.</p>`}
${projeto.floors.map((andar, i) => {
    if (!andar.rooms.length) return ''
    const juntos = andar.rooms.length === 1 ? andar.rooms : andar.rooms.filter(r => r.placement), soltos = andar.rooms.filter(r => !juntos.includes(r)), previa = Boolean(falta)
    // A numeração segue a do desenho: primeiro os da planta, e cada cômodo solto na sua.
    const grupos = [juntos, ...soltos.map(r => [r])].filter(g => g.length), vaos = grupos.flatMap(g => { let k = 0; const n = numerar(g.flatMap(r => r.openings)); return g.flatMap(r => n.slice(k, k += r.openings.length).map(x => ({ ...x, r }))) })
    const fechados = andar.rooms.map(area).filter(Boolean), pontos = legenda(andar.rooms)
    const semVer = andar.rooms.flatMap(r => r.walls.map((w, k) => (w.electricalCoverage ?? 0) < 0.8 && `${r.name} ${letra(k)}`).filter(Boolean))
    const baixas = andar.rooms.flatMap(r => r.walls.map((w, k) => w.gap?.answer === 'baixa' && html`<li>${r.name}, parede ${letra(k)}: ${valor(altura(r, w).altura, 'm')} de altura</li>`).filter(Boolean))
    return html`<section><h2>${andar.name}</h2>
${i > 0 && html`<p>Piso a ${valor(alturas[i], 'm')} do piso de ${projeto.floors[0].name}.</p>`}
${desenhar(juntos, `Planta baixa: ${andar.name}`, previa)}
${soltos.map(r => html`<h3>${r.name}</h3><p class="nota">Ainda sem posição na planta do andar.</p>${desenhar([r], `Planta baixa: ${r.name}`, previa)}`)}
${tabela('Cômodos', ['Cômodo', 'Área', 'Pé-direito'], andar.rooms.map(r => { const a = area(r); return [r.name, a ? valor(a, 'm²') : 'aberto, sem área', valor(r.ceilingHeight, 'm')] }))}
${fechados.length > 1 && html`<p><strong>Área útil: ${metros(fechados.reduce((s, a) => s + a.value, 0))}${fechados.some(deduzida) && '*'} m²</strong>${fechados.length < andar.rooms.length && ', sem os cômodos abertos'}</p>`}
${tabela('Portas, janelas e vãos', ['Marca', 'Tipo', 'Cômodo', 'Largura (m)', 'Altura (m)', 'Peitoril (m)'], vaos.map(({ marca, vao, r }) => [marca, TIPOS[vao.kind], r.name, valor(vao.width), valor(vao.height), vao.kind === 'janela' ? valor(vao.sill) : 'não tem']))}
${baixas.length > 0 && html`<ul>${baixas}</ul>`}
${pontos.length > 0 && html`<h3>Pontos elétricos</h3>${grupos.map(g => desenhar(g, `Pontos elétricos: ${g === juntos ? andar.name : g[0].name}`, previa, true))}
${tabela('Pontos visíveis', ['Tipo', 'Quantidade'], pontos.map(([, nome, n]) => [nome, n]))}
<p class="aviso">Só o que se vê na parede e no teto. Não use este desenho para decidir onde furar, cortar ou demolir.</p>
${semVer.length > 0 && html`<p>Paredes sem verificação completa, que podem ter outros pontos: ${semVer.join(', ')}.</p>`}`}</section>`
  })}
<section><h2>Sobre as medidas</h2>
<p>O levantamento foi feito com o sensor LiDAR de um aparelho Apple. Valores como 4,20 foram medidos pelo sensor ou digitados. Valores como <span class="deduzido">4,20*</span> foram deduzidos.</p>
<ul>${RESSALVAS.map(r => html`<li>${r}</li>`)}<li>Confira com trena o que for crítico, como marcenaria e esquadrias.</li><li>A espessura das paredes vale <span class="deduzido">0,15*</span> m para fora da face medida quando não foi informada. Entre dois cômodos vizinhos, é a distância entre as faces.</li></ul></section>`
}

const prontas = new Map()
/**
 * A vista de um projeto guardado, refeita só quando ele muda. Desenhar segura o servidor por até 0,6 s no maior projeto,
 * então os desenhos novos têm limite por conta, inclusive quando quem abre é o cliente.
 */
export function vistaPronta(c, p) {
  const chave = `${p.conta_id} ${p.id}`
  let v = prontas.get(chave)
  if (v?.etag !== p.etag) {
    c.contar('desenho', p.conta_id)
    v = { etag: p.etag, corpo: vista(JSON.parse(p.modelo)) }
  }
  prontas.delete(chave)
  prontas.set(chave, v)
  if (prontas.size > 20) prontas.delete(prontas.keys().next().value)
  return v.corpo
}
/** Projeto apagado não pode sobrar na memória. */
export const esquecerVistas = () => prontas.clear()
