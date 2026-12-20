-- 04_gold_rfm.sql
-- Camada GOLD: métricas RFM por domicílio, notas, segmentos e resumo para o painel.
USE ROLE ACCOUNTADMIN;
USE WAREHOUSE RFM_WH;

-- =====================================================================
-- 1. GOLD.RFM_BASE: R, F e M "crus" por domicílio
-- Decisões:
--  * Compra = cesta com valor > 0 (as 350 cestas só com itens grátis não contam).
--  * Dia de referência ("hoje") = último dia da base (711).
--  * Período = base inteira (711 dias).
-- =====================================================================
CREATE OR REPLACE TABLE DUNNHUMBY.GOLD.RFM_BASE AS
WITH cestas AS (
  SELECT
    HOUSEHOLD_KEY,
    BASKET_ID,
    MIN(DAY)         AS DAY,
    SUM(SALES_VALUE) AS VALOR_CESTA
  FROM DUNNHUMBY.SILVER.TRANSACTIONS
  GROUP BY HOUSEHOLD_KEY, BASKET_ID
  HAVING SUM(SALES_VALUE) > 0
),
ref AS (
  SELECT MAX(DAY) AS DIA_REFERENCIA FROM DUNNHUMBY.SILVER.TRANSACTIONS
)
SELECT
  c.HOUSEHOLD_KEY,
  MIN(c.DAY)                               AS PRIMEIRA_COMPRA_DIA,
  MAX(c.DAY)                               AS ULTIMA_COMPRA_DIA,
  ref.DIA_REFERENCIA - MAX(c.DAY)          AS RECENCIA_DIAS,
  COUNT(*)                                 AS FREQUENCIA_COMPRAS,
  SUM(c.VALOR_CESTA)                       AS VALOR_TOTAL,
  ROUND(SUM(c.VALOR_CESTA) / COUNT(*), 2)  AS TICKET_MEDIO
FROM cestas c
CROSS JOIN ref
GROUP BY c.HOUSEHOLD_KEY, ref.DIA_REFERENCIA;

-- 2. Conferência da RFM_BASE
SELECT
  COUNT(*)                                  AS domicilios,
  SUM(FREQUENCIA_COMPRAS)                   AS compras,
  SUM(VALOR_TOTAL)                          AS receita,
  MIN(RECENCIA_DIAS)                        AS recencia_min,
  MEDIAN(RECENCIA_DIAS)                     AS recencia_mediana,
  MAX(RECENCIA_DIAS)                        AS recencia_max,
  MIN(FREQUENCIA_COMPRAS)                   AS freq_min,
  MEDIAN(FREQUENCIA_COMPRAS)                AS freq_mediana,
  MAX(FREQUENCIA_COMPRAS)                   AS freq_max,
  MIN(VALOR_TOTAL)                          AS valor_min,
  MEDIAN(VALOR_TOTAL)                       AS valor_mediana,
  MAX(VALOR_TOTAL)                          AS valor_max
FROM DUNNHUMBY.GOLD.RFM_BASE;
-- Resultado em 20/12/2026: 2.500 domicílios, 275.542 compras, receita 8.057.463,08;
-- recência mediana 6 dias (máx 657), frequência mediana 78 (1 a 1.298),
-- valor mediano 2.157,75 (máx 38.319,79).

-- =====================================================================
-- 3. Recência em faixas de negócio (justifica a nota R por faixa, não por quintil)
-- Resultado: até 7 dias 56,3% dos domicílios e 75,7% da receita; 8-14 12,0%/9,4%;
-- 15-30 13,5%/8,1%; 31-90 11,3%/4,9%; 91-180 4,1%/1,5%; >180 2,7%/0,5%.
-- =====================================================================
SELECT
  CASE
    WHEN RECENCIA_DIAS <= 7   THEN '1. até 7 dias'
    WHEN RECENCIA_DIAS <= 14  THEN '2. 8 a 14 dias'
    WHEN RECENCIA_DIAS <= 30  THEN '3. 15 a 30 dias'
    WHEN RECENCIA_DIAS <= 90  THEN '4. 31 a 90 dias'
    WHEN RECENCIA_DIAS <= 180 THEN '5. 91 a 180 dias'
    ELSE                           '6. mais de 180 dias'
  END                                                       AS faixa_recencia,
  COUNT(*)                                                  AS domicilios,
  ROUND(100 * RATIO_TO_REPORT(COUNT(*)) OVER (), 1)         AS pct_domicilios,
  ROUND(100 * RATIO_TO_REPORT(SUM(VALOR_TOTAL)) OVER (), 1) AS pct_receita
