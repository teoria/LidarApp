import { existsSync } from 'node:fs'
import { abrirBanco } from './banco.js'
import { criarApp } from './app.js'
import { apagarVencidos } from './retencao.js'

process.umask(0o077) // o banco nasce legível só por quem roda o servidor
if (existsSync('.env')) process.loadEnvFile('.env')
const e = process.env
const numero = (nome, padrao, max) => {
  const n = Number(e[nome] || padrao)
  if (!Number.isInteger(n) || n < 0 || n > max) throw new Error(`${nome} precisa ser um número inteiro de 0 a ${max}.`)
  return n
}
const porta = numero('PORTA', 3000, 65535), retencaoDias = numero('RETENCAO_DIAS', 730, 36500), urlPublica = e.URL_PUBLICA || `http://localhost:${porta}`
if (urlPublica.startsWith('https:') && !(e.CONTATO_PRIVACIDADE && e.LOCAL_DOS_DADOS)) throw new Error('Informe CONTATO_PRIVACIDADE e LOCAL_DOS_DADOS antes de pôr o servidor no ar.')

const banco = abrirBanco(e.BANCO || 'dados/lidarapp.db')
const app = criarApp({ banco, urlPublica, retencaoDias, atrasDeProxy: e.ATRAS_DE_PROXY === 'sim', cadastroAberto: e.CADASTRO_ABERTO !== 'nao',
  contato: e.CONTATO_PRIVACIDADE, local: e.LOCAL_DOS_DADOS })

const limpar = () => {
  try { console.log(JSON.stringify({ quando: new Date().toISOString(), retencao: apagarVencidos(banco, { agora: Date.now(), retencaoDias }) })) }
  catch (erro) { console.error(JSON.stringify({ nivel: 'erro', onde: 'retencao', tipo: erro.name, codigo: erro.code })) }
}
limpar()
const relogio = setInterval(limpar, 86400_000)

app.listen(porta, e.ENDERECO || '127.0.0.1', () => console.log(JSON.stringify({ quando: new Date().toISOString(), ouvindo: app.address() })))

let saindo = false
for (const sinal of ['SIGTERM', 'SIGINT']) process.on(sinal, () => {
  if (saindo) return
  saindo = true
  clearInterval(relogio)
  // Termina o que está em andamento; depois de 10 s, corta.
  const corte = setTimeout(() => app.closeAllConnections(), 10_000)
  app.close(() => { clearTimeout(corte); banco.fechar(); console.log(JSON.stringify({ quando: new Date().toISOString(), encerrado: sinal })) })
  app.closeIdleConnections()
})
