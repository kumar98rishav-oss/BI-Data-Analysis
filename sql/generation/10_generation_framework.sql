/*==============================================================================
  Project : MediSupply Analytics — Healthcare Supply Chain
  Phase   : 2 — Generate SQL Server database & data
  File    : 10_generation_framework.sql
  Purpose : Generation control plane — parameter store, run log, tally table,
            and the deterministic pseudo-random generator every script uses.

  Run order -> 10, 20, 30, 40, 50, 60, 70, 80.  (90 = reset)

  WHY A FRAMEWORK FILE:
    Phase 2's requirement is *reproducible* generation, not "some random data".
    Reproducibility needs three things, all defined here:
      1. A single SEED. Every value is derived from it, so the same seed always
         produces byte-identical data.
      2. A PARAMETER STORE, so volume is a knob (small / full profile) rather
         than a hard-coded literal scattered through eight files.
      3. A DETERMINISTIC PRNG. RAND() and NEWID() are non-deterministic and
         would break reproducibility, so they are never used.
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

IF SCHEMA_ID('gen') IS NULL EXEC('CREATE SCHEMA gen AUTHORIZATION dbo;');
GO

/*------------------------------------------------------------------------------
  gen.Parameter — every volume/behaviour knob in one place.
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.Parameter') IS NULL
CREATE TABLE gen.Parameter
(
    ParameterName   VARCHAR(50)    NOT NULL,
    NumericValue    DECIMAL(18,4)  NULL,
    TextValue       VARCHAR(50)    NULL,
    Description     NVARCHAR(200)  NULL,
    CONSTRAINT PK_gen_Parameter PRIMARY KEY CLUSTERED (ParameterName)
);
GO

/*------------------------------------------------------------------------------
  gen.RunLog — what ran, when, how many rows. Makes generation auditable and
  lets you see which step is slow before blaming the whole run.
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.RunLog') IS NULL
CREATE TABLE gen.RunLog
(
    RunLogID        INT           IDENTITY(1,1) NOT NULL,
    StepName        VARCHAR(100)  NOT NULL,
    TargetTable     VARCHAR(100)  NULL,
    StartedUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    CompletedUtc    DATETIME2(3)  NULL,
    RowsAffected    BIGINT        NULL,
    Notes           NVARCHAR(300) NULL,
    CONSTRAINT PK_gen_RunLog PRIMARY KEY CLUSTERED (RunLogID)
);
GO

IF OBJECT_ID('gen.usp_LogStep') IS NOT NULL DROP PROCEDURE gen.usp_LogStep;
GO
CREATE PROCEDURE gen.usp_LogStep
    @StepName     VARCHAR(100),
    @TargetTable  VARCHAR(100)  = NULL,
    @RowsAffected BIGINT        = NULL,
    @Notes        NVARCHAR(300) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    INSERT gen.RunLog (StepName, TargetTable, CompletedUtc, RowsAffected, Notes)
    VALUES (@StepName, @TargetTable, SYSUTCDATETIME(), @RowsAffected, @Notes);
    PRINT CONCAT('  [', CONVERT(VARCHAR(8), SYSUTCDATETIME(), 108), '] ', @StepName,
                 ' -> ', ISNULL(CAST(@RowsAffected AS VARCHAR(20)), '-'), ' rows');
END;
GO

/*------------------------------------------------------------------------------
  gen.Numbers — tally table. Set-based generation needs a source of N rows;
  a tally table is the standard, fast way to get one without loops or cursors.

  Built by cross-joining sys.all_columns to itself. That catalogue view holds
  several thousand rows on any instance, so the cross join comfortably exceeds
  a million — and unlike a hand-rolled VALUES/CTE construction it does not
  depend on how a particular server version folds nested cross-joined CTEs.

  TWO GUARDS, both learned the hard way:

    1. Create the table if MISSING, and fill it if EMPTY. Guarding only on
       OBJECT_ID leaves a table that exists but is empty permanently empty,
       because every later run skips the whole block.

    2. Verify afterwards and FAIL LOUDLY. An empty tally does not raise an
       error downstream - `WHERE n.N <= 2000` against zero rows is legitimately
       zero rows - so every generator silently produces nothing and the run
       reports success. A wrong answer that looks like a right answer is the
       worst failure mode there is, so it is turned into a hard stop here.
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.Numbers') IS NULL
    CREATE TABLE gen.Numbers
    (
        N INT NOT NULL,
        CONSTRAINT PK_gen_Numbers PRIMARY KEY CLUSTERED (N)
    );
GO

IF NOT EXISTS (SELECT 1 FROM gen.Numbers)
BEGIN
    INSERT gen.Numbers (N)
    SELECT TOP (1000000) ROW_NUMBER() OVER (ORDER BY (SELECT NULL))
    FROM sys.all_columns a
    CROSS JOIN sys.all_columns b;

    PRINT CONCAT('  gen.Numbers populated: ', CAST(@@ROWCOUNT AS VARCHAR(20)), ' rows.');
END;
GO

DECLARE @tally INT = (SELECT COUNT(*) FROM gen.Numbers);
IF @tally < 1000000
    RAISERROR('gen.Numbers holds %d rows, expected 1000000. Every generator draws its rows from this table, so generation would silently produce NOTHING. Stop and fix the tally before running 20-80.',
              16, 1, @tally);
GO

/*------------------------------------------------------------------------------
  gen.Rand — deterministic PRNG, the heart of reproducibility.

  A two-round linear congruential generator. It is an INLINE table-valued
  function on purpose: the optimizer expands it into the calling query, so
  there is no per-row function-call overhead the way a scalar UDF would have
  (this matters at millions of rows, and SQL Server 2017 does not inline
  scalar UDFs).

  Two rounds, not one: a single LCG round leaves adjacent inputs visibly
  correlated, which would show up as stripes in the generated data.

  Callers pass @stream = (Seed * 1000 + <distinct stream id>) so that two
  different attributes derived from the same row number get independent
  values, while the whole dataset still hangs off one seed.

  Returns R in [0, 2147483646]. Always take digits from the MIDDLE of R
  (R / 1000 % k), never the low bits — LCG low bits are the weak ones.
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.Rand') IS NOT NULL DROP FUNCTION gen.Rand;
GO
CREATE FUNCTION gen.Rand (@n BIGINT, @stream BIGINT)
RETURNS TABLE
AS RETURN
    SELECT CAST(
        ((((@n * 1103515245 + 12345 + @stream * 7919) % 2147483647) * 1103515245 + 12345)
          % 2147483647) AS BIGINT) AS R;
GO

/*------------------------------------------------------------------------------
  Parameter accessors. These are called ONCE per step into a variable, never
  per row, so a scalar function is the right shape here.
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.fn_Num') IS NOT NULL DROP FUNCTION gen.fn_Num;
GO
CREATE FUNCTION gen.fn_Num (@name VARCHAR(50))
RETURNS DECIMAL(18,4)
AS
BEGIN
    RETURN (SELECT NumericValue FROM gen.Parameter WHERE ParameterName = @name);
END;
GO

IF OBJECT_ID('gen.fn_Txt') IS NOT NULL DROP FUNCTION gen.fn_Txt;
GO
CREATE FUNCTION gen.fn_Txt (@name VARCHAR(50))
RETURNS VARCHAR(50)
AS
BEGIN
    RETURN (SELECT TextValue FROM gen.Parameter WHERE ParameterName = @name);
END;
GO

/*------------------------------------------------------------------------------
  gen.usp_SetProfile — the scalability knob promised in
  docs/phase-1/06-data-volume-strategy.md.

    'small' ~1.5M rows   fast iteration; fits SQL Server Express comfortably
    'full'  ~15M+ rows   the performance story (needs Developer Edition;
                         Express caps a database at 10 GB)

  Same scripts, different parameters -> reproducible at either size.
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.usp_SetProfile') IS NOT NULL DROP PROCEDURE gen.usp_SetProfile;
GO
CREATE PROCEDURE gen.usp_SetProfile
    @Profile   VARCHAR(10) = 'small',
    @Seed      INT         = 20250827,
    @StartDate DATE        = '2023-01-01',
    @EndDate   DATE        = '2025-12-31'
AS
BEGIN
    SET NOCOUNT ON;

    IF @Profile NOT IN ('small','full')
    BEGIN
        RAISERROR('Profile must be ''small'' or ''full''.', 16, 1);
        RETURN;
    END;

    DECLARE @p TABLE (ParameterName VARCHAR(50), NumericValue DECIMAL(18,4),
                      TextValue VARCHAR(50), Description NVARCHAR(200));

    /*---- identity of the run -------------------------------------------------*/
    INSERT @p VALUES
      ('Profile',   NULL, @Profile,                        N'small | full'),
      ('Seed',      @Seed, NULL,                           N'Master seed. Same seed => identical data.'),
      ('StartDate', NULL, CONVERT(VARCHAR(10), @StartDate, 23), N'First day of transactional history'),
      ('EndDate',   NULL, CONVERT(VARCHAR(10), @EndDate,   23), N'Last day of transactional history'),
      ('BatchSize', 100000, NULL,                          N'Rows per insert chunk (log/tempdb guardrail)');

    /*---- volumes -------------------------------------------------------------*/
    IF @Profile = 'full'
        INSERT @p VALUES
          ('ManufacturerCount',       200,  NULL, N'master.Manufacturer'),
          ('ProductCount',          10000,  NULL, N'master.Product'),
          ('SupplierCount',           500,  NULL, N'master.Supplier'),
          ('SuppliersPerProduct',       4,  NULL, N'master.SupplierProduct fan-out'),
          ('WarehouseCount',           40,  NULL, N'master.Warehouse'),
          ('LocationsPerWarehouse',   100,  NULL, N'master.WarehouseLocation'),
          ('CustomerCount',         20000,  NULL, N'master.Customer'),
          ('LotsPerProduct',           25,  NULL, N'inv.Batch lots per product'),
          ('PurchaseOrdersPerDay',    137,  NULL, N'proc.PurchaseOrder ~150k over the window'),
          ('POLinesPerOrder',           4,  NULL, N'proc.PurchaseOrderLine avg'),
          ('CustomerOrdersPerDay',    456,  NULL, N'dist.CustomerOrder ~500k over the window'),
          ('OrderLinesPerOrder',        4,  NULL, N'dist.CustomerOrderLine avg'),
          ('StockAdjustmentCount',  60000,  NULL, N'inv.StockAdjustment'),
          ('WarehouseTransferCount',40000,  NULL, N'inv.WarehouseTransfer');
    ELSE
        INSERT @p VALUES
          ('ManufacturerCount',        60,  NULL, N'master.Manufacturer'),
          ('ProductCount',           2000,  NULL, N'master.Product'),
          ('SupplierCount',           150,  NULL, N'master.Supplier'),
          ('SuppliersPerProduct',       3,  NULL, N'master.SupplierProduct fan-out'),
          ('WarehouseCount',           12,  NULL, N'master.Warehouse'),
          ('LocationsPerWarehouse',    40,  NULL, N'master.WarehouseLocation'),
          ('CustomerCount',          3000,  NULL, N'master.Customer'),
          ('LotsPerProduct',            8,  NULL, N'inv.Batch lots per product'),
          ('PurchaseOrdersPerDay',     18,  NULL, N'proc.PurchaseOrder'),
          ('POLinesPerOrder',           4,  NULL, N'proc.PurchaseOrderLine avg'),
          ('CustomerOrdersPerDay',     60,  NULL, N'dist.CustomerOrder'),
          ('OrderLinesPerOrder',        4,  NULL, N'dist.CustomerOrderLine avg'),
          ('StockAdjustmentCount',   8000,  NULL, N'inv.StockAdjustment'),
          ('WarehouseTransferCount', 5000,  NULL, N'inv.WarehouseTransfer');

    /*---- data-quality injection rates ---------------------------------------
      Every rate below traces to a numbered scenario in
      docs/phase-1/07-data-quality-scenarios.md. The doc's guardrail is
      0.5-5% of eligible rows: controlled defects, never random corruption.
    --------------------------------------------------------------------------*/
    INSERT @p VALUES
      ('DQ_M1_NullUnitCostPct',      2.0, NULL, N'M1 new products not yet costed'),
      ('DQ_M2_NullSubcategoryPct',   1.5, NULL, N'M2 uncategorised products'),
      ('DQ_M3_NullRegionPct',        2.0, NULL, N'M3 supplier/customer missing region'),
      ('DQ_M4_DuplicateEntityPct',   0.5, NULL, N'M4 same entity entered twice'),
      ('DQ_M7_MessyCasingPct',       3.0, NULL, N'M7 casing/whitespace in codes+names'),
      ('DQ_R1_OrphanSupplierPct',    1.0, NULL, N'R1 supplier logically deleted after PO'),
      ('DQ_D1_BadExpiryPct',         1.0, NULL, N'D1 expiry <= manufacture, or NULL'),
      ('DQ_D2_DeliveryBeforeShipPct',0.5, NULL, N'D2 actual delivery precedes ship date'),
      ('DQ_D4_FutureDatedPct',       0.2, NULL, N'D4 future-dated transactions'),
      ('DQ_T3_MissingEventsPct',     3.0, NULL, N'T3 carrier never scanned'),
      ('DQ_T9_DuplicateTxnPct',      0.5, NULL, N'T9 double-posted ledger rows');

    MERGE gen.Parameter AS tgt
    USING @p AS src ON tgt.ParameterName = src.ParameterName
    WHEN MATCHED THEN UPDATE SET NumericValue = src.NumericValue,
                                 TextValue    = src.TextValue,
                                 Description  = src.Description
    WHEN NOT MATCHED BY TARGET THEN
        INSERT (ParameterName, NumericValue, TextValue, Description)
        VALUES (src.ParameterName, src.NumericValue, src.TextValue, src.Description);

    PRINT CONCAT('Generation profile set: ', @Profile,
                 ' | seed=', @Seed,
                 ' | window=', CONVERT(VARCHAR(10), @StartDate, 23),
                 ' .. ', CONVERT(VARCHAR(10), @EndDate, 23));
END;
GO

/*------------------------------------------------------------------------------
  Default to the SMALL profile. Deliberate: it is the safe default on Express,
  and an accidental 15M-row run on a 10 GB-capped instance is a bad afternoon.
  To go big:  EXEC gen.usp_SetProfile @Profile = 'full';
------------------------------------------------------------------------------*/
IF NOT EXISTS (SELECT 1 FROM gen.Parameter WHERE ParameterName = 'Profile')
    EXEC gen.usp_SetProfile @Profile = 'small';
GO

PRINT 'Generation framework ready (gen schema, parameters, tally, PRNG).';
GO
