*&---------------------------------------------------------------------*
*& Report  ZBCR002
*& Saneamento de Usuarios - Validade, Ultimo Logon e Endereco
*& Transacao: ZBC002
*& Desenvolvedor: RPIASSI - Rafael Piassi
*&---------------------------------------------------------------------*
*& Objetivo:
*&   Ferramenta de saneamento do cadastro de usuarios, em dois modos:
*&
*&   MODO 1 - VALIDADE / ULTIMO LOGON
*&     - Lista usuarios SEM LOGON ha mais de N dias (default 90)
*&     - Lista usuarios com a VALIDADE JA EXPIRADA (GLTGB < hoje)
*&     - Lista usuarios com validade ACIMA DO LIMITE (sem validade ou
*&       com validade maior que hoje + N dias, default 365 = 1 ano)
*&     - Ajusta a validade EM MASSA (checkbox na tela) ou
*&       INDIVIDUALMENTE (botao no ALV, linha a linha ou selecionadas)
*&     - BLOQUEIA o usuario de DIALOGO inativo: bloqueio propriamente
*&       dito, remocao da licenca contratual, validade cortada na data
*&       do ultimo logon e tipo de usuario trocado para REFERENCIA 'L'
*&       (com o qual nao e possivel efetuar logon)
*&     - Agenda um JOB DIARIO que refaz a verificacao e, se configurado,
*&       o ajuste, enviando o resultado por e-mail
*&
*&   MODO 2 - ENDERECO INCOMPLETO
*&     - Lista usuarios com dados de endereco/comunicacao em branco
*&       (e-mail, telefone, departamento, funcao, etc.)
*&     - EXPORTA a lista em planilha .xlsx no layout de carga
*&     - IMPORTA a planilha preenchida e grava os dados nos usuarios
*&
*& Toda gravacao e feita por BAPI (BAPI_USER_CHANGE) - nunca por UPDATE
*& direto na USR02/ADRP, para respeitar log de alteracao e validacoes.
*&
*& Tabelas SAP utilizadas:
*&   USR02 - Dados de logon (validade GLTGV/GLTGB, ultimo logon TRDAT)
*&   USR21 - Usuario -> numero de pessoa / numero de endereco
*&   ADRP / ADCP / ADRC / ADR2 / ADR3 / ADR6 - Enderecos e comunicacao
*&   TBTCO - Jobs (verificacao de agendamento duplicado)
*&
*& Regras de seguranca:
*&   - Verificacao de autorizacao S_USER_GRP: ACTVT 03 para exibir e
*&     ACTVT 02 para alterar (por grupo de usuario)
*&   - Usuarios protegidos (SAP*, DDIC, TMSADM, SAPCPIC, EARLYWATCH)
*&     nunca sao alterados - lista editavel na tela de selecao
*&   - Por default so usuarios de DIALOGO tem a validade ajustada, para
*&     nao derrubar usuarios de sistema/comunicacao (interfaces, RFC)
*&   - Usuarios JA EXPIRADOS nao sao prorrogados no ajuste em massa
*&     (isso reativaria o acesso); use o ajuste individual pelo ALV
*&---------------------------------------------------------------------*
REPORT zbcr002
  NO STANDARD PAGE HEADING
  LINE-SIZE 255.

TABLES usr02.

" Variavel STVARV (TVARVC) com a whitelist mantida pelo time de Basis:
" o que estiver nela e somado aos usuarios protegidos da tela. Como e
" lida em tempo de execucao, o job diario passa a respeitar alteracoes
" na lista sem precisar ser reagendado.
CONSTANTS c_stvarv TYPE tvarvc-name VALUE 'ZBC002_WHITELIST'.

" Tipo de usuario REFERENCIA (USR02-USTYP = 'L'): usuario generico, nao
" ligado a uma pessoa, com o qual NAO e possivel efetuar logon. E para
" onde o usuario de dialogo inativo e convertido no bloqueio.
CONSTANTS c_ustyp_ref TYPE usr02-ustyp VALUE 'L'.

"======================================================================
" Tipos locais
"======================================================================
TYPES:
  " --- Saida do modo VALIDADE ---
  BEGIN OF ty_val,
    bname      TYPE usr02-bname,      "Usuario
    name_text  TYPE adrp-name_text,   "Nome completo
    smtp_addr  TYPE adr6-smtp_addr,   "E-mail
    ustyp      TYPE usr02-ustyp,      "Tipo de usuario
    ustyp_txt  TYPE c LENGTH 22,      "Descricao do tipo
    class      TYPE usr02-class,      "Grupo de usuario
    bloqueado  TYPE c LENGTH 1,       "X = bloqueado
    trdat      TYPE usr02-trdat,      "Ultimo logon
    nunca      TYPE c LENGTH 1,       "X = nunca fez logon
    dias_sem   TYPE i,                "Dias sem logon
    gltgv      TYPE usr02-gltgv,      "Valido de
    gltgb      TYPE usr02-gltgb,      "Valido ate
    dias_venc  TYPE i,                "Dias ate vencer (negativo = vencido)
    lic_type   TYPE c LENGTH 4,       "Tipo de licenca contratual (USR06)
    sit_semlog TYPE c LENGTH 1,       "X = sem logon ha mais de N dias
    sit_expir  TYPE c LENGTH 1,       "X = validade expirada
    sit_acima  TYPE c LENGTH 1,       "X = validade acima do limite
    sit_inat   TYPE c LENGTH 1,       "X = dialogo inativo (alvo do bloqueio)
    protegido  TYPE c LENGTH 1,       "X = usuario na whitelist (S_PROT)
    situacao   TYPE c LENGTH 60,      "Situacao (texto)
    nova_val   TYPE usr02-gltgb,      "Nova validade proposta
    ajustavel  TYPE c LENGTH 1,       "X = pode ser ajustado
    ajustado   TYPE c LENGTH 1,       "X = ajustado nesta execucao
    acao_blq   TYPE c LENGTH 1,       "X = bloqueado nesta execucao
    status     TYPE c LENGTH 1,       "S/E/W do processamento
    msg        TYPE c LENGTH 200,     "Mensagem do processamento
    aname      TYPE usr02-aname,      "Criado por
    erdat      TYPE usr02-erdat,      "Criado em
  END OF ty_val,

  " --- Usada por duas listas de excecao ---
  "   gt_wl   : inativos que NAO foram bloqueados nesta execucao
  "   gt_isen : usuarios que a regra de bloqueio NUNCA alcanca
  BEGIN OF ty_wl,
    bname     TYPE usr02-bname,      "Usuario
    name_text TYPE adrp-name_text,   "Nome completo
    ustyp_txt TYPE c LENGTH 22,      "Tipo de usuario
    class     TYPE usr02-class,      "Grupo de usuario
    lic_type  TYPE c LENGTH 4,       "Tipo de licenca (mantida)
    trdat     TYPE usr02-trdat,      "Ultimo logon
    dias_sem  TYPE i,                "Dias sem logon
    gltgb     TYPE usr02-gltgb,      "Valido ate (inalterado)
    bloqueado TYPE c LENGTH 1,       "X = ja estava bloqueado
    motivo    TYPE c LENGTH 200,     "Por que nao foi bloqueado
  END OF ty_wl,

  " --- Saida do modo ENDERECO ---
  BEGIN OF ty_end,
    bname      TYPE usr02-bname,      "Usuario
    name_text  TYPE adrp-name_text,   "Nome completo
    ustyp_txt  TYPE c LENGTH 22,      "Tipo de usuario
    class      TYPE usr02-class,      "Grupo de usuario
    bloqueado  TYPE c LENGTH 1,       "X = bloqueado
    qtd_falta  TYPE i,                "Qtde de campos em branco
    faltantes  TYPE c LENGTH 120,     "Campos em branco
    " Campos mantidos pela carga
    name_first TYPE adrp-name_first,
    name_last  TYPE adrp-name_last,
    smtp_addr  TYPE adr6-smtp_addr,
    tel_number TYPE adr2-tel_number,
    tel_extens TYPE adr2-tel_extens,
    celular    TYPE adr2-tel_number,
    fax_number TYPE adr3-fax_number,
    department TYPE adcp-department,
    funcao     TYPE adcp-function,
    building   TYPE c LENGTH 20,
    floor      TYPE c LENGTH 10,
    roomnumber TYPE c LENGTH 10,
    " Endereco da empresa (informativo - nao mantido pela carga)
    street     TYPE adrc-street,
    house_num1 TYPE adrc-house_num1,
    city2      TYPE adrc-city2,
    city1      TYPE adrc-city1,
    post_code1 TYPE adrc-post_code1,
    region     TYPE adrc-region,
    country    TYPE adrc-country,
    " Resultado da carga
    status     TYPE c LENGTH 1,
    msg        TYPE c LENGTH 120,
    persnumber TYPE usr21-persnumber,
    addrnumber TYPE usr21-addrnumber,
  END OF ty_end,

  " --- Layout da planilha de carga (exportar / importar) ---
  BEGIN OF ty_carga,
    bname      TYPE c LENGTH 12,      "Usuario (chave - nao alterar)
    name_first TYPE c LENGTH 40,      "Nome
    name_last  TYPE c LENGTH 40,      "Sobrenome
    smtp_addr  TYPE c LENGTH 60,      "E-mail
    tel_number TYPE c LENGTH 30,      "Telefone
    tel_extens TYPE c LENGTH 10,      "Ramal
    fax_number TYPE c LENGTH 30,      "Fax
    department TYPE c LENGTH 40,      "Departamento
    funcao     TYPE c LENGTH 40,      "Funcao
    building   TYPE c LENGTH 20,      "Predio
    floor      TYPE c LENGTH 10,      "Andar
    roomnumber TYPE c LENGTH 10,      "Sala
    celular    TYPE c LENGTH 30,      "Celular (informativo)
    faltantes  TYPE c LENGTH 120,     "Campos em branco (informativo)
  END OF ty_carga,

  " --- Auxiliares ---
  BEGIN OF ty_usr02,
    bname TYPE usr02-bname,
    ustyp TYPE usr02-ustyp,
    class TYPE usr02-class,
    uflag TYPE usr02-uflag,
    trdat TYPE usr02-trdat,
    gltgv TYPE usr02-gltgv,
    gltgb TYPE usr02-gltgb,
    aname TYPE usr02-aname,
    erdat TYPE usr02-erdat,
  END OF ty_usr02,

  BEGIN OF ty_usr21,
    bname      TYPE usr21-bname,
    persnumber TYPE usr21-persnumber,
    addrnumber TYPE usr21-addrnumber,
  END OF ty_usr21,

  BEGIN OF ty_pers,
    persnumber TYPE usr21-persnumber,
  END OF ty_pers,

  BEGIN OF ty_addr,
    addrnumber TYPE usr21-addrnumber,
  END OF ty_addr,

  tt_usr02 TYPE TABLE OF ty_usr02.

"======================================================================
" Variaveis globais
"======================================================================
DATA:
  gt_val    TYPE TABLE OF ty_val,
  gt_wl     TYPE TABLE OF ty_wl,
  gt_isen   TYPE TABLE OF ty_wl,
  gt_end    TYPE TABLE OF ty_end,
  gt_usr21  TYPE TABLE OF ty_usr21,
  go_alv    TYPE REF TO cl_salv_table,
  gv_semaut TYPE i.               "Usuarios ocultos por falta de autorizacao

" Referencia para o SELECT-OPTIONS de e-mail
DATA gv_mail TYPE adr6-smtp_addr.

" Ultimo horario usado pela trava de agendamento (para nao colocar os
" dois jobs no mesmo minuto)
DATA: gv_ajdt TYPE sy-datum,
      gv_ajtm TYPE sy-uzeit.

" Campo da licenca na BAPIUCLASS e o flag correspondente na BAPIUCLASSX:
" os nomes mudam conforme o release e nem sempre sao iguais nas duas
" estruturas, entao sao descobertos em runtime (ver FORM f_lic_campo)
DATA: gv_licfld TYPE c LENGTH 30,     "campo em BAPIUCLASS
      gv_licfx  TYPE c LENGTH 30,     "flag em BAPIUCLASSX
      gv_liclst TYPE c LENGTH 200,    "diagnostico
      gv_licok  TYPE c LENGTH 1.

"======================================================================
" Macros (definidas fora dos FORMs, expandidas no ponto de uso)
"======================================================================
" Usuario protegido contra alteracao
DEFINE add_prot.
  s_prot-sign   = 'I'.
  s_prot-option = &2.
  s_prot-low    = &1.
  APPEND s_prot.
END-OF-DEFINITION.

" Campo obrigatorio em branco (modo endereco)
DEFINE falta.
  ADD 1 TO cs_end-qtd_falta.
  IF cs_end-faltantes IS INITIAL.
    cs_end-faltantes = &1.
  ELSE.
    CONCATENATE cs_end-faltantes &1 INTO cs_end-faltantes
                SEPARATED BY ', '.
  ENDIF.
END-OF-DEFINITION.

" Campo da planilha -> estrutura de endereco da BAPI
DEFINE set_addr.
  IF &2 IS NOT INITIAL.
    PERFORM f_bapi_set USING &1 &2 CHANGING ls_addr ls_addrx lv_erro.
    IF lv_erro IS INITIAL.
      lv_algum = 'X'.
    ENDIF.
  ENDIF.
END-OF-DEFINITION.

"======================================================================
" Tratamento de eventos do ALV
"   - duplo clique              -> SU01 do usuario
"   - botao "Ajustar validade"  -> ajuste individual das linhas marcadas
"   - botao "Validade em data"  -> ajuste com data informada em popup
"======================================================================
CLASS lcl_handler DEFINITION.
  PUBLIC SECTION.
    CLASS-METHODS on_double_click
      FOR EVENT double_click OF cl_salv_events_table
      IMPORTING row column.
    CLASS-METHODS on_function
      FOR EVENT added_function OF cl_salv_events
      IMPORTING e_salv_function.
ENDCLASS.

"======================================================================
" Tela de selecao
"======================================================================
SELECTION-SCREEN BEGIN OF BLOCK b_mod WITH FRAME TITLE tit_mod.
  PARAMETERS p_mval RADIOBUTTON GROUP gm DEFAULT 'X' USER-COMMAND ucmod.
  PARAMETERS p_mend RADIOBUTTON GROUP gm.
SELECTION-SCREEN END OF BLOCK b_mod.

SELECTION-SCREEN BEGIN OF BLOCK b_usr WITH FRAME TITLE tit_usr.
  SELECT-OPTIONS s_bname FOR usr02-bname.
  SELECT-OPTIONS s_ustyp FOR usr02-ustyp.
  SELECT-OPTIONS s_class FOR usr02-class.
  SELECT-OPTIONS s_prot  FOR usr02-bname NO INTERVALS.
  SELECTION-SCREEN COMMENT /1(70) txt_stv.
SELECTION-SCREEN END OF BLOCK b_usr.

SELECTION-SCREEN BEGIN OF BLOCK b_val WITH FRAME TITLE tit_val.
  PARAMETERS p_dias   TYPE i DEFAULT 90 MODIF ID val.
  PARAMETERS p_semlog AS CHECKBOX DEFAULT 'X' MODIF ID val.
  PARAMETERS p_nunca  AS CHECKBOX DEFAULT 'X' MODIF ID val.
  PARAMETERS p_expir  AS CHECKBOX DEFAULT 'X' MODIF ID val.
  PARAMETERS p_acima  AS CHECKBOX DEFAULT 'X' MODIF ID val.
SELECTION-SCREEN END OF BLOCK b_val.

SELECTION-SCREEN BEGIN OF BLOCK b_aju WITH FRAME TITLE tit_aju.
  PARAMETERS p_maxdia TYPE i DEFAULT 365 MODIF ID val.
  PARAMETERS p_ajust  AS CHECKBOX DEFAULT 'X' MODIF ID val.
  PARAMETERS p_teste  AS CHECKBOX MODIF ID val.
  PARAMETERS p_sodial AS CHECKBOX DEFAULT 'X' MODIF ID val.
SELECTION-SCREEN END OF BLOCK b_aju.

SELECTION-SCREEN BEGIN OF BLOCK b_blq WITH FRAME TITLE tit_blq.
  PARAMETERS p_bloqin AS CHECKBOX DEFAULT 'X' MODIF ID val.
  PARAMETERS p_bqlock AS CHECKBOX DEFAULT 'X' MODIF ID val.
  PARAMETERS p_bqlic  AS CHECKBOX DEFAULT 'X' MODIF ID val.
  PARAMETERS p_bqval  AS CHECKBOX DEFAULT 'X' MODIF ID val.
  PARAMETERS p_bqtip  AS CHECKBOX DEFAULT 'X' MODIF ID val.
  PARAMETERS p_lisen  AS CHECKBOX MODIF ID val.
SELECTION-SCREEN END OF BLOCK b_blq.

SELECTION-SCREEN BEGIN OF BLOCK b_job WITH FRAME TITLE tit_job.
  PARAMETERS p_agjob AS CHECKBOX DEFAULT 'X' MODIF ID val.
  PARAMETERS p_jname TYPE tbtcjob-jobname DEFAULT 'ZBC002_VALIDADE_USUARIOS' MODIF ID val.
  PARAMETERS p_jdate TYPE tbtcstrt-sdlstrtdt DEFAULT sy-datum MODIF ID val.
  PARAMETERS p_jtime TYPE tbtcstrt-sdlstrttm DEFAULT '000500' MODIF ID val.
  SELECTION-SCREEN SKIP 1.
  PARAMETERS p_agjb2 AS CHECKBOX DEFAULT 'X' MODIF ID val.
  PARAMETERS p_jnam2 TYPE tbtcjob-jobname DEFAULT 'ZBC002_BLOQUEIO_INATIVOS' MODIF ID val.
  PARAMETERS p_jdat2 TYPE tbtcstrt-sdlstrtdt DEFAULT sy-datum MODIF ID val.
  PARAMETERS p_jtim2 TYPE tbtcstrt-sdlstrttm DEFAULT '001500' MODIF ID val.
  SELECTION-SCREEN SKIP 1.
  PARAMETERS p_renov AS CHECKBOX DEFAULT 'X' MODIF ID val.
  SELECT-OPTIONS s_mail FOR gv_mail NO INTERVALS MODIF ID val.
SELECTION-SCREEN END OF BLOCK b_job.

SELECTION-SCREEN BEGIN OF BLOCK b_end WITH FRAME TITLE tit_end.
  PARAMETERS p_soinc AS CHECKBOX DEFAULT 'X' MODIF ID end.
  " Campos considerados obrigatorios na analise
  PARAMETERS p_cmail AS CHECKBOX DEFAULT 'X' MODIF ID end.
  PARAMETERS p_cnome AS CHECKBOX DEFAULT 'X' MODIF ID end.
  PARAMETERS p_ctel  AS CHECKBOX DEFAULT 'X' MODIF ID end.
  PARAMETERS p_cdep  AS CHECKBOX DEFAULT 'X' MODIF ID end.
  PARAMETERS p_cfun  AS CHECKBOX MODIF ID end.
  PARAMETERS p_crua  AS CHECKBOX MODIF ID end.
SELECTION-SCREEN END OF BLOCK b_end.

