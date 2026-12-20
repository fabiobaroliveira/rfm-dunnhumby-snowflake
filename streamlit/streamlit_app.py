# Painel RFM: "Em quem investir a verba de CRM?"
# Roda em dois lugares:
#   1) dentro do Snowflake (Streamlit in Snowflake): lê as tabelas da camada GOLD;
#   2) fora dele (Streamlit Community Cloud ou local): lê os CSVs exportados da GOLD em exports/.
from pathlib import Path

import altair as alt
import pandas as pd
import streamlit as st

st.set_page_config(page_title="Em quem investir a verba de CRM?", layout="wide")

PASTA_EXPORTS = Path(__file__).resolve().parent.parent / "exports"


@st.cache_data(ttl=3600)
def carregar_dados():
    """Tenta o Snowflake; se não houver conexão, usa os CSVs exportados."""
    try:
        conn = st.connection("snowflake")
        resumo = conn.query("SELECT * FROM DUNNHUMBY.GOLD.RFM_RESUMO_SEGMENTOS ORDER BY ORDEM_SEGMENTO")
        clientes = conn.query("SELECT * FROM DUNNHUMBY.GOLD.RFM_CLIENTES")
        origem = "tabelas da camada gold no Snowflake"
    except Exception:
        resumo = pd.read_csv(PASTA_EXPORTS / "rfm_resumo_segmentos.csv")
        clientes = pd.read_csv(PASTA_EXPORTS / "rfm_clientes.csv")
        origem = "CSVs exportados da camada gold"
    # Padroniza a flag (no CSV ela pode vir como texto "true"/"false")
    clientes["FL_TEM_DEMOGRAFIA"] = clientes["FL_TEM_DEMOGRAFIA"].astype(str).str.lower().eq("true")
    return resumo.sort_values("ORDEM_SEGMENTO"), clientes, origem


resumo, clientes, origem = carregar_dados()


def br(valor, casas=0):
    """Formata número no padrão brasileiro: 1.234,5 (sem valor vira traço)"""
    if pd.isna(valor):
        return "–"
    texto = f"{float(valor):,.{casas}f}"
    return texto.replace(",", "X").replace(".", ",").replace("X", ".")


# ---------- Cabeçalho ----------
st.title("Em quem investir a verba de CRM?")
st.caption(
    "Segmentação RFM de 2.500 domicílios · base dunnhumby The Complete Journey "
    "(711 dias) · bronze, silver e gold em SQL no Snowflake"
)
st.caption(f"Fonte dos dados nesta execução: {origem}.")

# ---------- Indicadores do topo ----------
campeoes = resumo[resumo["SEGMENTO"] == "Campeões"].iloc[0]

c1, c2, c3, c4 = st.columns(4)
c1.metric("Domicílios", br(resumo["DOMICILIOS"].sum()))
c2.metric("Receita total", f"US$ {br(float(resumo['RECEITA'].sum()) / 1e6, 2)} mi")
c3.metric("Campeões: fatia da receita", f"{br(campeoes['PCT_RECEITA'], 1)}%")
c4.metric("Campeões: fatia dos envios de campanha", f"{br(campeoes['PCT_ENVIOS'], 1)}%")

st.divider()

# ---------- Gráfico principal: receita x envios por segmento ----------
st.subheader("De onde vem a receita e para onde vão as campanhas")
st.caption("Fatia de cada segmento no total de domicílios, de receita e de envios de campanha (%).")

METRICAS = ["Domicílios", "Receita", "Envios de campanha"]
CORES = ["#00b894", "#257de0", "#f47230"]  # paleta categórica validada (slots 3, 1, 2)

comparacao = resumo[["ORDEM_SEGMENTO", "SEGMENTO", "PCT_DOMICILIOS", "PCT_RECEITA", "PCT_ENVIOS"]].rename(
    columns={"PCT_DOMICILIOS": "Domicílios", "PCT_RECEITA": "Receita", "PCT_ENVIOS": "Envios de campanha"}
)
longo = comparacao.melt(
    id_vars=["ORDEM_SEGMENTO", "SEGMENTO"], var_name="Métrica", value_name="Percentual"
)
longo["Percentual"] = longo["Percentual"].astype(float)
ordem_segmentos = list(resumo.sort_values("ORDEM_SEGMENTO")["SEGMENTO"])

grafico = (
    alt.Chart(longo)
    .mark_bar(cornerRadiusEnd=4, height=10)
    .encode(
        y=alt.Y("SEGMENTO:N", sort=ordem_segmentos, title=None, axis=alt.Axis(labelLimit=250)),
        yOffset=alt.YOffset("Métrica:N", sort=METRICAS),
        x=alt.X("Percentual:Q", title="% do total"),
        color=alt.Color(
            "Métrica:N", sort=METRICAS,
            scale=alt.Scale(domain=METRICAS, range=CORES),
            legend=alt.Legend(orient="top", title=None),
        ),
        tooltip=[
            alt.Tooltip("SEGMENTO:N", title="Segmento"),
            alt.Tooltip("Métrica:N"),
            alt.Tooltip("Percentual:Q", format=".1f", title="%"),
        ],
    )
    .properties(height=520)
)
st.altair_chart(grafico)