FROM DUNNHUMBY.GOLD.RFM_BASE
GROUP BY 1
ORDER BY 1;

-- =====================================================================
-- 4. GOLD.RFM_SCORES: notas de 1 a 5
--  * R por faixa de negócio (91+ dias juntos na nota 1).
--  * F e M por quintil (NTILE), com desempate fixo para o resultado não variar entre execuções.
-- =====================================================================
CREATE OR REPLACE TABLE DUNNHUMBY.GOLD.RFM_SCORES AS
SELECT
  b.*,
  CASE
    WHEN RECENCIA_DIAS <= 7  THEN 5
    WHEN RECENCIA_DIAS <= 14 THEN 4
    WHEN RECENCIA_DIAS <= 30 THEN 3
    WHEN RECENCIA_DIAS <= 90 THEN 2
    ELSE 1
  END                                                                   AS NOTA_R,
  NTILE(5) OVER (ORDER BY FREQUENCIA_COMPRAS, VALOR_TOTAL, HOUSEHOLD_KEY) AS NOTA_F,
  NTILE(5) OVER (ORDER BY VALOR_TOTAL, FREQUENCIA_COMPRAS, HOUSEHOLD_KEY) AS NOTA_M
FROM DUNNHUMBY.GOLD.RFM_BASE b;

-- 5. Conferência: quantos domicílios em cada nota
SELECT 'R' AS eixo, NOTA_R AS nota, COUNT(*) AS domicilios FROM DUNNHUMBY.GOLD.RFM_SCORES GROUP BY 1, 2
UNION ALL
SELECT 'F', NOTA_F, COUNT(*) FROM DUNNHUMBY.GOLD.RFM_SCORES GROUP BY 1, 2
UNION ALL
SELECT 'M', NOTA_M, COUNT(*) FROM DUNNHUMBY.GOLD.RFM_SCORES GROUP BY 1, 2
ORDER BY eixo, nota;
-- Resultado em 20/12/2026: R = 1.407 / 301 / 338 / 283 / 171 (notas 5 a 1); F e M com 500 em cada nota.