SELECTION-SCREEN BEGIN OF BLOCK b_car WITH FRAME TITLE tit_car.
  PARAMETERS p_exp   AS CHECKBOX MODIF ID end.
  PARAMETERS p_imp   AS CHECKBOX MODIF ID end.
  PARAMETERS p_file  TYPE rlgrap-filename MODIF ID end.
  PARAMETERS p_itest AS CHECKBOX DEFAULT 'X' MODIF ID end.
SELECTION-SCREEN END OF BLOCK b_car.

SELECTION-SCREEN BEGIN OF BLOCK b_opt WITH FRAME TITLE tit_opt.
  PARAMETERS p_vari TYPE disvariant-variant.
SELECTION-SCREEN END OF BLOCK b_opt.

"======================================================================
" Inicializacao
"======================================================================
INITIALIZATION.
  tit_mod = 'Modo de Operacao'.
  tit_usr = 'Selecao de Usuarios'.
  tit_val = 'Validade e Ultimo Logon'.
  tit_aju = 'Ajuste da Validade'.
  tit_blq = 'Bloqueio de Usuarios de Dialogo Inativos'.
  tit_job = 'Agendamento dos Jobs Diarios'.
  tit_end = 'Analise de Endereco'.
  tit_car = 'Carga por Planilha'.
  tit_opt = 'Opcoes de Exibicao'.

  CONCATENATE '(+ usuarios da STVARV' c_stvarv ')'
         INTO txt_stv SEPARATED BY space.

  " Usuarios protegidos: nunca sao alterados por este programa
  PERFORM f_protegidos_default.

"======================================================================
" Blocos visiveis conforme o modo escolhido
"======================================================================
AT SELECTION-SCREEN OUTPUT.
  LOOP AT SCREEN.
    IF screen-group1 = 'VAL' AND p_mval IS INITIAL.
      screen-active = '0'.
      MODIFY SCREEN.
    ENDIF.
    IF screen-group1 = 'END' AND p_mend IS INITIAL.
      screen-active = '0'.
      MODIFY SCREEN.
    ENDIF.
  ENDLOOP.

"======================================================================
" Value help (F4)
"======================================================================
AT SELECTION-SCREEN ON VALUE-REQUEST FOR p_vari.
  PERFORM f_f4_variante.

AT SELECTION-SCREEN ON VALUE-REQUEST FOR p_file.
  PERFORM f_f4_arquivo.

"======================================================================
" Consistencias da tela
"======================================================================
AT SELECTION-SCREEN.
  IF p_mval = 'X'.
    IF p_dias < 0.
      MESSAGE 'Informe um numero de dias sem logon maior ou igual a zero.'
              TYPE 'E'.
    ENDIF.
    IF p_maxdia <= 0.
      MESSAGE 'A validade maxima (dias) deve ser maior que zero.' TYPE 'E'.
    ENDIF.
    IF p_semlog IS INITIAL AND p_expir IS INITIAL AND p_acima IS INITIAL.
      MESSAGE 'Marque pelo menos uma situacao a ser listada.' TYPE 'E'.
    ENDIF.
    IF p_agjob = 'X' AND p_jname IS INITIAL.
      MESSAGE 'Informe o nome do job de verificacao.' TYPE 'E'.
    ENDIF.
    IF p_agjb2 = 'X' AND p_jnam2 IS INITIAL.
      MESSAGE 'Informe o nome do job de bloqueio.' TYPE 'E'.
    ENDIF.
    IF p_agjob = 'X' AND p_agjb2 = 'X' AND p_jname = p_jnam2.
      MESSAGE 'Os dois jobs nao podem ter o mesmo nome.' TYPE 'E'.
    ENDIF.
    IF ( p_bloqin = 'X' OR p_agjb2 = 'X' ) AND p_semlog IS INITIAL.
      MESSAGE 'Para bloquear inativos marque "Listar sem logon no periodo".'
              TYPE 'E'.
    ENDIF.
    IF p_bloqin = 'X'
   AND p_bqlock IS INITIAL AND p_bqlic IS INITIAL AND p_bqval IS INITIAL
   AND p_bqtip  IS INITIAL.
      MESSAGE 'Marque o que fazer com os inativos (bloquear/licenca/validade/tipo).'
              TYPE 'E'.
    ENDIF.
  ELSE.
    IF p_exp = 'X' AND p_imp = 'X'.
      MESSAGE 'Escolha exportar OU importar, nao os dois ao mesmo tempo.'
              TYPE 'E'.
    ENDIF.
    IF ( p_exp = 'X' OR p_imp = 'X' ) AND p_file IS INITIAL.
      MESSAGE 'Informe o arquivo da planilha.' TYPE 'E'.
    ENDIF.
    IF ( p_exp = 'X' OR p_imp = 'X' ) AND sy-batch = 'X'.
      MESSAGE 'Exportar/importar planilha so funciona em modo dialogo.'
              TYPE 'E'.
    ENDIF.
  ENDIF.

"======================================================================
" Processamento principal
"======================================================================
START-OF-SELECTION.

  " A whitelist da STVARV e somada a da tela (vale tambem no job)
  PERFORM f_whitelist_stvarv.

  IF p_mval = 'X'.
    PERFORM f_val_selecionar.
    PERFORM f_val_complementar.

    IF gt_val IS INITIAL.
      PERFORM f_msg_vazio.
      PERFORM f_jobs_agendar.         "agendamento independe de haver dados
      PERFORM f_job_renovar.          "mantem a execucao diaria de pe
      IF p_lisen = 'X'.
        PERFORM f_wl_alv USING 'I'.
      ENDIF.
      STOP.
    ENDIF.

    IF p_ajust = 'X'.
      PERFORM f_val_ajuste_massa.
    ENDIF.

    IF p_bloqin = 'X'.
      PERFORM f_val_bloq_inativos.
    ENDIF.

    PERFORM f_jobs_agendar.
    PERFORM f_job_renovar.            "mantem a execucao diaria de pe
    PERFORM f_val_email.
    PERFORM f_msg_semaut.
    IF p_lisen = 'X'.
      PERFORM f_wl_alv USING 'I'.   "popup dos isentos do bloqueio
    ENDIF.
    PERFORM f_wl_alv USING 'W'.     "popup dos inativos nao bloqueados
    PERFORM f_val_alv.

  ELSE.
    PERFORM f_end_selecionar.

    IF p_imp = 'X'.
      PERFORM f_end_importar.
    ENDIF.

    IF gt_end IS INITIAL.
      PERFORM f_msg_vazio.
      STOP.
    ENDIF.

    IF p_exp = 'X'.
      PERFORM f_end_exportar.
    ENDIF.

    IF p_imp IS INITIAL AND p_exp IS INITIAL.
      PERFORM f_msg_semaut.
    ENDIF.
    PERFORM f_end_alv.
  ENDIF.

"======================================================================
" Implementacao do tratamento de eventos do ALV
"======================================================================
CLASS lcl_handler IMPLEMENTATION.

  METHOD on_double_click.
    DATA: ls_val  TYPE ty_val,
          ls_end  TYPE ty_end,
          lv_usr  TYPE usr02-bname,
          lv_opc  TYPE c LENGTH 1,
          lv_data TYPE usr02-gltgb,
          lv_ok   TYPE c LENGTH 1.

    IF p_mval = 'X'.
      READ TABLE gt_val INTO ls_val INDEX row.
      IF sy-subrc = 0.
        lv_usr = ls_val-bname.
      ENDIF.
    ELSE.
      READ TABLE gt_end INTO ls_end INDEX row.
      IF sy-subrc = 0.
        lv_usr = ls_end-bname.
      ENDIF.
    ENDIF.

    IF lv_usr IS INITIAL.
      RETURN.
    ENDIF.

    " No modo endereco o duplo clique so abre a SU01
    IF p_mend = 'X'.
      SET PARAMETER ID 'XUS' FIELD lv_usr.
      CALL TRANSACTION 'SU01'.                          "#EC CI_CALLTA
      RETURN.
    ENDIF.

    " No modo validade o duplo clique pergunta o que fazer: e por aqui
    " que se faz o ajuste INDIVIDUAL quando o ALV de tela cheia nao
    " aceita botao proprio
    PERFORM f_popup_acao USING lv_usr CHANGING lv_opc.

    CASE lv_opc.
      WHEN '1'.
        PERFORM f_popup_data CHANGING lv_data lv_ok.
        IF lv_ok = 'X'.
          PERFORM f_val_ajustar_lin USING row lv_data.
        ENDIF.
      WHEN '2'.
        SET PARAMETER ID 'XUS' FIELD lv_usr.
        CALL TRANSACTION 'SU01'.                        "#EC CI_CALLTA
      WHEN OTHERS.
        RETURN.
    ENDCASE.
  ENDMETHOD.

  METHOD on_function.
    DATA: lv_data TYPE usr02-gltgb,
          lv_ok   TYPE c LENGTH 1.

    CASE e_salv_function.

      WHEN 'AJUSTAR'.
        " Nova validade = data de execucao + validade maxima
        lv_data = sy-datum + p_maxdia.
        PERFORM f_val_ajustar_sel USING lv_data.

      WHEN 'AJUSTDT'.
        " Nova validade informada pelo usuario
        PERFORM f_popup_data CHANGING lv_data lv_ok.
        IF lv_ok = 'X'.
          PERFORM f_val_ajustar_sel USING lv_data.
        ENDIF.

      WHEN OTHERS.
        RETURN.
    ENDCASE.
  ENDMETHOD.

ENDCLASS.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_protegidos_default
*& Preenche a lista de usuarios que nunca podem ser alterados
*&--------------------------------------------------------------------*
FORM f_protegidos_default.

  add_prot 'SAP*'       'EQ'.
  add_prot 'DDIC'       'EQ'.
  add_prot 'TMSADM'     'EQ'.
  add_prot 'SAPCPIC'    'EQ'.
  add_prot 'EARLYWATCH' 'EQ'.
  add_prot 'SOLMAN*'    'CP'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_whitelist_stvarv
*& Soma a whitelist mantida na STVARV (TVARVC) aos usuarios protegidos
*& informados na tela.
*&
*& A variavel pode ser do tipo S (opcao de selecao, com sinal/opcao) ou
*& P (parametro, valor unico). Valor com '*' e tratado como padrao (CP).
*& Como a leitura e feita aqui, em tempo de execucao, alterar a lista na
*& STVARV vale imediatamente para os jobs ja agendados.
*&--------------------------------------------------------------------*
FORM f_whitelist_stvarv.

  DATA: lt_var TYPE TABLE OF tvarvc,
        ls_var TYPE tvarvc,
        lv_qtd TYPE i,
        lv_num TYPE c LENGTH 12,
        lv_txt TYPE c LENGTH 120.

  SELECT * FROM tvarvc
    INTO TABLE lt_var
    WHERE name = c_stvarv.

  IF sy-subrc <> 0.
    RETURN.
  ENDIF.

  LOOP AT lt_var INTO ls_var.

    IF ls_var-low IS INITIAL.
      CONTINUE.
    ENDIF.

    CLEAR s_prot.
    s_prot-low  = ls_var-low.
    s_prot-high = ls_var-high.

    s_prot-sign = ls_var-sign.
    IF s_prot-sign IS INITIAL.
      s_prot-sign = 'I'.
    ENDIF.

    s_prot-option = ls_var-opti.
    IF s_prot-option IS INITIAL.
      IF s_prot-low CA '*'.
        s_prot-option = 'CP'.       "valor com curinga = padrao
      ELSE.
        s_prot-option = 'EQ'.
      ENDIF.
    ENDIF.

    APPEND s_prot.
    ADD 1 TO lv_qtd.

  ENDLOOP.

  " No job a informacao fica registrada no log (SM37)
  IF lv_qtd > 0 AND sy-batch = 'X'.
    WRITE lv_qtd TO lv_num LEFT-JUSTIFIED.
    CONCATENATE lv_num 'usuario(s) da STVARV' c_stvarv
                'somado(s) a whitelist.'
           INTO lv_txt SEPARATED BY space.
    MESSAGE lv_txt TYPE 'S'.
  ENDIF.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_f4_variante  - F4 da variante de layout do ALV
*&--------------------------------------------------------------------*
FORM f_f4_variante.

  DATA ls_vari TYPE disvariant.

  ls_vari-report = sy-repid.
  CALL FUNCTION 'REUSE_ALV_VARIANT_F4'
    EXPORTING
      is_variant = ls_vari
      i_save     = 'A'
    IMPORTING
      es_variant = ls_vari
    EXCEPTIONS
      not_found  = 1
      OTHERS     = 2.
  IF sy-subrc = 0.
    p_vari = ls_vari-variant.
  ENDIF.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_f4_arquivo  - F4 do arquivo da planilha (.xlsx)
*&--------------------------------------------------------------------*
FORM f_f4_arquivo.

  DATA: lt_file TYPE filetable,
        ls_file TYPE file_table,
        lv_rc   TYPE i,
        lv_path TYPE string,
        lv_nome TYPE string,
        lv_acao TYPE i.

  IF p_exp = 'X'.
    " Exportacao: pergunta onde gravar
    lv_nome = 'CargaEnderecoUsuarios.xlsx'.
    cl_gui_frontend_services=>file_save_dialog(
      EXPORTING
        default_file_name = lv_nome
        default_extension = 'xlsx'
        file_filter       = 'Planilha (*.xlsx)|*.xlsx|'
      CHANGING
        filename          = lv_nome
        path              = lv_path
        fullpath          = lv_path
        user_action       = lv_acao
      EXCEPTIONS
        OTHERS            = 1 ).
    IF sy-subrc = 0 AND lv_acao = 0.
      p_file = lv_path.
    ENDIF.
  ELSE.
    " Importacao: pergunta qual arquivo ler
    cl_gui_frontend_services=>file_open_dialog(
      EXPORTING
        file_filter = 'Planilha (*.xlsx)|*.xlsx|Todos (*.*)|*.*|'
      CHANGING
        file_table  = lt_file
        rc          = lv_rc
      EXCEPTIONS
        OTHERS      = 1 ).
    IF sy-subrc = 0.
      READ TABLE lt_file INTO ls_file INDEX 1.
      IF sy-subrc = 0.
        p_file = ls_file-filename.
      ENDIF.
    ENDIF.
  ENDIF.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_msg_vazio
*&--------------------------------------------------------------------*
FORM f_msg_vazio.

  MESSAGE 'Nenhum usuario encontrado para os filtros informados.' TYPE 'S'
          DISPLAY LIKE 'W'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_msg_semaut
*& Avisa quantos usuarios ficaram de fora por falta de autorizacao
*&--------------------------------------------------------------------*
FORM f_msg_semaut.

  DATA: lv_txt TYPE c LENGTH 120,
        lv_num TYPE c LENGTH 12.

  IF gv_semaut = 0.
    RETURN.
  ENDIF.

  WRITE gv_semaut TO lv_num LEFT-JUSTIFIED.
  CONCATENATE lv_num
              'usuario(s) ocultado(s) por falta de autorizacao (S_USER_GRP).'
         INTO lv_txt SEPARATED BY space.
  MESSAGE lv_txt TYPE 'S' DISPLAY LIKE 'W'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_ler_usuarios
*& Le a USR02 conforme a selecao e aplica a autorizacao S_USER_GRP 03.
*&--------------------------------------------------------------------*
FORM f_ler_usuarios CHANGING ct_usr02 TYPE tt_usr02.

  TYPES: BEGIN OF ty_auth,
           class TYPE usr02-class,
           ok    TYPE c LENGTH 1,
         END OF ty_auth.

  DATA: lt_auth  TYPE HASHED TABLE OF ty_auth WITH UNIQUE KEY class,
        ls_auth  TYPE ty_auth,
        lt_ok    TYPE tt_usr02,
        ls_usr   TYPE ty_usr02,
        lv_class TYPE usr02-class.

  CLEAR ct_usr02.

  SELECT bname ustyp class uflag trdat gltgv gltgb aname erdat
    FROM usr02
    INTO TABLE ct_usr02
    WHERE bname IN s_bname
      AND ustyp IN s_ustyp
      AND class IN s_class.

  IF sy-subrc <> 0.
    RETURN.
  ENDIF.

  LOOP AT ct_usr02 INTO ls_usr.

    lv_class = ls_usr-class.
    READ TABLE lt_auth INTO ls_auth WITH TABLE KEY class = lv_class.
    IF sy-subrc <> 0.
      CLEAR ls_auth.
      ls_auth-class = lv_class.
      AUTHORITY-CHECK OBJECT 'S_USER_GRP'
        ID 'CLASS' FIELD lv_class
        ID 'ACTVT' FIELD '03'.
      IF sy-subrc = 0.
        ls_auth-ok = 'X'.
      ENDIF.
      INSERT ls_auth INTO TABLE lt_auth.
    ENDIF.

    IF ls_auth-ok IS INITIAL.
      ADD 1 TO gv_semaut.
    ELSE.
      APPEND ls_usr TO lt_ok.
    ENDIF.

  ENDLOOP.

  ct_usr02 = lt_ok.
  SORT ct_usr02 BY bname.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_desc_ustyp  - texto do tipo de usuario
*&--------------------------------------------------------------------*
FORM f_desc_ustyp USING iv_ustyp TYPE usr02-ustyp
               CHANGING cv_texto TYPE any.

  CASE iv_ustyp.
    WHEN 'A'.     cv_texto = 'Dialogo'.
    WHEN 'B'.     cv_texto = 'Sistema'.
    WHEN 'C'.     cv_texto = 'Comunicacao (CPIC)'.
    WHEN 'S'.     cv_texto = 'Servico'.
    WHEN 'L'.     cv_texto = 'Referencia'.
    WHEN space.   cv_texto = 'Dialogo'.
    WHEN OTHERS.  cv_texto = 'Nao classificado'.
  ENDCASE.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_val_selecionar
