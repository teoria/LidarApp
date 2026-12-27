# Spec do servidor (site)

O site guarda os projetos que o usuário manda pelo app, mostra a planta, abre o link para o cliente e escreve os arquivos de CAD, BIM e planilha. As decisões tomadas durante a construção estão em [decisoes-servidor.md](decisoes-servidor.md). Como rodar está em [servidor/README.md](../servidor/README.md).

## O que entra e o que fica de fora

Entra:

- contas, com aparelhos ligados por token
- envio, leitura, atualização e exclusão de projetos
- link para o cliente, com validade e revogação
- exportação em DXF, IFC, CSV e SVG no plano pago
- retenção, exclusão e aviso de privacidade

Fica de fora, por decisão ou por falta de peça:

- quadros brutos da gravação: nunca sobem
- fotos: o envio de hoje não tem fotos. Elas só entram quando o app tiver a opção de incluí-las
- edição do modelo no site: quem edita é o app
- cobrança: o plano muda por comando de quem mantém o servidor
- e-mail: não há confirmação de endereço nem recuperação de senha sozinha
- visualização 3D

## Peças

Um processo Node.js 24 ou mais novo, sem dependências, com SQLite num arquivo. As páginas são HTML pronto, sem JavaScript no navegador.

| Arquivo em `servidor/src` | Papel |
|---|---|
| `servidor.js` | Lê o ambiente, liga, desliga e roda a retenção |
| `app.js` | Tabela de rotas, acesso, limites, cabeçalhos e erros |
| `formato.js` | Confere `project.json` |
| `modelo.js` | Contas de geometria, iguais às do Swift |
| `dxf.js`, `ifc.js`, `csv.js`, `svg.js` | Escrevem os arquivos |
| `contas.js`, `projetos.js`, `exportar.js`, `links.js`, `privacidade.js` | Rotas |
| `admin.js` | Comandos de manutenção |

## Acesso

Toda rota declara quem pode usá-la, e o servidor não sobe se faltar essa declaração.

- **Site:** cookie de sessão, válido por 14 dias. Todo formulário confere a origem e um código por sessão.
- **App:** `Authorization: Bearer <token>`. O token vence depois de 180 dias sem uso. O cookie não abre a API, e o token não abre o site.
- **Cliente:** o endereço do link contém um segredo de 256 bits.

Senhas passam por scrypt. Tokens e links ficam no banco só como hash, então o link aparece uma única vez, quando é criado.

Projeto de outra conta responde 404, igual a projeto que não existe. A chave do projeto é conta mais id: o id vem do aparelho e não é prova de nada.

## API do app

| Rota | O que faz | Sucesso |
|---|---|---|
| `POST /api/aparelhos` | Entra. Corpo `{email, senha, nome}`, devolve `{token, id, plano}` | 201 |
| `DELETE /api/aparelhos/atual` | Sai deste aparelho | 204 |
| `GET /api/conta` | `{email, plano}` | 200 |
| `GET /api/projetos` | `{projetos: [{id, nome, etag, enviadoEm, atualizadoEm}]}` | 200 |
| `PUT /api/projetos/{id}` | Envia ou troca o projeto | 201 ou 200 |
| `GET /api/projetos/{id}` | Devolve o `project.json` guardado | 200 |
| `DELETE /api/projetos/{id}` | Apaga o projeto e os links dele | 204 |
| `GET /api/projetos/{id}/exportar/{formato}` | Baixa um arquivo | 200 |

A conta se cria no site, em `/criar-conta`.

### Envio

O corpo é o próprio `project.json` do app, em `application/json`, sem compactação, com até 2 MB. O app pede confirmação antes e diz o que sobe.

1. No primeiro envio, mande sem `If-Match`. A resposta 201 traz o `ETag`. Guarde esse valor com o projeto.
2. Nos seguintes, mande `If-Match` com o último `ETag`. A resposta 200 traz o novo.
3. Repetir o mesmo conteúdo sempre responde 200 e não muda nada, mesmo com `ETag` antigo. Se a resposta se perdeu, basta repetir.
4. `If-Match: *` troca o que houver no servidor. Use só depois de perguntar.

A resposta é `{id, nome, etag, enviadoEm, atualizadoEm, camposIgnorados}`. Campos que o servidor não conhece são descartados e aparecem em `camposIgnorados`.

### Erros

Sempre `{erro, mensagem}`. `erro` é estável e serve para o app decidir. `mensagem` está em português e pode ser mostrada.

