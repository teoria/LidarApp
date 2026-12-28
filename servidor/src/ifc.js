import { randomUUID } from 'node:crypto'
import { abertura, altura, area, comprimento, contorno, corpos, cruz, degraus, direcao, distancia, escalar, exigirPronto, letra, menos, metros, niveis, numerar, passante, PONTOS, posicao, posicionado, vigas } from './modelo.js'

/** Modelo em IFC4 (STEP), em metros: andares, ambientes, paredes com vãos, portas, janelas, vigas e pontos elétricos visíveis. */
export function ifc(projeto, data = new Date()) {
  const todos = projeto.floors.flatMap(f => f.rooms)
  exigirPronto(todos)
  let corpo = '', conta = 0
  const usados = new Set()
  const por = s => { corpo += `#${++conta}=${s};\n`; return `#${conta}` }
  const guid = id => {
    const proprio = id && !usados.has(id) ? id : randomUUID()
    usados.add(proprio)
    return `'${comprimir(proprio)}'`
  }
  const n = v => { const s = v.toFixed(5); return s === '-0.00000' ? '0.00000' : s }
  const ponto = (...c) => por(`IFCCARTESIANPOINT((${c.map(n).join(',')}))`)
  const lista = ids => `(${ids.join(',')})`

  const cima = por('IFCDIRECTION((0.,0.,1.))'), leste = por('IFCDIRECTION((1.,0.,0.))'), origem = ponto(0, 0, 0)
  const eixos = por(`IFCAXIS2PLACEMENT3D(${origem},${cima},${leste})`)
  const lugar = (pai, x, y, z, d = [1, 0]) => {
    const centro = ponto(x, y, z), rumo = por(`IFCDIRECTION((${n(d[0])},${n(d[1])},0.))`)
    return por(`IFCLOCALPLACEMENT(${pai},${por(`IFCAXIS2PLACEMENT3D(${centro},${cima},${rumo})`)})`)
  }
  const modelo = por(`IFCGEOMETRICREPRESENTATIONCONTEXT($,'Model',3,1.E-05,${eixos},$)`)
  const contexto = por(`IFCGEOMETRICREPRESENTATIONSUBCONTEXT('Body','Model',*,*,*,*,${modelo},$,.MODEL_VIEW.,$)`)
  const unidades = por(`IFCUNITASSIGNMENT(${lista([['LENGTHUNIT', 'METRE'], ['AREAUNIT', 'SQUARE_METRE'], ['VOLUMEUNIT', 'CUBIC_METRE'], ['PLANEANGLEUNIT', 'RADIAN']].map(([a, b]) => por(`IFCSIUNIT(*,.${a}.,$,.${b}.)`)))})`)
  /** Prisma: contorno na base e altura. */
  const solido = (contorno, z, h) => {
    const pontos = contorno.map(p => ponto(...p)), linha = por(`IFCPOLYLINE(${lista([...pontos, pontos[0]])})`)
    const perfil = por(`IFCARBITRARYCLOSEDPROFILEDEF(.AREA.,$,${linha})`), base = por(`IFCAXIS2PLACEMENT3D(${ponto(0, 0, z)},${cima},${leste})`)
    return por(`IFCEXTRUDEDAREASOLID(${perfil},${base},${cima},${n(h)})`)
  }
  const forma3d = solidos => por(`IFCPRODUCTDEFINITIONSHAPE($,$,(${por(`IFCSHAPEREPRESENTATION(${contexto},'Body','SweptSolid',${lista(solidos)})`)}))`)
  const prisma = (contorno, z, h) => forma3d([solido(contorno, z, h)])
  const bloco = (a, b, y0, y1, z, h) => { const [p, q] = y0 < y1 ? [y0, y1] : [y1, y0]; return prisma([[a, p], [b, p], [b, q], [a, q]], z, h) }
  const descrever = (objeto, valores) => {
    const itens = valores.map(([nome, v]) => por(`IFCPROPERTYSINGLEVALUE(${texto(nome)},$,IFCLABEL(${texto(v)}),$)`))
    por(`IFCRELDEFINESBYPROPERTIES(${guid()},$,$,$,(${objeto}),${por(`IFCPROPERTYSET(${guid()},$,'Levantamento LiDAR',$,${lista(itens)})`)})`)
  }

  const raiz = por(`IFCPROJECT(${guid(projeto.id)},$,${texto(projeto.name)},$,$,$,$,(${modelo}),${unidades})`)
  const lugarTerreno = lugar('$', 0, 0, 0), terreno = por(`IFCSITE(${guid()},$,'Terreno',$,$,${lugarTerreno},$,$,.ELEMENT.,$,$,$,$,$)`)
  const lugarPredio = lugar(lugarTerreno, 0, 0, 0)
  const predio = por(`IFCBUILDING(${guid()},$,${texto(projeto.name)},${projeto.address ? texto(projeto.address) : '$'},$,${lugarPredio},$,$,.ELEMENT.,$,$,$)`)
  por(`IFCRELAGGREGATES(${guid()},$,$,$,${raiz},(${terreno}))`)
  por(`IFCRELAGGREGATES(${guid()},$,$,$,${terreno},(${predio}))`)

  const alturas = niveis(projeto), andares = projeto.floors.map((andar, i) => {
    const chao = lugar(lugarPredio, 0, 0, alturas[i].value), comodos = andar.rooms.map(r => posicionado(r) ?? r), solidos = corpos(comodos)
    const pavimento = por(`IFCBUILDINGSTOREY(${guid(andar.id)},$,${texto(andar.name)},$,$,${chao},$,$,.ELEMENT.,${n(alturas[i].value)})`)
    descrever(pavimento, [['Origem da altura', alturas[i].origin]])
    const elementos = [], ambientes = []
    for (const r of comodos) {
      const pd = r.ceilingHeight.value, a = area(r)
      if (a?.value > 0.001) {
        const ambiente = por(`IFCSPACE(${guid(r.id)},$,${texto(r.name)},$,$,${lugar(chao, 0, 0, 0)},${prisma(contorno(r).map(w => w.start), 0, pd)},${texto(r.name)},.ELEMENT.,.INTERNAL.,$)`)
        ambientes.push(ambiente)
        descrever(ambiente, [['Área (m²)', metros(a)], ['Pé-direito (m)', metros(r.ceilingHeight)], ['Teto', r.hasPlasterCeiling ? 'gesso' : 'não informado']])
      }
      const marcas = numerar(r.openings)
      r.walls.forEach((w, i) => {
        const c = solidos.get(w)
        if (!c) return
        const l = comprimento(w), faixa = altura(r, w), d = direcao(w), base = lugar(chao, ...w.start, 0, d)
        // Eixo x ao longo da parede. Num contorno, o cômodo fica do lado do y positivo.
        const local = p => { const v = menos(p, w.start); return [escalar(v, d), cruz(d, v)] }
        const planta = c.planta.map(local), lado = Math.sign(cruz(d, c.fora))
        const parede = por(`IFCWALL(${guid(w.id)},$,${texto(`${r.name} ${letra(i)}`)},$,$,${base},${prisma(lado < 0 ? planta.toReversed() : planta, faixa.base, faixa.altura.value)},$,.NOTDEFINED.)`)
        elementos.push(parede)
        descrever(parede, [['Origem do comprimento', w.lengthOrigin], ['Espessura da parede (m)', metros(c.espessura)], ['Origem da espessura', c.espessura.origin], ['Origem da altura', faixa.altura.origin]])
        for (const { marca, vao: o } of marcas) {
          if (o.wallID !== w.id) continue
          const de = Math.max(0, o.center - o.width.value / 2), ate = Math.min(l, o.center + o.width.value / 2), baixo = Math.max(0, o.sill.value), alto = Math.min(pd, o.sill.value + o.height.value)
          if (ate - de <= 0.05 || alto - baixo <= 0.05) continue
          const t = lado * c.trechos.find(x => (de + ate) / 2 <= x.ate + 1e-6).fundo, longe = lado * (passante(c, de, ate) + 0.05)
          const furo = por(`IFCOPENINGELEMENT(${guid()},$,${texto(marca)},$,$,${lugar(base, 0, 0, 0)},${bloco(de, ate, longe, -lado * 0.05, baixo, alto - baixo)},$,.OPENING.)`)
          por(`IFCRELVOIDSELEMENT(${guid()},$,$,$,${parede},${furo})`)
          if (o.kind === 'vao') continue
          // No IFC a porta abre para o y positivo dela: a que abre para o outro lado fica girada meia-volta.
          const giro = o.swing && o.swing.inward !== lado < 0 ? -1 : 1, [x0, x1] = giro > 0 ? [de, ate] : [-ate, -de]
          const forma = bloco(x0, x1, giro * t * 0.75, giro * t * 0.25, baixo, alto - baixo), comum = `${guid(o.id)},$,${texto(marca)},$,$,${lugar(base, 0, 0, 0, [giro, 0])},${forma},$,${n(alto - baixo)},${n(ate - de)}`
          const peca = o.kind === 'porta' ? por(`IFCDOOR(${comum},.DOOR.,${!o.swing ? '.NOTDEFINED.' : o.swing.hingeAtStart === giro > 0 ? '.SINGLE_SWING_LEFT.' : '.SINGLE_SWING_RIGHT.'},$)`) : por(`IFCWINDOW(${comum},.WINDOW.,.NOTDEFINED.,$)`)
          por(`IFCRELFILLSELEMENT(${guid()},$,$,$,${furo},${peca})`)
          elementos.push(peca)
          descrever(peca, [['Origem da largura', o.width.origin], ['Origem da altura', o.height.origin],
            ...(o.kind === 'porta' ? [['Abertura', abertura(r, w, o)]] : [])])
        }
      })
      vigas(r).forEach((v, i) => {
        const l = distancia(v.start, v.end), h = Math.min(v.drop.value, pd)
        if (h < 0.005) return
        const meia = v.width.value / 2
        const viga = por(`IFCBEAM(${guid(v.id)},$,${texto(`${r.name} viga ${i + 1}`)},$,$,${lugar(chao, ...v.start, 0, direcao(v))},${bloco(0, l, -meia, meia, pd - h, h)},$,.BEAM.)`)
        elementos.push(viga)
        descrever(viga, [['Largura (m)', metros(v.width)], ['Altura abaixo do teto (m)', metros(v.drop)], ['Alcance', 'Só o que se vê abaixo do teto; não descreve a estrutura']])
      })
      r.stairs?.forEach((e, i) => {
        // Cada degrau desce até o de baixo. O que há sob a escada não foi medido.
        const h = e.rise.value, blocos = degraus(e).pisos.map((p, k) => solido(p, Math.max(0, k - 1) * h, Math.min(k + 1, 2) * h))
        const tipo = { reta: 'STRAIGHT_RUN_STAIR', L: 'QUARTER_TURN_STAIR', U: 'HALF_TURN_STAIR' }[e.shape]
        const escada = por(`IFCSTAIR(${guid(e.id)},$,${texto(`${r.name} escada ${i + 1}`)},$,$,${lugar(chao, 0, 0, 0)},${forma3d(blocos)},$,.${tipo}.)`)
        elementos.push(escada)
        descrever(escada, [['Espelhos', String(e.risers)], ['Altura do espelho (m)', metros(e.rise)], ['Piso (m)', metros(e.tread)], ['Largura (m)', metros(e.width)], ['Alcance', 'Medidas digitadas; não avalia a estrutura']])
      })
      for (const p of r.electricalPoints) {
        const onde = p.status === 'confirmado' && posicao(p, r)
        if (!onde) continue
        const w = r.walls.find(w => w.id === p.wallID)
        const comum = `${guid(p.id)},$,${texto(PONTOS[p.kind])},$,$,${lugar(chao, ...onde, p.height.value, w ? direcao(w) : [1, 0])},${bloco(-0.04, 0.04, 0, 0.02, -0.06, 0.12)},$`
        const objeto = por(p.kind === 'tomada' ? `IFCOUTLET(${comum},.POWEROUTLET.)`
          : p.kind.startsWith('interruptor') ? `IFCSWITCHINGDEVICE(${comum},.TOGGLESWITCH.)`
            : ['luzTeto', 'arandela', 'spot'].includes(p.kind) ? `IFCLIGHTFIXTURE(${comum},.NOTDEFINED.)` : `IFCBUILDINGELEMENTPROXY(${comum},.NOTDEFINED.)`)
        elementos.push(objeto)
        descrever(objeto, [['Tipo', PONTOS[p.kind]], ['Altura (m)', metros(p.height)], ['Alcance', 'Só o que é visível; não descreve circuito nem fiação']])
      }
    }
    if (ambientes.length) por(`IFCRELAGGREGATES(${guid()},$,$,$,${pavimento},${lista(ambientes)})`)
    if (elementos.length) por(`IFCRELCONTAINEDINSPATIALSTRUCTURE(${guid()},$,$,$,${lista(elementos)},${pavimento})`)
    return pavimento
  })
  por(`IFCRELAGGREGATES(${guid()},$,$,$,${predio},${lista(andares)})`)

  return `ISO-10303-21;
HEADER;
FILE_DESCRIPTION(('ViewDefinition [ReferenceView_V1.2]'),'2;1');
FILE_NAME(${texto(projeto.name + '.ifc')},'${data.toISOString().slice(0, 19)}',(''),(''),'LidarApp','LidarApp','');
FILE_SCHEMA(('IFC4'));
ENDSEC;
DATA;
${corpo}ENDSEC;
END-ISO-10303-21;
`
}

/** Texto STEP: só ASCII, com o resto em UTF-16 hexadecimal. */
export const texto = s => `'${s.replace(/[\u0000-\u001f]/g, ' ').replaceAll('\\', '\\\\').replaceAll("'", "''")
  .replace(/[^ -~]/gu, c => `\\X2\\${Array.from({ length: c.length }, (_, i) => c.charCodeAt(i).toString(16).toUpperCase().padStart(4, '0')).join('')}\\X0\\`)}'`

const ALFABETO = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_$'
/** GUID do IFC: 128 bits em 22 caracteres de base 64 própria. */
export function comprimir(uuid) {
  let v = BigInt('0x' + uuid.replaceAll('-', '')), s = ''
  for (let i = 0; i < 22; i++) { s = ALFABETO[Number(v & 63n)] + s; v >>= 6n }
  return s
}
