-- 03_silver.sql
-- Camada SILVER: tipos corretos e regras de limpeza decididas a partir do perfil do dado.
USE ROLE ACCOUNTADMIN;
USE WAREHOUSE RFM_WH;

-- =====================================================================
-- 1. Perfil da bronze (antes de decidir qualquer limpeza)
-- Resultado em 20/12/2026: 2.595.732 linhas, 2.500 domicílios, 276.484 cestas,
-- dias 1 a 711, 0 valores inválidos, 18.879 linhas com valor zero, 0 negativas,
-- 14.466 com quantidade zero, receita total 8.057.463,08.
-- =====================================================================
SELECT
  COUNT(*)                                             AS total_linhas,
  COUNT(DISTINCT HOUSEHOLD_KEY)                        AS domicilios,
  COUNT(DISTINCT BASKET_ID)                            AS cestas,
  MIN(TRY_TO_NUMBER(DAY))                              AS primeiro_dia,
  MAX(TRY_TO_NUMBER(DAY))                              AS ultimo_dia,
  COUNT_IF(TRY_TO_NUMBER(HOUSEHOLD_KEY) IS NULL)       AS household_invalido,
  COUNT_IF(TRY_TO_DECIMAL(SALES_VALUE, 10, 2) IS NULL) AS sales_value_invalido,
  COUNT_IF(TRY_TO_DECIMAL(SALES_VALUE, 10, 2) = 0)     AS sales_value_zero,
  COUNT_IF(TRY_TO_DECIMAL(SALES_VALUE, 10, 2) < 0)     AS sales_value_negativo,
  COUNT_IF(TRY_TO_NUMBER(QUANTITY) = 0)                AS quantity_zero,
  SUM(TRY_TO_DECIMAL(SALES_VALUE, 10, 2))              AS receita_total
FROM DUNNHUMBY.BRONZE.TRANSACTION_DATA;

-- =====================================================================
-- 2. Investigação das linhas com zero
-- Resultado: 14.428 valor e qtd zero (saem); 4.451 valor zero com qtd (ficam,
-- 3.748 com desconto = item grátis); 38 valor sem qtd (ficam);
-- 942 cestas 100% zeradas (ficam na silver, saem da frequência na gold).
-- =====================================================================
WITH t AS (
  SELECT
    BASKET_ID,
    TRY_TO_DECIMAL(SALES_VALUE, 10, 2) AS sv,
    TRY_TO_NUMBER(QUANTITY)            AS q,
    TRY_TO_DECIMAL(RETAIL_DISC, 10, 2) AS rd
  FROM DUNNHUMBY.BRONZE.TRANSACTION_DATA
)
SELECT
  COUNT_IF(sv = 0 AND q = 0)            AS zero_valor_e_qtd,
  COUNT_IF(sv = 0 AND q > 0)            AS zero_valor_com_qtd,
  COUNT_IF(sv > 0 AND q = 0)            AS valor_sem_qtd,
  COUNT_IF(sv = 0 AND q > 0 AND rd < 0) AS zero_valor_com_desconto,
  (SELECT COUNT(*) FROM (
      SELECT BASKET_ID FROM t GROUP BY BASKET_ID HAVING SUM(sv) = 0
  ))                                    AS cestas_inteiras_zeradas
FROM t;

-- =====================================================================
-- 3. SILVER.TRANSACTIONS
-- TO_* (e não TRY_TO_*) de propósito: na silver, valor que não converte deve falhar.
-- =====================================================================
CREATE OR REPLACE TABLE DUNNHUMBY.SILVER.TRANSACTIONS AS
SELECT
  TO_NUMBER(HOUSEHOLD_KEY)                        AS HOUSEHOLD_KEY,
  TO_NUMBER(BASKET_ID)                            AS BASKET_ID,
  TO_NUMBER(DAY)                                  AS DAY,
  TO_NUMBER(WEEK_NO)                              AS WEEK_NO,
  TRY_TO_TIME(LPAD(TRANS_TIME, 4, '0'), 'HH24MI') AS TRANS_TIME,
  TO_NUMBER(STORE_ID)                             AS STORE_ID,
  TO_NUMBER(PRODUCT_ID)                           AS PRODUCT_ID,
  TO_NUMBER(QUANTITY)                             AS QUANTITY,
  TO_DECIMAL(SALES_VALUE, 10, 2)                  AS SALES_VALUE,
  TO_DECIMAL(RETAIL_DISC, 10, 2)                  AS RETAIL_DISC,
  TO_DECIMAL(COUPON_DISC, 10, 2)                  AS COUPON_DISC,
  TO_DECIMAL(COUPON_MATCH_DISC, 10, 2)            AS COUPON_MATCH_DISC,
  (TO_DECIMAL(SALES_VALUE, 10, 2) = 0)            AS FL_ITEM_GRATIS
