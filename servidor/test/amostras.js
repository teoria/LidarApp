// Grava uma amostra de cada arquivo, para `conferir.py` abrir com bibliotecas de fora.
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { FORMATOS } from '../src/exportar.js'
import { casa } from './apoio.js'

const pasta = process.argv[2] ?? 'amostras', projeto = casa(), medida = value => ({ value, origin: 'manual' })
projeto.floors[0].rooms[0].stairs = [{ id: '6A5C7C43-9A3B-4B51-8C0B-3E1B0C0F7A11', start: [1, 1], direction: [1, 0], width: medida(0.8), tread: medida(0.25), rise: medida(0.18), risers: 9, shape: 'U', firstRisers: 5, turnsLeft: true }]
mkdirSync(pasta, { recursive: true })
for (const [nome, f] of Object.entries(FORMATOS)) {
  for (const [i, andar] of (f.porAndar ? projeto.floors : [null]).entries()) writeFileSync(join(pasta, `${nome}${f.porAndar ? i : ''}.${f.final}`), f.fazer(projeto, andar))
}