-- =====================================================================
-- 6. GOLD.RFM_CLIENTES: segmento por domicílio + perfil demográfico (para o painel)
-- NOTA_FM = média de F e M arredondada (3,5 vira 4). Regras avaliadas em ordem:
--   R=5 e FM>=4 -> Campeões | R 3-4 e FM>=4 -> Fiéis | R<=2 e FM>=4 -> Em risco
--   R>=4 e FM=3 -> Potenciais fiéis | R>=4 e FM<=2 -> Novos ou ocasionais
--   R=3 e FM<=3 -> Precisam de atenção | R=2 e FM<=3 -> Quase dormindo | R=1 e FM<=3 -> Perdidos
-- =====================================================================
CREATE OR REPLACE TABLE DUNNHUMBY.GOLD.RFM_CLIENTES AS
WITH s AS (
  SELECT *, ROUND((NOTA_F + NOTA_M) / 2.0)::INT AS NOTA_FM
  FROM DUNNHUMBY.GOLD.RFM_SCORES
),
seg AS (
  SELECT
    s.*,
    CASE
      WHEN NOTA_R = 5            AND NOTA_FM >= 4 THEN 'Campeões'
      WHEN NOTA_R IN (3, 4)      AND NOTA_FM >= 4 THEN 'Fiéis'
      WHEN NOTA_R <= 2           AND NOTA_FM >= 4 THEN 'Em risco'
      WHEN NOTA_R >= 4           AND NOTA_FM = 3  THEN 'Potenciais fiéis'
      WHEN NOTA_R >= 4           AND NOTA_FM <= 2 THEN 'Novos ou ocasionais'
      WHEN NOTA_R = 3            AND NOTA_FM <= 3 THEN 'Precisam de atenção'
      WHEN NOTA_R = 2            AND NOTA_FM <= 3 THEN 'Quase dormindo'
      WHEN NOTA_R = 1            AND NOTA_FM <= 3 THEN 'Perdidos'
      ELSE 'VERIFICAR'
    END AS SEGMENTO
  FROM s
)
SELECT
  seg.*,
  CASE SEGMENTO
    WHEN 'Campeões'            THEN 1 WHEN 'Fiéis'               THEN 2
    WHEN 'Potenciais fiéis'    THEN 3 WHEN 'Novos ou ocasionais' THEN 4
    WHEN 'Precisam de atenção' THEN 5 WHEN 'Em risco'            THEN 6
    WHEN 'Quase dormindo'      THEN 7 WHEN 'Perdidos'            THEN 8
  END                                    AS ORDEM_SEGMENTO,
  CONCAT(NOTA_R, NOTA_F, NOTA_M)         AS CODIGO_RFM,
  (h.HOUSEHOLD_KEY IS NOT NULL)          AS FL_TEM_DEMOGRAFIA,
  h.FAIXA_ETARIA, h.ORDEM_FAIXA_ETARIA,
  h.GRUPO_RENDA, h.FAIXA_RENDA, h.ORDEM_RENDA,
  h.ESTADO_CIVIL, h.MORADIA, h.COMPOSICAO_FAMILIAR,
  h.TAMANHO_DOMICILIO, h.QTD_FILHOS
FROM seg
LEFT JOIN DUNNHUMBY.SILVER.HOUSEHOLDS h
  ON h.HOUSEHOLD_KEY = seg.HOUSEHOLD_KEY;

-- 7. Conferência: tamanho e peso de cada segmento
SELECT
  ORDEM_SEGMENTO,
  SEGMENTO,
  COUNT(*)                                                  AS domicilios,
  ROUND(100 * RATIO_TO_REPORT(COUNT(*)) OVER (), 1)         AS pct_domicilios,
  ROUND(100 * RATIO_TO_REPORT(SUM(VALOR_TOTAL)) OVER (), 1) AS pct_receita,
  ROUND(AVG(RECENCIA_DIAS), 0)                              AS recencia_media,
  ROUND(AVG(FREQUENCIA_COMPRAS), 0)                         AS freq_media,
  ROUND(AVG(VALOR_TOTAL), 0)                                AS valor_medio
FROM DUNNHUMBY.GOLD.RFM_CLIENTES
GROUP BY ORDEM_SEGMENTO, SEGMENTO
ORDER BY ORDEM_SEGMENTO;
-- Resultado em 20/12/2026 (domicílios | % dom | % receita | recência | freq | valor médio):
-- Campeões 892 | 35,7 | 66,6 | 2 | 201 | 6.017
-- Fiéis 197 | 7,9 | 10,5 | 15 | 139 | 4.302
-- Potenciais fiéis 347 | 13,9 | 8,4 | 5 | 74 | 1.941
-- Novos ou ocasionais 353 | 14,1 | 3,7 | 5 | 35 | 841
-- Precisam de atenção 257 | 10,3 | 4,0 | 21 | 44 | 1.249
-- Em risco 53 | 2,1 | 2,9 | 82 | 147 | 4.406
-- Quase dormindo 247 | 9,9 | 2,8 | 53 | 33 | 922
-- Perdidos 154 | 6,2 | 1,1 | 213 | 23 | 586