*& Monta a lista do modo VALIDADE: calcula dias sem logon, situacao de
*& validade e a nova validade proposta.
*&--------------------------------------------------------------------*
FORM f_val_selecionar.

  DATA: lt_usr02 TYPE tt_usr02,
        ls_usr02 TYPE ty_usr02,
        ls_val   TYPE ty_val,
        ls_isen  TYPE ty_wl,
        lv_flag  TYPE i,
        lv_lim   TYPE usr02-gltgb.

  PERFORM f_ler_usuarios CHANGING lt_usr02.

  " Data limite: validade nao pode passar disso
  lv_lim = sy-datum + p_maxdia.

  LOOP AT lt_usr02 INTO ls_usr02.

    CLEAR ls_val.
    ls_val-bname = ls_usr02-bname.
    ls_val-ustyp = ls_usr02-ustyp.
    ls_val-class = ls_usr02-class.
    ls_val-trdat = ls_usr02-trdat.
    ls_val-gltgv = ls_usr02-gltgv.
    ls_val-gltgb = ls_usr02-gltgb.
    ls_val-aname = ls_usr02-aname.
    ls_val-erdat = ls_usr02-erdat.

    PERFORM f_desc_ustyp USING ls_usr02-ustyp
                      CHANGING ls_val-ustyp_txt.

    lv_flag = ls_usr02-uflag.
    IF lv_flag >= 32.
      ls_val-bloqueado = 'X'.
    ENDIF.

    "--- Dias sem logon -----------------------------------------------
    IF ls_usr02-trdat IS INITIAL.
      ls_val-nunca = 'X'.
      IF ls_usr02-erdat IS NOT INITIAL.
        ls_val-dias_sem = sy-datum - ls_usr02-erdat.
      ENDIF.
    ELSE.
      ls_val-dias_sem = sy-datum - ls_usr02-trdat.
    ENDIF.

    IF ls_val-dias_sem > p_dias.
      IF ls_val-nunca IS INITIAL OR p_nunca = 'X'.
        ls_val-sit_semlog = 'X'.
      ENDIF.
    ENDIF.

    "--- Validade -----------------------------------------------------
    IF ls_usr02-gltgb IS NOT INITIAL.
      ls_val-dias_venc = ls_usr02-gltgb - sy-datum.
      IF ls_usr02-gltgb < sy-datum.
        ls_val-sit_expir = 'X'.
      ELSEIF ls_usr02-gltgb > lv_lim.
        ls_val-sit_acima = 'X'.
      ENDIF.
    ELSE.
      " Sem data de validade = validade ilimitada = acima do limite
      ls_val-sit_acima = 'X'.
    ENDIF.

    "--- Nova validade proposta ---------------------------------------
    IF ls_val-sit_acima = 'X'.
      ls_val-nova_val = lv_lim.
      PERFORM f_val_ajustavel USING ls_val-bname ls_usr02-ustyp
                           CHANGING ls_val-ajustavel.
    ENDIF.

    "--- Dialogo inativo: alvo do bloqueio -----------------------------
    IF ls_val-bname IN s_prot.
      ls_val-protegido = 'X'.
    ENDIF.

    IF ls_val-sit_semlog = 'X'
   AND ( ls_usr02-ustyp = 'A' OR ls_usr02-ustyp = space ).
      ls_val-sit_inat = 'X'.
    ENDIF.

    "--- Isentos: a regra de bloqueio nunca alcanca estes usuarios ----
    " (independe de estarem inativos hoje - sao os que podem ficar sem
    "  logar por qualquer tempo sem sofrer bloqueio automatico)
    CLEAR ls_isen.
    IF ls_val-protegido = 'X'.
      ls_isen-motivo = 'Whitelist: usuario protegido na tela de selecao'.
    ELSEIF ls_usr02-ustyp <> 'A' AND ls_usr02-ustyp <> space.
      CONCATENATE 'Tipo de usuario' ls_val-ustyp_txt
                  '- a regra so bloqueia usuario de dialogo'
             INTO ls_isen-motivo SEPARATED BY space.
    ENDIF.

    IF ls_isen-motivo IS NOT INITIAL.
      ls_isen-bname     = ls_val-bname.
      ls_isen-ustyp_txt = ls_val-ustyp_txt.
      ls_isen-class     = ls_val-class.
      ls_isen-trdat     = ls_val-trdat.
      ls_isen-dias_sem  = ls_val-dias_sem.
      ls_isen-gltgb     = ls_val-gltgb.
      ls_isen-bloqueado = ls_val-bloqueado.
      APPEND ls_isen TO gt_isen.
    ENDIF.

    "--- Texto da situacao --------------------------------------------
    IF ls_val-sit_semlog = 'X'.
      IF ls_val-nunca = 'X'.
        ls_val-situacao = 'Nunca fez logon'.
      ELSE.
        ls_val-situacao = 'Sem logon no periodo'.
      ENDIF.
    ENDIF.
    IF ls_val-sit_expir = 'X'.
      IF ls_val-situacao IS INITIAL.
        ls_val-situacao = 'Validade expirada'.
      ELSE.
        CONCATENATE ls_val-situacao '+ validade expirada'
               INTO ls_val-situacao SEPARATED BY space.
      ENDIF.
    ENDIF.
    IF ls_val-sit_acima = 'X'.
      IF ls_val-situacao IS INITIAL.
        IF ls_usr02-gltgb IS INITIAL.
          ls_val-situacao = 'Sem data de validade'.
        ELSE.
          ls_val-situacao = 'Validade acima do limite'.
        ENDIF.
      ELSE.
        CONCATENATE ls_val-situacao '+ validade acima do limite'
               INTO ls_val-situacao SEPARATED BY space.
      ENDIF.
    ENDIF.

    "--- Filtro por situacao marcada na tela --------------------------
    IF ( p_semlog = 'X' AND ls_val-sit_semlog = 'X' )
    OR ( p_expir  = 'X' AND ls_val-sit_expir  = 'X' )
    OR ( p_acima  = 'X' AND ls_val-sit_acima  = 'X' ).
      APPEND ls_val TO gt_val.
    ENDIF.

  ENDLOOP.

  SORT gt_val  BY bname.
  SORT gt_isen BY bname.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_val_ajustavel
*& Decide se o usuario pode ter a validade ajustada automaticamente.
*&--------------------------------------------------------------------*
FORM f_val_ajustavel USING iv_bname TYPE usr02-bname
                           iv_ustyp TYPE usr02-ustyp
                  CHANGING cv_ok    TYPE any.

  CLEAR cv_ok.

  " Usuario protegido (SAP*, DDIC, ...)
  IF iv_bname IN s_prot.
    RETURN.
  ENDIF.

  " Somente usuarios de dialogo, se assim configurado
  IF p_sodial = 'X' AND iv_ustyp <> 'A' AND iv_ustyp <> space.
    RETURN.
  ENDIF.

  cv_ok = 'X'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_val_complementar
*& Nome e e-mail dos usuarios listados (USR21 -> ADRP / ADR6).
*&--------------------------------------------------------------------*
FORM f_val_complementar.

  TYPES: BEGIN OF ty_adrp,
           persnumber TYPE adrp-persnumber,
           date_from  TYPE adrp-date_from,
           name_first TYPE adrp-name_first,
           name_last  TYPE adrp-name_last,
           name_text  TYPE adrp-name_text,
         END OF ty_adrp,
         BEGIN OF ty_adr6,
           persnumber TYPE adr6-persnumber,
           consnumber TYPE adr6-consnumber,
           flgdefault TYPE adr6-flgdefault,
           smtp_addr  TYPE adr6-smtp_addr,
         END OF ty_adr6.

  TYPES: BEGIN OF ty_usr06,
           bname    TYPE usr02-bname,
           lic_type TYPE c LENGTH 4,
         END OF ty_usr06.

  TYPES: BEGIN OF ty_key,
           bname TYPE usr02-bname,
         END OF ty_key.

  DATA: lt_key   TYPE TABLE OF ty_key,
        ls_key   TYPE ty_key,
        lt_pers  TYPE TABLE OF ty_pers,
        ls_pers  TYPE ty_pers,
        lt_adrp  TYPE TABLE OF ty_adrp,
        ls_adrp  TYPE ty_adrp,
        lt_adr6  TYPE TABLE OF ty_adr6,
        ls_adr6  TYPE ty_adr6,
        lt_usr06 TYPE TABLE OF ty_usr06,
        ls_usr06 TYPE ty_usr06,
        ls_usr21 TYPE ty_usr21,
        ls_val   TYPE ty_val,
        ls_isen  TYPE ty_wl.

  FIELD-SYMBOLS: <ls_val>  TYPE ty_val,
                 <ls_isen> TYPE ty_wl.

  "--- Chaves das duas listas (a lista e a de isentos) -----------------
  LOOP AT gt_val INTO ls_val.
    ls_key-bname = ls_val-bname.
    APPEND ls_key TO lt_key.
  ENDLOOP.
  LOOP AT gt_isen INTO ls_isen.
    ls_key-bname = ls_isen-bname.
    APPEND ls_key TO lt_key.
  ENDLOOP.
  SORT lt_key BY bname.
  DELETE ADJACENT DUPLICATES FROM lt_key COMPARING bname.

  IF lt_key IS INITIAL.
    RETURN.
  ENDIF.

  "--- Tipo de licenca contratual (USR06) -----------------------------
  " Leitura dinamica: se o campo nao existir no release a coluna fica
  " vazia, sem dump e sem erro de sintaxe
  TRY.
      SELECT bname lic_type
        FROM ('USR06')
        INTO CORRESPONDING FIELDS OF TABLE lt_usr06
        FOR ALL ENTRIES IN lt_key
        WHERE bname = lt_key-bname.
    CATCH cx_sy_dynamic_osql_error.
      CLEAR lt_usr06.
  ENDTRY.
  SORT lt_usr06 BY bname.

  LOOP AT gt_val ASSIGNING <ls_val>.
    READ TABLE lt_usr06 INTO ls_usr06
         WITH KEY bname = <ls_val>-bname BINARY SEARCH.
    IF sy-subrc = 0.
      <ls_val>-lic_type = ls_usr06-lic_type.
    ENDIF.
  ENDLOOP.

  LOOP AT gt_isen ASSIGNING <ls_isen>.
    READ TABLE lt_usr06 INTO ls_usr06
         WITH KEY bname = <ls_isen>-bname BINARY SEARCH.
    IF sy-subrc = 0.
      <ls_isen>-lic_type = ls_usr06-lic_type.
    ENDIF.
  ENDLOOP.

  SELECT bname persnumber addrnumber
    FROM usr21
    INTO TABLE gt_usr21
    FOR ALL ENTRIES IN lt_key
    WHERE bname = lt_key-bname.
  IF sy-subrc <> 0.
    RETURN.
  ENDIF.
  SORT gt_usr21 BY bname.

  LOOP AT gt_usr21 INTO ls_usr21.
    IF ls_usr21-persnumber IS NOT INITIAL.
      ls_pers-persnumber = ls_usr21-persnumber.
      APPEND ls_pers TO lt_pers.
    ENDIF.
  ENDLOOP.
  SORT lt_pers BY persnumber.
  DELETE ADJACENT DUPLICATES FROM lt_pers COMPARING persnumber.

  IF lt_pers IS INITIAL.
    RETURN.
  ENDIF.

  SELECT persnumber date_from name_first name_last name_text
    FROM adrp
    INTO TABLE lt_adrp
    FOR ALL ENTRIES IN lt_pers
    WHERE persnumber = lt_pers-persnumber
      AND nation     = space.
  SORT lt_adrp BY persnumber date_from DESCENDING.
  DELETE ADJACENT DUPLICATES FROM lt_adrp COMPARING persnumber.

  SELECT persnumber consnumber flgdefault smtp_addr
    FROM adr6
    INTO TABLE lt_adr6
    FOR ALL ENTRIES IN lt_pers
    WHERE persnumber = lt_pers-persnumber.
  SORT lt_adr6 BY persnumber flgdefault DESCENDING consnumber.
  DELETE ADJACENT DUPLICATES FROM lt_adr6 COMPARING persnumber.

  LOOP AT gt_val ASSIGNING <ls_val>.

    READ TABLE gt_usr21 INTO ls_usr21
         WITH KEY bname = <ls_val>-bname BINARY SEARCH.
    IF sy-subrc <> 0.
      CONTINUE.
    ENDIF.

    READ TABLE lt_adrp INTO ls_adrp
         WITH KEY persnumber = ls_usr21-persnumber BINARY SEARCH.
    IF sy-subrc = 0.
      <ls_val>-name_text = ls_adrp-name_text.
      IF <ls_val>-name_text IS INITIAL.
        CONCATENATE ls_adrp-name_first ls_adrp-name_last
               INTO <ls_val>-name_text SEPARATED BY space.
        CONDENSE <ls_val>-name_text.
      ENDIF.
    ENDIF.

    READ TABLE lt_adr6 INTO ls_adr6
         WITH KEY persnumber = ls_usr21-persnumber BINARY SEARCH.
    IF sy-subrc = 0.
      <ls_val>-smtp_addr = ls_adr6-smtp_addr.
    ENDIF.

  ENDLOOP.

  "--- Mesmo enriquecimento para a lista de isentos --------------------
  LOOP AT gt_isen ASSIGNING <ls_isen>.

    READ TABLE gt_usr21 INTO ls_usr21
         WITH KEY bname = <ls_isen>-bname BINARY SEARCH.
    IF sy-subrc <> 0.
      CONTINUE.
    ENDIF.

    READ TABLE lt_adrp INTO ls_adrp
         WITH KEY persnumber = ls_usr21-persnumber BINARY SEARCH.
    IF sy-subrc = 0.
      <ls_isen>-name_text = ls_adrp-name_text.
      IF <ls_isen>-name_text IS INITIAL.
        CONCATENATE ls_adrp-name_first ls_adrp-name_last
               INTO <ls_isen>-name_text SEPARATED BY space.
        CONDENSE <ls_isen>-name_text.
      ENDIF.
    ENDIF.

  ENDLOOP.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_val_ajuste_massa
*& Ajusta em massa a validade de todos os usuarios marcados como
*& "acima do limite" e ajustaveis. Usuarios ja expirados NAO sao
*& prorrogados aqui (isso reativaria o acesso).
*&--------------------------------------------------------------------*
FORM f_val_ajuste_massa.

  DATA: lv_nova TYPE usr02-gltgb,
        lv_qtd  TYPE i,
        lv_txt  TYPE c LENGTH 100,
        lv_num  TYPE c LENGTH 12.

  FIELD-SYMBOLS <ls_val> TYPE ty_val.

  lv_nova = sy-datum + p_maxdia.

  LOOP AT gt_val ASSIGNING <ls_val>.
    IF <ls_val>-sit_acima IS INITIAL OR <ls_val>-ajustavel IS INITIAL.
      CONTINUE.
    ENDIF.
    PERFORM f_val_gravar USING lv_nova CHANGING <ls_val>.
    IF <ls_val>-status = 'S'.
      ADD 1 TO lv_qtd.
    ENDIF.
  ENDLOOP.

  WRITE lv_qtd TO lv_num LEFT-JUSTIFIED.
  IF p_teste = 'X'.
    CONCATENATE 'SIMULACAO:' lv_num 'usuario(s) seriam ajustados.'
           INTO lv_txt SEPARATED BY space.
  ELSE.
    CONCATENATE lv_num 'usuario(s) ajustado(s).'
           INTO lv_txt SEPARATED BY space.
  ENDIF.
  MESSAGE lv_txt TYPE 'S'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_val_bloq_inativos
*& Trata os usuarios de DIALOGO sem logon ha mais de N dias:
*&   - bloqueia o usuario            (BAPI_USER_LOCK)
*&   - remove a licenca contratual   (BAPI_USER_CHANGE / UCLASS)
*&   - corta a validade na data do ULTIMO LOGON
*&     (quem nunca logou usa a data de criacao)
*&   - troca o tipo de usuario para REFERENCIA 'L' (nao permite logon)
*& Usuarios protegidos ficam de fora. Respeita a simulacao (P_TESTE).
*&--------------------------------------------------------------------*
FORM f_val_bloq_inativos.

  DATA: lv_qtd    TYPE i,
        lv_qtd_wl TYPE i,
        lv_num    TYPE c LENGTH 12,
        lv_wl     TYPE c LENGTH 12,
        lv_txt    TYPE c LENGTH 150.

  FIELD-SYMBOLS <ls_val> TYPE ty_val.

  CLEAR gt_wl.

  LOOP AT gt_val ASSIGNING <ls_val>.

    IF <ls_val>-sit_inat IS INITIAL.
      CONTINUE.
    ENDIF.

    "--- Whitelist: se enquadra no criterio, mas nao e tocado ---------
    IF <ls_val>-protegido = 'X'.
      <ls_val>-status = 'W'.
      <ls_val>-msg    = 'Usuario na whitelist - nao bloqueado.'.
      PERFORM f_wl_add USING <ls_val> 'Usuario na whitelist (lista de protegidos)'.
      CONTINUE.
    ENDIF.

    PERFORM f_val_bloquear CHANGING <ls_val>.

    IF <ls_val>-status = 'S' AND <ls_val>-acao_blq = 'X'.
      ADD 1 TO lv_qtd.
    ELSEIF <ls_val>-status = 'E' OR <ls_val>-status = 'W'.
      " Nao passou pelo bloqueio por autorizacao, erro da BAPI, etc.
      PERFORM f_wl_add USING <ls_val> <ls_val>-msg.
    ENDIF.

  ENDLOOP.

  DESCRIBE TABLE gt_wl LINES lv_qtd_wl.

  WRITE lv_qtd    TO lv_num LEFT-JUSTIFIED.
  WRITE lv_qtd_wl TO lv_wl  LEFT-JUSTIFIED.

  IF p_teste = 'X'.
    CONCATENATE 'SIMULACAO:' lv_num
                'usuario(s) de dialogo inativo(s) seriam tratados,'
                lv_wl 'nao tratado(s).'
           INTO lv_txt SEPARATED BY space.
  ELSE.
    CONCATENATE lv_num 'usuario(s) de dialogo inativo(s) tratado(s),'
                lv_wl 'nao tratado(s).'
           INTO lv_txt SEPARATED BY space.
  ENDIF.
  MESSAGE lv_txt TYPE 'S'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_wl_add
*& Inclui o usuario na lista dos inativos que NAO foram bloqueados
*&--------------------------------------------------------------------*
FORM f_wl_add USING is_val    TYPE ty_val
                    iv_motivo TYPE any.

  DATA ls_wl TYPE ty_wl.

  CLEAR ls_wl.
  ls_wl-bname     = is_val-bname.
  ls_wl-name_text = is_val-name_text.
  ls_wl-ustyp_txt = is_val-ustyp_txt.
  ls_wl-class     = is_val-class.
  ls_wl-lic_type  = is_val-lic_type.
  ls_wl-trdat     = is_val-trdat.
  ls_wl-dias_sem  = is_val-dias_sem.
  ls_wl-gltgb     = is_val-gltgb.
  ls_wl-bloqueado = is_val-bloqueado.
  ls_wl-motivo    = iv_motivo.
  APPEND ls_wl TO gt_wl.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_wl_alv
