import { altura, area, comprimento, contorno, exigirPronto, furos, medida, metros, perimetro, PONTOS, vigas } from './modelo.js'

const pior = origens => origens.includes('deduzido') ? 'deduzido' : origens.includes('manual') ? 'manual' : 'medido'

/** Quantitativos de um cômodo fechado. Nulo no aberto: sem contorno, qualquer soma seria inventada. */
export function quantitativos(r) {
  const piso = area(r), volta = perimetro(r), pd = r.ceilingHeight
  if (!piso) return null
  // Um vão não desconta mais que a própria parede.
  const vaos = contorno(r).flatMap(w => furos(r, w)).map(({ vao: o, a, b }) => ({
    largura: b - a, altura: Math.max(0, Math.min(pd.value, o.sill.value + o.height.value) - Math.max(0, o.sill.value)), noPiso: o.sill.value < 0.05, origens: [o.width.origin, o.height.origin],
  }))
  const faixas = contorno(r).map(w => [comprimento(w), altura(r, w).altura])
  const bruta = faixas.reduce((s, [l, h]) => s + l * h.value, 0), origem = pior([volta.origin, pd.origin, ...faixas.map(f => f[1].origin)])
  const noPiso = vaos.filter(v => v.noPiso), contar = tipo => r.openings.filter(o => o.kind === tipo).length
  return {
    piso, forro: medida(piso.value, 'deduzido'), // o teto é suposto plano
    paredeBruta: medida(bruta, origem),
    paredeLiquida: medida(Math.max(0, bruta - vaos.reduce((s, v) => s + v.largura * v.altura, 0)), pior([origem, ...vaos.flatMap(v => v.origens)])),
    rodape: medida(Math.max(0, volta.value - noPiso.reduce((s, v) => s + v.largura, 0)), pior([volta.origin, ...noPiso.map(v => v.origens[0])])),
    portas: contar('porta'), janelas: contar('janela'), vaos: contar('vao'),
    pontos: Object.keys(PONTOS).map(k => [k, r.electricalPoints.filter(p => p.status === 'confirmado' && p.kind === k).length]).filter(([, n]) => n > 0),
  }
}

/** O nome vem do usuário: aspas protegem o separador, e o apóstrofo impede que vire fórmula na planilha. */
const campo = s => `"${(/^[=+\-@\t\r]/.test(s) ? "'" + s : s).replaceAll('"', '""')}"`

/** CSV com ponto e vírgula e vírgula decimal, como o Excel em português espera. */
export function csv(projeto) {
  const comodos = projeto.floors.flatMap(f => f.rooms)
  exigirPronto(comodos, { juntos: false, comVigas: false })
  const linhas = ['Cômodo;Item;Quantidade;Unidade;Origem']
  for (const r of comodos) {
    const nome = campo(r.name), q = quantitativos(r)
    if (!q) { linhas.push(`${nome};Cômodo aberto, sem quantitativos;;;`); continue }
    for (const [item, m, unidade] of [['Piso', q.piso, 'm²'], [r.hasPlasterCeiling ? 'Forro de gesso' : 'Forro', q.forro, 'm²'], ['Parede bruta', q.paredeBruta, 'm²'], ['Parede líquida', q.paredeLiquida, 'm²'], ['Rodapé', q.rodape, 'm']]) {
      linhas.push(`${nome};${item};${metros(m.value)};${unidade};${m.origin}`)
    }
    // Corre no alto da parede, então portas e janelas não descontam.
    if (r.mouldingHeight > 0) linhas.push(`${nome};Moldura do teto;${metros(perimetro(r).value)};m;${perimetro(r).origin}`)
    for (const [item, n] of [['Portas', q.portas], ['Janelas', q.janelas], ['Vãos', q.vaos], ...(vigas(r).length ? [['Vigas', vigas(r).length]] : []), ...q.pontos.map(([k, n]) => [PONTOS[k], n])]) linhas.push(`${nome};${item};${n};un;`)
    for (const e of r.stairs ?? []) linhas.push(`${nome};Degraus da escada (${metros(e.rise)} x ${metros(e.tread)});${e.risers};un;manual`)
  }
  return '\u{FEFF}' + linhas.join('\r\n') + '\r\n' // a marca faz o Excel ler os acentos
}