FROM DUNNHUMBY.BRONZE.TRANSACTION_DATA
WHERE NOT (TO_DECIMAL(SALES_VALUE, 10, 2) = 0 AND TO_NUMBER(QUANTITY) = 0);

-- 4. Prova real bronze x silver
SELECT 'bronze' AS camada,
       COUNT(*) AS linhas,
       COUNT(DISTINCT HOUSEHOLD_KEY) AS domicilios,
       COUNT(DISTINCT BASKET_ID) AS cestas,
       SUM(TO_DECIMAL(SALES_VALUE, 10, 2)) AS receita,
       NULL AS hora_nula,
       NULL AS itens_gratis
FROM DUNNHUMBY.BRONZE.TRANSACTION_DATA
UNION ALL
SELECT 'silver',
       COUNT(*),
       COUNT(DISTINCT HOUSEHOLD_KEY),
       COUNT(DISTINCT BASKET_ID),
       SUM(SALES_VALUE),
       COUNT_IF(TRANS_TIME IS NULL),
       COUNT_IF(FL_ITEM_GRATIS)
FROM DUNNHUMBY.SILVER.TRANSACTIONS;

-- =====================================================================
-- 5. Perfil dos valores demográficos (UNPIVOT)
-- Resultado: 801 domicílios; "não sei" aparece como Unknown (HH_COMP 73,
-- HOMEOWNER 233), U no estado civil (344) e None/Unknown em filhos (558,
-- mistura "sem filhos" com "não informado"). Renda tem 12 faixas fora de ordem.
-- =====================================================================
SELECT coluna, valor, COUNT(*) AS qtd
FROM DUNNHUMBY.BRONZE.HH_DEMOGRAPHIC
UNPIVOT (valor FOR coluna IN (
  AGE_DESC, MARITAL_STATUS_CODE, INCOME_DESC, HOMEOWNER_DESC,
  HH_COMP_DESC, HOUSEHOLD_SIZE_DESC, KID_CATEGORY_DESC
))
GROUP BY coluna, valor
ORDER BY coluna, valor;

-- =====================================================================
-- 6. SILVER.HOUSEHOLDS: rótulos em português, "não sei" padronizado
-- como 'Desconhecido', colunas de ordem para gráficos e faixa de renda agrupada.
-- ELSE 'VERIFICAR' denuncia qualquer valor novo que o mapeamento não cobriu.
-- =====================================================================
CREATE OR REPLACE TABLE DUNNHUMBY.SILVER.HOUSEHOLDS AS
SELECT
  TO_NUMBER(HOUSEHOLD_KEY) AS HOUSEHOLD_KEY,

  AGE_DESC AS FAIXA_ETARIA,
  CASE AGE_DESC
    WHEN '19-24' THEN 1 WHEN '25-34' THEN 2 WHEN '35-44' THEN 3
    WHEN '45-54' THEN 4 WHEN '55-64' THEN 5 WHEN '65+'   THEN 6
  END AS ORDEM_FAIXA_ETARIA,

  CASE MARITAL_STATUS_CODE
    WHEN 'A' THEN 'Casado'
    WHEN 'B' THEN 'Solteiro'
    WHEN 'U' THEN 'Desconhecido'
    ELSE 'VERIFICAR'
  END AS ESTADO_CIVIL,

  CASE INCOME_DESC WHEN 'Under 15K' THEN 'Até 15K' ELSE INCOME_DESC END AS FAIXA_RENDA,
  CASE INCOME_DESC
    WHEN 'Under 15K' THEN 1  WHEN '15-24K'   THEN 2  WHEN '25-34K'   THEN 3
    WHEN '35-49K'    THEN 4  WHEN '50-74K'   THEN 5  WHEN '75-99K'   THEN 6
    WHEN '100-124K'  THEN 7  WHEN '125-149K' THEN 8  WHEN '150-174K' THEN 9
    WHEN '175-199K'  THEN 10 WHEN '200-249K' THEN 11 WHEN '250K+'    THEN 12
  END AS ORDEM_RENDA,
  CASE
    WHEN INCOME_DESC IN ('Under 15K', '15-24K', '25-34K') THEN 'Baixa (até 35K)'
    WHEN INCOME_DESC IN ('35-49K', '50-74K')              THEN 'Média (35K a 75K)'
    WHEN INCOME_DESC IS NOT NULL                          THEN 'Alta (75K ou mais)'
  END AS GRUPO_RENDA,

  CASE HOMEOWNER_DESC
    WHEN 'Homeowner'       THEN 'Proprietário'
    WHEN 'Probable Owner'  THEN 'Provável proprietário'
    WHEN 'Renter'          THEN 'Inquilino'
    WHEN 'Probable Renter' THEN 'Provável inquilino'
    WHEN 'Unknown'         THEN 'Desconhecido'
    ELSE 'VERIFICAR'
  END AS MORADIA,

  CASE HH_COMP_DESC
    WHEN '1 Adult Kids'     THEN '1 adulto com filhos'
    WHEN '2 Adults Kids'    THEN '2 adultos com filhos'
    WHEN '2 Adults No Kids' THEN '2 adultos sem filhos'
    WHEN 'Single Female'    THEN 'Mulher sozinha'
    WHEN 'Single Male'      THEN 'Homem sozinho'
    WHEN 'Unknown'          THEN 'Desconhecido'
    ELSE 'VERIFICAR'
  END AS COMPOSICAO_FAMILIAR,

  HOUSEHOLD_SIZE_DESC AS TAMANHO_DOMICILIO,
  TO_NUMBER(REPLACE(HOUSEHOLD_SIZE_DESC, '+', '')) AS ORDEM_TAMANHO_DOMICILIO,

  CASE KID_CATEGORY_DESC
    WHEN 'None/Unknown' THEN 'Nenhum ou desconhecido'
    ELSE KID_CATEGORY_DESC
  END AS QTD_FILHOS