*& Listas de excecao, exibidas em popup antes da lista principal:
*&   'I' - usuarios ISENTOS: a regra de bloqueio nunca os alcanca, ou
*&         seja, podem ficar sem logar sem sofrer bloqueio automatico
*&   'W' - inativos que NAO foram bloqueados nesta execucao
*& Em background nao ha popup: as listas vao no e-mail e no spool.
*&--------------------------------------------------------------------*
FORM f_wl_alv USING iv_qual TYPE c.

  DATA: lo_alv    TYPE REF TO cl_salv_table,
        lo_cols   TYPE REF TO cl_salv_columns_table,
        lo_funcs  TYPE REF TO cl_salv_functions_list,
        lo_disp   TYPE REF TO cl_salv_display_settings,
        lv_titulo TYPE lvc_title,
        lv_motivo TYPE string,
        lx_msg    TYPE REF TO cx_salv_msg.

  IF sy-batch = 'X'.
    RETURN.
  ENDIF.

  TRY.
      IF iv_qual = 'I'.
        IF gt_isen IS INITIAL.
          RETURN.
        ENDIF.
        cl_salv_table=>factory(
          IMPORTING r_salv_table = lo_alv
          CHANGING  t_table      = gt_isen ).
        lv_titulo = 'Isentos do bloqueio - podem ficar sem logar'.
        lv_motivo = 'Por que esta isento'.
      ELSE.
        IF gt_wl IS INITIAL.
          RETURN.
        ENDIF.
        cl_salv_table=>factory(
          IMPORTING r_salv_table = lo_alv
          CHANGING  t_table      = gt_wl ).
        lv_titulo = 'Inativos NAO bloqueados nesta execucao'.
        lv_motivo = 'Motivo de nao ter sido bloqueado'.
      ENDIF.

      lo_funcs = lo_alv->get_functions( ).
      lo_funcs->set_all( abap_true ).

      lo_disp = lo_alv->get_display_settings( ).
      lo_disp->set_list_header( lv_titulo ).
      lo_disp->set_striped_pattern( abap_true ).

      lo_cols = lo_alv->get_columns( ).
      lo_cols->set_optimize( abap_true ).

      PERFORM f_set_coluna USING lo_cols 'BNAME'     'Usuario'              'Usuario'      'Usr' 12 abap_true.
      PERFORM f_set_coluna USING lo_cols 'NAME_TEXT' 'Nome Completo'        'Nome Completo' 'Nom' 35 abap_true.
      PERFORM f_set_coluna USING lo_cols 'USTYP_TXT' 'Tipo de Usuario'      'Tipo Usuario' 'TU'  20 abap_true.
      PERFORM f_set_coluna USING lo_cols 'CLASS'     'Grupo de Usuario'     'Grupo'        'Grp' 12 abap_true.
      PERFORM f_set_coluna USING lo_cols 'LIC_TYPE'  'Licenca (mantida)'    'Licenca'      'Lic'  6 abap_true.
      PERFORM f_set_coluna USING lo_cols 'TRDAT'     'Data do Ultimo Logon' 'Ultimo Logon' 'ULg' 10 abap_true.
      PERFORM f_set_coluna USING lo_cols 'DIAS_SEM'  'Dias sem Logon'       'Dias s/ Logon' 'DSL' 8 abap_true.
      PERFORM f_set_coluna USING lo_cols 'GLTGB'     'Valido Ate'           'Valido Ate'   'VAt' 10 abap_true.
      PERFORM f_set_coluna USING lo_cols 'BLOQUEADO' 'Bloqueado'            'Bloqueado'    'Blq'  4 abap_true.
      PERFORM f_set_coluna USING lo_cols 'MOTIVO'    lv_motivo              'Motivo'       'Mot' 60 abap_true.

      lo_alv->set_screen_popup(
        start_column = 5
        end_column   = 150
        start_line   = 2
        end_line     = 22 ).

      lo_alv->display( ).

    CATCH cx_salv_msg INTO lx_msg.
      MESSAGE lx_msg->get_text( ) TYPE 'S' DISPLAY LIKE 'W'.
  ENDTRY.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_val_bloquear
*& Bloqueio + remocao de licenca + corte da validade + troca do tipo
*& de usuario para REFERENCIA de um usuario.
*&--------------------------------------------------------------------*
FORM f_val_bloquear CHANGING cs_val TYPE ty_val.

  DATA: ls_logon  TYPE bapilogond,
        ls_logonx TYPE bapilogonx,
        ls_uclass  TYPE bapiuclass,
        ls_uclassx TYPE bapiuclassx,
        lt_ret    TYPE TABLE OF bapiret2,
        ls_ret    TYPE bapiret2,
        lv_class  TYPE usr02-class,
        lv_data   TYPE usr02-gltgb,
        lv_dtx    TYPE c LENGTH 10,
        lv_erro   TYPE c LENGTH 1,
        lv_acao   TYPE c LENGTH 1,
        lv_semdt  TYPE c LENGTH 1,
        lv_msg    TYPE c LENGTH 120.

  CLEAR: cs_val-status, cs_val-msg, cs_val-acao_blq.

  "--- Protecao e autorizacao -----------------------------------------
  IF cs_val-bname IN s_prot.
    cs_val-status = 'E'.
    cs_val-msg    = 'Usuario protegido - nao alterado.'.
    RETURN.
  ENDIF.

  lv_class = cs_val-class.
  AUTHORITY-CHECK OBJECT 'S_USER_GRP'
    ID 'CLASS' FIELD lv_class
    ID 'ACTVT' FIELD '02'.
  IF sy-subrc <> 0.
    cs_val-status = 'E'.
    cs_val-msg    = 'Sem autorizacao para alterar usuarios deste grupo.'.
    RETURN.
  ENDIF.

  "--- Nova validade = data do ultimo logon ----------------------------
  IF cs_val-trdat IS NOT INITIAL.
    lv_data = cs_val-trdat.
  ELSE.
    " Nunca fez logon: usa a data de criacao do usuario
    lv_data = cs_val-erdat.
  ENDIF.

  IF p_bqval = 'X' AND lv_data IS INITIAL.
    lv_semdt = 'X'.   "sem ultimo logon e sem data de criacao
  ENDIF.

  "--- Simulacao -------------------------------------------------------
  IF p_teste = 'X'.
    CLEAR lv_msg.
    IF p_bqlock = 'X'.
      lv_msg = 'bloquearia'.
    ENDIF.
    IF p_bqlic = 'X'.
      " Confere ja na simulacao se o campo da licenca foi encontrado
      PERFORM f_lic_campo.
      IF gv_licfld IS INITIAL.
        cs_val-status = 'E'.
        CONCATENATE 'Nao encontrei o campo da licenca na interface da BAPI.'
                    gv_liclst
               INTO cs_val-msg SEPARATED BY space.
        RETURN.
      ENDIF.
      IF lv_msg IS INITIAL.
        lv_msg = 'removeria a licenca'.
      ELSE.
        CONCATENATE lv_msg '+ removeria a licenca' INTO lv_msg
                    SEPARATED BY space.
      ENDIF.
    ENDIF.
    IF p_bqval = 'X' AND lv_data IS NOT INITIAL.
      WRITE lv_data TO lv_dtx.
      IF lv_msg IS INITIAL.
        CONCATENATE 'validade =' lv_dtx INTO lv_msg SEPARATED BY space.
      ELSE.
        CONCATENATE lv_msg '+ validade =' lv_dtx INTO lv_msg
                    SEPARATED BY space.
      ENDIF.
      cs_val-nova_val = lv_data.
    ENDIF.
    IF p_bqtip = 'X'.
      IF lv_msg IS INITIAL.
        lv_msg = 'tipo = Referencia'.
      ELSE.
        CONCATENATE lv_msg '+ tipo = Referencia' INTO lv_msg
                    SEPARATED BY space.
      ENDIF.
    ENDIF.
    CONCATENATE 'SIMULACAO:' lv_msg INTO cs_val-msg SEPARATED BY space.
    IF lv_semdt = 'X'.
      CONCATENATE cs_val-msg
                  '(sem ultimo logon nem data de criacao: validade nao seria alterada)'
             INTO cs_val-msg SEPARATED BY space.
    ENDIF.
    cs_val-status   = 'S'.
    cs_val-acao_blq = 'X'.
    RETURN.
  ENDIF.

  "--- Bloqueio --------------------------------------------------------
  IF p_bqlock = 'X'.
    CLEAR lt_ret.
    CALL FUNCTION 'BAPI_USER_LOCK'
      EXPORTING
        username = cs_val-bname
      TABLES
        return   = lt_ret.

    LOOP AT lt_ret INTO ls_ret WHERE type = 'E' OR type = 'A'.
      cs_val-status = 'E'.
      cs_val-msg    = ls_ret-message.
      EXIT.
    ENDLOOP.

    IF cs_val-status = 'E'.
      CALL FUNCTION 'BAPI_TRANSACTION_ROLLBACK'.
      RETURN.
    ENDIF.

    lv_acao = 'X'.
  ENDIF.

  "--- Licenca e validade ----------------------------------------------
  IF p_bqlic = 'X'.
    PERFORM f_lic_campo.
    IF gv_licfld IS INITIAL.
      cs_val-status = 'E'.
      CONCATENATE 'BAPIUCLASS sem campo de licenca. Campos existentes:'
                  gv_liclst
             INTO cs_val-msg SEPARATED BY space.
      RETURN.
    ENDIF.
    " Valor em branco + flag X na estrutura X = limpa o campo
    PERFORM f_bapi_set_x USING gv_licfld gv_licfx space
                      CHANGING ls_uclass ls_uclassx lv_erro.
    IF lv_erro = 'X'.
      cs_val-status = 'E'.
      CONCATENATE 'Nao foi possivel preencher o campo' gv_licfld
                  'da BAPIUCLASS.'
             INTO cs_val-msg SEPARATED BY space.
      RETURN.
    ENDIF.
    lv_acao = 'X'.
  ENDIF.

  IF p_bqval = 'X' AND lv_data IS NOT INITIAL.
    PERFORM f_bapi_set USING 'GLTGB' lv_data
                    CHANGING ls_logon ls_logonx lv_erro.
    IF lv_erro = 'X'.
      cs_val-status = 'E'.
      cs_val-msg    = 'Campo GLTGB nao existe na interface da BAPI.'.
      RETURN.
    ENDIF.
    lv_acao = 'X'.
  ENDIF.

  "--- Tipo de usuario = Referencia ('L', nao permite logon) ------------
  IF p_bqtip = 'X'.
    PERFORM f_bapi_set USING 'USTYP' c_ustyp_ref
                    CHANGING ls_logon ls_logonx lv_erro.
    IF lv_erro = 'X'.
      cs_val-status = 'E'.
      cs_val-msg    = 'Campo USTYP nao existe na interface da BAPI.'.
      RETURN.
    ENDIF.
    lv_acao = 'X'.
  ENDIF.

  IF p_bqlic = 'X' OR p_bqtip = 'X'
  OR ( p_bqval = 'X' AND lv_data IS NOT INITIAL ).
    CLEAR lt_ret.
    CALL FUNCTION 'BAPI_USER_CHANGE'
      EXPORTING
        username   = cs_val-bname
        logondata  = ls_logon
        logondatax = ls_logonx
        uclass     = ls_uclass
        uclassx    = ls_uclassx
      TABLES
        return     = lt_ret.

    LOOP AT lt_ret INTO ls_ret WHERE type = 'E' OR type = 'A'.
      cs_val-status = 'E'.
      cs_val-msg    = ls_ret-message.
      EXIT.
    ENDLOOP.

    IF cs_val-status = 'E'.
      CALL FUNCTION 'BAPI_TRANSACTION_ROLLBACK'.
      RETURN.
    ENDIF.
  ENDIF.

  IF lv_acao IS INITIAL.
    cs_val-status = 'W'.
    cs_val-msg    = 'Nada a fazer para este usuario.'.
    RETURN.
  ENDIF.

  CALL FUNCTION 'BAPI_TRANSACTION_COMMIT'
    EXPORTING
      wait = 'X'.

  "--- Atualiza a linha exibida ----------------------------------------
  CLEAR lv_msg.
  IF p_bqlock = 'X'.
    cs_val-bloqueado = 'X'.
    lv_msg = 'Bloqueado'.
  ENDIF.
  IF p_bqlic = 'X'.
    CLEAR cs_val-lic_type.
    IF lv_msg IS INITIAL.
      lv_msg = 'Licenca removida'.
    ELSE.
      CONCATENATE lv_msg '+ licenca removida' INTO lv_msg
                  SEPARATED BY space.
    ENDIF.
  ENDIF.
  IF p_bqval = 'X' AND lv_data IS NOT INITIAL.
    cs_val-gltgb     = lv_data.
    cs_val-nova_val  = lv_data.
    cs_val-dias_venc = lv_data - sy-datum.
    cs_val-sit_expir = 'X'.
    CLEAR cs_val-sit_acima.
    WRITE lv_data TO lv_dtx.
    IF lv_msg IS INITIAL.
      CONCATENATE 'validade =' lv_dtx INTO lv_msg SEPARATED BY space.
    ELSE.
      CONCATENATE lv_msg '+ validade =' lv_dtx INTO lv_msg
                  SEPARATED BY space.
    ENDIF.
  ENDIF.
  IF p_bqtip = 'X'.
    cs_val-ustyp = c_ustyp_ref.
    PERFORM f_desc_ustyp USING c_ustyp_ref
                      CHANGING cs_val-ustyp_txt.
    " A regra so alcanca usuario de dialogo: convertido em referencia,
    " o usuario deixa de ser candidato nas proximas execucoes (passa a
    " constar na lista de isentos)
    IF lv_msg IS INITIAL.
      lv_msg = 'Tipo = Referencia'.
    ELSE.
      CONCATENATE lv_msg '+ tipo = Referencia' INTO lv_msg
                  SEPARATED BY space.
    ENDIF.
  ENDIF.

  IF lv_semdt = 'X'.
    CONCATENATE lv_msg
                '(sem ultimo logon nem data de criacao: validade inalterada)'
           INTO lv_msg SEPARATED BY space.
  ENDIF.

  cs_val-status   = 'S'.
  cs_val-acao_blq = 'X'.
  cs_val-msg      = lv_msg.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_val_ajustar_sel
*& Ajuste individual: aplica a nova validade nas linhas marcadas no ALV
*&--------------------------------------------------------------------*
FORM f_val_ajustar_sel USING iv_data TYPE usr02-gltgb.

  DATA: lo_sel   TYPE REF TO cl_salv_selections,
        lt_rows  TYPE salv_t_row,
        lv_row   TYPE i,
        lv_qtd   TYPE i,
        lv_txt   TYPE c LENGTH 100,
        lv_num   TYPE c LENGTH 12.

  FIELD-SYMBOLS <ls_val> TYPE ty_val.

  IF go_alv IS NOT BOUND.
    RETURN.
  ENDIF.

  lo_sel  = go_alv->get_selections( ).
  lt_rows = lo_sel->get_selected_rows( ).

  IF lt_rows IS INITIAL.
    MESSAGE 'Marque pelo menos uma linha para ajustar.' TYPE 'S'
            DISPLAY LIKE 'W'.
    RETURN.
  ENDIF.

  LOOP AT lt_rows INTO lv_row.
    READ TABLE gt_val ASSIGNING <ls_val> INDEX lv_row.
    IF sy-subrc <> 0.
      CONTINUE.
    ENDIF.
    " No ajuste individual o usuario protegido continua protegido,
    " mas usuario de sistema e usuario expirado podem ser ajustados
    IF <ls_val>-bname IN s_prot.
      <ls_val>-status = 'E'.
      <ls_val>-msg    = 'Usuario protegido - nao alterado.'.
      CONTINUE.
    ENDIF.
    PERFORM f_val_gravar USING iv_data CHANGING <ls_val>.
    IF <ls_val>-status = 'S'.
      ADD 1 TO lv_qtd.
    ENDIF.
  ENDLOOP.

  go_alv->refresh( ).

  WRITE lv_qtd TO lv_num LEFT-JUSTIFIED.
  IF p_teste = 'X'.
    CONCATENATE 'SIMULACAO:' lv_num 'usuario(s) seriam ajustados.'
           INTO lv_txt SEPARATED BY space.
  ELSE.
    CONCATENATE lv_num 'usuario(s) ajustado(s).'
           INTO lv_txt SEPARATED BY space.
  ENDIF.
  MESSAGE lv_txt TYPE 'S'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_val_gravar
*& Grava a nova validade (USR02-GLTGB) por BAPI_USER_CHANGE.
*& Respeita a simulacao (P_TESTE) e a autorizacao de alteracao.
*&--------------------------------------------------------------------*
FORM f_val_gravar USING    iv_data TYPE usr02-gltgb
                  CHANGING cs_val  TYPE ty_val.

  DATA: ls_logon  TYPE bapilogond,
        ls_logonx TYPE bapilogonx,
        lt_ret    TYPE TABLE OF bapiret2,
        ls_ret    TYPE bapiret2,
        lv_class  TYPE usr02-class,
        lv_limite TYPE usr02-gltgb,
        lv_erro   TYPE c LENGTH 1.

  CLEAR: cs_val-status, cs_val-msg.

  "--- Autorizacao de alteracao (S_USER_GRP, ACTVT 02) ----------------
  lv_class = cs_val-class.
  AUTHORITY-CHECK OBJECT 'S_USER_GRP'
    ID 'CLASS' FIELD lv_class
    ID 'ACTVT' FIELD '02'.
  IF sy-subrc <> 0.
    cs_val-status = 'E'.
    cs_val-msg    = 'Sem autorizacao para alterar usuarios deste grupo.'.
    RETURN.
  ENDIF.

  cs_val-nova_val = iv_data.

  "--- Simulacao ------------------------------------------------------
  IF p_teste = 'X'.
    cs_val-status = 'S'.
    cs_val-msg    = 'Simulacao - nada foi gravado.'.
    RETURN.
  ENDIF.

  "--- Gravacao pela BAPI ---------------------------------------------
  PERFORM f_bapi_set USING 'GLTGB' iv_data
                  CHANGING ls_logon ls_logonx lv_erro.
  IF lv_erro = 'X'.
    cs_val-status = 'E'.
    cs_val-msg    = 'Campo GLTGB nao existe na interface da BAPI.'.
    RETURN.
  ENDIF.

  CALL FUNCTION 'BAPI_USER_CHANGE'
    EXPORTING
      username   = cs_val-bname
      logondata  = ls_logon
      logondatax = ls_logonx
    TABLES
      return     = lt_ret.

  LOOP AT lt_ret INTO ls_ret WHERE type = 'E' OR type = 'A'.
    cs_val-status = 'E'.
    cs_val-msg    = ls_ret-message.
    EXIT.
  ENDLOOP.

  IF cs_val-status = 'E'.
    CALL FUNCTION 'BAPI_TRANSACTION_ROLLBACK'.
    RETURN.
  ENDIF.

  CALL FUNCTION 'BAPI_TRANSACTION_COMMIT'
    EXPORTING
      wait = 'X'.

  cs_val-status    = 'S'.
  cs_val-ajustado  = 'X'.
  cs_val-gltgb     = iv_data.
  cs_val-dias_venc = iv_data - sy-datum.
  cs_val-msg       = 'Validade alterada com sucesso.'.

  " A situacao "acima do limite" deixa de valer apos o ajuste
  lv_limite = sy-datum + p_maxdia.
  IF iv_data <= lv_limite.
    CLEAR cs_val-sit_acima.
  ENDIF.
  IF iv_data >= sy-datum.
    CLEAR cs_val-sit_expir.
  ENDIF.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_lic_campo
