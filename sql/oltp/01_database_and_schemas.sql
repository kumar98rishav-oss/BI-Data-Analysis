/*==============================================================================
  Project : MediSupply Analytics — Healthcare Supply Chain
  Layer   : Source / OLTP (operational, normalized)
  File    : 01_database_and_schemas.sql
  Purpose : Create the operational database and schema containers.
  Notes   : Run order -> 01, 02, 03, 04, 05, 06, 07.
            This is the SOURCE system. It is intentionally NOT a star schema.
==============================================================================*/

/*------------------------------------------------------------------------------
  Create database (guarded). Adjust file paths for your instance if needed.
------------------------------------------------------------------------------*/
IF DB_ID('HC_SupplyChain_OLTP') IS NULL
BEGIN
    CREATE DATABASE HC_SupplyChain_OLTP;
END;
GO

ALTER DATABASE HC_SupplyChain_OLTP SET RECOVERY SIMPLE;   -- portfolio/dev; use FULL in prod
GO

USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/*------------------------------------------------------------------------------
  Schemas map to the represented source systems (see docs/phase-1/03).
    master  -> ERP master data management
    proc    -> ERP procurement
    inv     -> WMS inventory
    dist    -> OMS orders / distribution
    demand  -> demand planning system
    config  -> business-rule policy / reference thresholds
------------------------------------------------------------------------------*/
/* Schema names are BRACKETED. `proc` is a reserved T-SQL keyword (short for
   PROCEDURE), so `CREATE SCHEMA proc` is a syntax error on SQL Server 2019+.
   Worse, the failure is quiet: the error is raised inside the dynamic batch,
   so the surrounding batch carries on and the remaining schemas still get
   created - leaving a database that looks fine until 03_procurement.sql
   cannot find its schema. Bracketing every name avoids the whole class of
   problem and costs nothing. */
IF SCHEMA_ID('master') IS NULL EXEC('CREATE SCHEMA [master] AUTHORIZATION dbo;');
IF SCHEMA_ID('proc')   IS NULL EXEC('CREATE SCHEMA [proc]   AUTHORIZATION dbo;');
IF SCHEMA_ID('inv')    IS NULL EXEC('CREATE SCHEMA [inv]    AUTHORIZATION dbo;');
IF SCHEMA_ID('dist')   IS NULL EXEC('CREATE SCHEMA [dist]   AUTHORIZATION dbo;');
IF SCHEMA_ID('demand') IS NULL EXEC('CREATE SCHEMA [demand] AUTHORIZATION dbo;');
IF SCHEMA_ID('config') IS NULL EXEC('CREATE SCHEMA [config] AUTHORIZATION dbo;');
GO

PRINT 'Database HC_SupplyChain_OLTP and schemas created.';
GO