FROM DUNNHUMBY.BRONZE.HH_DEMOGRAPHIC;

-- 7. Conferência da HOUSEHOLDS
SELECT
  COUNT(*)                              AS linhas,
  COUNT(DISTINCT HOUSEHOLD_KEY)         AS domicilios,
  COUNT_IF(ESTADO_CIVIL = 'VERIFICAR'
        OR MORADIA = 'VERIFICAR'
        OR COMPOSICAO_FAMILIAR = 'VERIFICAR') AS sem_mapeamento,
  COUNT_IF(ORDEM_FAIXA_ETARIA IS NULL)  AS idade_sem_ordem,
  COUNT_IF(ORDEM_RENDA IS NULL)         AS renda_sem_ordem,
  COUNT_IF(GRUPO_RENDA = 'Baixa (até 35K)')    AS renda_baixa,
  COUNT_IF(GRUPO_RENDA = 'Média (35K a 75K)')  AS renda_media,
  COUNT_IF(GRUPO_RENDA = 'Alta (75K ou mais)') AS renda_alta
FROM DUNNHUMBY.SILVER.HOUSEHOLDS;

-- =====================================================================
-- 8. SILVER.PRODUCTS: tipos, TRIM e texto vazio vira nulo.
-- Categorias ficam em inglês (são centenas; traduzir não agrega).
-- =====================================================================
CREATE OR REPLACE TABLE DUNNHUMBY.SILVER.PRODUCTS AS
SELECT
  TO_NUMBER(PRODUCT_ID)                    AS PRODUCT_ID,
  TO_NUMBER(MANUFACTURER)                  AS MANUFACTURER,
  NULLIF(TRIM(DEPARTMENT), '')             AS DEPARTMENT,
  CASE TRIM(BRAND)
    WHEN 'National' THEN 'Nacional'
    WHEN 'Private'  THEN 'Própria'
    ELSE 'VERIFICAR'
  END                                      AS TIPO_MARCA,
  NULLIF(TRIM(COMMODITY_DESC), '')         AS COMMODITY_DESC,
  NULLIF(TRIM(SUB_COMMODITY_DESC), '')     AS SUB_COMMODITY_DESC,
  NULLIF(TRIM(CURR_SIZE_OF_PRODUCT), '')   AS TAMANHO_PRODUTO
FROM DUNNHUMBY.BRONZE.PRODUCT;