*& Descobre, na estrutura BAPIUCLASS (dados de licenca da
*& BAPI_USER_CHANGE), qual e o campo do tipo de licenca contratual.
*&
*& O nome muda conforme o release, entao em vez de fixar 'LIC_TYPE' o
*& programa percorre os componentes da estrutura por RTTI: procura
*& primeiro os nomes conhecidos e depois qualquer campo com 'LIC' no
*& nome, sempre conferindo se o mesmo campo existe na estrutura X.
*& Se nao encontrar, guarda a lista de campos para a mensagem de erro.
*&--------------------------------------------------------------------*
FORM f_lic_campo.

  DATA: lo_str     TYPE REF TO cl_abap_structdescr,
        lo_strx    TYPE REF TO cl_abap_structdescr,
        ls_comp    TYPE abap_compdescr,
        ls_uclass  TYPE bapiuclass,
        ls_uclassx TYPE bapiuclassx,
        lv_nome    TYPE c LENGTH 30,
        lv_qtd     TYPE i.

  FIELD-SYMBOLS <lv_x> TYPE any.

  IF gv_licok = 'X'.
    RETURN.
  ENDIF.
  gv_licok = 'X'.

  TRY.
      lo_str  ?= cl_abap_typedescr=>describe_by_data( ls_uclass ).
      lo_strx ?= cl_abap_typedescr=>describe_by_data( ls_uclassx ).
    CATCH cx_root.                                     "#EC NO_HANDLER
      RETURN.
  ENDTRY.

  "--- 1) Campo da licenca na BAPIUCLASS -------------------------------
  LOOP AT lo_str->components INTO ls_comp.
    lv_nome = ls_comp-name.
    IF lv_nome = 'LIC_TYPE'  OR lv_nome = 'LICTYPE'
    OR lv_nome = 'LIC_TYP'   OR lv_nome = 'LICENSE_TYPE'
    OR lv_nome = 'UCLASS'    OR lv_nome = 'USERTYP'.
      gv_licfld = lv_nome.
      EXIT.
    ENDIF.
  ENDLOOP.

  IF gv_licfld IS INITIAL.
    LOOP AT lo_str->components INTO ls_comp.
      lv_nome = ls_comp-name.
      IF lv_nome CS 'LIC'.
        gv_licfld = lv_nome.
        EXIT.
      ENDIF.
    ENDLOOP.
  ENDIF.

  "--- 2) Flag correspondente na BAPIUCLASSX ---------------------------
  " Nem sempre tem o mesmo nome do campo de dados: quando a estrutura X
  " tem um unico campo, ele vale para a estrutura inteira
  IF gv_licfld IS NOT INITIAL.
    ASSIGN COMPONENT gv_licfld OF STRUCTURE ls_uclassx TO <lv_x>.
    IF sy-subrc = 0.
      gv_licfx = gv_licfld.
    ENDIF.
  ENDIF.

  IF gv_licfx IS INITIAL.
    LOOP AT lo_strx->components INTO ls_comp.
      lv_nome = ls_comp-name.
      IF lv_nome CS 'LIC' OR lv_nome = 'UCLASS'.
        gv_licfx = lv_nome.
        EXIT.
      ENDIF.
    ENDLOOP.
  ENDIF.

  IF gv_licfx IS INITIAL.
    DESCRIBE TABLE lo_strx->components LINES lv_qtd.
    IF lv_qtd = 1.
      READ TABLE lo_strx->components INTO ls_comp INDEX 1.
      IF sy-subrc = 0.
        gv_licfx = ls_comp-name.
      ENDIF.
    ENDIF.
  ENDIF.

  " Sem o flag nao adianta ter o campo: a BAPI ignoraria a alteracao
  IF gv_licfx IS INITIAL.
    CLEAR gv_licfld.
  ENDIF.

  "--- Diagnostico: campos das duas estruturas -------------------------
  IF gv_licfld IS INITIAL OR gv_licfx IS INITIAL.
    gv_liclst = 'BAPIUCLASS:'.
    LOOP AT lo_str->components INTO ls_comp.
      CONCATENATE gv_liclst ls_comp-name INTO gv_liclst SEPARATED BY space.
    ENDLOOP.
    CONCATENATE gv_liclst '| BAPIUCLASSX:' INTO gv_liclst
                SEPARATED BY space.
    LOOP AT lo_strx->components INTO ls_comp.
      CONCATENATE gv_liclst ls_comp-name INTO gv_liclst SEPARATED BY space.
    ENDLOOP.
  ENDIF.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_bapi_set
*& Preenche um campo da estrutura da BAPI e a respectiva estrutura X
*& por nome (ASSIGN COMPONENT). Assim uma diferenca de nome de campo
*& entre releases nao provoca erro de sintaxe: retorna erro em CV_ERRO.
*&--------------------------------------------------------------------*
FORM f_bapi_set USING    iv_campo TYPE c
                         iv_valor TYPE any
               CHANGING  cs_dados TYPE any
                         cs_dadox TYPE any
                         cv_erro  TYPE any.

  PERFORM f_bapi_set_x USING iv_campo iv_campo iv_valor
                    CHANGING cs_dados cs_dadox cv_erro.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_bapi_set_x
*& Igual ao f_bapi_set, mas para quando o flag na estrutura X tem nome
*& diferente do campo de dados (caso da licenca).
*&--------------------------------------------------------------------*
FORM f_bapi_set_x USING    iv_campo  TYPE c
                           iv_campox TYPE c
                           iv_valor  TYPE any
                 CHANGING  cs_dados  TYPE any
                           cs_dadox  TYPE any
                           cv_erro   TYPE any.

  FIELD-SYMBOLS: <lv_dado> TYPE any,
                 <lv_flag> TYPE any.

  CLEAR cv_erro.

  ASSIGN COMPONENT iv_campo OF STRUCTURE cs_dados TO <lv_dado>.
  IF sy-subrc <> 0.
    cv_erro = 'X'.
    RETURN.
  ENDIF.

  ASSIGN COMPONENT iv_campox OF STRUCTURE cs_dadox TO <lv_flag>.
  IF sy-subrc <> 0.
    cv_erro = 'X'.
    RETURN.
  ENDIF.

  <lv_dado> = iv_valor.
  <lv_flag> = 'X'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_popup_acao
*& Popup do duplo clique: o que fazer com o usuario da linha
*&--------------------------------------------------------------------*
FORM f_popup_acao USING    iv_usr TYPE usr02-bname
                  CHANGING cv_opc TYPE any.

  DATA: lv_perg TYPE c LENGTH 100,
        lv_resp TYPE c LENGTH 1.

  CLEAR cv_opc.

  CONCATENATE 'Usuario' iv_usr '- o que deseja fazer?'
         INTO lv_perg SEPARATED BY space.

  CALL FUNCTION 'POPUP_TO_CONFIRM'
    EXPORTING
      titlebar              = 'Ajuste individual'
      text_question         = lv_perg
      text_button_1         = 'Ajustar validade'
      text_button_2         = 'Abrir SU01'
      display_cancel_button = 'X'
    IMPORTING
      answer                = lv_resp
    EXCEPTIONS
      text_not_found        = 1
      OTHERS                = 2.

  IF sy-subrc <> 0.
    RETURN.
  ENDIF.

  cv_opc = lv_resp.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_val_ajustar_lin
*& Ajuste individual de uma unica linha (duplo clique)
*&--------------------------------------------------------------------*
FORM f_val_ajustar_lin USING iv_row  TYPE i
                             iv_data TYPE usr02-gltgb.

  FIELD-SYMBOLS <ls_val> TYPE ty_val.

  READ TABLE gt_val ASSIGNING <ls_val> INDEX iv_row.
  IF sy-subrc <> 0.
    RETURN.
  ENDIF.

  IF <ls_val>-bname IN s_prot.
    <ls_val>-status = 'E'.
    <ls_val>-msg    = 'Usuario protegido - nao alterado.'.
    MESSAGE 'Usuario protegido - nao alterado.' TYPE 'S' DISPLAY LIKE 'W'.
    RETURN.
  ENDIF.

  PERFORM f_val_gravar USING iv_data CHANGING <ls_val>.

  IF go_alv IS BOUND.
    go_alv->refresh( ).
  ENDIF.

  IF <ls_val>-status = 'S'.
    MESSAGE <ls_val>-msg TYPE 'S'.
  ELSE.
    MESSAGE <ls_val>-msg TYPE 'S' DISPLAY LIKE 'E'.
  ENDIF.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_popup_data
*& Popup para informar a nova data de validade (ajuste individual).
*& Ja vem preenchido com hoje + validade maxima.
*&--------------------------------------------------------------------*
FORM f_popup_data CHANGING cv_data TYPE usr02-gltgb
                           cv_ok   TYPE any.

  DATA: lt_fields TYPE TABLE OF sval,
        ls_field  TYPE sval,
        lv_sug    TYPE usr02-gltgb,
        lv_ret    TYPE c LENGTH 1.

  CLEAR: cv_ok, cv_data.

  lv_sug = sy-datum + p_maxdia.

  ls_field-tabname   = 'USR02'.
  ls_field-fieldname = 'GLTGB'.
  ls_field-fieldtext = 'Nova validade ate'.
  WRITE lv_sug TO ls_field-value.
  APPEND ls_field TO lt_fields.

  CALL FUNCTION 'POPUP_GET_VALUES'
    EXPORTING
      popup_title     = 'Ajuste individual da validade'
    IMPORTING
      returncode      = lv_ret
    TABLES
      fields          = lt_fields
    EXCEPTIONS
      error_in_fields = 1
      OTHERS          = 2.

  IF sy-subrc <> 0 OR lv_ret = 'A'.
    RETURN.
  ENDIF.

  READ TABLE lt_fields INTO ls_field INDEX 1.
  IF sy-subrc <> 0 OR ls_field-value IS INITIAL.
    RETURN.
  ENDIF.

  " Converte a data digitada (formato do usuario) para AAAAMMDD
  CALL FUNCTION 'CONVERT_DATE_TO_INTERNAL'
    EXPORTING
      date_external            = ls_field-value
    IMPORTING
      date_internal            = cv_data
    EXCEPTIONS
      date_external_is_invalid = 1
      OTHERS                   = 2.

  IF sy-subrc <> 0 OR cv_data IS INITIAL.
    MESSAGE 'Data invalida.' TYPE 'S' DISPLAY LIKE 'E'.
    RETURN.
  ENDIF.

  cv_ok = 'X'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_jobs_agendar
*& Agenda os dois jobs diarios, conforme marcado na tela:
*&   'V' - verificacao (e ajuste da validade, se assim configurado)
*&   'B' - bloqueio dos usuarios de dialogo inativos
*&--------------------------------------------------------------------*
FORM f_jobs_agendar.

  IF p_agjob = 'X'.
    PERFORM f_job_agendar USING 'V' p_jname p_jdate p_jtime.
  ENDIF.

  IF p_agjb2 = 'X'.
    PERFORM f_job_agendar USING 'B' p_jnam2 p_jdat2 p_jtim2.
    IF p_teste = 'X'.
      MESSAGE 'Atencao: o job de bloqueio foi agendado em SIMULACAO ' &&
              '(desmarque "Simulacao" para ele bloquear de verdade).'
              TYPE 'S' DISPLAY LIKE 'W'.
    ENDIF.
  ENDIF.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_job_renovar
*& Garante que o job continue rodando TODO DIA.
*&
*& O JOB_CLOSE ja cria o job com periodicidade diaria (PRDDAYS = 1) e o
*& proprio SAP gera a proxima execucao. Mas essa corrente se perde se o
*& job for eliminado, se alguem tirar a periodicidade ou se a execucao
*& for cancelada de um jeito que nao gere sucessor. Por isso, no fim de
*& cada execucao em background, o programa confere se existe uma
*& proxima execucao agendada e, se nao existir, agenda ele mesmo para o
*& dia seguinte no mesmo horario.
*&--------------------------------------------------------------------*
FORM f_job_renovar.

  DATA: lt_rspar TYPE TABLE OF rsparams,
        lv_nome  TYPE tbtcjob-jobname,
        lv_atual TYPE tbtcjob-jobcount,
        lv_count TYPE tbtcjob-jobcount,
        lv_cnt   TYPE i,
        lv_data  TYPE sy-datum,
        lv_hora  TYPE sy-uzeit,
        lv_dtx   TYPE c LENGTH 10,
        lv_hrx   TYPE c LENGTH 10,
        lv_txt   TYPE c LENGTH 150.

  FIELD-SYMBOLS <ls_par> TYPE rsparams.

  " So faz sentido dentro do proprio job
  IF sy-batch <> 'X' OR p_renov IS INITIAL.
    RETURN.
  ENDIF.

  CALL FUNCTION 'GET_JOB_RUNTIME_INFO'
    IMPORTING
      jobcount        = lv_atual
      jobname         = lv_nome
    EXCEPTIONS
      no_runtime_info = 1
      OTHERS          = 2.

  IF sy-subrc <> 0 OR lv_nome IS INITIAL.
    RETURN.
  ENDIF.

  "--- Ja existe proxima execucao agendada? ---------------------------
  SELECT COUNT(*) FROM tbtco INTO lv_cnt
    WHERE jobname    = lv_nome
      AND jobcount  <> lv_atual
      AND status     IN ('P', 'S', 'Y')
      AND sdlstrtdt >= sy-datum.

  IF lv_cnt > 0.
    RETURN.                          "a corrente diaria esta de pe
  ENDIF.

  "--- Mantem o horario da execucao atual ------------------------------
  SELECT SINGLE sdlstrttm FROM tbtco INTO lv_hora
    WHERE jobname  = lv_nome
      AND jobcount = lv_atual.
  IF sy-subrc <> 0 OR lv_hora IS INITIAL.
    lv_hora = sy-uzeit.
  ENDIF.
  lv_data = sy-datum + 1.

  CALL FUNCTION 'RS_REFRESH_FROM_SELECTOPTIONS'
    EXPORTING
      curr_report     = sy-repid
    TABLES
      selection_table = lt_rspar
    EXCEPTIONS
      not_found       = 1
      no_report       = 2
      OTHERS          = 3.
  IF sy-subrc <> 0.
    RETURN.
  ENDIF.

  " O sucessor nao pode reagendar os jobs da tela nem mexer em arquivo
  LOOP AT lt_rspar ASSIGNING <ls_par>.
    CASE <ls_par>-selname.
      WHEN 'P_AGJOB' OR 'P_AGJB2' OR 'P_EXP' OR 'P_IMP'.
        <ls_par>-low = space.
      WHEN 'P_RENOV'.
        <ls_par>-low = 'X'.
    ENDCASE.
  ENDLOOP.

  CALL FUNCTION 'JOB_OPEN'
    EXPORTING
      jobname          = lv_nome
    IMPORTING
      jobcount         = lv_count
    EXCEPTIONS
      cant_create_job  = 1
      invalid_job_data = 2
      jobname_missing  = 3
      OTHERS           = 4.
  IF sy-subrc <> 0.
    MESSAGE 'Nao foi possivel renovar o agendamento do job.' TYPE 'S'
            DISPLAY LIKE 'W'.
    RETURN.
  ENDIF.

  SUBMIT (sy-repid)
    WITH SELECTION-TABLE lt_rspar
    WITH s_mail IN s_mail[]
    USER sy-uname
    VIA JOB lv_nome NUMBER lv_count
    AND RETURN.

  CALL FUNCTION 'JOB_CLOSE'
    EXPORTING
      jobcount             = lv_count
      jobname              = lv_nome
      sdlstrtdt            = lv_data
      sdlstrttm            = lv_hora
      prddays              = 1
    EXCEPTIONS
      cant_start_immediate = 1
      invalid_startdate    = 2
      jobname_missing      = 3
      job_close_failed     = 4
      job_nosteps          = 5
      job_notex            = 6
      lock_failed          = 7
      OTHERS               = 8.
  IF sy-subrc <> 0.
    MESSAGE 'Falha ao renovar o agendamento do job (ver SM37).' TYPE 'S'
            DISPLAY LIKE 'W'.
    RETURN.
  ENDIF.

  WRITE lv_data TO lv_dtx.
  WRITE lv_hora TO lv_hrx.
  CONCATENATE 'Agendamento renovado: proxima execucao em'
              lv_dtx lv_hrx
         INTO lv_txt SEPARATED BY space.
  MESSAGE lv_txt TYPE 'S'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_job_agendar
*& Agenda um job diario (JOB_OPEN / SUBMIT / JOB_CLOSE) reaproveitando
*& a selecao atual da tela, com os ajustes proprios de cada tipo.
*&--------------------------------------------------------------------*
FORM f_job_agendar USING iv_tipo TYPE c
                         iv_nome TYPE tbtcjob-jobname
                         iv_data TYPE sy-datum
                         iv_hora TYPE sy-uzeit.

  DATA: lt_rspar TYPE TABLE OF rsparams,
        lv_name  TYPE tbtcjob-jobname,
        lv_count TYPE tbtcjob-jobcount,
        lv_cnt   TYPE i,
        lv_data  TYPE sy-datum,
        lv_hora  TYPE sy-uzeit,
        lv_dtx   TYPE c LENGTH 10,
        lv_hrx   TYPE c LENGTH 10,
        lv_num   TYPE c LENGTH 12,
        lv_erro  TYPE c LENGTH 60,
        lv_ajust TYPE c LENGTH 1,
        lv_txt   TYPE c LENGTH 150.

  FIELD-SYMBOLS <ls_par> TYPE rsparams.

  " Em background o programa nao reagenda nada
  IF sy-batch = 'X'.
    RETURN.
  ENDIF.

  lv_name = iv_nome.

  "--- Nao duplicar o agendamento -------------------------------------
  SELECT COUNT(*) FROM tbtco INTO lv_cnt
    WHERE jobname = lv_name
      AND status IN ('P', 'S', 'R', 'Y').
  IF lv_cnt > 0.
    CONCATENATE 'Ja existe o job' lv_name
                'agendado/ativo. Elimine na SM37 ou use outro nome.'
           INTO lv_txt SEPARATED BY space.
    MESSAGE lv_txt TYPE 'S' DISPLAY LIKE 'E'.
    RETURN.
  ENDIF.

  "--- Selecao atual da tela ------------------------------------------
  CALL FUNCTION 'RS_REFRESH_FROM_SELECTOPTIONS'
    EXPORTING
      curr_report     = sy-repid
    TABLES
      selection_table = lt_rspar
    EXCEPTIONS
      not_found       = 1
      no_report       = 2
      OTHERS          = 3.
  IF sy-subrc <> 0.
    MESSAGE 'Nao foi possivel ler a selecao atual para o job.' TYPE 'S'
            DISPLAY LIKE 'E'.
    RETURN.
  ENDIF.

  " O job nao pode reagendar a si mesmo e nao acessa a estacao de
  " trabalho (exportar/importar planilha so funciona em dialogo)
  LOOP AT lt_rspar ASSIGNING <ls_par>.
    CASE <ls_par>-selname.
      WHEN 'P_AGJOB' OR 'P_AGJB2' OR 'P_EXP' OR 'P_IMP'.
        <ls_par>-low = space.
      WHEN 'P_MVAL'.
        <ls_par>-low = 'X'.
      WHEN 'P_MEND'.
        <ls_par>-low = space.
    ENDCASE.

    " Cada job faz uma coisa: o de verificacao nao bloqueia, e o de
    " bloqueio nao mexe na validade em massa
    IF iv_tipo = 'V'.
      CASE <ls_par>-selname.
        WHEN 'P_BLOQIN'.
          <ls_par>-low = space.
      ENDCASE.
    ELSE.
      CASE <ls_par>-selname.
        WHEN 'P_BLOQIN' OR 'P_SEMLOG'.
          <ls_par>-low = 'X'.
        WHEN 'P_AJUST'.
          <ls_par>-low = space.
      ENDCASE.
    ENDIF.
  ENDLOOP.

  CALL FUNCTION 'JOB_OPEN'
    EXPORTING
      jobname          = lv_name
    IMPORTING
      jobcount         = lv_count
    EXCEPTIONS
      cant_create_job  = 1
      invalid_job_data = 2
      jobname_missing  = 3
      OTHERS           = 4.
  IF sy-subrc <> 0.
    MESSAGE 'Falha ao abrir o job.' TYPE 'S' DISPLAY LIKE 'E'.
    RETURN.
  ENDIF.

  " LOW/HIGH de RSPARAMS tem 45 caracteres: os e-mails vao
  " explicitamente depois da tabela de selecao para nao truncar
  SUBMIT (sy-repid)
    WITH SELECTION-TABLE lt_rspar
    WITH s_mail IN s_mail[]
    USER sy-uname
    VIA JOB lv_name NUMBER lv_count
    AND RETURN.

  " A data/hora de inicio precisa estar no futuro, senao o JOB_CLOSE
  " recusa (INVALID_STARTDATE). Trava: se o horario informado ja passou,
  " agenda para 2 minutos a frente da hora atual (virando o dia se a
  " soma passar da meia-noite). A periodicidade diaria passa a valer
  " nesse novo horario - por isso o horario efetivo vai na mensagem.
  lv_data = iv_data.
  lv_hora = iv_hora.

  IF lv_data < sy-datum
  OR ( lv_data = sy-datum AND lv_hora <= sy-uzeit ).

    lv_hora = sy-uzeit + 120.
    lv_data = sy-datum.
    IF lv_hora < sy-uzeit.        "somou e passou da meia-noite
      lv_data = sy-datum + 1.
    ENDIF.

    " Se o outro job ja tinha sido empurrado para este mesmo horario,
    " afasta mais 2 minutos: os dois rodando juntos disputariam o lock
    " dos mesmos usuarios
    IF gv_ajdt = lv_data AND lv_hora <= gv_ajtm.
      lv_hora = gv_ajtm + 120.
      IF lv_hora < gv_ajtm.
        lv_data = lv_data + 1.
      ENDIF.
    ENDIF.

    gv_ajdt  = lv_data.
    gv_ajtm  = lv_hora.
    lv_ajust = 'X'.
  ENDIF.

  CALL FUNCTION 'JOB_CLOSE'
    EXPORTING
      jobcount             = lv_count
      jobname              = lv_name
      sdlstrtdt            = lv_data
      sdlstrttm            = lv_hora
      prddays              = 1
    EXCEPTIONS
      cant_start_immediate = 1
      invalid_startdate    = 2
      jobname_missing      = 3
      job_close_failed     = 4
      job_nosteps          = 5
      job_notex            = 6
      lock_failed          = 7
      OTHERS               = 8.
  IF sy-subrc <> 0.
    CASE sy-subrc.
      WHEN 2.
        lv_erro = 'data/hora de inicio invalida'.
      WHEN 5.
        lv_erro = 'o job ficou sem step (falha no SUBMIT)'.
      WHEN 7.
        lv_erro = 'nao foi possivel bloquear o job'.
      WHEN OTHERS.
        WRITE sy-subrc TO lv_num LEFT-JUSTIFIED.
        CONCATENATE 'erro' lv_num 'no JOB_CLOSE'
               INTO lv_erro SEPARATED BY space.
    ENDCASE.
    CONCATENATE 'Falha ao agendar o job:' lv_erro '(verifique na SM37).'
           INTO lv_txt SEPARATED BY space.
    MESSAGE lv_txt TYPE 'S' DISPLAY LIKE 'E'.
    RETURN.
  ENDIF.

  WRITE lv_data TO lv_dtx.
  WRITE lv_hora TO lv_hrx.
  CONCATENATE 'Job' lv_name 'agendado (diario) a partir de'
              lv_dtx lv_hrx
         INTO lv_txt SEPARATED BY space.
  IF lv_ajust = 'X'.
    CONCATENATE lv_txt '- horario informado ja tinha passado.'
           INTO lv_txt SEPARATED BY space.
  ENDIF.
  MESSAGE lv_txt TYPE 'S'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_val_email
