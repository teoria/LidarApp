/** Texto já seguro, que não é escapado de novo. */
export class Cru {
  constructor(texto) { this.texto = texto }
  toString() { return this.texto }
}

const TROCAS = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }
/** Serve para HTML e SVG. Caracteres de controle saem, porque o XML não os aceita. */
export const escapar = v => String(v).toWellFormed()
  .replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f\u007f\ufffe\uffff]/g, ' ').replace(/[&<>"']/g, c => TROCAS[c])

const juntar = v => v === null || v === undefined || v === false ? ''
  : Array.isArray(v) ? v.map(juntar).join('') : v instanceof Cru ? v.texto : escapar(v)

/** Tudo que entra por `${}` é escapado, menos o que já saiu de `html`. */
export const html = (partes, ...valores) => new Cru(partes.reduce((s, p, i) => s + juntar(valores[i - 1]) + p))
