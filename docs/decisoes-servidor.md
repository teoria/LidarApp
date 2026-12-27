# Decisões do servidor

Escolhas feitas durante a construção, sem o usuário por perto. Cada uma diz o que foi pesado e como voltar atrás. O funcionamento está em [spec-servidor.md](spec-servidor.md).

## Para você rever primeiro

1. **Conta grátis parada por 730 dias é apagada.** O servidor não manda e-mail, então ninguém recebe aviso. O prazo está na página de privacidade e na de conta. Para desligar, use `RETENCAO_DIAS=0`.
2. **Não há confirmação de e-mail nem recuperação de senha.** Quem esquece a senha depende de `npm run admin -- senha`. Isso basta para um grupo pequeno e não basta para abrir ao público.
3. **O plano pago é um comando.** Falta escolher o meio de pagamento e o preço.
4. **Os registros não guardam endereço de rede.** É melhor para a privacidade, mas o Marco Civil da Internet (art. 15) pede que empresas guardem registros de acesso por seis meses, em sigilo. Confirme com um advogado antes de cobrar.
5. **O texto de privacidade é meu, não de um advogado.** Precisa de revisão, com o contato e o nome de quem responde pelos dados.
6. **O link do cliente aparece uma vez só.** Perdeu, cria outro.
7. **O site só mostra e exporta; não edita.**

## Servidor

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| Node.js 24, JavaScript com ES modules, zero dependências | TypeScript, Express, Fastify | O que o servidor precisa já vem no Node: http, SQLite, scrypt e testes. Sem dependência não há atualização de segurança de terceiros para seguir | As rotas são funções numa tabela; trocar por um framework muda só `app.js` |
| SQLite num arquivo, pelo `node:sqlite` | PostgreSQL | Um processo e poucos usuários. A cópia de segurança é um arquivo. O módulo ainda é marcado como experimental no Node 24, e só `banco.js` o usa | O SQL é simples e cabe no PostgreSQL. Trocar quando for preciso mais de um servidor |
| O projeto fica inteiro, em JSON, numa coluna | Tabelas de cômodos, paredes e vãos | O servidor sempre lê o projeto todo, e o formato já é versionado pelo app | Migrar lendo cada JSON |
| Páginas em HTML pronto, sem JavaScript | React, Vue | A planta é SVG e as ações são formulários. A política de segurança proíbe qualquer script | A API já existe para um site mais rico |
| Um arquivo de tabela de rotas com acesso obrigatório | Conferir em cada função | Rota sem declarar quem pode usar impede o servidor de subir | Não recomendo |
| Limites de tentativa na memória | Guardar no banco, Redis | Um processo só. Reiniciar zera as contagens | Trocar a classe `Limitador` |
| O desenho pronto fica na memória até o projeto mudar, com no máximo 20 desenhos novos por minuto por conta | Redesenhar a cada visita | O maior projeto leva 0,6 s para desenhar, e recarregar a página sem parar travaria o site para todos | `vistaPronta`, em `vista.js` |
| Exportação feita na hora, dentro do pedido | Fila de trabalhos | O projeto do tamanho máximo leva cerca de 2 segundos no Mac. Nesse tempo o servidor não atende outros | Levar para `worker_threads` se houver espera |

## Contas e segurança

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| E-mail e senha, com scrypt (N=2^15, r=8, p=3) | Entrar com Apple, link por e-mail | Os outros exigem conta em serviço, que eu não podia criar | Entrar com Apple pode vir ao lado. Os parâmetros ficam guardados com cada senha, então podem subir sem trocar as antigas |
| A conta se cria só no site | Criar também pelo app | Um caminho só para o aviso de privacidade. Conta criada dentro do app também obrigaria a excluir a conta por ele, pela regra da App Store | Acrescentar `POST /api/contas` e a exclusão |
| Token de aparelho aleatório, guardado como hash, 180 dias desde o último uso | JWT | O token pode ser desligado na hora, e o banco vazado não dá acesso | Mudar o prazo em `contas.js` |
| Cookie não abre a API, e token não abre o site | Aceitar os dois | Tira a API do alcance de falsificação de pedido | Não recomendo |
| Origem conferida e código por sessão nos formulários | Só `SameSite` | Duas barreiras independentes, por poucas linhas | Não recomendo |
| Cadastro com e-mail repetido responde uma frase genérica | Dizer que já existe | Não entrega de graça quem tem conta. Sem e-mail não dá para esconder por completo: quem testa ainda percebe a recusa | Resolve-se junto com a confirmação de e-mail |
| Trocar a senha desliga tudo | Manter os aparelhos | Quem troca a senha costuma desconfiar de alguém | Tirar uma linha em `contas.js` |

