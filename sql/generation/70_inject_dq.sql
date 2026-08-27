/*==============================================================================
  Phase   : 2 — Generate SQL Server database & data
  File    : 70_inject_dq.sql
  Purpose : Inject the controlled data-quality defects catalogued in
            docs/phase-1/07-data-quality-scenarios.md.
  Depends : 60_demand.sql

  WHY THIS IS A SEPARATE, LAST STEP
    Generation produces CLEAN data; defects are then applied deliberately at a
    known rate. Smearing corruption through generation would make the defect
    count unknowable, and an unknowable defect count cannot be used to grade
    the Silver layer.

  GROUND TRUTH
    Every injected defect is recorded in gen.InjectedDefect. Phase 5 builds
    Silver.DataQualityLog independently; Phase 11 then compares the two. That
    comparison is only possible because the answer key is written down here.
    A DQ pipeline you cannot score is a DQ pipeline you cannot trust.

  ON REFERENTIAL INTEGRITY (scenarios R1 / R2)
    The Phase 1 doc calls for orphaned references. The OLTP database CANNOT
    hold a true orphan - the foreign keys in 02-06 forbid it, and disabling
    them to force one would misrepresent how the source system actually
    behaves. Real feeds break RI for a different reason: the master row is
    logically deleted or purged AFTER the fact row was written, so the extract
    emits a fact pointing at a dimension member that never arrives.
    That is what is reproduced here, via IsDeleted plus nulled optional FKs.
    The downstream anti-join in Silver behaves identically.
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
SET NOCOUNT ON;
GO

/*------------------------------------------------------------------------------
  gen.InjectedDefect — the answer key.
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.InjectedDefect') IS NULL
CREATE TABLE gen.InjectedDefect
(
    InjectedDefectID BIGINT        IDENTITY(1,1) NOT NULL,
    RuleCode         VARCHAR(30)   NOT NULL,   -- traces to docs/phase-1/07 (M1, D2, T9...)
    SourceTable      VARCHAR(100)  NOT NULL,
    BusinessKey      VARCHAR(100)  NOT NULL,   -- the key BEFORE the defect was applied
    Detail           NVARCHAR(300) NULL,
    InjectedAtUtc    DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    CONSTRAINT PK_gen_InjectedDefect PRIMARY KEY CLUSTERED (InjectedDefectID)
);
GO

IF NOT EXISTS (SELECT 1 FROM sys.indexes
               WHERE name = 'IX_InjectedDefect_Rule'
                 AND object_id = OBJECT_ID('gen.InjectedDefect'))
    CREATE NONCLUSTERED INDEX IX_InjectedDefect_Rule
        ON gen.InjectedDefect (RuleCode, SourceTable) INCLUDE (BusinessKey);
GO

/*==============================================================================
  Everything below runs as ONE batch so the re-entry guard's RETURN actually
  stops the whole script. A GO here would start a new batch and the guard
  would be silently bypassed.
==============================================================================*/
IF EXISTS (SELECT 1 FROM gen.InjectedDefect)
BEGIN
    PRINT 'Defects already injected - skipping (run 90_reset.sql to start over).';
    RETURN;
END;

DECLARE @Seed BIGINT = CAST(gen.fn_Num('Seed') AS BIGINT) * 1000;
DECLARE @n INT, @m INT;

PRINT 'Injecting controlled data-quality defects...';

/*==============================================================================
  M1 — NULL UnitCost on products created before costing was finalised.
       Handling: Report + default (keep the row, flag CostMissing).
==============================================================================*/
DECLARE @M1 DECIMAL(18,4) = gen.fn_Num('DQ_M1_NullUnitCostPct');

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'M1_NullUnitCost', 'master.Product', p.SKU,
       CONCAT(N'UnitCost cleared (was ', CAST(p.UnitCost AS VARCHAR(30)), N')')
FROM master.Product p
CROSS APPLY gen.Rand(p.ProductID, @Seed + 1201) r
WHERE (r.R / 1000) % 1000 < @M1 * 10;

