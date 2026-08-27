/*==============================================================================
  File    : 06_demand_config.sql
  Schemas : demand (demand planning), config (business-rule policy)
  Purpose : Demand actuals, demand forecasts (versioned), tunable rule thresholds.
  Grains  : DemandHistory  = one product x region x month of actual demand
            DemandForecast = one product x region x month x forecast version
            BusinessRuleParameter = one named tunable parameter (optionally scoped)
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/*------------------------------------------------------------------------------
  demand.DemandHistory — actual demand as the planning system records it.
  Aggregated monthly by product x region (not per-transaction) — matches how
  planners consume it and how forecast accuracy is computed.
------------------------------------------------------------------------------*/
IF OBJECT_ID('demand.DemandHistory') IS NULL
CREATE TABLE demand.DemandHistory
(
    DemandHistoryID     INT           IDENTITY(1,1) NOT NULL,
    ProductID           INT           NOT NULL,
    RegionID            INT           NOT NULL,
    DemandYear          SMALLINT      NOT NULL,
    DemandMonth         TINYINT       NOT NULL,          -- 1..12
    ActualDemandQuantity DECIMAL(18,3) NOT NULL DEFAULT 0,
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    CONSTRAINT PK_DemandHistory PRIMARY KEY CLUSTERED (DemandHistoryID),
    CONSTRAINT UQ_DemandHistory UNIQUE (ProductID, RegionID, DemandYear, DemandMonth),
    CONSTRAINT FK_DemHist_Product FOREIGN KEY (ProductID) REFERENCES master.Product (ProductID),
    CONSTRAINT FK_DemHist_Region  FOREIGN KEY (RegionID)  REFERENCES master.Region (RegionID),
    CONSTRAINT CK_DemHist_Month CHECK (DemandMonth BETWEEN 1 AND 12)
);
GO

/*------------------------------------------------------------------------------
  demand.DemandForecast — versioned forecast (forecasts get revised).
  ForecastVersion lets us compare successive forecasts and measure accuracy of
  the version that was current before the period started.
------------------------------------------------------------------------------*/
IF OBJECT_ID('demand.DemandForecast') IS NULL
CREATE TABLE demand.DemandForecast
(
    DemandForecastID    INT           IDENTITY(1,1) NOT NULL,
    ProductID           INT           NOT NULL,
    RegionID            INT           NOT NULL,
    ForecastYear        SMALLINT      NOT NULL,
    ForecastMonth       TINYINT       NOT NULL,          -- target period
    ForecastVersion     VARCHAR(20)   NOT NULL DEFAULT 'V1', -- e.g. run tag / snapshot
    ForecastGeneratedDate DATE        NOT NULL,           -- when this forecast was produced
    ForecastQuantity    DECIMAL(18,3) NOT NULL DEFAULT 0,
    ForecastMethod      VARCHAR(30)   NULL,               -- e.g. MovingAvg/Seasonal/Manual
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    CONSTRAINT PK_DemandForecast PRIMARY KEY CLUSTERED (DemandForecastID),
    CONSTRAINT UQ_DemandForecast UNIQUE (ProductID, RegionID, ForecastYear, ForecastMonth, ForecastVersion),
    CONSTRAINT FK_DemFc_Product FOREIGN KEY (ProductID) REFERENCES master.Product (ProductID),
    CONSTRAINT FK_DemFc_Region  FOREIGN KEY (RegionID)  REFERENCES master.Region (RegionID),
    CONSTRAINT CK_DemFc_Month CHECK (ForecastMonth BETWEEN 1 AND 12)
);
GO

/*------------------------------------------------------------------------------
  config.BusinessRuleParameter — tunable thresholds so rules aren't hard-coded.
  Optional scoping by category/criticality lets rules vary (e.g. critical items
  get a stricter near-expiry window). See docs/phase-1/08-business-rules.md.
------------------------------------------------------------------------------*/
IF OBJECT_ID('config.BusinessRuleParameter') IS NULL
CREATE TABLE config.BusinessRuleParameter
(
    ParameterID         INT           IDENTITY(1,1) NOT NULL,
    ParameterName       VARCHAR(50)   NOT NULL,      -- NearExpiryDays / OverstockMultiplier / OnTimeToleranceDays
    ScopeType           VARCHAR(20)   NOT NULL DEFAULT 'Global', -- Global/Category/Criticality
    ScopeValue          VARCHAR(50)   NULL,          -- e.g. 'Critical' or 'Vaccines'
    NumericValue        DECIMAL(18,4) NULL,
    TextValue           NVARCHAR(100) NULL,
    EffectiveFromDate   DATE          NOT NULL DEFAULT CAST(SYSUTCDATETIME() AS DATE),
    IsActive            BIT           NOT NULL DEFAULT 1,
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    CONSTRAINT PK_BusinessRuleParameter PRIMARY KEY CLUSTERED (ParameterID),
    CONSTRAINT UQ_BizRule UNIQUE (ParameterName, ScopeType, ScopeValue)
);
GO

/*------------------------------------------------------------------------------
  Seed default business-rule parameters (safe to re-run).
------------------------------------------------------------------------------*/
MERGE config.BusinessRuleParameter AS tgt
USING (VALUES
    ('NearExpiryDays',      'Global',      NULL,       90,   NULL),
    ('NearExpiryDays',      'Criticality', 'Critical', 180,  NULL),
    ('OverstockMultiplier', 'Global',      NULL,       3.0,  NULL),  -- on-hand > 3x reorder = overstock
    ('OnTimeToleranceDays', 'Global',      NULL,       0,    NULL),  -- delivered <= promised
    ('LowStockUsesReorder', 'Global',      NULL,       1,    NULL),
    ('SlowMovingDays',      'Global',      NULL,       180,  NULL)
) AS src (ParameterName, ScopeType, ScopeValue, NumericValue, TextValue)
    ON  tgt.ParameterName = src.ParameterName
    AND tgt.ScopeType     = src.ScopeType
    AND ISNULL(tgt.ScopeValue,'~') = ISNULL(src.ScopeValue,'~')
WHEN NOT MATCHED BY TARGET THEN
    INSERT (ParameterName, ScopeType, ScopeValue, NumericValue, TextValue)
    VALUES (src.ParameterName, src.ScopeType, src.ScopeValue, src.NumericValue, src.TextValue);
GO

PRINT 'demand and config schema tables created and seeded.';
GO