*& Envia por e-mail o resumo da verificacao (usado pelo job diario).
*&--------------------------------------------------------------------*
FORM f_val_email.

  DATA: lo_send  TYPE REF TO cl_bcs,
        lo_doc   TYPE REF TO cl_document_bcs,
        lo_recip TYPE REF TO if_recipient_bcs,
        lt_text  TYPE bcsy_text,
        ls_text  TYPE soli,
        lv_subj  TYPE so_obj_des,
        lv_lin   TYPE c LENGTH 255,
        lv_num   TYPE c LENGTH 12,
        lv_qtx   TYPE c LENGTH 12,
        lv_dat   TYPE c LENGTH 10,
        lv_sem   TYPE i,
        lv_exp   TYPE i,
        lv_aci   TYPE i,
        lv_aju   TYPE i,
        lv_blq   TYPE i,
        lv_cnt   TYPE i,
        lv_qtd   TYPE i,
        lv_mail  TYPE adr6-smtp_addr,
        lx_bcs   TYPE REF TO cx_bcs.

  DATA: ls_val TYPE ty_val,
        ls_wl  TYPE ty_wl.

  IF s_mail[] IS INITIAL OR gt_val IS INITIAL.
    RETURN.
  ENDIF.

  LOOP AT gt_val INTO ls_val.
    IF ls_val-sit_semlog = 'X'.
      ADD 1 TO lv_sem.
    ENDIF.
    IF ls_val-sit_expir = 'X'.
      ADD 1 TO lv_exp.
    ENDIF.
    IF ls_val-sit_acima = 'X'.
      ADD 1 TO lv_aci.
    ENDIF.
    IF ls_val-ajustado = 'X'.
      ADD 1 TO lv_aju.
    ENDIF.
    IF ls_val-acao_blq = 'X'.
      ADD 1 TO lv_blq.
    ENDIF.
  ENDLOOP.

  lv_subj = 'ZBC002 - Verificacao diaria de usuarios'.

  WRITE sy-datum TO lv_dat.
  CONCATENATE 'Verificacao de usuarios em' lv_dat
         INTO lv_lin SEPARATED BY space.
  ls_text-line = lv_lin. APPEND ls_text TO lt_text.
  CLEAR ls_text.         APPEND ls_text TO lt_text.

  WRITE p_dias TO lv_num LEFT-JUSTIFIED.
  WRITE lv_sem TO lv_qtx LEFT-JUSTIFIED.
  CONCATENATE 'Sem logon ha mais de' lv_num 'dias:' lv_qtx
         INTO lv_lin SEPARATED BY space.
  ls_text-line = lv_lin. APPEND ls_text TO lt_text.

  WRITE lv_exp TO lv_qtx LEFT-JUSTIFIED.
  CONCATENATE 'Com validade expirada:' lv_qtx
         INTO lv_lin SEPARATED BY space.
  ls_text-line = lv_lin. APPEND ls_text TO lt_text.

  WRITE lv_aci TO lv_qtx LEFT-JUSTIFIED.
  CONCATENATE 'Com validade acima do limite:' lv_qtx
         INTO lv_lin SEPARATED BY space.
  ls_text-line = lv_lin. APPEND ls_text TO lt_text.

  WRITE lv_aju TO lv_qtx LEFT-JUSTIFIED.
  CONCATENATE 'Ajustados nesta execucao:' lv_qtx
         INTO lv_lin SEPARATED BY space.
  ls_text-line = lv_lin. APPEND ls_text TO lt_text.

  IF p_bloqin = 'X'.
    WRITE lv_blq TO lv_qtx LEFT-JUSTIFIED.
    CONCATENATE 'Dialogo inativo bloqueado'
                '(licenca removida / validade no ultimo logon /'
                'tipo Referencia):' lv_qtx
           INTO lv_lin SEPARATED BY space.
    ls_text-line = lv_lin. APPEND ls_text TO lt_text.
  ENDIF.

  "--- Isentos do bloqueio ---------------------------------------------
  IF gt_isen IS NOT INITIAL.
    DESCRIBE TABLE gt_isen LINES lv_cnt.
    WRITE lv_cnt TO lv_qtx LEFT-JUSTIFIED.
    CONCATENATE 'Isentos do bloqueio (whitelist / nao dialogo):' lv_qtx
           INTO lv_lin SEPARATED BY space.
    ls_text-line = lv_lin. APPEND ls_text TO lt_text.
  ENDIF.

  "--- Inativos que NAO foram bloqueados -------------------------------
  IF gt_wl IS NOT INITIAL.
    DESCRIBE TABLE gt_wl LINES lv_cnt.
    WRITE lv_cnt TO lv_qtx LEFT-JUSTIFIED.
    CLEAR ls_text.         APPEND ls_text TO lt_text.
    CONCATENATE 'Inativos NAO bloqueados (whitelist/excecoes):' lv_qtx
           INTO lv_lin SEPARATED BY space.
    ls_text-line = lv_lin. APPEND ls_text TO lt_text.

    LOOP AT gt_wl INTO ls_wl.
      CONCATENATE ls_wl-bname ls_wl-name_text ls_wl-motivo
             INTO lv_lin SEPARATED BY ' | '.
      ls_text-line = lv_lin.
      APPEND ls_text TO lt_text.
    ENDLOOP.
  ENDIF.

  CLEAR ls_text.         APPEND ls_text TO lt_text.
  ls_text-line = 'Usuarios (ate 100 primeiros):'.
  APPEND ls_text TO lt_text.

  LOOP AT gt_val INTO ls_val.
    ADD 1 TO lv_qtd.
    IF lv_qtd > 100.
      ls_text-line = '... lista truncada. Veja o spool do job na SM37.'.
      APPEND ls_text TO lt_text.
      EXIT.
    ENDIF.
    CONCATENATE ls_val-bname ls_val-name_text ls_val-situacao
           INTO lv_lin SEPARATED BY ' | '.
    ls_text-line = lv_lin.
    APPEND ls_text TO lt_text.
  ENDLOOP.

  TRY.
      lo_send = cl_bcs=>create_persistent( ).

      lo_doc = cl_document_bcs=>create_document(
                 i_type    = 'RAW'
                 i_text    = lt_text
                 i_subject = lv_subj ).

      lo_send->set_document( lo_doc ).

      LOOP AT s_mail.
        lv_mail = s_mail-low.
        IF lv_mail IS INITIAL.
          CONTINUE.
        ENDIF.
        lo_recip = cl_cam_address_bcs=>create_internet_address( lv_mail ).
        lo_send->add_recipient( i_recipient = lo_recip ).
      ENDLOOP.

      lo_send->set_send_immediately( 'X' ).
      lo_send->send( ).
      COMMIT WORK.

    CATCH cx_bcs INTO lx_bcs.
      MESSAGE lx_bcs->get_text( ) TYPE 'S' DISPLAY LIKE 'W'.
  ENDTRY.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_val_alv  - ALV do modo VALIDADE (com botoes de ajuste)
*&--------------------------------------------------------------------*
FORM f_val_alv.

  DATA: lo_cols   TYPE REF TO cl_salv_columns_table,
        lo_funcs  TYPE REF TO cl_salv_functions_list,
        lo_layout TYPE REF TO cl_salv_layout,
        lo_disp   TYPE REF TO cl_salv_display_settings,
        lo_sel    TYPE REF TO cl_salv_selections,
        lo_events TYPE REF TO cl_salv_events_table,
        ls_key    TYPE salv_s_layout_key,
        lv_titulo TYPE lvc_title,
        lx_msg    TYPE REF TO cx_salv_msg.

  TRY.
      cl_salv_table=>factory(
        IMPORTING r_salv_table = go_alv
        CHANGING  t_table      = gt_val ).

      lo_funcs = go_alv->get_functions( ).
      lo_funcs->set_all( abap_true ).

      " Botoes proprios para ajustar varias linhas de uma vez.
      " Em ALV de tela cheia (sem container) o SALV nao aceita botao
      " proprio e levanta CX_SALV_METHOD_NOT_SUPPORTED: nesse caso o
      " ALV abre sem os botoes e o ajuste individual continua
      " disponivel pelo DUPLO CLIQUE na linha.
      TRY.
          lo_funcs->add_function(
            name     = 'AJUSTAR'
            icon     = '@0V@'                          "ICON_CHANGE
            text     = 'Ajustar validade'
            tooltip  = 'Ajusta as linhas marcadas para hoje + validade maxima'
            position = if_salv_c_function_position=>right_of_salv_functions ).

          lo_funcs->add_function(
            name     = 'AJUSTDT'
            icon     = '@1P@'                          "ICON_DATE
            text     = 'Validade em data'
            tooltip  = 'Ajusta as linhas marcadas para uma data informada'
            position = if_salv_c_function_position=>right_of_salv_functions ).
        CATCH cx_root.                                 "#EC NO_HANDLER
          " Sem botoes proprios neste modo de exibicao
      ENDTRY.

      lo_layout = go_alv->get_layout( ).
      ls_key-report = sy-repid.
      lo_layout->set_key( ls_key ).
      lo_layout->set_save_restriction( if_salv_c_layout=>restrict_none ).
      IF p_vari IS NOT INITIAL.
        lo_layout->set_initial_layout( p_vari ).
      ENDIF.

      lo_disp = go_alv->get_display_settings( ).
      lv_titulo = 'Usuarios - Validade e Ultimo Logon'.
      lo_disp->set_list_header( lv_titulo ).
      lo_disp->set_striped_pattern( abap_true ).

      lo_sel = go_alv->get_selections( ).
      lo_sel->set_selection_mode( if_salv_c_selection_mode=>row_column ).

      lo_events = go_alv->get_event( ).
      SET HANDLER lcl_handler=>on_double_click FOR lo_events.
      SET HANDLER lcl_handler=>on_function     FOR lo_events.

      lo_cols = go_alv->get_columns( ).
      lo_cols->set_optimize( abap_true ).

      PERFORM f_set_coluna USING lo_cols 'BNAME'      'Usuario'                 'Usuario'        'Usr' 12 abap_true.
      PERFORM f_set_coluna USING lo_cols 'NAME_TEXT'  'Nome Completo'           'Nome Completo'  'Nom' 35 abap_true.
      PERFORM f_set_coluna USING lo_cols 'SMTP_ADDR'  'E-mail'                  'E-mail'         'Eml' 40 abap_true.
      PERFORM f_set_coluna USING lo_cols 'USTYP'      'Tipo de Usuario'         'Tipo'           'Tp'   4 abap_false.
      PERFORM f_set_coluna USING lo_cols 'USTYP_TXT'  'Descricao Tipo Usuario'  'Tipo Usuario'   'TU'  20 abap_true.
      PERFORM f_set_coluna USING lo_cols 'CLASS'      'Grupo de Usuario'        'Grupo'          'Grp' 12 abap_true.
      PERFORM f_set_coluna USING lo_cols 'LIC_TYPE'   'Tipo de Licenca (USR06)' 'Licenca'        'Lic'  6 abap_true.
      PERFORM f_set_coluna USING lo_cols 'BLOQUEADO'  'Bloqueado'               'Bloqueado'      'Blq'  4 abap_true.
      PERFORM f_set_coluna USING lo_cols 'TRDAT'      'Data do Ultimo Logon'    'Ultimo Logon'   'ULg' 10 abap_true.
      PERFORM f_set_coluna USING lo_cols 'NUNCA'      'Nunca Fez Logon'         'Nunca Logou'    'NLg'  4 abap_true.
      PERFORM f_set_coluna USING lo_cols 'DIAS_SEM'   'Dias sem Logon'          'Dias s/ Logon'  'DSL'  8 abap_true.
      PERFORM f_set_coluna USING lo_cols 'GLTGV'      'Valido De'               'Valido De'      'VDe' 10 abap_true.
      PERFORM f_set_coluna USING lo_cols 'GLTGB'      'Valido Ate'              'Valido Ate'     'VAt' 10 abap_true.
      PERFORM f_set_coluna USING lo_cols 'DIAS_VENC'  'Dias para Vencer'        'Dias p/ Vencer' 'DVc'  8 abap_true.
      PERFORM f_set_coluna USING lo_cols 'SITUACAO'   'Situacao'                'Situacao'       'Sit' 45 abap_true.
      PERFORM f_set_coluna USING lo_cols 'NOVA_VAL'   'Nova Validade Proposta'  'Nova Validade'  'NVl' 10 abap_true.
      PERFORM f_set_coluna USING lo_cols 'AJUSTAVEL'  'Pode ser Ajustado'       'Ajustavel'      'Ajv'  4 abap_true.
      PERFORM f_set_coluna USING lo_cols 'AJUSTADO'   'Ajustado nesta Execucao' 'Ajustado'       'Aju'  4 abap_true.
      PERFORM f_set_coluna USING lo_cols 'STATUS'     'Status do Processamento' 'Status'         'St'   3 abap_true.
      PERFORM f_set_coluna USING lo_cols 'MSG'        'Mensagem'                'Mensagem'       'Msg' 60 abap_true.
      PERFORM f_set_coluna USING lo_cols 'SIT_SEMLOG' 'Sem Logon no Periodo'    'Sem Logon'      'SLg'  4 abap_false.
      PERFORM f_set_coluna USING lo_cols 'SIT_EXPIR'  'Validade Expirada'       'Expirado'       'Exp'  4 abap_false.
      PERFORM f_set_coluna USING lo_cols 'SIT_ACIMA'  'Validade Acima do Limite' 'Acima Limite'  'AcL'  4 abap_false.
      PERFORM f_set_coluna USING lo_cols 'SIT_INAT'   'Dialogo Inativo'         'Dial.Inativo'   'DIn'  4 abap_true.
      PERFORM f_set_coluna USING lo_cols 'PROTEGIDO'  'Whitelist (protegido)'   'Whitelist'      'WhL'  4 abap_true.
      PERFORM f_set_coluna USING lo_cols 'ACAO_BLQ'   'Bloqueado nesta Execucao' 'Bloq.Agora'    'BAg'  4 abap_true.
      PERFORM f_set_coluna USING lo_cols 'ANAME'      'Criado Por'              'Criado Por'     'CrP' 12 abap_false.
      PERFORM f_set_coluna USING lo_cols 'ERDAT'      'Criado Em'               'Criado Em'      'CrE' 10 abap_false.

      go_alv->display( ).

    CATCH cx_salv_msg INTO lx_msg.
      MESSAGE lx_msg->get_text( ) TYPE 'E'.
  ENDTRY.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_end_selecionar