UPDATE p SET UnitCost = NULL, ModifiedDateUtc = SYSUTCDATETIME()
FROM master.Product p
JOIN gen.InjectedDefect d ON d.RuleCode = 'M1_NullUnitCost' AND d.BusinessKey = p.SKU;

SET @n = @@ROWCOUNT;
EXEC gen.usp_LogStep 'DQ M1: null unit cost', 'master.Product', @n;

/*==============================================================================
  M2 — Uncategorised products (fast setup skipped classification).
       Handling: Correct in Silver -> map to an 'Unknown' subcategory member.
==============================================================================*/
DECLARE @M2 DECIMAL(18,4) = gen.fn_Num('DQ_M2_NullSubcategoryPct');

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'M2_NullSubcategory', 'master.Product', p.SKU,
       CONCAT(N'SubcategoryID cleared (was ', CAST(p.SubcategoryID AS VARCHAR(20)), N')')
FROM master.Product p
CROSS APPLY gen.Rand(p.ProductID, @Seed + 1202) r
WHERE (r.R / 1000) % 1000 < @M2 * 10
  AND p.SubcategoryID IS NOT NULL;

UPDATE p SET SubcategoryID = NULL, ModifiedDateUtc = SYSUTCDATETIME()
FROM master.Product p
JOIN gen.InjectedDefect d ON d.RuleCode = 'M2_NullSubcategory' AND d.BusinessKey = p.SKU;

SET @n = @@ROWCOUNT;
EXEC gen.usp_LogStep 'DQ M2: uncategorised products', 'master.Product', @n;

/*==============================================================================
  M3 — Missing region on suppliers and customers (data-entry gap).
       Handling: Correct in Silver -> 'Unknown' region dimension member.
==============================================================================*/
DECLARE @M3 DECIMAL(18,4) = gen.fn_Num('DQ_M3_NullRegionPct');

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'M3_NullRegion', 'master.Supplier', s.SupplierCode, N'RegionID cleared'
FROM master.Supplier s
CROSS APPLY gen.Rand(s.SupplierID, @Seed + 1203) r
WHERE (r.R / 1000) % 1000 < @M3 * 10 AND s.RegionID IS NOT NULL;

UPDATE s SET RegionID = NULL, ModifiedDateUtc = SYSUTCDATETIME()
FROM master.Supplier s
JOIN gen.InjectedDefect d ON d.RuleCode = 'M3_NullRegion'
                         AND d.SourceTable = 'master.Supplier'
                         AND d.BusinessKey = s.SupplierCode;
SET @n = @@ROWCOUNT;

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'M3_NullRegion', 'master.Customer', c.CustomerCode, N'RegionID cleared'
FROM master.Customer c
CROSS APPLY gen.Rand(c.CustomerID, @Seed + 1204) r
WHERE (r.R / 1000) % 1000 < @M3 * 10 AND c.RegionID IS NOT NULL;

UPDATE c SET RegionID = NULL, ModifiedDateUtc = SYSUTCDATETIME()
FROM master.Customer c
JOIN gen.InjectedDefect d ON d.RuleCode = 'M3_NullRegion'
                         AND d.SourceTable = 'master.Customer'
                         AND d.BusinessKey = c.CustomerCode;
SET @m = @@ROWCOUNT;

EXEC gen.usp_LogStep 'DQ M3: missing supplier/customer region',
                     'master.Supplier + master.Customer', @n, N'suppliers + customers';
EXEC gen.usp_LogStep 'DQ M3: customers affected', 'master.Customer', @m;

/*==============================================================================
  M4 — Duplicate entities: the same real-world product or supplier entered
       twice under different codes (mergers, manual re-entry).
       Handling: Quarantine the duplicate, keep the survivor by rule.
==============================================================================*/
DECLARE @M4 DECIMAL(18,4) = gen.fn_Num('DQ_M4_DuplicateEntityPct');

INSERT master.Product
    (SKU, ProductName, SubcategoryID, ManufacturerID, UnitOfMeasure, UnitCost,
     SellingPrice, Criticality, TemperatureReq, StorageRequirement, ShelfLifeDays,
     IsControlled, IsBatchTracked, ReorderLevel, SafetyStock, MinOrderQuantity,
     StandardLeadTimeDays, ProductStatus)
