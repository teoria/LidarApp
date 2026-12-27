import { DatabaseSync } from 'node:sqlite'
import { mkdirSync } from 'node:fs'
import { dirname } from 'node:path'

const ESQUEMA = `
CREATE TABLE contas (
  id TEXT PRIMARY KEY,
  email TEXT NOT NULL UNIQUE,
  senha TEXT NOT NULL,
  plano TEXT NOT NULL DEFAULT 'gratis' CHECK (plano IN ('gratis', 'pago')),
  criada_em INTEGER NOT NULL,
  usada_em INTEGER NOT NULL
) STRICT;
-- Sessão do site ou token de aparelho. Só o hash fica guardado.
CREATE TABLE acessos (
  hash TEXT PRIMARY KEY,
  id TEXT NOT NULL UNIQUE,
  conta_id TEXT NOT NULL REFERENCES contas(id) ON DELETE CASCADE,
  tipo TEXT NOT NULL CHECK (tipo IN ('sessao', 'aparelho')),
  nome TEXT NOT NULL,
  criado_em INTEGER NOT NULL,
  usado_em INTEGER NOT NULL,
  vence_em INTEGER NOT NULL
) STRICT;
CREATE INDEX acessos_da_conta ON acessos(conta_id);
-- O id vem do aparelho, então só é único dentro da conta.
CREATE TABLE projetos (
  conta_id TEXT NOT NULL REFERENCES contas(id) ON DELETE CASCADE,
  id TEXT NOT NULL,
  nome TEXT NOT NULL,
  modelo TEXT NOT NULL,
  etag TEXT NOT NULL,
  criado_em INTEGER NOT NULL,
  atualizado_em INTEGER NOT NULL,
  PRIMARY KEY (conta_id, id)
) STRICT;
CREATE TABLE links (
  hash TEXT PRIMARY KEY,
  id TEXT NOT NULL UNIQUE,
  conta_id TEXT NOT NULL,
  projeto_id TEXT NOT NULL,
  criado_em INTEGER NOT NULL,
  vence_em INTEGER NOT NULL,
  FOREIGN KEY (conta_id, projeto_id) REFERENCES projetos(conta_id, id) ON DELETE CASCADE
) STRICT;
CREATE INDEX links_do_projeto ON links(conta_id, projeto_id);
`

/** @param {string} caminho Arquivo do banco. */
export function abrirBanco(caminho) {
  mkdirSync(dirname(caminho), { recursive: true })
  const db = new DatabaseSync(caminho)
  // secure_delete escreve zeros por cima do que foi apagado; sem ele o dado continua no arquivo.
  db.exec('PRAGMA busy_timeout = 5000; PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL; PRAGMA foreign_keys = ON; PRAGMA secure_delete = ON')
  const versao = db.prepare('PRAGMA user_version').get().user_version
  if (versao > 1) throw new Error(`Banco na versão ${versao}, mais nova que este servidor.`)
  if (versao === 0) db.exec(`BEGIN IMMEDIATE; ${ESQUEMA} PRAGMA user_version = 1; COMMIT`)
  const prontas = new Map()
  const preparar = sql => prontas.get(sql) ?? prontas.set(sql, db.prepare(sql)).get(sql)
  return {
    um: (sql, ...v) => preparar(sql).get(...v),
    todos: (sql, ...v) => preparar(sql).all(...v),
    rodar: (sql, ...v) => Number(preparar(sql).run(...v).changes),
    /** O WAL guarda cópias das páginas antigas: depois de apagar, ele também precisa ser esvaziado. */
    limparRastros: () => { db.exec('PRAGMA wal_checkpoint(TRUNCATE)') },
    fechar: () => db.close(),
  }
}