*& Monta a lista do modo ENDERECO: le os dados de endereco e comunicacao
*& e aponta quais campos estao em branco.
*&--------------------------------------------------------------------*
FORM f_end_selecionar.

  TYPES: BEGIN OF ty_adrp,
           persnumber TYPE adrp-persnumber,
           date_from  TYPE adrp-date_from,
           name_first TYPE adrp-name_first,
           name_last  TYPE adrp-name_last,
           name_text  TYPE adrp-name_text,
         END OF ty_adrp,

         BEGIN OF ty_adcp,
           persnumber TYPE adcp-persnumber,
           addrnumber TYPE adcp-addrnumber,
           date_from  TYPE adcp-date_from,
           department TYPE adcp-department,
           function   TYPE adcp-function,
         END OF ty_adcp,

         BEGIN OF ty_sala,
           persnumber TYPE adcp-persnumber,
           date_from  TYPE adcp-date_from,
           building_p TYPE c LENGTH 20,
           floor_p    TYPE c LENGTH 10,
           roomnum_p  TYPE c LENGTH 10,
         END OF ty_sala,

         BEGIN OF ty_adrc,
           addrnumber TYPE adrc-addrnumber,
           date_from  TYPE adrc-date_from,
           street     TYPE adrc-street,
           house_num1 TYPE adrc-house_num1,
           city1      TYPE adrc-city1,
           city2      TYPE adrc-city2,
           post_code1 TYPE adrc-post_code1,
           region     TYPE adrc-region,
           country    TYPE adrc-country,
         END OF ty_adrc,

         BEGIN OF ty_adr6,
           persnumber TYPE adr6-persnumber,
           consnumber TYPE adr6-consnumber,
           flgdefault TYPE adr6-flgdefault,
           smtp_addr  TYPE adr6-smtp_addr,
         END OF ty_adr6,

         BEGIN OF ty_adr2,
           persnumber TYPE adr2-persnumber,
           consnumber TYPE adr2-consnumber,
           flgdefault TYPE adr2-flgdefault,
           r3_user    TYPE adr2-r3_user,
           tel_number TYPE adr2-tel_number,
           tel_extens TYPE adr2-tel_extens,
         END OF ty_adr2,

         BEGIN OF ty_adr3,
           persnumber TYPE adr3-persnumber,
           consnumber TYPE adr3-consnumber,
           flgdefault TYPE adr3-flgdefault,
           fax_number TYPE adr3-fax_number,
         END OF ty_adr3.

  DATA: lt_usr02 TYPE tt_usr02,
        ls_usr02 TYPE ty_usr02,
        ls_end   TYPE ty_end,
        lt_pers  TYPE TABLE OF ty_pers,
        ls_pers  TYPE ty_pers,
        lt_addr  TYPE TABLE OF ty_addr,
        ls_addr  TYPE ty_addr,
        lt_adrp  TYPE TABLE OF ty_adrp,
        ls_adrp  TYPE ty_adrp,
        lt_adcp  TYPE TABLE OF ty_adcp,
        ls_adcp  TYPE ty_adcp,
        lt_sala  TYPE TABLE OF ty_sala,
        ls_sala  TYPE ty_sala,
        lt_adrc  TYPE TABLE OF ty_adrc,
        ls_adrc  TYPE ty_adrc,
        lt_adr6  TYPE TABLE OF ty_adr6,
        ls_adr6  TYPE ty_adr6,
        lt_adr2  TYPE TABLE OF ty_adr2,
        ls_adr2  TYPE ty_adr2,
        lt_adr3  TYPE TABLE OF ty_adr3,
        ls_adr3  TYPE ty_adr3,
        ls_usr21 TYPE ty_usr21,
        lv_flag  TYPE i,
        lv_idx   TYPE sy-tabix.

  FIELD-SYMBOLS <ls_end> TYPE ty_end.

  PERFORM f_ler_usuarios CHANGING lt_usr02.

  LOOP AT lt_usr02 INTO ls_usr02.
    CLEAR ls_end.
    ls_end-bname = ls_usr02-bname.
    ls_end-class = ls_usr02-class.
    PERFORM f_desc_ustyp USING ls_usr02-ustyp
                      CHANGING ls_end-ustyp_txt.
    lv_flag = ls_usr02-uflag.
    IF lv_flag >= 32.
      ls_end-bloqueado = 'X'.
    ENDIF.
    APPEND ls_end TO gt_end.
  ENDLOOP.

  IF gt_end IS INITIAL.
    RETURN.
  ENDIF.
  SORT gt_end BY bname.

  "--- USR21 -----------------------------------------------------------
  SELECT bname persnumber addrnumber
    FROM usr21
    INTO TABLE gt_usr21
    FOR ALL ENTRIES IN gt_end
    WHERE bname = gt_end-bname.
  SORT gt_usr21 BY bname.

  LOOP AT gt_usr21 INTO ls_usr21.
    IF ls_usr21-persnumber IS NOT INITIAL.
      ls_pers-persnumber = ls_usr21-persnumber.
      APPEND ls_pers TO lt_pers.
    ENDIF.
    IF ls_usr21-addrnumber IS NOT INITIAL.
      ls_addr-addrnumber = ls_usr21-addrnumber.
      APPEND ls_addr TO lt_addr.
    ENDIF.
  ENDLOOP.
  SORT lt_pers BY persnumber.
  DELETE ADJACENT DUPLICATES FROM lt_pers COMPARING persnumber.
  SORT lt_addr BY addrnumber.
  DELETE ADJACENT DUPLICATES FROM lt_addr COMPARING addrnumber.

  IF lt_pers IS NOT INITIAL.
    SELECT persnumber date_from name_first name_last name_text
      FROM adrp
      INTO TABLE lt_adrp
      FOR ALL ENTRIES IN lt_pers
      WHERE persnumber = lt_pers-persnumber
        AND nation     = space.
    SORT lt_adrp BY persnumber date_from DESCENDING.
    DELETE ADJACENT DUPLICATES FROM lt_adrp COMPARING persnumber.

    SELECT persnumber addrnumber date_from department function
      FROM adcp
      INTO TABLE lt_adcp
      FOR ALL ENTRIES IN lt_pers
      WHERE persnumber = lt_pers-persnumber
        AND nation     = space.
    SORT lt_adcp BY persnumber date_from DESCENDING.
    DELETE ADJACENT DUPLICATES FROM lt_adcp COMPARING persnumber.

    " Predio / andar / sala: nomes de campo variam por release
    TRY.
        SELECT persnumber date_from building_p floor_p roomnum_p
          FROM ('ADCP')
          INTO CORRESPONDING FIELDS OF TABLE lt_sala
          FOR ALL ENTRIES IN lt_pers
          WHERE persnumber = lt_pers-persnumber
            AND nation     = space.
      CATCH cx_sy_dynamic_osql_error.
        CLEAR lt_sala.
    ENDTRY.
    SORT lt_sala BY persnumber date_from DESCENDING.
    DELETE ADJACENT DUPLICATES FROM lt_sala COMPARING persnumber.

    SELECT persnumber consnumber flgdefault smtp_addr
      FROM adr6
      INTO TABLE lt_adr6
      FOR ALL ENTRIES IN lt_pers
      WHERE persnumber = lt_pers-persnumber.
    SORT lt_adr6 BY persnumber flgdefault DESCENDING consnumber.
    DELETE ADJACENT DUPLICATES FROM lt_adr6 COMPARING persnumber.

    SELECT persnumber consnumber flgdefault r3_user tel_number tel_extens
      FROM adr2
      INTO TABLE lt_adr2
      FOR ALL ENTRIES IN lt_pers
      WHERE persnumber = lt_pers-persnumber.
    SORT lt_adr2 BY persnumber r3_user flgdefault DESCENDING consnumber.

    SELECT persnumber consnumber flgdefault fax_number
      FROM adr3
      INTO TABLE lt_adr3
      FOR ALL ENTRIES IN lt_pers
      WHERE persnumber = lt_pers-persnumber.
    SORT lt_adr3 BY persnumber flgdefault DESCENDING consnumber.
    DELETE ADJACENT DUPLICATES FROM lt_adr3 COMPARING persnumber.
  ENDIF.

  IF lt_addr IS NOT INITIAL.
    SELECT addrnumber date_from street house_num1 city1 city2
           post_code1 region country
      FROM adrc
      INTO TABLE lt_adrc
      FOR ALL ENTRIES IN lt_addr
      WHERE addrnumber = lt_addr-addrnumber
        AND nation     = space.
    SORT lt_adrc BY addrnumber date_from DESCENDING.
    DELETE ADJACENT DUPLICATES FROM lt_adrc COMPARING addrnumber.
  ENDIF.

  "--- Distribuicao ----------------------------------------------------
  LOOP AT gt_end ASSIGNING <ls_end>.

    READ TABLE gt_usr21 INTO ls_usr21
         WITH KEY bname = <ls_end>-bname BINARY SEARCH.
    IF sy-subrc = 0.
      <ls_end>-persnumber = ls_usr21-persnumber.
      <ls_end>-addrnumber = ls_usr21-addrnumber.
    ENDIF.

    READ TABLE lt_adrp INTO ls_adrp
         WITH KEY persnumber = <ls_end>-persnumber BINARY SEARCH.
    IF sy-subrc = 0.
      <ls_end>-name_first = ls_adrp-name_first.
      <ls_end>-name_last  = ls_adrp-name_last.
      <ls_end>-name_text  = ls_adrp-name_text.
      IF <ls_end>-name_text IS INITIAL.
        CONCATENATE ls_adrp-name_first ls_adrp-name_last
               INTO <ls_end>-name_text SEPARATED BY space.
        CONDENSE <ls_end>-name_text.
      ENDIF.
    ENDIF.

    READ TABLE lt_adcp INTO ls_adcp
         WITH KEY persnumber = <ls_end>-persnumber BINARY SEARCH.
    IF sy-subrc = 0.
      <ls_end>-department = ls_adcp-department.
      <ls_end>-funcao     = ls_adcp-function.
      IF <ls_end>-addrnumber IS INITIAL.
        <ls_end>-addrnumber = ls_adcp-addrnumber.
      ENDIF.
    ENDIF.

    READ TABLE lt_sala INTO ls_sala
         WITH KEY persnumber = <ls_end>-persnumber BINARY SEARCH.
    IF sy-subrc = 0.
      <ls_end>-building   = ls_sala-building_p.
      <ls_end>-floor      = ls_sala-floor_p.
      <ls_end>-roomnumber = ls_sala-roomnum_p.
    ENDIF.

    READ TABLE lt_adr6 INTO ls_adr6
         WITH KEY persnumber = <ls_end>-persnumber BINARY SEARCH.
    IF sy-subrc = 0.
      <ls_end>-smtp_addr = ls_adr6-smtp_addr.
    ENDIF.

    READ TABLE lt_adr2 TRANSPORTING NO FIELDS
         WITH KEY persnumber = <ls_end>-persnumber BINARY SEARCH.
    IF sy-subrc = 0.
      lv_idx = sy-tabix.
      LOOP AT lt_adr2 INTO ls_adr2 FROM lv_idx.
        IF ls_adr2-persnumber <> <ls_end>-persnumber.
          EXIT.
        ENDIF.
        IF ls_adr2-r3_user = '3'.
          IF <ls_end>-celular IS INITIAL.
            <ls_end>-celular = ls_adr2-tel_number.
          ENDIF.
        ELSE.
          IF <ls_end>-tel_number IS INITIAL.
            <ls_end>-tel_number = ls_adr2-tel_number.
            <ls_end>-tel_extens = ls_adr2-tel_extens.
          ENDIF.
        ENDIF.
      ENDLOOP.
    ENDIF.

    READ TABLE lt_adr3 INTO ls_adr3
         WITH KEY persnumber = <ls_end>-persnumber BINARY SEARCH.
    IF sy-subrc = 0.
      <ls_end>-fax_number = ls_adr3-fax_number.
    ENDIF.

    IF <ls_end>-addrnumber IS NOT INITIAL.
      READ TABLE lt_adrc INTO ls_adrc
           WITH KEY addrnumber = <ls_end>-addrnumber BINARY SEARCH.
      IF sy-subrc = 0.
        <ls_end>-street     = ls_adrc-street.
        <ls_end>-house_num1 = ls_adrc-house_num1.
        <ls_end>-city1      = ls_adrc-city1.
        <ls_end>-city2      = ls_adrc-city2.
        <ls_end>-post_code1 = ls_adrc-post_code1.
        <ls_end>-region     = ls_adrc-region.
        <ls_end>-country    = ls_adrc-country.
      ENDIF.
    ENDIF.

    PERFORM f_end_avaliar CHANGING <ls_end>.

  ENDLOOP.

  "--- Somente os incompletos -----------------------------------------
  IF p_soinc = 'X'.
    DELETE gt_end WHERE qtd_falta = 0.
  ENDIF.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_end_avaliar
*& Marca quais campos obrigatorios estao em branco.
*&--------------------------------------------------------------------*
FORM f_end_avaliar CHANGING cs_end TYPE ty_end.

  CLEAR: cs_end-faltantes, cs_end-qtd_falta.

  IF p_cnome = 'X' AND cs_end-name_last IS INITIAL.
    falta 'Sobrenome'.
  ENDIF.
  IF p_cnome = 'X' AND cs_end-name_first IS INITIAL.
    falta 'Nome'.
  ENDIF.
  IF p_cmail = 'X' AND cs_end-smtp_addr IS INITIAL.
    falta 'E-mail'.
  ENDIF.
  IF p_ctel = 'X' AND cs_end-tel_number IS INITIAL
                  AND cs_end-celular    IS INITIAL.
    falta 'Telefone'.
  ENDIF.
  IF p_cdep = 'X' AND cs_end-department IS INITIAL.
    falta 'Departamento'.
  ENDIF.
  IF p_cfun = 'X' AND cs_end-funcao IS INITIAL.
    falta 'Funcao'.
  ENDIF.
  IF p_crua = 'X' AND cs_end-street IS INITIAL.
    falta 'Rua'.
  ENDIF.
  IF p_crua = 'X' AND cs_end-city1 IS INITIAL.
    falta 'Cidade'.
  ENDIF.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_end_exportar
*& Gera a planilha .xlsx no layout de carga (usa o mesmo mecanismo do
*& ZFI007: SALV -> transformacao XLSX -> download).
*&--------------------------------------------------------------------*
FORM f_end_exportar.

  DATA: lt_carga   TYPE TABLE OF ty_carga,
        ls_carga   TYPE ty_carga,
        ls_end     TYPE ty_end,
        lo_salv    TYPE REF TO cl_salv_table,
        lo_cols    TYPE REF TO cl_salv_columns_table,
        lt_fcat    TYPE lvc_t_fcat,
        lo_result  TYPE REF TO cl_salv_ex_result_data_table,
        lr_data    TYPE REF TO data,
        lv_xstring TYPE xstring,
        lt_bin     TYPE TABLE OF solix,
        lv_size    TYPE i,
        lv_file    TYPE string,
        lv_txt     TYPE c LENGTH 120.

  LOOP AT gt_end INTO ls_end.
    CLEAR ls_carga.
    ls_carga-bname      = ls_end-bname.
    ls_carga-name_first = ls_end-name_first.
    ls_carga-name_last  = ls_end-name_last.
    ls_carga-smtp_addr  = ls_end-smtp_addr.
    ls_carga-tel_number = ls_end-tel_number.
    ls_carga-tel_extens = ls_end-tel_extens.
    ls_carga-fax_number = ls_end-fax_number.
    ls_carga-department = ls_end-department.
    ls_carga-funcao     = ls_end-funcao.
    ls_carga-building   = ls_end-building.
    ls_carga-floor      = ls_end-floor.
    ls_carga-roomnumber = ls_end-roomnumber.
    ls_carga-celular    = ls_end-celular.
    ls_carga-faltantes  = ls_end-faltantes.
    APPEND ls_carga TO lt_carga.
  ENDLOOP.

  IF lt_carga IS INITIAL.
    MESSAGE 'Nada a exportar.' TYPE 'S' DISPLAY LIKE 'W'.
    RETURN.
  ENDIF.

  TRY.
      cl_salv_table=>factory(
        IMPORTING r_salv_table = lo_salv
        CHANGING  t_table      = lt_carga ).
    CATCH cx_salv_msg.
      MESSAGE 'Erro ao montar a planilha.' TYPE 'E'.
  ENDTRY.

  lo_cols = lo_salv->get_columns( ).

  PERFORM f_set_coluna USING lo_cols 'BNAME'      'Usuario'      'Usuario'      'Usr' 12 abap_true.
  PERFORM f_set_coluna USING lo_cols 'NAME_FIRST' 'Nome'         'Nome'         'Nom' 40 abap_true.
  PERFORM f_set_coluna USING lo_cols 'NAME_LAST'  'Sobrenome'    'Sobrenome'    'Sob' 40 abap_true.
  PERFORM f_set_coluna USING lo_cols 'SMTP_ADDR'  'E-mail'       'E-mail'       'Eml' 60 abap_true.
  PERFORM f_set_coluna USING lo_cols 'TEL_NUMBER' 'Telefone'     'Telefone'     'Tel' 30 abap_true.
  PERFORM f_set_coluna USING lo_cols 'TEL_EXTENS' 'Ramal'        'Ramal'        'Ram' 10 abap_true.
  PERFORM f_set_coluna USING lo_cols 'FAX_NUMBER' 'Fax'          'Fax'          'Fax' 30 abap_true.
  PERFORM f_set_coluna USING lo_cols 'DEPARTMENT' 'Departamento' 'Departamento' 'Dep' 40 abap_true.
  PERFORM f_set_coluna USING lo_cols 'FUNCAO'     'Funcao'       'Funcao'       'Fun' 40 abap_true.
  PERFORM f_set_coluna USING lo_cols 'BUILDING'   'Predio'       'Predio'       'Prd' 20 abap_true.
  PERFORM f_set_coluna USING lo_cols 'FLOOR'      'Andar'        'Andar'        'And' 10 abap_true.
  PERFORM f_set_coluna USING lo_cols 'ROOMNUMBER' 'Sala'         'Sala'         'Sal' 10 abap_true.
  PERFORM f_set_coluna USING lo_cols 'CELULAR'    'Celular (informativo)' 'Celular' 'Cel' 30 abap_true.
  PERFORM f_set_coluna USING lo_cols 'FALTANTES'  'Campos em Branco (informativo)' 'Campos Branco' 'CBr' 60 abap_true.

  lt_fcat = cl_salv_controller_metadata=>get_lvc_fieldcatalog(
              r_columns      = lo_cols
              r_aggregations = lo_salv->get_aggregations( ) ).

  GET REFERENCE OF lt_carga INTO lr_data.

  TRY.
      lo_result = cl_salv_ex_util=>factory_result_data_table(
                    r_data         = lr_data
                    t_fieldcatalog = lt_fcat ).

      cl_salv_bs_tt_util=>if_salv_bs_tt_util~transform(
        EXPORTING
          xml_type      = if_salv_bs_xml=>c_type_xlsx
          xml_version   = cl_salv_bs_a_xml_base=>get_version( )
          r_result_data = lo_result
          xml_flavour   = if_salv_bs_c_tt=>c_tt_xml_flavour_export
          gui_type      = if_salv_bs_xml=>c_gui_type_gui
        IMPORTING
          xml           = lv_xstring ).
    CATCH cx_root.
      MESSAGE 'Erro na geracao do arquivo XLSX.' TYPE 'E'.
  ENDTRY.

  CALL FUNCTION 'SCMS_XSTRING_TO_BINARY'
    EXPORTING
      buffer        = lv_xstring
    IMPORTING
      output_length = lv_size
    TABLES
      binary_tab    = lt_bin.

  lv_file = p_file.

  cl_gui_frontend_services=>gui_download(
    EXPORTING
      bin_filesize = lv_size
      filename     = lv_file
      filetype     = 'BIN'
    CHANGING
      data_tab     = lt_bin
    EXCEPTIONS
      OTHERS       = 1 ).

  IF sy-subrc <> 0.
    CONCATENATE 'Erro na gravacao do arquivo' lv_file
           INTO lv_txt SEPARATED BY space.
    MESSAGE lv_txt TYPE 'E'.
  ENDIF.

  CONCATENATE 'Planilha gravada em' lv_file
         INTO lv_txt SEPARATED BY space.
  MESSAGE lv_txt TYPE 'S'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_end_importar