SELECT
    CONCAT(LEFT(p.SKU, 22), '-DUP'), p.ProductName, p.SubcategoryID, p.ManufacturerID,
    p.UnitOfMeasure, p.UnitCost, p.SellingPrice, p.Criticality, p.TemperatureReq,
    p.StorageRequirement, p.ShelfLifeDays, p.IsControlled, p.IsBatchTracked,
    p.ReorderLevel, p.SafetyStock, p.MinOrderQuantity, p.StandardLeadTimeDays,
    p.ProductStatus
FROM master.Product p
CROSS APPLY gen.Rand(p.ProductID, @Seed + 1205) r
WHERE (r.R / 1000) % 1000 < @M4 * 10
  AND p.SKU NOT LIKE '%-DUP'
ORDER BY p.SKU
OPTION (MAXDOP 1);
SET @n = @@ROWCOUNT;

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'M4_DuplicateEntity', 'master.Product', p.SKU,
       N'Second code for a product name that already exists'
FROM master.Product p WHERE p.SKU LIKE '%-DUP';

INSERT master.Supplier
    (SupplierCode, SupplierName, RegionID, CountryCode, ContactEmail,
     OnTimeTargetPct, QualityRating, PaymentTermsDays, SupplierStatus)
SELECT
    CONCAT(LEFT(s.SupplierCode, 15), '-DUP'), s.SupplierName, s.RegionID, s.CountryCode,
    s.ContactEmail, s.OnTimeTargetPct, s.QualityRating, s.PaymentTermsDays, s.SupplierStatus
FROM master.Supplier s
CROSS APPLY gen.Rand(s.SupplierID, @Seed + 1206) r
WHERE (r.R / 1000) % 1000 < @M4 * 10
  AND s.SupplierCode NOT LIKE '%-DUP'
ORDER BY s.SupplierCode
OPTION (MAXDOP 1);
SET @m = @@ROWCOUNT;

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'M4_DuplicateEntity', 'master.Supplier', s.SupplierCode,
       N'Second code for a supplier name that already exists'
FROM master.Supplier s WHERE s.SupplierCode LIKE '%-DUP';

EXEC gen.usp_LogStep 'DQ M4: duplicate products', 'master.Product', @n;
EXEC gen.usp_LogStep 'DQ M4: duplicate suppliers', 'master.Supplier', @m;

/*==============================================================================
  M7 — Inconsistent casing and whitespace from multiple entry systems.
       Handling: Correct in Silver -> TRIM + standardise business keys.
       BusinessKey in the answer key is the ORIGINAL clean code, so Silver's
       standardised output can be matched straight back against it.
==============================================================================*/
DECLARE @M7 DECIMAL(18,4) = gen.fn_Num('DQ_M7_MessyCasingPct');

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'M7_MessyCasing', 'master.Customer', c.CustomerCode,
       N'Business key lower-cased and padded; name upper-cased'
FROM master.Customer c
CROSS APPLY gen.Rand(c.CustomerID, @Seed + 1207) r
WHERE (r.R / 1000) % 1000 < @M7 * 10
  AND c.CustomerCode NOT LIKE ' %';

UPDATE c
SET CustomerCode    = CONCAT(' ', LOWER(c.CustomerCode), ' '),
    FacilityName    = UPPER(c.FacilityName),
    ModifiedDateUtc = SYSUTCDATETIME()
FROM master.Customer c
JOIN gen.InjectedDefect d ON d.RuleCode = 'M7_MessyCasing'
                         AND d.SourceTable = 'master.Customer'
                         AND d.BusinessKey = c.CustomerCode;

SET @n = @@ROWCOUNT;
EXEC gen.usp_LogStep 'DQ M7: casing/whitespace in customer keys', 'master.Customer', @n;

/*==============================================================================
  R1 — Supplier logically deleted after its purchase orders were raised.
       The PO still points at it; the master extract will not deliver it.
       Handling: Quarantine, or route to an 'Unknown' supplier, per severity.
==============================================================================*/
DECLARE @R1 DECIMAL(18,4) = gen.fn_Num('DQ_R1_OrphanSupplierPct');

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'R1_OrphanSupplierRef', 'master.Supplier', s.SupplierCode,
       N'Supplier soft-deleted while purchase orders still reference it'
