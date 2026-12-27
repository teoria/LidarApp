# Servidor do LidarApp

Guarda os projetos enviados pelo app, mostra a planta, abre o link para o cliente e escreve DXF, IFC, CSV e SVG. O funcionamento está em [docs/spec-servidor.md](../docs/spec-servidor.md), e as escolhas em [docs/decisoes-servidor.md](../docs/decisoes-servidor.md).

Precisa só do Node.js 24 ou mais novo. Não há nada para instalar.

## Rodar no Mac

```sh
cd servidor
cp .env.example .env
npm start
```

Abra `http://localhost:3000`, crie uma conta e entre. O banco fica em `servidor/dados/`, fora do git.

Para o iPhone alcançar o Mac na mesma rede, use `ENDERECO=0.0.0.0` e `URL_PUBLICA=http://<ip do Mac>:3000`. É só para teste: sem https, a senha passa aberta pela rede, e o iOS pede uma exceção no app.

## Testar

```sh
npm test
```

Para abrir os arquivos com bibliotecas de fora, como o CI faz:

```sh
pip install ifcopenshell==0.9.0.post1 ezdxf==1.4.5 pytest
node test/amostras.js /tmp/amostras && python test/conferir.py /tmp/amostras
```

## Manutenção

```sh
npm run admin -- plano <e-mail> pago     # libera a exportação; "gratis" volta atrás
npm run admin -- senha <e-mail>          # gera uma senha provisória e desliga os aparelhos
npm run admin -- excluir <e-mail> sim    # apaga a conta com tudo dela
npm run admin -- copia <arquivo novo>    # cópia de segurança, com o servidor ligado
npm run admin -- contas                  # contagem por plano
```

Os comandos usam o mesmo `BANCO` do servidor. Antes de gerar uma senha provisória, confirme que o pedido é mesmo do dono da conta.

## Pôr no ar

O servidor fala http e espera um proxy com TLS na frente, como Caddy ou nginx.

```sh
docker build -t lidarapp-servidor servidor
docker run -d --name lidarapp --restart unless-stopped \
  -p 127.0.0.1:3000:3000 -v lidarapp-dados:/dados --env-file servidor/producao.env \
  --read-only --cap-drop ALL --security-opt no-new-privileges lidarapp-servidor
```

Em `producao.env`, que não vai para o git:

```sh
URL_PUBLICA=https://o-seu-endereco
ATRAS_DE_PROXY=sim
CONTATO_PRIVACIDADE=o contato para pedidos sobre dados pessoais
LOCAL_DOS_DADOS=São Paulo, Brasil
```

Cuidados:

- `URL_PUBLICA` precisa ser igual ao endereço do navegador, senão os formulários são recusados.
- O proxy precisa sobrescrever ou completar `X-Forwarded-For`. Desligue o registro de endereços dele, ou inclua esse registro no aviso de privacidade.
- Os endereços `/c/...` são secretos. Não deixe o proxy gravar o caminho completo.
- Rode um processo só. O banco é um arquivo, e os limites de tentativas ficam na memória.
- O disco de `/dados` precisa ser cifrado e não pode ser de rede.
- `GET /saude` responde 200 quando o servidor e o banco estão bem.
- `SIGTERM` termina o que está em andamento, por até 10 segundos.

## Cópia de segurança

Uma vez por dia:

```sh
docker exec lidarapp node src/admin.js copia /dados/copia-$(date +%F).db
```

Leve o arquivo para outro lugar, cifrado, e tire-o de `/dados`. Apague toda cópia com mais de 30 dias: é o prazo dito na página de privacidade.

Para voltar uma cópia, pare o servidor, ponha o arquivo no lugar de `lidarapp.db`, apague `lidarapp.db-wal` e `lidarapp.db-shm` e ligue de novo. Volta também o que os usuários apagaram depois da cópia. Repita essas exclusões antes de abrir ao público.
