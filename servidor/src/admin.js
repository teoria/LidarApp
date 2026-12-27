// Comandos de quem mantém o servidor. Não há tela para isto de propósito.
import { existsSync } from 'node:fs'
import { abrirBanco } from './banco.js'
import { guardarSenha, novoToken } from './seguranca.js'

process.umask(0o077)
if (existsSync('.env')) process.loadEnvFile('.env')
const [comando, email = '', valor] = process.argv.slice(2), alvo = email.trim().toLowerCase()
const banco = abrirBanco(process.env.BANCO || 'dados/lidarapp.db')
const achou = n => { if (!n) { console.error('Não há conta com esse e-mail.'); process.exitCode = 1 } return n > 0 }

if (comando === 'plano' && ['gratis', 'pago'].includes(valor)) {
  if (achou(banco.rodar('UPDATE contas SET plano = ? WHERE email = ?', valor, alvo))) console.log(`Plano mudado para ${valor}.`)
} else if (comando === 'senha' && alvo) {
  const senha = novoToken().slice(0, 20)
  if (achou(banco.rodar('UPDATE contas SET senha = ? WHERE email = ?', await guardarSenha(senha), alvo))) {
    banco.rodar('DELETE FROM acessos WHERE conta_id = (SELECT id FROM contas WHERE email = ?)', alvo)
    console.log(`Senha provisória: ${senha}\nPasse por um canal seguro e peça para trocar na página Conta.`)
  }
} else if (comando === 'excluir' && valor === 'sim') {
  if (achou(banco.rodar('DELETE FROM contas WHERE email = ?', alvo))) { banco.limparRastros(); console.log('Conta excluída com tudo dela.') }
} else if (comando === 'copia' && email) {
  // Cópia inteira e coerente, com o servidor ligado. O arquivo de destino não pode existir.
  banco.rodar('VACUUM INTO ?', email)
  console.log('Cópia gravada.')
} else if (comando === 'contas') {
  console.table(banco.todos(`SELECT plano, count(*) AS contas, (SELECT count(*) FROM projetos p JOIN contas d ON d.id = p.conta_id WHERE d.plano = c.plano) AS projetos FROM contas c GROUP BY plano`))
} else {
  console.error(`Uso:
  npm run admin -- plano <e-mail> pago|gratis
  npm run admin -- senha <e-mail>
  npm run admin -- excluir <e-mail> sim
  npm run admin -- copia <arquivo novo>
  npm run admin -- contas`)
  process.exitCode = 2
}
banco.fechar()
