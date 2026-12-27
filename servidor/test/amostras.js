// Grava uma amostra de cada arquivo, para `conferir.py` abrir com bibliotecas de fora.
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { FORMATOS } from '../src/exportar.js'
import { casa } from './apoio.js'

const pasta = process.argv[2] ?? 'amostras', projeto = casa()
mkdirSync(pasta, { recursive: true })
for (const [nome, f] of Object.entries(FORMATOS)) {
  for (const [i, andar] of (f.porAndar ? projeto.floors : [null]).entries()) writeFileSync(join(pasta, `${nome}${f.porAndar ? i : ''}.${f.final}`), f.fazer(projeto, andar))
}
