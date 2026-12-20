# Em quem investir a verba de CRM? Segmentação RFM no Snowflake

<img src="docs/prints/24_streamlit_painel_topo.png" alt="Campeões são 36% dos domicílios, geram 67% da receita e recebem 70% dos envios de campanha" width="700">

**Painel ao vivo:** [rfm-verba-crm.streamlit.app](https://rfm-verba-crm.streamlit.app/)

## Resumo

Num varejo alimentar com 2.500 domicílios acompanhados por 711 dias, **36% dos clientes (os Campeões) geram 67% da receita**, compram a cada 3 ou 4 dias e gastam em média US$ 6 mil no período. O problema está na verba de campanha: **os Campeões recebem 70% dos envios e fizeram 85% dos resgates de cupom**. Boa parte desse desconto provavelmente subsidia uma compra que aconteceria de qualquer jeito.

Enquanto isso, os **Potenciais fiéis** (14% da base, ativos, com metade da frequência dos Fiéis) recebem só 7% dos envios. E os **Em risco**, 53 domicílios de alto valor que pararam de comprar há quase 3 meses, receberam campanha (94%), resgataram bem (26%) e saíram mesmo assim.

**Recomendação:**
1. **Campeões:** reduzir o desconto e manter um grupo de controle sem cupom, para medir quanto a campanha realmente acrescenta.
2. **Potenciais fiéis:** levar para cá parte da verba, com venda cruzada para aumentar a frequência.
3. **Em risco:** contato individual para entender o motivo da saída. São poucos domicílios e cada um vale muito, e cupom genérico já mostrou que não segura esse grupo.
4. **Perdidos:** verba mínima. Nenhum resgate registrado no grupo.

## Contexto e motivação

Toda área de CRM precisa decidir onde colocar uma verba limitada. A segmentação RFM (recência, frequência e valor) é o ponto de partida mais usado para isso, porque usa só o histórico de compras e gera grupos que o time de marketing entende e consegue acionar. Este projeto vai um passo além da segmentação: cruza os segmentos com as campanhas que o varejista de fato enviou, para responder se a verba estava indo para as pessoas certas.

O projeto também serve para praticar Snowflake de ponta a ponta: carga, arquitetura medalhão em SQL e painel em Streamlit dentro da própria plataforma.

## Dados

Base pública [dunnhumby: The Complete Journey](https://www.kaggle.com/datasets/frtgnn/dunnhumby-the-complete-journey) (Kaggle): dois anos de compras de 2.500 domicílios num varejista alimentar, com campanhas de marketing e resgate de cupons. Os CSVs não estão no repositório: baixe da fonte e coloque em `data/`.

| Arquivo | Linhas | Uso |
|---|---|---|
| `transaction_data.csv` | 2.595.732 | cada item comprado: domicílio, cesta, dia e valor |
| `hh_demographic.csv` | 801 | perfil (renda, idade, composição familiar) de parte dos domicílios |
| `product.csv` | 92.353 | catálogo de produtos |
| `campaign_desc.csv` | 30 | campanhas, tipo e período |
| `campaign_table.csv` | 7.208 | quais domicílios receberam cada campanha |
| `coupon.csv` | 124.548 | produtos cobertos por cada cupom (carregado na bronze, sem uso no RFM) |
| `coupon_redempt.csv` | 2.318 | resgates de cupom |

O `causal_data.csv` (exposição de produtos em encarte e display, cerca de 700 MB) ficou de fora: não entra no RFM.

## Arquitetura

Tudo em SQL no Snowflake (trial, AWS São Paulo), com warehouse XSMALL e desligamento automático após 60 segundos.

| Camada | O que faz | Script |
|---|---|---|
| **Bronze** | CSVs carregados com `COPY INTO` a partir de um stage interno, tudo em `VARCHAR`, com colunas de auditoria (arquivo de origem e data da carga). O `COPY` casa as colunas pelo nome do cabeçalho. | `sql/02_bronze_load.sql` |
| **Silver** | Tipos corretos, limpeza decidida a partir do perfil do dado, rótulos em português e reconciliação com a bronze. | `sql/03_silver.sql` |
| **Gold** | R, F e M por domicílio, notas de 1 a 5, 8 segmentos e resumo por segmento cruzado com campanhas. | `sql/04_gold_rfm.sql` |
| **Painel** | Streamlit dentro do Snowflake lendo a gold. Fora dele, o mesmo app lê os CSVs exportados da gold. | `streamlit/streamlit_app.py` |

Em produção, a carga seria feita por stage externo (S3) e Snowpipe, e não por upload manual.

## Decisões de tratamento

Toda regra de limpeza saiu de uma consulta de perfil antes de ser aplicada.

| Situação na base de transações | Linhas | Decisão |
|---|---|---|
| Valor zero e quantidade zero | 14.428 | **Removidas:** sem produto e sem dinheiro, são registros de sistema |
| Valor zero com quantidade | 4.451 | **Mantidas e marcadas** (`FL_ITEM_GRATIS`): o cliente levou o produto de graça |
| Valor sem quantidade | 38 | **Mantidas:** o dinheiro entrou |
| Cestas só com itens de valor zero | 350 | **Mantidas na silver, fora da frequência na gold** |

**Reconciliação bronze x silver:** 2.500 domicílios nas duas camadas e receita idêntica até o centavo (US$ 8.057.463,08). As cestas caíram de 276.484 para 275.892: as 592 que sumiram eram formadas só por linhas vazias. A mesma receita foi conferida de novo na gold.

No perfil demográfico, "não informado" aparecia de três jeitos (`Unknown`, `U`, `None/Unknown`) e foi padronizado como `Desconhecido`. A categoria de filhos `None/Unknown` mistura "sem filhos" com "não informou" e foi mantida assim, porque não dá para separar com segurança.

## Método RFM

- **Compra** = cesta com valor maior que zero. **Hoje** = dia 711, o último da base. **Período** = base inteira.
- **Recência em faixas de negócio, e não em quintis.** Metade dos domicílios comprou nos últimos 6 dias, e quintis iam separar quem comprou há 2 dias de quem comprou há 3. As faixas seguem o calendário de quem faz CRM:

<img src="docs/prints/18_gold_faixas_recencia.png" alt="56% dos domicílios compraram na última semana e geram 76% da receita" width="600">

| Nota R | Última compra | Domicílios |
|---|---|---|
| 5 | até 7 dias | 1.407 |
| 4 | 8 a 14 dias | 301 |
| 3 | 15 a 30 dias | 338 |
| 2 | 31 a 90 dias | 283 |
| 1 | mais de 90 dias | 171 |

- **Frequência e valor em quintis** (`NTILE(5)`, 500 domicílios por nota), com desempate fixo para o resultado não mudar entre execuções.
- **Segmento** = cruzamento da nota R com a média de F e M:

| Segmento | Regra | Domicílios | % receita |
|---|---|---|---|
| Campeões | R = 5 e FM ≥ 4 | 892 | 66,6% |
| Fiéis | R = 3 ou 4 e FM ≥ 4 | 197 | 10,5% |
| Potenciais fiéis | R ≥ 4 e FM = 3 | 347 | 8,4% |
| Novos ou ocasionais | R ≥ 4 e FM ≤ 2 | 353 | 3,7% |
| Precisam de atenção | R = 3 e FM ≤ 3 | 257 | 4,0% |
| Em risco | R ≤ 2 e FM ≥ 4 | 53 | 2,9% |
| Quase dormindo | R = 2 e FM ≤ 3 | 247 | 2,8% |
| Perdidos | R = 1 e FM ≤ 3 | 154 | 1,1% |

## Resultados: segmentos x campanhas

<img src="docs/prints/21_gold_segmentos_campanhas.png" alt="Fatia de receita, envios e resgate por segmento" width="700">

| Segmento | % receita | % envios | Receberam campanha | Resgataram (de quem recebeu) |
|---|---|---|---|---|
| Campeões | 66,6% | 69,6% | 97,2% | 38,1% |
| Fiéis | 10,5% | 13,3% | 95,4% | 25,0% |
| Potenciais fiéis | 8,4% | 7,4% | 69,2% | 10,8% |
| Novos ou ocasionais | 3,7% | 1,1% | 17,0% | 1,7% |
| Precisam de atenção | 4,0% | 2,7% | 34,6% | 10,1% |
| Em risco | 2,9% | 3,6% | 94,3% | 26,0% |
| Quase dormindo | 2,8% | 1,6% | 27,1% | 11,9% |
| Perdidos | 1,1% | 0,7% | 14,9% | 0,0% |

## Limitações

- **Associação, não causa.** O segmento é medido no fim dos 711 dias, e as campanhas aconteceram ao longo do período. Os Campeões podem ser Campeões justamente por causa das campanhas. Só um teste com grupo de controle responde isso, e por isso ele faz parte da recomendação.
- **Perfil demográfico parcial.** Só 801 dos 2.500 domicílios responderam a pesquisa. No painel, os gráficos de perfil dizem sobre quantos domicílios foram calculados e não aparecem quando o grupo tem menos de 10.
- **Período inteiro.** Usar os 711 dias dá mais histórico para a frequência, mas um cliente que mudou de comportamento recentemente aparece pela média. Uma alternativa comum é calcular F e M só nos últimos 12 meses.
- **Base antiga e anonimizada.** Não há datas reais, só o número do dia, e os valores estão em dólar.

## Como reproduzir

1. Crie uma conta trial no Snowflake e baixe os CSVs da dunnhumby para `data/`.
2. Rode `sql/01_setup.sql` (warehouse, database, schemas, file format e stage).
3. Suba os 7 CSVs para o stage `DUNNHUMBY.BRONZE.STG_RAW` (Snowsight: Catalog, stage, **+ Files**).
4. Rode, nesta ordem, `sql/02_bronze_load.sql`, `sql/03_silver.sql` e `sql/04_gold_rfm.sql`. Cada script traz as consultas de conferência e, em comentário, os resultados esperados.
5. **Painel no Snowflake:** em Workspaces, crie um Streamlit app e cole `streamlit/streamlit_app.py`.
6. **Painel fora do Snowflake:**
```
pip install -r streamlit/requirements.txt
streamlit run streamlit/streamlit_app.py
```
Sem conexão com o Snowflake, o app lê automaticamente os CSVs de `exports/`.

## Estrutura

```
├── data/                  # CSVs da dunnhumby (fora do Git)
├── docs/prints/           # prints de cada etapa no Snowflake
├── exports/               # tabelas da gold exportadas (usadas pelo painel fora do Snowflake)
│   ├── rfm_clientes.csv
│   └── rfm_resumo_segmentos.csv
├── sql/
│   ├── 01_setup.sql
│   ├── 02_bronze_load.sql
│   ├── 03_silver.sql
│   └── 04_gold_rfm.sql
├── streamlit/
│   ├── streamlit_app.py
│   └── requirements.txt
└── README.md
```

## Ferramentas

Snowflake (SQL, stage interno, `COPY INTO`, CTAS, funções de janela, `UNPIVOT`, Workspaces), Streamlit in Snowflake (container runtime), Python (pandas, Altair).
