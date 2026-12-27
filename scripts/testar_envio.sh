#!/bin/sh
# Liga o servidor num banco temporário, cria uma conta de teste e roda o cliente do app contra ele.
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); PORTA=${PORTA:-3987}; URL=http://localhost:$PORTA
SITE_EMAIL=teste@exemplo.com SITE_SENHA=$(openssl rand -hex 12); export SITE_EMAIL SITE_SENHA
URL_PUBLICA=$URL PORTA=$PORTA BANCO="$T/b.db" node servidor/src/servidor.js > "$T/log" 2>&1 & P=$!
trap 'kill $P; wait $P 2>/dev/null; rm -rf "$T"' EXIT
curl -s --retry 20 --retry-connrefused --retry-delay 1 -o /dev/null "$URL/saude" || { cat "$T/log"; exit 1; }
curl -s -o /dev/null -w 'conta: %{http_code}\n' -H "Origin: $URL" -d ciente=sim -d "email=$SITE_EMAIL" -d "senha=$SITE_SENHA" "$URL/criar-conta"
SITE_TESTE=$URL scripts/test.sh --filter projectGoesToTheSite
