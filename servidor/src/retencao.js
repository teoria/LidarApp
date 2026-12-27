import { esquecerVistas } from './vista.js'

/** Apaga acessos e links vencidos e as contas grátis sem uso. Devolve só contagens. */
export function apagarVencidos(banco, { agora, retencaoDias }) {
  const r = {
    acessos: banco.rodar('DELETE FROM acessos WHERE vence_em <= ?', agora),
    links: banco.rodar('DELETE FROM links WHERE vence_em <= ?', agora),
    contas: retencaoDias > 0 ? banco.rodar(`DELETE FROM contas WHERE plano = 'gratis' AND usada_em <= ?`, agora - retencaoDias * 86400_000) : 0,
  }
  banco.limparRastros()
  esquecerVistas()
  return r
}
