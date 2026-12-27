/** Erro que pode ser mostrado a quem chamou. Qualquer outro vira 500 sem detalhe. */
export class Erro extends Error {
  /** @param {number} status @param {string} codigo Estável, para o app decidir. @param {string} mensagem Em português, para a pessoa. */
  constructor(status, codigo, mensagem, extra = {}, cabecalhos = {}) {
    super(mensagem)
    Object.assign(this, { status, codigo, extra, cabecalhos })
  }
}

export const json = (status, dados, cabecalhos = {}) =>
  ({ status, corpo: JSON.stringify(dados), cabecalhos: { 'content-type': 'application/json; charset=utf-8', ...cabecalhos } })
export const tela = (status, corpo, cabecalhos = {}) =>
  ({ status, corpo: corpo.toString(), cabecalhos: { 'content-type': 'text/html; charset=utf-8', ...cabecalhos } })
export const ir = (para, cabecalhos = {}) => ({ status: 303, corpo: '', cabecalhos: { location: para, ...cabecalhos } })