## Projetos

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| Campo desconhecido é descartado, e a resposta diz qual foi | Preservar, recusar o envio | O servidor só guarda o que conferiu e o que a página de privacidade descreve. O original continua no aparelho. Recusar travaria o app a cada campo novo | Acrescentar o campo em `formato.js`; o próximo envio o traz |
| Versão pelo hash do conteúdo (`ETag`) | Número de versão | Repetir o envio é sempre seguro, mesmo se a resposta se perdeu | O app só guarda e devolve o valor, então a troca não o afeta |
| Projeto apagado no site responde 412 ao envio seguinte | Recriar calado | Recriar desfaria a exclusão sem a pessoa saber | Tirar a condição em `projetos.js` |
| Chave do projeto é conta mais id | Só o id | O id vem do aparelho. Duas pessoas podem ter o mesmo projeto, por cópia, sem uma alcançar a outra | Não recomendo |
| Limites: 2 MB, 200 projetos por conta, 200 cômodos, 2.000 paredes | Sem limite | Protege o disco e o tempo de desenho. Uma casa de três cômodos ocupa 6 KB | Constantes em `formato.js` e `projetos.js` |
| Fotos ficam fora | Aceitar já | O app ainda não oferece incluí-las. Aceitar antes seria guardar dado sem uso | Nova rota, com limite próprio e exclusão junto do projeto |

## Exportação

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| Contas portadas do Swift para `modelo.js`, com os mesmos casos de teste | Rodar o Swift no servidor | Decisão já tomada: o servidor escreve os arquivos, e o Swift é a referência | Se os dois divergirem, vale o Swift |
| Viga pendente impede DXF, IFC, planta e link | Só deixar a viga de fora | O Swift novo faz assim: a pessoa pode não ter visto a viga | Tirar a linha de `vigas_pendentes` em `modelo.js` |
| Vazio entre dois cômodos entra como espessura medida | Marcar como deduzida | Igual ao Swift. Quando o encaixe usou o valor padrão, o app grava a espessura como deduzida na parede, e o servidor respeita. Projeto encaixado por versão antiga do app não tem essa marca e pode sair como medido | Trocar `'medido'` em `corpos` |
| Andar com cômodo fora da planta não exporta | Exportar só os posicionados, como a planta do Swift | Um arquivo pago sem um cômodo, sem aviso, é pior que um erro que diz qual falta | Filtrar os cômodos em `exportar.js` |
| No DXF, texto e linha deduzidos têm cor laranja própria | Só a camada | A regra do projeto é laranja e asterisco em todo lugar | Tirar o grupo 62 |
| No IFC, a porta com sentido informado leva `SINGLE_SWING_LEFT` ou `RIGHT` | Só a propriedade em texto | É como o IFC descreve a abertura. O Swift ainda não faz | Trocar por `NOTDEFINED` |
| SVG em escala 1:50, com duas folhas: planta e pontos | PDF | O navegador imprime SVG. A prancha em PDF já sai do app | Acrescentar um formato em `exportar.js` |
| O JSON do projeto é grátis | Cobrar também | São dados do usuário, e a LGPD garante que ele os leve | Não recomendo |

## Link para o cliente

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| Só sai depois da revisão | Liberar sempre | Regra do projeto: nenhuma entrega sem revisão | Tirar `exigirPronto` em `links.js` |
| Mostra a versão atual, com aviso se ela tiver algo sem revisar | Congelar a versão de quando foi criado | O cliente não fica com medida velha | Guardar o etag no link |
| Esconde endereço, observações, circuito, tensão e dados da prancha | Mostrar tudo | O link pode ser repassado a qualquer pessoa | Acrescentar em `vista.js` |
| 7, 30 ou 90 dias | Sem prazo | A regra do projeto pede validade | Lista `PRAZOS` em `links.js` |
| Criado só no site | Também pela API | "Link é função do site" já estava decidido | A função `criar` pode ganhar uma rota na API |

## Privacidade e hospedagem

| Decisão | Alternativas | Motivo | Como voltar atrás |
|---|---|---|---|
| Exclusão na hora, com zeros por cima no arquivo | Lixeira de 30 dias | "Exclusão de verdade" já estava decidido. As cópias de segurança são o único resto, e vencem em 30 dias | Acrescentar uma marca de apagado |
| Registro só com rota, status e tempo | Registro comum de acesso | Endereço de rede e caminho do link são dados pessoais ou segredo | Ver o item 4 no alto |
| Recomendo hospedar no Brasil, numa máquina pequena com disco cifrado | Região fora do país, serviço sem disco | Evita a transferência internacional de dados na LGPD. SQLite precisa de disco que não some | Qualquer lugar que rode o contêiner com um volume. O local vai em `LOCAL_DOS_DADOS` |
| O servidor não sobe com https sem contato e local dos dados | Só avisar | Ninguém põe no ar sem a informação que a página de privacidade promete | Tirar a conferência em `servidor.js` |

## Pendências

- Escolher hospedagem, domínio e meio de pagamento. Nada foi publicado e nenhuma conta foi criada.
- E-mail: confirmação do endereço, recuperação de senha e aviso antes da exclusão por falta de uso.
- Tela de envio no app, com a lista do que sobe.
- Fotos por escolha do usuário.
- Abrir o DXF e o IFC no AutoCAD, no Revit e no Archicad. Até aqui só `ezdxf` e `ifcopenshell` os abriram.
- Conferir `modelo.js` contra o Swift quando o desenho com espessura estiver fechado lá.
