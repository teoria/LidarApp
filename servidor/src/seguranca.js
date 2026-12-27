import { createHash, randomBytes, scrypt, timingSafeEqual } from 'node:crypto'
import { promisify } from 'node:util'

const derivar = promisify(scrypt)
// 32 MB por senha, três passadas: uma das combinações que o OWASP recomenda para scrypt.
const PADRAO = { N: 2 ** 15, r: 8, p: 3 }
const calcular = (senha, sal, { N, r, p }) => derivar(senha.normalize('NFKC'), sal, 32, { N, r, p, maxmem: 256 * N * r })

export async function guardarSenha(senha) {
  const sal = randomBytes(16)
  const { N, r, p } = PADRAO
  return ['scrypt', N, r, p, sal.toString('base64url'), (await calcular(senha, sal, PADRAO)).toString('base64url')].join('$')
}

// Gasta o mesmo tempo quando a conta não existe, para a demora não revelar quais e-mails têm conta.
const falsa = await guardarSenha(randomBytes(16).toString('hex'))

/** @param {string | undefined} guardada */
export async function conferirSenha(senha, guardada) {
  const [, N, r, p, sal, chave] = (guardada ?? falsa).split('$')
  const obtida = await calcular(senha, Buffer.from(sal, 'base64url'), { N: +N, r: +r, p: +p })
  return timingSafeEqual(obtida, Buffer.from(chave, 'base64url')) && guardada !== undefined
}

export const novoToken = () => randomBytes(32).toString('base64url')
export const hash = texto => createHash('sha256').update(texto).digest('hex')
export const iguais = (a, b) => timingSafeEqual(Buffer.from(hash(a)), Buffer.from(hash(b)))

/** Conta eventos por chave numa janela. */
// ponytail: em memória, vale para um processo só; com vários servidores, levar para o banco.
export class Limitador {
  #janelas = new Map()
  constructor(limite, janelaMs) { this.limite = limite; this.janelaMs = janelaMs }
  excedeu(chave, agora) {
    const j = this.#janelas.get(chave)
    return j !== undefined && j.ate > agora && j.n >= this.limite
  }
  somar(chave, agora) {
    let j = this.#janelas.get(chave)
    if (!j || j.ate <= agora) this.#janelas.set(chave, j = { n: 0, ate: agora + this.janelaMs })
    j.n++
  }
  zerar(chave) { this.#janelas.delete(chave) }
  limpar(agora) { for (const [k, j] of this.#janelas) if (j.ate <= agora) this.#janelas.delete(k) }
}

/** Endereço de quem chama. Em IPv6 vale o bloco /64, que costuma ser de uma pessoa só. */
export function endereco(req, atrasDeProxy) {
  let ip = req.socket.remoteAddress ?? ''
  // O último valor é o que o proxy escreveu; os anteriores podem ter vindo de quem chama.
  if (atrasDeProxy) ip = String(req.headers['x-forwarded-for'] ?? '').split(',').at(-1).trim() || ip
  ip = ip.replace(/^::ffff:(?=\d+\.)/, '')
  if (!ip.includes(':')) return ip
  const [antes, depois] = ip.split('::')
  const a = antes.split(':').filter(Boolean), d = (depois ?? '').split(':').filter(Boolean)
  return [...a, ...Array(Math.max(0, 8 - a.length - d.length)).fill('0'), ...d].slice(0, 4).join(':')
}