-- =====================================================================
-- 8. GOLD.RFM_RESUMO_SEGMENTOS: uma linha por segmento, com valor e campanhas.
-- Compara a fatia da receita com a fatia dos envios de campanha.
-- Limitação: o segmento é medido no fim do período e as campanhas ocorreram ao longo
-- dele; a comparação mostra associação, não efeito causal da campanha.
-- =====================================================================
CREATE OR REPLACE TABLE DUNNHUMBY.GOLD.RFM_RESUMO_SEGMENTOS AS
WITH camp AS (
  SELECT HOUSEHOLD_KEY, COUNT(*) AS CAMPANHAS_RECEBIDAS
  FROM DUNNHUMBY.SILVER.HOUSEHOLD_CAMPAIGNS
  GROUP BY HOUSEHOLD_KEY
),
resg AS (
  SELECT HOUSEHOLD_KEY, COUNT(*) AS CUPONS_RESGATADOS
  FROM DUNNHUMBY.SILVER.COUPON_REDEMPTIONS
  GROUP BY HOUSEHOLD_KEY
)
SELECT
  c.ORDEM_SEGMENTO,
  c.SEGMENTO,
  COUNT(*)                                                         AS DOMICILIOS,
  ROUND(100 * RATIO_TO_REPORT(COUNT(*)) OVER (), 1)                AS PCT_DOMICILIOS,
  SUM(c.VALOR_TOTAL)                                               AS RECEITA,
  ROUND(100 * RATIO_TO_REPORT(SUM(c.VALOR_TOTAL)) OVER (), 1)      AS PCT_RECEITA,
  ROUND(AVG(c.RECENCIA_DIAS), 0)                                   AS RECENCIA_MEDIA,
  ROUND(AVG(c.FREQUENCIA_COMPRAS), 0)                              AS FREQUENCIA_MEDIA,
  ROUND(AVG(c.VALOR_TOTAL), 2)                                     AS VALOR_MEDIO,
  ROUND(SUM(c.VALOR_TOTAL) / SUM(c.FREQUENCIA_COMPRAS), 2)         AS TICKET_MEDIO,
  COUNT_IF(camp.HOUSEHOLD_KEY IS NOT NULL)                         AS RECEBERAM_CAMPANHA,
  ROUND(100 * COUNT_IF(camp.HOUSEHOLD_KEY IS NOT NULL) / COUNT(*), 1) AS PCT_RECEBERAM,
  SUM(COALESCE(camp.CAMPANHAS_RECEBIDAS, 0))                       AS ENVIOS,
  ROUND(100 * RATIO_TO_REPORT(SUM(COALESCE(camp.CAMPANHAS_RECEBIDAS, 0))) OVER (), 1) AS PCT_ENVIOS,
  COUNT_IF(resg.HOUSEHOLD_KEY IS NOT NULL)                         AS RESGATARAM,
  ROUND(100 * COUNT_IF(resg.HOUSEHOLD_KEY IS NOT NULL)
        / NULLIF(COUNT_IF(camp.HOUSEHOLD_KEY IS NOT NULL), 0), 1)  AS PCT_RESGATE_ENTRE_QUEM_RECEBEU,
  SUM(COALESCE(resg.CUPONS_RESGATADOS, 0))                         AS CUPONS_RESGATADOS
FROM DUNNHUMBY.GOLD.RFM_CLIENTES c
LEFT JOIN camp ON camp.HOUSEHOLD_KEY = c.HOUSEHOLD_KEY
LEFT JOIN resg ON resg.HOUSEHOLD_KEY = c.HOUSEHOLD_KEY
GROUP BY c.ORDEM_SEGMENTO, c.SEGMENTO;

-- 9. Leitura do resumo: receita x envios x resgate
SELECT
  SEGMENTO, DOMICILIOS, PCT_RECEITA, PCT_ENVIOS,
  PCT_RECEBERAM, PCT_RESGATE_ENTRE_QUEM_RECEBEU, CUPONS_RESGATADOS
FROM DUNNHUMBY.GOLD.RFM_RESUMO_SEGMENTOS
ORDER BY ORDEM_SEGMENTO;