FROM master.Supplier s
CROSS APPLY gen.Rand(s.SupplierID, @Seed + 1208) r
WHERE (r.R / 1000) % 1000 < @R1 * 10
  AND s.IsDeleted = 0
  AND EXISTS (SELECT 1 FROM [proc].PurchaseOrder po WHERE po.SupplierID = s.SupplierID);

UPDATE s SET IsDeleted = 1, ModifiedDateUtc = SYSUTCDATETIME()
FROM master.Supplier s
JOIN gen.InjectedDefect d ON d.RuleCode = 'R1_OrphanSupplierRef'
                         AND d.BusinessKey = s.SupplierCode;
SET @n = @@ROWCOUNT;

/* the same break seen from the other side: a lot whose source supplier is gone */
UPDATE b SET SupplierID = NULL, ModifiedDateUtc = SYSUTCDATETIME()
FROM inv.Batch b
JOIN master.Supplier s ON s.SupplierID = b.SupplierID
WHERE s.IsDeleted = 1;
SET @m = @@ROWCOUNT;

EXEC gen.usp_LogStep 'DQ R1: soft-deleted suppliers with live POs', 'master.Supplier', @n;
EXEC gen.usp_LogStep 'DQ R1: batches left with no supplier', 'inv.Batch', @m;

/*==============================================================================
  D1 — Bad batch expiry: expiry on or before manufacture, or missing entirely
       on a lot-tracked item (manual batch entry error).
       Handling: Quarantine the expiry; recompute from ShelfLifeDays if possible.
==============================================================================*/
DECLARE @D1 DECIMAL(18,4) = gen.fn_Num('DQ_D1_BadExpiryPct');

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'D1_BadExpiry', 'inv.Batch', b.BatchNumber,
       CASE WHEN (r.R / 1000) % 2 = 0 THEN N'ExpiryDate set before ManufactureDate'
            ELSE N'ExpiryDate cleared on a batch-tracked item' END
FROM inv.Batch b
CROSS APPLY gen.Rand(b.BatchID, @Seed + 1209) r
WHERE (r.R / 1000) % 1000 < @D1 * 10
  AND b.ManufactureDate IS NOT NULL;

UPDATE b
SET ExpiryDate = CASE WHEN d.Detail LIKE N'ExpiryDate set before%'
                      THEN DATEADD(DAY, -3, b.ManufactureDate)
                      ELSE NULL END,
    ModifiedDateUtc = SYSUTCDATETIME()
FROM inv.Batch b
JOIN gen.InjectedDefect d ON d.RuleCode = 'D1_BadExpiry' AND d.BusinessKey = b.BatchNumber;

SET @n = @@ROWCOUNT;
EXEC gen.usp_LogStep 'DQ D1: bad/missing batch expiry', 'inv.Batch', @n;

/*==============================================================================
  D2 — ActualDeliveryDate earlier than ShipDate (clock or entry error).
       Handling: Quarantine / null the actual date; report.
       Distinct from D3 (a genuinely late delivery), which is KEPT because it
       is the on-time KPI signal, not an error.
==============================================================================*/
DECLARE @D2 DECIMAL(18,4) = gen.fn_Num('DQ_D2_DeliveryBeforeShipPct');

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'D2_DeliveryBeforeShip', 'dist.Shipment', sh.ShipmentNumber,
       N'ActualDeliveryDate moved before ShipDate'
FROM dist.Shipment sh
CROSS APPLY gen.Rand(sh.ShipmentID, @Seed + 1210) r
WHERE (r.R / 1000) % 1000 < @D2 * 10
  AND sh.ActualDeliveryDate IS NOT NULL
  AND sh.ShipDate IS NOT NULL;

UPDATE sh
SET ActualDeliveryDate = DATEADD(DAY, -2, sh.ShipDate),
    ModifiedDateUtc    = SYSUTCDATETIME()