| Status | `erro` | O que fazer |
|---|---|---|
| 400 | `json_invalido`, `pedido_invalido`, `envio_interrompido` | Defeito do app ou da rede |
| 401 | `acesso_negado` | E-mail ou senha errados |
| 401 | `sem_acesso` | Token vencido ou desligado: entrar de novo |
| 402 | `plano_pago` | A exportação pede o plano pago |
| 404 | `projeto_inexistente` | O projeto não existe nesta conta |
| 409 | `nao_revisado`, `pontos_pendentes`, `vigas_pendentes`, `fora_da_planta`, `nada_para_desenhar` | Terminar no app e enviar de novo |
| 409 | `limite_de_projetos` | A conta chegou a 200 projetos |
| 412 | `versao_mais_nova` | Outro aparelho mudou o projeto: perguntar antes de trocar |
| 412 | `apagado_no_servidor` | Foi apagado no site: perguntar antes de recriar, e enviar sem `If-Match` |
| 413 | `grande_demais` | Passou do tamanho |
| 415 | `tipo_invalido` | Tipo de conteúdo errado |
| 422 | `formato_invalido`, `id_diferente` | `campo` diz onde está o problema |
| 422 | `versao_nova` | O servidor não conhece este `formatVersion` |
| 422 | `falta_andar` | O projeto tem vários andares: informe `?andar=<id>` |
| 428 | `falta_versao` | O projeto já existe com outro conteúdo: mandar `If-Match` |
| 429 | `muitas_tentativas` | Esperar o tempo de `Retry-After` |

## Conferência do formato

O servidor aceita `formatVersion` 1. Os campos obrigatórios são os mesmos que o Swift exige ao ler. Todo número precisa ser finito e estar numa faixa possível, todo texto tem tamanho máximo, e as listas têm limite por cômodo e por projeto (200 cômodos, 2.000 paredes, 2.000 vãos, 5.000 pontos, 500 vigas).

## Exportação

| Formato | Conteúdo |
|---|---|
| `dxf` | Planta de um andar, R12, em metros, com camadas |
| `ifc` | IFC4 com todos os andares |
| `csv` | Quadro de áreas e quantitativos de todos os cômodos |
| `svg` | Planta de um andar em escala 1:50 |
| `svg-eletrica` | Pontos elétricos de um andar em escala 1:50 |

Regras:

- Plano pago. Sem ele, 402.
- Todos os cômodos revisados, e todos os pontos e vigas confirmados ou descartados. Viga pendente não impede o CSV nem a planta de pontos.
- Com mais de um cômodo, todos precisam estar posicionados na planta. Isso não vale para o CSV, que não depende de posição.
- Dado deduzido leva `*` e laranja. Todo arquivo diz o erro esperado e o que não representa.

Regras de desenho que valem para DXF, IFC e SVG:

- **Espessura:** sem `Wall.thickness`, vale 0,15 m deduzido, para fora da face medida. Entre dois cômodos com paredes de frente uma para a outra (até 3 graus, sobrepostas) e vazio de 5 a 40 cm, a espessura é esse vazio, e cada cômodo desenha metade. Isso vale só no trecho em que o vizinho existe: no resto, a parede leva a espessura inteira. É a mesma conta do `wallBodies` do Swift.
- **Vigas:** só as confirmadas. Camada `VIGAS` tracejada no DXF, `IFCBEAM` no IFC, duas linhas tracejadas no SVG.
- **Portas:** com `Opening.swing`, saem a folha e o arco. Sem ele, só o vão.
- **Parede baixa:** `Wall.gap` com resposta `baixa` reduz a altura no IFC e no CSV.

## Link para o cliente

- Vale 7, 30 ou 90 dias e pode ser revogado. Cada projeto tem até 20 links válidos.
- Só pode ser criado com os cômodos revisados e os pontos e vigas resolvidos, porque também é uma entrega.
- Mostra sempre a versão atual. Se ela tiver algo sem revisar, a página diz isso no alto.
- Não mostra endereço, observações, circuito e tensão, nem os dados da prancha.
- Link vencido, revogado ou inventado responde o mesmo 404.
- A visualização é grátis.

## Privacidade e LGPD

| Dado | Quanto tempo fica |
|---|---|
| Projeto | Até o usuário apagar. Sai do banco na hora, com os links |
| Conta | Até o usuário excluir. Sai na hora, com tudo dela |
| Conta grátis sem uso | 730 dias, configurável |
| Sessão, aparelho e link vencidos | Até a faxina diária |
| Cópia de segurança | Até 30 dias, por conta de quem opera |

O banco escreve zeros por cima do que é apagado. Os registros trazem só rota, status e tempo. Os dados do projeto podem ser baixados em qualquer plano, porque são do usuário.

A hospedagem recomendada é numa região no Brasil. O local e o contato aparecem na página de privacidade, e o servidor não sobe com https sem eles.