*& Le a planilha preenchida e grava os dados de endereco nos usuarios
*& (BAPI_USER_CHANGE / estrutura ADDRESS).
*&--------------------------------------------------------------------*
FORM f_end_importar.

  DATA: lt_bin     TYPE TABLE OF solix,
        lv_len     TYPE i,
        lv_xstring TYPE xstring,
        lo_excel   TYPE REF TO cl_fdt_xl_spreadsheet,
        lt_ws      TYPE if_fdt_doc_spreadsheet=>t_worksheet_names,
        lv_ws      TYPE string,
        lr_ws      TYPE REF TO data,
        lv_file    TYPE string,
        lv_lin     TYPE i,
        lv_ok      TYPE i,
        lv_erro    TYPE i,
        lv_ignor   TYPE i,
        lv_txt     TYPE c LENGTH 150,
        lv_num     TYPE c LENGTH 12,
        ls_carga   TYPE ty_carga,
        lv_col     TYPE i.

  FIELD-SYMBOLS: <lt_xls>  TYPE STANDARD TABLE,
                 <ls_xls>  TYPE any,
                 <lv_cell> TYPE any,
                 <lv_alvo> TYPE any,
                 <ls_end>  TYPE ty_end.

  IF gt_end IS INITIAL.
    MESSAGE 'Nenhum usuario selecionado - a carga nao tem onde gravar.'
            TYPE 'S' DISPLAY LIKE 'W'.
    RETURN.
  ENDIF.

  lv_file = p_file.

  "--- Le o arquivo do frontend ---------------------------------------
  cl_gui_frontend_services=>gui_upload(
    EXPORTING
      filename   = lv_file
      filetype   = 'BIN'
    IMPORTING
      filelength = lv_len
    CHANGING
      data_tab   = lt_bin
    EXCEPTIONS
      OTHERS     = 1 ).

  IF sy-subrc <> 0.
    CONCATENATE 'Erro na leitura do arquivo' lv_file
           INTO lv_txt SEPARATED BY space.
    MESSAGE lv_txt TYPE 'E'.
  ENDIF.

  CALL FUNCTION 'SCMS_BINARY_TO_XSTRING'
    EXPORTING
      input_length = lv_len
    IMPORTING
      buffer       = lv_xstring
    TABLES
      binary_tab   = lt_bin.

  "--- Abre a planilha -------------------------------------------------
  TRY.
      CREATE OBJECT lo_excel
        EXPORTING
          document_name = lv_file
          xdocument     = lv_xstring.

      lo_excel->if_fdt_doc_spreadsheet~get_worksheet_names(
        IMPORTING worksheet_names = lt_ws ).

      IF lt_ws IS INITIAL.
        MESSAGE 'A planilha nao tem nenhuma aba.' TYPE 'E'.
      ENDIF.

      READ TABLE lt_ws INTO lv_ws INDEX 1.
      lr_ws = lo_excel->if_fdt_doc_spreadsheet~get_itab_from_worksheet( lv_ws ).

    CATCH cx_root.
      MESSAGE 'Nao foi possivel ler a planilha. Grave como .xlsx e tente de novo.'
              TYPE 'E'.
  ENDTRY.

  ASSIGN lr_ws->* TO <lt_xls>.
  IF <lt_xls> IS NOT ASSIGNED OR <lt_xls> IS INITIAL.
    MESSAGE 'Planilha sem dados.' TYPE 'E'.
  ENDIF.

  "--- Percorre as linhas ----------------------------------------------
  LOOP AT <lt_xls> ASSIGNING <ls_xls>.
    ADD 1 TO lv_lin.

    " Le a linha da planilha nas 12 primeiras colunas do layout
    CLEAR ls_carga.
    DO 12 TIMES.
      lv_col = sy-index.
      ASSIGN COMPONENT lv_col OF STRUCTURE <ls_xls> TO <lv_cell>.
      IF sy-subrc <> 0.
        EXIT.
      ENDIF.
      ASSIGN COMPONENT lv_col OF STRUCTURE ls_carga TO <lv_alvo>.
      IF sy-subrc = 0.
        <lv_alvo> = <lv_cell>.
      ENDIF.
    ENDDO.

    " Cabecalho / linha em branco
    IF ls_carga-bname IS INITIAL.
      CONTINUE.
    ENDIF.
    TRANSLATE ls_carga-bname TO UPPER CASE.
    IF ls_carga-bname = 'USUARIO'.
      CONTINUE.
    ENDIF.

    PERFORM f_end_gravar USING ls_carga lv_lin
                      CHANGING lv_ok lv_erro lv_ignor.

  ENDLOOP.

  "--- Resultado -------------------------------------------------------
  WRITE lv_ok TO lv_num LEFT-JUSTIFIED.
  IF p_itest = 'X'.
    CONCATENATE 'SIMULACAO:' lv_num 'usuario(s) seriam atualizados.'
           INTO lv_txt SEPARATED BY space.
  ELSE.
    CONCATENATE lv_num 'usuario(s) atualizado(s).'
           INTO lv_txt SEPARATED BY space.
  ENDIF.
  IF lv_erro > 0.
    WRITE lv_erro TO lv_num LEFT-JUSTIFIED.
    CONCATENATE lv_txt lv_num 'com erro (ver coluna Mensagem).'
           INTO lv_txt SEPARATED BY space.
  ENDIF.
  IF lv_ignor > 0.
    WRITE lv_ignor TO lv_num LEFT-JUSTIFIED.
    CONCATENATE lv_txt lv_num 'linha(s) fora da selecao ignorada(s).'
           INTO lv_txt SEPARATED BY space.
  ENDIF.
  MESSAGE lv_txt TYPE 'S'.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_end_gravar
*& Grava uma linha da planilha no usuario (BAPI_USER_CHANGE).
*& Somente campos preenchidos na planilha sao alterados.
*&--------------------------------------------------------------------*
FORM f_end_gravar USING    is_carga TYPE ty_carga
                           iv_linha TYPE i
                  CHANGING cv_ok    TYPE i
                           cv_erro  TYPE i
                           cv_ignor TYPE i.

  DATA: ls_addr  TYPE bapiaddr3,
        ls_addrx TYPE bapiaddr3x,
        lt_ret   TYPE TABLE OF bapiret2,
        ls_ret   TYPE bapiret2,
        lv_erro  TYPE c LENGTH 1,
        lv_algum TYPE c LENGTH 1,
        lv_class TYPE usr02-class,
        lv_num   TYPE c LENGTH 12,
        lv_msg   TYPE c LENGTH 120,
        lv_user  TYPE usr02-bname.

  FIELD-SYMBOLS <ls_end> TYPE ty_end.

  lv_user = is_carga-bname.

  READ TABLE gt_end ASSIGNING <ls_end>
       WITH KEY bname = lv_user BINARY SEARCH.
  IF sy-subrc <> 0.
    " Usuario da planilha fora da lista selecionada (filtros da tela ou
    " "somente incompletos") - a linha e ignorada, nao e erro
    ADD 1 TO cv_ignor.
    RETURN.
  ENDIF.

  CLEAR: <ls_end>-status, <ls_end>-msg.

  "--- Autorizacao de alteracao ---------------------------------------
  lv_class = <ls_end>-class.
  AUTHORITY-CHECK OBJECT 'S_USER_GRP'
    ID 'CLASS' FIELD lv_class
    ID 'ACTVT' FIELD '02'.
  IF sy-subrc <> 0.
    <ls_end>-status = 'E'.
    <ls_end>-msg    = 'Sem autorizacao para alterar usuarios deste grupo.'.
    ADD 1 TO cv_erro.
    RETURN.
  ENDIF.

  IF <ls_end>-bname IN s_prot.
    <ls_end>-status = 'E'.
    <ls_end>-msg    = 'Usuario protegido - nao alterado.'.
    ADD 1 TO cv_erro.
    RETURN.
  ENDIF.

  "--- Monta a estrutura de endereco da BAPI --------------------------
  " Os nomes de campo da BAPIADDR3 variam por release: cada campo e
  " atribuido por nome e o que nao existir e apenas ignorado
  set_addr 'FIRSTNAME'  is_carga-name_first.
  set_addr 'LASTNAME'   is_carga-name_last.
  set_addr 'E_MAIL'     is_carga-smtp_addr.
  set_addr 'TEL1_NUMBR' is_carga-tel_number.
  set_addr 'TEL1_EXT'   is_carga-tel_extens.
  set_addr 'FAX_NUMBER' is_carga-fax_number.
  set_addr 'DEPARTMENT' is_carga-department.
  set_addr 'FUNCTION'   is_carga-funcao.
  set_addr 'BUILDING_P' is_carga-building.
  set_addr 'FLOOR_P'    is_carga-floor.
  set_addr 'ROOM_NO_P'  is_carga-roomnumber.

  IF lv_algum IS INITIAL.
    <ls_end>-status = 'W'.
    <ls_end>-msg    = 'Linha sem nenhum campo preenchido - ignorada.'.
    RETURN.
  ENDIF.

  "--- Simulacao ------------------------------------------------------
  IF p_itest = 'X'.
    <ls_end>-status = 'S'.
    <ls_end>-msg    = 'Simulacao - nada foi gravado.'.
    ADD 1 TO cv_ok.
    RETURN.
  ENDIF.

  CALL FUNCTION 'BAPI_USER_CHANGE'
    EXPORTING
      username  = lv_user
      address   = ls_addr
      addressx  = ls_addrx
    TABLES
      return    = lt_ret.

  LOOP AT lt_ret INTO ls_ret WHERE type = 'E' OR type = 'A'.
    <ls_end>-status = 'E'.
    <ls_end>-msg    = ls_ret-message.
    EXIT.
  ENDLOOP.

  IF <ls_end>-status = 'E'.
    CALL FUNCTION 'BAPI_TRANSACTION_ROLLBACK'.
    WRITE iv_linha TO lv_num LEFT-JUSTIFIED.
    CONCATENATE 'Linha' lv_num '-' <ls_end>-msg INTO lv_msg SEPARATED BY space.
    <ls_end>-msg = lv_msg.
    ADD 1 TO cv_erro.
    RETURN.
  ENDIF.

  CALL FUNCTION 'BAPI_TRANSACTION_COMMIT'
    EXPORTING
      wait = 'X'.

  "--- Atualiza a linha exibida ---------------------------------------
  IF is_carga-name_first IS NOT INITIAL.
    <ls_end>-name_first = is_carga-name_first.
  ENDIF.
  IF is_carga-name_last IS NOT INITIAL.
    <ls_end>-name_last = is_carga-name_last.
  ENDIF.
  IF is_carga-smtp_addr IS NOT INITIAL.
    <ls_end>-smtp_addr = is_carga-smtp_addr.
  ENDIF.
  IF is_carga-tel_number IS NOT INITIAL.
    <ls_end>-tel_number = is_carga-tel_number.
  ENDIF.
  IF is_carga-tel_extens IS NOT INITIAL.
    <ls_end>-tel_extens = is_carga-tel_extens.
  ENDIF.
  IF is_carga-fax_number IS NOT INITIAL.
    <ls_end>-fax_number = is_carga-fax_number.
  ENDIF.
  IF is_carga-department IS NOT INITIAL.
    <ls_end>-department = is_carga-department.
  ENDIF.
  IF is_carga-funcao IS NOT INITIAL.
    <ls_end>-funcao = is_carga-funcao.
  ENDIF.
  IF is_carga-building IS NOT INITIAL.
    <ls_end>-building = is_carga-building.
  ENDIF.
  IF is_carga-floor IS NOT INITIAL.
    <ls_end>-floor = is_carga-floor.
  ENDIF.
  IF is_carga-roomnumber IS NOT INITIAL.
    <ls_end>-roomnumber = is_carga-roomnumber.
  ENDIF.

  PERFORM f_end_avaliar CHANGING <ls_end>.

  <ls_end>-status = 'S'.
  <ls_end>-msg    = 'Dados atualizados com sucesso.'.
  ADD 1 TO cv_ok.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_end_alv  - ALV do modo ENDERECO
*&--------------------------------------------------------------------*
FORM f_end_alv.

  DATA: lo_cols   TYPE REF TO cl_salv_columns_table,
        lo_funcs  TYPE REF TO cl_salv_functions_list,
        lo_layout TYPE REF TO cl_salv_layout,
        lo_disp   TYPE REF TO cl_salv_display_settings,
        lo_sel    TYPE REF TO cl_salv_selections,
        lo_events TYPE REF TO cl_salv_events_table,
        ls_key    TYPE salv_s_layout_key,
        lv_titulo TYPE lvc_title,
        lx_msg    TYPE REF TO cx_salv_msg.

  TRY.
      cl_salv_table=>factory(
        IMPORTING r_salv_table = go_alv
        CHANGING  t_table      = gt_end ).

      lo_funcs = go_alv->get_functions( ).
      lo_funcs->set_all( abap_true ).

      lo_layout = go_alv->get_layout( ).
      ls_key-report = sy-repid.
      lo_layout->set_key( ls_key ).
      lo_layout->set_save_restriction( if_salv_c_layout=>restrict_none ).
      IF p_vari IS NOT INITIAL.
        lo_layout->set_initial_layout( p_vari ).
      ENDIF.

      lo_disp = go_alv->get_display_settings( ).
      lv_titulo = 'Usuarios - Endereco Incompleto'.
      lo_disp->set_list_header( lv_titulo ).
      lo_disp->set_striped_pattern( abap_true ).

      lo_sel = go_alv->get_selections( ).
      lo_sel->set_selection_mode( if_salv_c_selection_mode=>row_column ).

      lo_events = go_alv->get_event( ).
      SET HANDLER lcl_handler=>on_double_click FOR lo_events.

      lo_cols = go_alv->get_columns( ).
      lo_cols->set_optimize( abap_true ).

      PERFORM f_set_coluna USING lo_cols 'BNAME'      'Usuario'                'Usuario'       'Usr' 12 abap_true.
      PERFORM f_set_coluna USING lo_cols 'NAME_TEXT'  'Nome Completo'          'Nome Completo' 'Nom' 35 abap_true.
      PERFORM f_set_coluna USING lo_cols 'USTYP_TXT'  'Tipo de Usuario'        'Tipo Usuario'  'TU'  20 abap_true.
      PERFORM f_set_coluna USING lo_cols 'CLASS'      'Grupo de Usuario'       'Grupo'         'Grp' 12 abap_true.
      PERFORM f_set_coluna USING lo_cols 'BLOQUEADO'  'Bloqueado'              'Bloqueado'     'Blq'  4 abap_true.
      PERFORM f_set_coluna USING lo_cols 'QTD_FALTA'  'Qtde de Campos em Branco' 'Qtd.Branco'  'QBr'  6 abap_true.
      PERFORM f_set_coluna USING lo_cols 'FALTANTES'  'Campos em Branco'       'Campos Branco' 'CBr' 60 abap_true.
      PERFORM f_set_coluna USING lo_cols 'NAME_FIRST' 'Nome'                   'Nome'          'Nm'  25 abap_true.
      PERFORM f_set_coluna USING lo_cols 'NAME_LAST'  'Sobrenome'              'Sobrenome'     'Sob' 25 abap_true.
      PERFORM f_set_coluna USING lo_cols 'SMTP_ADDR'  'E-mail'                 'E-mail'        'Eml' 40 abap_true.
      PERFORM f_set_coluna USING lo_cols 'TEL_NUMBER' 'Telefone'               'Telefone'      'Tel' 20 abap_true.
      PERFORM f_set_coluna USING lo_cols 'TEL_EXTENS' 'Ramal'                  'Ramal'         'Ram'  8 abap_true.
      PERFORM f_set_coluna USING lo_cols 'CELULAR'    'Celular'                'Celular'       'Cel' 20 abap_true.
      PERFORM f_set_coluna USING lo_cols 'FAX_NUMBER' 'Fax'                    'Fax'           'Fax' 20 abap_false.
      PERFORM f_set_coluna USING lo_cols 'DEPARTMENT' 'Departamento'           'Departamento'  'Dep' 30 abap_true.
      PERFORM f_set_coluna USING lo_cols 'FUNCAO'     'Funcao'                 'Funcao'        'Fun' 30 abap_true.
      PERFORM f_set_coluna USING lo_cols 'BUILDING'   'Predio'                 'Predio'        'Prd' 12 abap_false.
      PERFORM f_set_coluna USING lo_cols 'FLOOR'      'Andar'                  'Andar'         'And' 10 abap_false.
      PERFORM f_set_coluna USING lo_cols 'ROOMNUMBER' 'Sala'                   'Sala'          'Sal' 10 abap_false.
      PERFORM f_set_coluna USING lo_cols 'STREET'     'Rua (endereco da empresa)' 'Rua'        'Rua' 30 abap_true.
      PERFORM f_set_coluna USING lo_cols 'HOUSE_NUM1' 'Numero'                 'Numero'        'Num' 10 abap_true.
      PERFORM f_set_coluna USING lo_cols 'CITY2'      'Bairro'                 'Bairro'        'Bai' 25 abap_false.
      PERFORM f_set_coluna USING lo_cols 'CITY1'      'Cidade'                 'Cidade'        'Cid' 25 abap_true.
      PERFORM f_set_coluna USING lo_cols 'POST_CODE1' 'CEP'                    'CEP'           'CEP' 12 abap_true.
      PERFORM f_set_coluna USING lo_cols 'REGION'     'UF'                     'UF'            'UF'   4 abap_true.
      PERFORM f_set_coluna USING lo_cols 'COUNTRY'    'Pais'                   'Pais'          'Pai'  4 abap_false.
      PERFORM f_set_coluna USING lo_cols 'STATUS'     'Status da Carga'        'Status'        'St'   3 abap_true.
      PERFORM f_set_coluna USING lo_cols 'MSG'        'Mensagem da Carga'      'Mensagem'      'Msg' 60 abap_true.
      PERFORM f_set_coluna USING lo_cols 'PERSNUMBER' 'Numero da Pessoa'       'Nr.Pessoa'     'NPe' 10 abap_false.
      PERFORM f_set_coluna USING lo_cols 'ADDRNUMBER' 'Numero do Endereco'     'Nr.Endereco'   'NEn' 10 abap_false.

      go_alv->display( ).

    CATCH cx_salv_msg INTO lx_msg.
      MESSAGE lx_msg->get_text( ) TYPE 'E'.
  ENDTRY.

ENDFORM.

"======================================================================
*&--------------------------------------------------------------------*
*& FORM f_set_coluna  - configura textos e largura de coluna ALV
*&--------------------------------------------------------------------*
FORM f_set_coluna
  USING io_cols    TYPE REF TO cl_salv_columns_table
        iv_name    TYPE lvc_fname
        iv_long    TYPE string
        iv_medium  TYPE string
        iv_short   TYPE string
        iv_len     TYPE lvc_outlen
        iv_visible TYPE abap_bool.

  DATA: lo_col   TYPE REF TO cl_salv_column_table,
        lv_long  TYPE scrtext_l,
        lv_med   TYPE scrtext_m,
        lv_short TYPE scrtext_s.

  TRY.
      lo_col ?= io_cols->get_column( iv_name ).
      lv_long  = iv_long.
      lv_med   = iv_medium.
      lv_short = iv_short.
      lo_col->set_long_text(   lv_long  ).
      lo_col->set_medium_text( lv_med   ).
      lo_col->set_short_text(  lv_short ).
      lo_col->set_output_length( iv_len ).
      lo_col->set_visible( iv_visible ).
    CATCH cx_salv_not_found.                           "#EC NO_HANDLER
  ENDTRY.

ENDFORM.
