-- 01_setup.sql
-- Projeto RFM dunnhumby "The Complete Journey" no Snowflake
-- Cria warehouse, database, schemas da arquitetura medalhão, file format e stage.

USE ROLE ACCOUNTADMIN;

-- Warehouse pequeno, desliga sozinho após 60s parado (economiza crédito do trial)
CREATE WAREHOUSE IF NOT EXISTS RFM_WH
  WAREHOUSE_SIZE = 'XSMALL'
  AUTO_SUSPEND = 60
  AUTO_RESUME = TRUE
  INITIALLY_SUSPENDED = TRUE;

USE WAREHOUSE RFM_WH;

-- Database e camadas
CREATE DATABASE IF NOT EXISTS DUNNHUMBY;
CREATE SCHEMA IF NOT EXISTS DUNNHUMBY.BRONZE;  -- CSVs carregados como vieram
CREATE SCHEMA IF NOT EXISTS DUNNHUMBY.SILVER;  -- tipos corrigidos, limpeza, chaves
CREATE SCHEMA IF NOT EXISTS DUNNHUMBY.GOLD;    -- RFM, segmentos e visões para o painel

USE SCHEMA DUNNHUMBY.BRONZE;

-- Formato dos CSVs da dunnhumby
CREATE FILE FORMAT IF NOT EXISTS FF_CSV
  TYPE = CSV
  SKIP_HEADER = 1
  FIELD_OPTIONALLY_ENCLOSED_BY = '"'
  EMPTY_FIELD_AS_NULL = TRUE
  NULL_IF = ('', 'NULL');

-- Stage interno onde os 8 CSVs serão enviados
CREATE STAGE IF NOT EXISTS STG_RAW
  FILE_FORMAT = FF_CSV
  DIRECTORY = (ENABLE = TRUE);

-- Conferência
SHOW SCHEMAS IN DATABASE DUNNHUMBY;
SHOW STAGES IN SCHEMA DUNNHUMBY.BRONZE;