FROM dist.Shipment sh
JOIN gen.InjectedDefect d ON d.RuleCode = 'D2_DeliveryBeforeShip'
                         AND d.BusinessKey = sh.ShipmentNumber;

SET @n = @@ROWCOUNT;
EXEC gen.usp_LogStep 'DQ D2: delivery before ship', 'dist.Shipment', @n;

/*==============================================================================
  D4 — Future-dated ledger transactions (entry typo).
       Handling: Quarantine; report.
       Dated forward from TODAY, not from the row's own date - the history
       window has already closed, so "+1 year" on a 2025 row would still land
       in the past and detect nothing.
==============================================================================*/
DECLARE @D4 DECIMAL(18,4) = gen.fn_Num('DQ_D4_FutureDatedPct');
DECLARE @FutureIDs TABLE (InventoryTransactionID BIGINT PRIMARY KEY);

INSERT @FutureIDs (InventoryTransactionID)
SELECT it.InventoryTransactionID
FROM inv.InventoryTransaction it
CROSS APPLY gen.Rand(it.InventoryTransactionID, @Seed + 1211) r
WHERE (r.R / 1000) % 10000 < @D4 * 100;

UPDATE it
SET TransactionDateUtc = DATEADD(DAY,
        30 + CAST(it.InventoryTransactionID % 300 AS INT), SYSUTCDATETIME())
FROM inv.InventoryTransaction it
JOIN @FutureIDs f ON f.InventoryTransactionID = it.InventoryTransactionID;

SET @n = @@ROWCOUNT;

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'D4_FutureDated', 'inv.InventoryTransaction',
       CAST(f.InventoryTransactionID AS VARCHAR(30)),
       N'TransactionDateUtc pushed 30-330 days into the future'
FROM @FutureIDs f;

EXEC gen.usp_LogStep 'DQ D4: future-dated transactions', 'inv.InventoryTransaction', @n;

/*==============================================================================
  T9 — Double-posted ledger rows (integration retry / replay).
       Handling: Correct in Silver -> dedup on the business key; report count.
       The copy is identical apart from its identity, which is exactly what a
       replayed integration message produces.
==============================================================================*/
DECLARE @T9 DECIMAL(18,4) = gen.fn_Num('DQ_T9_DuplicateTxnPct');
DECLARE @Dupes TABLE (InventoryTransactionID BIGINT PRIMARY KEY);

INSERT inv.InventoryTransaction
    (TransactionDateUtc, TransactionType, WarehouseID, ProductID, BatchID,
     Quantity, UnitCost, RefDocType, RefDocID)
OUTPUT inserted.InventoryTransactionID INTO @Dupes (InventoryTransactionID)
SELECT it.TransactionDateUtc, it.TransactionType, it.WarehouseID, it.ProductID,
       it.BatchID, it.Quantity, it.UnitCost, it.RefDocType, it.RefDocID
FROM inv.InventoryTransaction it
CROSS APPLY gen.Rand(it.InventoryTransactionID, @Seed + 1212) r
WHERE (r.R / 1000) % 10000 < @T9 * 100
ORDER BY it.InventoryTransactionID
OPTION (MAXDOP 1);

SET @n = @@ROWCOUNT;

INSERT gen.InjectedDefect (RuleCode, SourceTable, BusinessKey, Detail)
SELECT 'T9_DuplicateTransaction', 'inv.InventoryTransaction',
       CAST(d.InventoryTransactionID AS VARCHAR(30)),
       N'Replayed copy of an existing ledger row'
FROM @Dupes d;

EXEC gen.usp_LogStep 'DQ T9: duplicate ledger rows', 'inv.InventoryTransaction', @n;

PRINT 'Data-quality injection complete. Answer key: gen.InjectedDefect.';
GO

/*------------------------------------------------------------------------------
  What was injected, by rule.
------------------------------------------------------------------------------*/
SELECT RuleCode, SourceTable, COUNT(*) AS DefectsInjected
FROM gen.InjectedDefect
GROUP BY RuleCode, SourceTable
ORDER BY RuleCode, SourceTable;
GO