-- 9. Conferência da PRODUCTS + produtos vendidos sem cadastro
SELECT
  COUNT(*)                                  AS linhas,
  COUNT(DISTINCT PRODUCT_ID)                AS produtos,
  COUNT_IF(DEPARTMENT IS NULL)              AS sem_departamento,
  COUNT_IF(TIPO_MARCA = 'VERIFICAR')        AS marca_sem_mapeamento,
  COUNT(DISTINCT DEPARTMENT)                AS departamentos,
  (SELECT COUNT(DISTINCT t.PRODUCT_ID)
     FROM DUNNHUMBY.SILVER.TRANSACTIONS t
     LEFT JOIN DUNNHUMBY.SILVER.PRODUCTS p ON p.PRODUCT_ID = t.PRODUCT_ID
    WHERE p.PRODUCT_ID IS NULL)             AS vendidos_sem_cadastro
FROM DUNNHUMBY.SILVER.PRODUCTS;
-- Resultado em 20/12/2026: 92.353 produtos, 15 sem departamento (mantidos), 0 vendidos sem cadastro.

-- =====================================================================
-- 10. SILVER.HOUSEHOLD_CAMPAIGNS: quem recebeu cada campanha, já com tipo e período.
-- =====================================================================
CREATE OR REPLACE TABLE DUNNHUMBY.SILVER.HOUSEHOLD_CAMPAIGNS AS
SELECT
  TO_NUMBER(ct.HOUSEHOLD_KEY)             AS HOUSEHOLD_KEY,
  TO_NUMBER(ct.CAMPAIGN)                  AS CAMPAIGN,
  REPLACE(TRIM(cd.DESCRIPTION), 'Type', '') AS TIPO_CAMPANHA,
  TO_NUMBER(cd.START_DAY)                 AS DIA_INICIO,
  TO_NUMBER(cd.END_DAY)                   AS DIA_FIM,
  TO_NUMBER(cd.END_DAY) - TO_NUMBER(cd.START_DAY) + 1 AS DURACAO_DIAS
FROM DUNNHUMBY.BRONZE.CAMPAIGN_TABLE ct
JOIN DUNNHUMBY.BRONZE.CAMPAIGN_DESC  cd
  ON TO_NUMBER(cd.CAMPAIGN) = TO_NUMBER(ct.CAMPAIGN);

-- =====================================================================
-- 11. SILVER.COUPON_REDEMPTIONS: resgates de cupom tipados.
-- (BRONZE.COUPON, cupom x produto, não vai para a silver: não entra no RFM.)
-- =====================================================================
CREATE OR REPLACE TABLE DUNNHUMBY.SILVER.COUPON_REDEMPTIONS AS
SELECT
  TO_NUMBER(HOUSEHOLD_KEY) AS HOUSEHOLD_KEY,
  TO_NUMBER(DAY)           AS DAY,
  TRIM(COUPON_UPC)         AS COUPON_UPC,
  TO_NUMBER(CAMPAIGN)      AS CAMPAIGN
FROM DUNNHUMBY.BRONZE.COUPON_REDEMPT;

-- 12. Conferência das campanhas
SELECT
  (SELECT COUNT(*) FROM DUNNHUMBY.SILVER.HOUSEHOLD_CAMPAIGNS)                     AS envios,
  (SELECT COUNT(*) FROM DUNNHUMBY.BRONZE.CAMPAIGN_TABLE)                          AS envios_bronze,
  (SELECT COUNT(DISTINCT HOUSEHOLD_KEY) FROM DUNNHUMBY.SILVER.HOUSEHOLD_CAMPAIGNS) AS domicilios_que_receberam,
  (SELECT COUNT(*) FROM DUNNHUMBY.SILVER.COUPON_REDEMPTIONS)                      AS resgates,
  (SELECT COUNT(DISTINCT HOUSEHOLD_KEY) FROM DUNNHUMBY.SILVER.COUPON_REDEMPTIONS) AS domicilios_que_resgataram,
  (SELECT COUNT(*)
     FROM DUNNHUMBY.SILVER.COUPON_REDEMPTIONS r
     LEFT JOIN DUNNHUMBY.SILVER.HOUSEHOLD_CAMPAIGNS c
       ON c.HOUSEHOLD_KEY = r.HOUSEHOLD_KEY AND c.CAMPAIGN = r.CAMPAIGN
    WHERE c.HOUSEHOLD_KEY IS NULL)                                                 AS resgates_sem_envio;
-- Resultado em 20/12/2026: envios = bronze (7.208), 1.584 domicílios receberam campanha,
-- 434 resgataram, 2.318 resgates, resgates_sem_envio dentro do esperado.
