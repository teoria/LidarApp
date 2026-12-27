import { csv } from './csv.js'
import { dxf } from './dxf.js'
import { ifc } from './ifc.js'
import { exigirPronto } from './modelo.js'
import { doDono } from './projetos.js'
import { Erro } from './resposta.js'
import { svg } from './svg.js'

const planta = eletrica => (projeto, andar) => {
  exigirPronto(andar.rooms, { comVigas: !eletrica })
  return svg(andar.rooms, { titulo: `${eletrica ? 'Pontos elétricos' : 'Planta baixa'}: ${projeto.name}, ${andar.name}`, eletrica, completa: true }).toString()
}
export const FORMATOS = {
  dxf: { nome: 'DXF', final: 'dxf', tipo: 'application/dxf', porAndar: true, fazer: dxf },
  svg: { nome: 'Planta em SVG', final: 'svg', tipo: 'image/svg+xml; charset=utf-8', porAndar: true, fazer: planta(false) },
  'svg-eletrica': { nome: 'Pontos em SVG', final: 'svg', tipo: 'image/svg+xml; charset=utf-8', porAndar: true, fazer: planta(true) },
  ifc: { nome: 'IFC', final: 'ifc', tipo: 'application/x-step', fazer: p => ifc(p) },
  csv: { nome: 'Quantitativos em CSV', final: 'csv', tipo: 'text/csv; charset=utf-8', fazer: csv },
}

const nomeDeArquivo = s => s.normalize('NFD').replace(/\p{M}/gu, '').replace(/[^A-Za-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 60).toLowerCase() || 'projeto'

function exportar(c) {
  const formato = Object.hasOwn(FORMATOS, c.parametros.formato) ? FORMATOS[c.parametros.formato] : null
  if (!formato) throw new Erro(404, 'nao_encontrado', 'Este formato não existe.')
  const guardado = doDono(c)
  if (c.conta.plano !== 'pago') throw new Erro(402, 'plano_pago', 'Baixar arquivos faz parte do plano pago. A visualização e o link para o cliente continuam grátis.')
  c.contar('arquivo', c.conta.id)
  const projeto = JSON.parse(guardado.modelo)
  let andar
  if (formato.porAndar) {
    const pedido = c.busca.get('andar')?.toUpperCase(), comComodos = projeto.floors.filter(f => f.rooms.length)
    andar = pedido ? projeto.floors.find(f => f.id === pedido) : comComodos.length === 1 ? comComodos[0] : null
    if (pedido && !andar) throw new Erro(404, 'nao_encontrado', 'Este andar não existe no projeto.')
    if (!andar && comComodos.length) throw new Erro(422, 'falta_andar', 'O projeto tem mais de um andar. Diga qual deles baixar.', { andares: projeto.floors.map(f => ({ id: f.id, nome: f.name })) })
    andar ??= projeto.floors[0]
  }
  const corpo = formato.fazer(projeto, andar)
  const nome = [projeto.name, formato.porAndar && projeto.floors.length > 1 && andar.name, c.parametros.formato === 'svg-eletrica' && 'eletrica'].filter(Boolean).map(nomeDeArquivo).join('-')
  return { status: 200, corpo, cabecalhos: { 'content-type': formato.tipo, 'content-disposition': `attachment; filename="${nome}.${formato.final}"` } }
}

/** O modelo cru sai em qualquer plano: são os dados do usuário, e a lei garante que ele os leve. */
function dados(c) {
  const p = doDono(c)
  return { status: 200, corpo: p.modelo, cabecalhos: { 'content-type': 'application/json; charset=utf-8', 'content-disposition': `attachment; filename="${nomeDeArquivo(p.nome)}.json"` } }
}

export const rotas = [
  { metodo: 'GET', caminho: '/api/projetos/:id/exportar/:formato', quem: 'aparelho', fazer: exportar },
  { metodo: 'GET', caminho: '/projetos/:id/exportar/:formato', quem: 'site', fazer: exportar },
  { metodo: 'GET', caminho: '/projetos/:id/dados', quem: 'site', fazer: dados },
]
