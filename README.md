# ZBC002 / ZBCR002 - Saneamento de Usuários (validade, logon e endereço)

**Desenvolvedor:** RPIASSI - Rafael Piassi

Fonte: [ZBCR002.ABAP](ZBCR002.ABAP) — complementa a [ZBC001](https://github.com/RafaelPiassi/sap-zbc001-relacao-usuarios)
(que é só listagem). Aqui há **alteração de dados**, sempre via `BAPI_USER_CHANGE`.

---

## 1. Objetos a criar no SAP

| Objeto | Nome | Como criar |
|---|---|---|
| Programa | `ZBCR002` | SE38 → programa executável |
| Transação | `ZBC002` | SE93 → report transaction → `ZBCR002`, tela `1000` |

Texto sugerido da transação: `Saneamento de Usuários - Validade e Endereço`.

---

## 2. Os dois modos

A tela tem um seletor no topo; os blocos aparecem/somem conforme o modo.

### Modo 1 — Validade e último logon

**Lista** (marque as situações desejadas):

| Situação | Regra |
|---|---|
| Sem logon há mais de N dias | `hoje - USR02-TRDAT > N` (default 90 dias) |
| Nunca fez logon | `TRDAT` vazio — usa a data de criação como referência |
| Validade expirada | `GLTGB < hoje` (o "prazo já atingido") |
| Validade acima do limite | `GLTGB` vazio (ilimitado) ou `GLTGB > hoje + N` (default 365) |

**Ajuste da validade** — nova data = **data de execução + validade máxima** (365 = 1 ano):

- **Em massa**: marque `Ajustar validade em massa` na tela. Ajusta todos os
  listados como *acima do limite* e *ajustáveis*.
- **Individual**: no ALV, marque as linhas e use o botão **Ajustar validade**
  (usa hoje + limite) ou **Validade em data** (pede a data num popup).
- **Simulação** (`P_TESTE`) mostra o que seria feito sem gravar nada.
  **Atenção: por decisão de configuração ela vem DESMARCADA**, e o ajuste em
  massa e o bloqueio de inativos vêm marcados — ou seja, abrir a ZBC002 e
  executar já grava. Para testar, marque `Simulação` (vale a pena salvar uma
  variante `SIMULACAO` com ela marcada).

**Regras de proteção** (deliberadas, não são limitação técnica):

- Usuários **SAP\*, DDIC, TMSADM, SAPCPIC, EARLYWATCH, SOLMAN\*** nunca são
  alterados. A lista é um select-option na tela (`S_PROT`) — dá para incluir
  outros — **somada** à variável STVARV `ZBC002_WHITELIST` (ver abaixo).
- Por padrão só usuários de **diálogo** têm a validade ajustada. Limitar a
  validade de usuário de sistema/comunicação derruba interface e RFC — desmarque
  `Somente usuários de diálogo` só se souber o que está fazendo.
- Usuários **já expirados não são prorrogados** no ajuste em massa (isso
  reativaria o acesso). Para prorrogar um expirado, use o botão individual.
- Autorização: `S_USER_GRP` **ACTVT 03** para listar e **ACTVT 02** para alterar,
  verificado por grupo de usuário.

**Bloqueio de usuários de diálogo inativos** (bloco próprio na tela):

Alvo = usuário de **diálogo** + **sem logon há mais de N dias** + **fora da
whitelist**. Para cada um, conforme os checkboxes:

| Ação | O que faz |
|---|---|
| Bloquear o usuário | `BAPI_USER_LOCK` |
| Remover a licença | `BAPI_USER_CHANGE` com `UCLASS-LIC_TYPE` em branco (`USR06`) |
| Validade = último logon | `GLTGB` = `USR02-TRDAT`; quem **nunca** logou usa a data de criação (`ERDAT`); sem nenhuma das duas, a validade fica inalterada e isso é registrado na mensagem |
| Tipo de usuário = Referência | `BAPI_USER_CHANGE` com `LOGONDATA-USTYP` = `L` (*Referência — não é possível o logon*), o mesmo que a SU01 faz na aba **Dados logon** |

Respeita a `Simulação` e a lista de protegidos. Cortar a validade na data do
último logon deixa o usuário **expirado**, o que é o efeito desejado — mas note
que isso é diferente de "só bloquear": para reativar depois é preciso mexer na
validade também.

A troca do tipo para **Referência** (`USR02-USTYP = 'L'`) é a terceira trava, além
do bloqueio e da validade: o usuário de referência é genérico, não ligado a uma
pessoa, e **não permite logon** em hipótese nenhuma. Consequências a conhecer
antes de reativar alguém:

- Nas execuções seguintes o usuário **deixa de ser alvo** da regra (que só alcança
  diálogo) e passa a aparecer na lista de **isentos**, com o motivo
  "*Tipo de usuário Referência — a regra só bloqueia usuário de diálogo*".
- Para devolver o acesso é preciso desfazer as três coisas na SU01: voltar o tipo
  para **Diálogo**, prorrogar a validade e desbloquear (além de reatribuir a
  licença contratual, se aplicável).

### Whitelist: como isentar um usuário

Dois caminhos, que se **somam**:

1. **Na tela** — campo `S_PROT` (*Usuários protegidos*), no bloco de seleção de
   usuários. Já vem preenchido com SAP\*, DDIC, TMSADM, SAPCPIC, EARLYWATCH e
   SOLMAN\*; acrescente sem apagar essas linhas. Vale padrão (`INTF*`).
2. **Na STVARV** — variável **`ZBC002_WHITELIST`** (STVARV / SM30 da `TVARVC`),
   lida em tempo de execução.

Use a **STVARV** para a lista de verdade. O agendamento do job congela os valores
da tela, então um usuário incluído em `S_PROT` depois do agendamento só passa a
valer se o job for reagendado — já a STVARV é lida a cada execução e vale na hora,
inclusive para jobs já agendados.

Como cadastrar na STVARV:

- Transação **STVARV** (ou SM30 da view `V_TVARVC`)
- Nome: `ZBC002_WHITELIST`
- Tipo **S** (opção de seleção) com uma linha por usuário — sinal `I`, opção `EQ`
  (ou `CP` para padrão, ex.: `RFC_*`). Tipo **P** (parâmetro) também é aceito,
  para um valor único.
- Se o valor tiver `*` e a opção estiver em branco, o programa assume `CP`.

Se a variável não existir, o programa simplesmente usa só a lista da tela. No job,
a quantidade lida da STVARV é registrada no log da SM37.

**Duas tabelas de exceção**, ambas em ALV popup antes da lista principal (em
background não há popup — elas vão para o e-mail e o spool):

| Tabela | Quem entra | Quando aparece |
|---|---|---|
| **Isentos do bloqueio** | Quem a regra **nunca** alcança, mesmo estando ativo hoje: usuários da whitelist e todos os que **não são de diálogo** (sistema, comunicação, serviço, referência). São os que podem ficar mais de N dias sem logar sem penalidade. | Checkbox `Listar isentos do bloqueio` (vem marcado) |
| **Inativos NÃO bloqueados** | Quem se enquadrou no critério nesta execução mas não foi tocado: whitelist, sem autorização `S_USER_GRP`, erro da BAPI. O motivo vai linha a linha. | Sempre que o bloqueio roda e sobra alguém |

A diferença entre as duas: a primeira é a **regra** (quem está fora do alcance,
independente de estar inativo); a segunda é o **resultado desta execução**.

Na lista principal isso também aparece nas colunas `Whitelist`,
`Diálogo Inativo` e `Bloq.Agora`.

Atenção: usuários que ficam de fora pelos **filtros da tela** (usuário, tipo,
grupo) também escapam do bloqueio, mas não entram na lista de isentos — ali só
entra quem a regra dispensa. Se o job for agendado com filtros, quem está fora
deles simplesmente não é verificado.

**Jobs diários** — são dois, independentes:

| Job | Default | O que faz |
|---|---|---|
| Verificação | `ZBC002_VALIDADE_USUARIOS` | Refaz a verificação e, se configurado, o ajuste da validade. Nunca bloqueia (`P_BLOQIN` é forçado a vazio). |
| Bloqueio | `ZBC002_BLOQUEIO_INATIVOS` | Refaz a verificação e **bloqueia os inativos** (`P_BLOQIN` e `P_SEMLOG` forçados a `X`, ajuste em massa desligado). |

Se você agendar o job de bloqueio com `Simulação` marcada, ele roda em simulação
todo dia (só reporta) — o programa avisa isso na hora do agendamento.

**Renovação diária automática** (`P_RENOV`, marcado por padrão): o `JOB_CLOSE` já
cria o job com `PRDDAYS = 1` e o SAP gera o sucessor sozinho — mas essa corrente
se perde se o job for eliminado, se alguém tirar a periodicidade ou se a execução
terminar sem gerar sucessor. Por isso, **ao fim de cada execução em background**,
o programa confere se existe uma próxima execução agendada (`TBTCO`, status
planejado/liberado/pronto) e, se não existir, reagenda a si mesmo para o **dia
seguinte no mesmo horário**. A verificação impede duplicidade: se a corrente
está de pé, ele não cria nada. O que foi feito fica registrado no log da SM37.

Ressalva: isso mantém a corrente enquanto **houver execuções**. Se o job for
eliminado antes de rodar, não há o que se renovar — aí é reagendar pela tela.

Marque `Agendar job diário`, informe nome/data/hora e os e-mails.
O programa agenda a si mesmo (`JOB_OPEN` / `SUBMIT VIA JOB` / `JOB_CLOSE` com
`PRDDAYS = 1`) reaproveitando a seleção da tela. No job:

- `P_AGJOB` é forçado a vazio (senão o job se reagendaria todo dia);
- exportar/importar planilha é desligado (não existe estação de trabalho em
  background);
- o resultado vai para o **spool** (SM37) e, se houver e-mails informados, um
  resumo é enviado por e-mail (`CL_BCS`);
- se quiser que o job **corrija** e não só reporte, deixe `Ajustar validade em
  massa` marcado e `Simulação` desmarcado antes de agendar.

O agendamento é recusado se já existir um job ativo com o mesmo nome (evita
duplicar e mandar e-mail em dobro).

**Trava de horário** (vale para os dois jobs): se a data/hora informada já passou
(ex.: agendar 00:05 às 10:57), o `JOB_CLOSE` recusaria com `INVALID_STARTDATE`.
Nesse caso o programa agenda para **2 minutos à frente da hora atual** (virando o
dia se passar da meia-noite) e avisa na mensagem. Se os dois jobs forem
empurrados na mesma execução, o segundo ganha mais 2 minutos — senão os dois
rodariam no mesmo minuto disputando o lock dos mesmos usuários.

Atenção: a periodicidade diária passa a valer nesse novo horário — se quiser
mesmo 00:05 todo dia, agende num horário futuro ou ajuste depois na SM37.

**Ajuste individual sem os botões**: em ALV de tela cheia o SALV não aceita botão
próprio (`CX_SALV_METHOD_NOT_SUPPORTED`). O programa trata isso e abre o ALV sem
os botões; o ajuste individual continua disponível pelo **duplo clique** na
linha, que pergunta *Ajustar validade* (com a data sugerida, editável) ou
*Abrir SU01*.

### Modo 2 — Endereço incompleto

Lista os usuários com campos de endereço/comunicação em branco. Quais campos são
obrigatórios é configurável na tela (e-mail, nome/sobrenome, telefone,
departamento, função, rua/cidade). A coluna **Campos em Branco** mostra o que
falta em cada usuário.

**Exportar** (`P_EXP` + arquivo): gera `.xlsx` no layout de carga, já com os
valores atuais preenchidos — basta completar as células vazias.

**Importar** (`P_IMP` + arquivo): lê a planilha e grava por
`BAPI_USER_CHANGE` (estrutura `ADDRESS`). Só grava o que estiver **preenchido**
na planilha — célula vazia não apaga o que já existe. `Simulação da carga` vem
marcada por padrão.

Layout da planilha (a ordem das colunas é o que vale; a linha de cabeçalho é
detectada e ignorada):

| # | Coluna | Carregado? |
|---|---|---|
| 1 | Usuário | chave — não alterar |
| 2 | Nome | sim |
| 3 | Sobrenome | sim |
| 4 | E-mail | sim |
| 5 | Telefone | sim |
| 6 | Ramal | sim |
| 7 | Fax | sim |
| 8 | Departamento | sim |
| 9 | Função | sim |
| 10 | Prédio | sim |
| 11 | Andar | sim |
| 12 | Sala | sim |
| 13 | Celular | **não** — informativo |
| 14 | Campos em Branco | **não** — informativo |

Linhas de usuários que não estão na lista selecionada são **ignoradas** (não são
erro) e a quantidade aparece na mensagem final. Rua/cidade/CEP são exibidos, mas
**não** são mantidos pela carga: eles vêm do endereço da empresa (ADRC), que é
compartilhado — alterar por aqui mudaria o endereço de todo mundo que aponta
para ele.

---

## 3. Textos de seleção (SE38 → Ir para → Textos de seleção)

| Campo | Texto |
|---|---|
| `P_MVAL` | Modo: validade e último logon |
| `P_MEND` | Modo: endereço incompleto |
| `S_BNAME` | Usuário |
| `S_USTYP` | Tipo de usuário |
| `S_CLASS` | Grupo de usuário |
| `S_PROT` | Usuários protegidos (não alterar) |
| `P_DIAS` | Dias sem logon |
| `P_SEMLOG` | Listar sem logon no período |
| `P_NUNCA` | Considerar quem nunca logou |
| `P_EXPIR` | Listar validade expirada |
| `P_ACIMA` | Listar validade acima do limite |
| `P_MAXDIA` | Validade máxima (dias a partir de hoje) |
| `P_AJUST` | Ajustar validade em massa |
| `P_TESTE` | Simulação (não grava) |
| `P_SODIAL` | Somente usuários de diálogo |
| `P_BLOQIN` | Bloquear diálogo inativos |
| `P_BQLOCK` | Bloquear o usuário |
| `P_BQLIC` | Remover a licença |
| `P_BQVAL` | Validade = data do último logon |
| `P_BQTIP` | Tipo de usuário = Referência |
| `P_LISEN` | Listar isentos do bloqueio |
| `P_AGJOB` | Agendar job diário de verificação |
| `P_JNAME` | Nome do job de verificação |
| `P_JDATE` | Data do primeiro início |
| `P_JTIME` | Hora do início |
| `P_AGJB2` | Agendar job diário de bloqueio |
| `P_JNAM2` | Nome do job de bloqueio |
| `P_JDAT2` | Data do primeiro início |
| `P_JTIM2` | Hora do início |
| `P_RENOV` | Renovar agendamento a cada execução |
| `S_MAIL` | E-mail para o resultado |
| `P_SOINC` | Somente usuários incompletos |
| `P_CMAIL` | Exigir e-mail |
| `P_CNOME` | Exigir nome e sobrenome |
| `P_CTEL` | Exigir telefone |
| `P_CDEP` | Exigir departamento |
| `P_CFUN` | Exigir função |
| `P_CRUA` | Exigir rua e cidade |
| `P_EXP` | Exportar planilha |
| `P_IMP` | Importar planilha (carga) |
| `P_FILE` | Arquivo da planilha |
| `P_ITEST` | Simulação da carga |
| `P_VARI` | Variante de layout ALV |

Título do programa: `Saneamento de Usuários - Validade, Logon e Endereço`.

---

## 4. Pontos a conferir na ativação

Padrões já usados e aprovados nesse sistema foram reaproveitados: o agendamento
de job vem do `ZFIR048` e a geração/leitura de `.xlsx`
(`cl_salv_bs_tt_util` + `cl_fdt_xl_spreadsheet`) vem do `ZFIB002` (ZFI007).

Riscos conhecidos, todos tratados para não quebrar na ativação:

- Os campos da `BAPIADDR3` são preenchidos **por nome**
  (`ASSIGN COMPONENT`), então um nome diferente no release não gera erro de
  sintaxe — o campo é apenas ignorado. Vale conferir na SE11 se
  `BUILDING_P` / `FLOOR_P` / `ROOM_NO_P` existem na `BAPIADDR3`; se tiverem outro
  nome, ajuste as linhas `set_addr` no `f_end_gravar`.
- Prédio/andar/sala na leitura (`ADCP`) e a licença (`USR06-LIC_TYPE`) usam
  SELECT dinâmico com `TRY/CATCH`.
- A remoção da licença usa as estruturas `BAPIUCLASS` / `BAPIUCLASSX` do
  `BAPI_USER_CHANGE`. O **nome do campo** da licença dentro delas muda por
  release, então é descoberto em tempo de execução por RTTI (`f_lic_campo`):
  procura os nomes conhecidos (`LIC_TYPE`, `LICTYPE`, `UCLASS`, `USERTYP`…) e
  depois qualquer campo com `LIC` no nome que exista também na estrutura X.
  Se não encontrar nenhum, a mensagem da linha traz **a lista dos campos que
  existem** na estrutura — é por ali que se descobre o nome certo.
- A troca do tipo de usuário é gravada em `LOGONDATA-USTYP` / `LOGONDATAX-USTYP`
  pelo mesmo `f_bapi_set` (por nome, `ASSIGN COMPONENT`): se a `BAPILOGOND` do
  release não tiver o campo, a linha volta com a mensagem *"Campo USTYP não
  existe na interface da BAPI"* em vez de erro de sintaxe. **Confirmar no teste**
  que a `BAPI_USER_CHANGE` aceita a mudança de tipo `A → L` — se ela recusar, a
  mensagem da própria BAPI aparece na coluna de mensagem da linha.
- Os botões próprios do ALV (`add_function`) estão em `TRY/CATCH`: se o release
  não permitir, o ALV abre sem eles e o ajuste em massa pela tela continua
  funcionando.

---

## 5. Status

- [x] Fonte escrito
- [ ] Programa criado e ativado (SE38)
- [ ] Textos de seleção cadastrados
- [ ] Transação `ZBC002` criada (SE93)
- [ ] Teste em DEV/QAS: listagem, simulação, ajuste individual, ajuste em massa
- [ ] Teste do bloqueio de inativos: confirmar na SU01 que o usuário ficou
      bloqueado, sem licença, com validade na data do último logon e com
      `Tp.usuário = Referência`
- [ ] Teste do job diário (SM37) e do e-mail
- [ ] Teste da exportação/importação da planilha