with st.expander("Ver os números em tabela"):
    st.dataframe(
        comparacao.drop(columns="ORDEM_SEGMENTO").rename(columns={"SEGMENTO": "Segmento"}),
        hide_index=True,
    )

st.divider()

# ---------- Detalhe de um segmento ----------
st.subheader("Raio-x do segmento")

ACOES = {
    "Campeões": "Proteger sem subsidiar. Compram a cada 3 a 4 dias mesmo sem cupom: reduzir o desconto "
                "e manter um grupo de controle para medir quanto a campanha realmente acrescenta.",
    "Fiéis": "Programa de fidelidade e reconhecimento. Valiosos, com um intervalo um pouco maior entre compras.",
    "Potenciais fiéis": "Maior espaço de crescimento: ativos, mas com metade da frequência dos Fiéis e sub-atendidos "
                        "pelas campanhas. Venda cruzada de categorias que ainda não compram.",
    "Novos ou ocasionais": "Incentivar a segunda e a terceira compra com oferta de baixo custo e canal barato.",
    "Precisam de atenção": "Lembrete e oferta leve antes que esfriem de vez.",
    "Em risco": "Alto valor indo embora, e cupom genérico não segurou. Contato individual para entender o motivo "
                "da saída: são poucos domicílios, cada um vale muito.",
    "Quase dormindo": "Oferta pontual de reativação, com verba limitada.",
    "Perdidos": "Verba mínima. Nenhum resgate de cupom registrado neste grupo.",
}

segmento = st.selectbox("Escolha um segmento", ordem_segmentos)
linha = resumo[resumo["SEGMENTO"] == segmento].iloc[0]
do_segmento = clientes[clientes["SEGMENTO"] == segmento]

k1, k2, k3, k4, k5 = st.columns(5)
k1.metric("Domicílios", br(linha["DOMICILIOS"]))
k2.metric("Recência média", f"{br(linha['RECENCIA_MEDIA'])} dias",
          help="Dias, em média, desde a última compra (referência: dia 711).")
k3.metric("Compras (média)", br(linha["FREQUENCIA_MEDIA"]),
          help="Número médio de compras por domicílio nos 711 dias.")
k4.metric("Com campanha", f"{br(linha['PCT_RECEBERAM'], 1)}%",
          help="Domicílios do segmento que receberam ao menos uma campanha.")
k5.metric("Taxa de resgate", f"{br(linha['PCT_RESGATE_ENTRE_QUEM_RECEBEU'], 1)}%",
          help="Entre os que receberam campanha, quantos resgataram ao menos um cupom.")

st.info(f"**Ação de CRM sugerida:** {ACOES.get(segmento, '')}")

# Perfil demográfico: só parte dos domicílios respondeu à pesquisa
com_perfil = do_segmento[do_segmento["FL_TEM_DEMOGRAFIA"] == True]
st.caption(
    f"Perfil demográfico disponível para {len(com_perfil)} de {len(do_segmento)} domicílios deste segmento "
    "(a pesquisa cobre cerca de um terço da base)."
)


def barras_perfil(coluna, titulo, ordem=None):
    """Barras horizontais com a distribuição (%) de uma coluna de perfil no segmento."""
    dist = (
        com_perfil[coluna].value_counts(normalize=True).mul(100).round(1)
        .rename_axis("Categoria").reset_index(name="Percentual")
    )
    return (
        alt.Chart(dist)
        .mark_bar(cornerRadiusEnd=4, height=14, color="#257de0")
        .encode(
            y=alt.Y("Categoria:N", sort=ordem or "-x", title=None, axis=alt.Axis(labelLimit=250)),
            x=alt.X("Percentual:Q", title="% dos domicílios com perfil"),
            tooltip=[alt.Tooltip("Categoria:N"), alt.Tooltip("Percentual:Q", format=".1f", title="%")],
        )
        .properties(title=titulo, height=220)
    )


if len(com_perfil) >= 10:
    p1, p2 = st.columns(2)
    p1.altair_chart(
        barras_perfil("GRUPO_RENDA", "Renda", ["Baixa (até 35K)", "Média (35K a 75K)", "Alta (75K ou mais)"])
    )
    p2.altair_chart(barras_perfil("COMPOSICAO_FAMILIAR", "Composição familiar"))
else:
    st.warning("Poucos domicílios com perfil neste segmento para mostrar a distribuição com segurança.")
