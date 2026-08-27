/*==============================================================================
  Phase   : 2 — Generate SQL Server database & data
  File    : 80_validate.sql
  Purpose : Prove the generated dataset is correct before Phase 3 touches it.
  Depends : 70_inject_dq.sql

  Generation that is not validated is generation you are guessing about. Each
  section below returns a result set with an explicit PASS / FAIL / REVIEW
  verdict, so a run can be judged at a glance instead of by squinting at counts.

  A FAIL here means stop and fix. A REVIEW is a judgement call - usually a
  volume that drifted from the Phase 1 target but is not wrong.
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
SET NOCOUNT ON;
GO

PRINT '======================================================================';
PRINT ' MediSupply — Phase 2 generation validation';
PRINT '======================================================================';
GO

/*==============================================================================
  1. Volume — actual vs the Phase 1 targets (docs/phase-1/06).
     Targets are the FULL-profile numbers; on the small profile the ratio
     column is expected to be well under 1 and that is not a failure.
==============================================================================*/
SELECT '1. Row counts vs Phase 1 targets' AS Section;

;WITH actual AS (
    SELECT 'master.Region'            AS TableName, COUNT_BIG(*) AS RowCnt FROM master.Region
    UNION ALL SELECT 'master.ProductCategory',      COUNT_BIG(*) FROM master.ProductCategory
    UNION ALL SELECT 'master.ProductSubcategory',   COUNT_BIG(*) FROM master.ProductSubcategory
    UNION ALL SELECT 'master.Manufacturer',         COUNT_BIG(*) FROM master.Manufacturer
    UNION ALL SELECT 'master.Product',              COUNT_BIG(*) FROM master.Product
    UNION ALL SELECT 'master.Supplier',             COUNT_BIG(*) FROM master.Supplier
    UNION ALL SELECT 'master.SupplierProduct',      COUNT_BIG(*) FROM master.SupplierProduct
    UNION ALL SELECT 'master.Warehouse',            COUNT_BIG(*) FROM master.Warehouse
    UNION ALL SELECT 'master.WarehouseLocation',    COUNT_BIG(*) FROM master.WarehouseLocation
    UNION ALL SELECT 'master.Customer',             COUNT_BIG(*) FROM master.Customer
    UNION ALL SELECT 'proc.PurchaseOrder',          COUNT_BIG(*) FROM [proc].PurchaseOrder
    UNION ALL SELECT 'proc.PurchaseOrderLine',      COUNT_BIG(*) FROM [proc].PurchaseOrderLine
    UNION ALL SELECT 'proc.GoodsReceipt',           COUNT_BIG(*) FROM [proc].GoodsReceipt
    UNION ALL SELECT 'proc.GoodsReceiptLine',       COUNT_BIG(*) FROM [proc].GoodsReceiptLine
    UNION ALL SELECT 'inv.Batch',                   COUNT_BIG(*) FROM inv.Batch
    UNION ALL SELECT 'inv.InventoryTransaction',    COUNT_BIG(*) FROM inv.InventoryTransaction
    UNION ALL SELECT 'inv.InventoryBalance',        COUNT_BIG(*) FROM inv.InventoryBalance
    UNION ALL SELECT 'inv.StockAdjustment',         COUNT_BIG(*) FROM inv.StockAdjustment
    UNION ALL SELECT 'inv.WarehouseTransfer',       COUNT_BIG(*) FROM inv.WarehouseTransfer
    UNION ALL SELECT 'dist.CustomerOrder',          COUNT_BIG(*) FROM dist.CustomerOrder
    UNION ALL SELECT 'dist.CustomerOrderLine',      COUNT_BIG(*) FROM dist.CustomerOrderLine
    UNION ALL SELECT 'dist.Shipment',               COUNT_BIG(*) FROM dist.Shipment
    UNION ALL SELECT 'dist.ShipmentLine',           COUNT_BIG(*) FROM dist.ShipmentLine
    UNION ALL SELECT 'dist.DeliveryEvent',          COUNT_BIG(*) FROM dist.DeliveryEvent
    UNION ALL SELECT 'demand.DemandHistory',        COUNT_BIG(*) FROM demand.DemandHistory
    UNION ALL SELECT 'demand.DemandForecast',       COUNT_BIG(*) FROM demand.DemandForecast
),
target (TableName, FullTarget) AS (SELECT * FROM (VALUES
    ('master.Region',30),('master.ProductCategory',10),('master.ProductSubcategory',50),
    ('master.Manufacturer',200),('master.Product',10000),('master.Supplier',500),
    ('master.SupplierProduct',40000),('master.Warehouse',40),('master.WarehouseLocation',4000),
    ('master.Customer',20000),('proc.PurchaseOrder',150000),('proc.PurchaseOrderLine',600000),
    ('proc.GoodsReceipt',140000),('proc.GoodsReceiptLine',560000),('inv.Batch',250000),
    ('inv.InventoryTransaction',4000000),('inv.InventoryBalance',300000),
    ('inv.StockAdjustment',60000),('inv.WarehouseTransfer',40000),
    ('dist.CustomerOrder',500000),('dist.CustomerOrderLine',2000000),
    ('dist.Shipment',550000),('dist.ShipmentLine',2000000),('dist.DeliveryEvent',2250000),
    ('demand.DemandHistory',360000),('demand.DemandForecast',700000)) AS v(t, f))
SELECT
    a.TableName,
    a.RowCnt                                      AS ActualRows,
    t.FullTarget                                  AS FullProfileTarget,
    CAST(100.0 * a.RowCnt / NULLIF(t.FullTarget,0) AS DECIMAL(6,1)) AS PctOfFullTarget,
    CASE WHEN a.RowCnt = 0 THEN 'FAIL - empty' ELSE 'OK' END      AS Verdict
FROM actual a
JOIN target t ON t.TableName = a.TableName
ORDER BY a.TableName;

SELECT 'TOTAL ROWS GENERATED' AS Metric,
       (SELECT SUM(row_count) FROM sys.dm_db_partition_stats ps
        JOIN sys.tables tb ON tb.object_id = ps.object_id
        JOIN sys.schemas sc ON sc.schema_id = tb.schema_id
        WHERE ps.index_id IN (0,1)
          AND sc.name IN ('master','proc','inv','dist','demand','config')) AS Value;
GO

/*==============================================================================
  2. Date-rule conformance (docs/phase-1/06).
     Violations should equal ONLY what 70_inject_dq.sql deliberately injected.
     Anything above that is a generation bug.
==============================================================================*/
SELECT '2. Date rule conformance' AS Section;

SELECT 'PO: ExpectedDelivery < OrderDate' AS RuleName,
       COUNT_BIG(*) AS Violations, 0 AS Expected,
       CASE WHEN COUNT_BIG(*) = 0 THEN 'PASS' ELSE 'FAIL' END AS Verdict
FROM [proc].PurchaseOrder WHERE ExpectedDeliveryDate < OrderDate
UNION ALL
SELECT 'Receipt: ReceiptDate < PO OrderDate',
       COUNT_BIG(*), 0,
       CASE WHEN COUNT_BIG(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM [proc].GoodsReceipt gr
JOIN [proc].PurchaseOrder po ON po.PurchaseOrderID = gr.PurchaseOrderID
WHERE gr.ReceiptDate < po.OrderDate
UNION ALL
SELECT 'Batch: ExpiryDate <= ManufactureDate  (D1, injected)',
       COUNT_BIG(*),
       (SELECT COUNT_BIG(*) FROM gen.InjectedDefect
        WHERE RuleCode = 'D1_BadExpiry' AND Detail LIKE N'ExpiryDate set before%'),
       CASE WHEN COUNT_BIG(*) = (SELECT COUNT_BIG(*) FROM gen.InjectedDefect
                                 WHERE RuleCode = 'D1_BadExpiry'
                                   AND Detail LIKE N'ExpiryDate set before%')
            THEN 'PASS' ELSE 'REVIEW' END
FROM inv.Batch WHERE ExpiryDate IS NOT NULL AND ManufactureDate IS NOT NULL
  AND ExpiryDate <= ManufactureDate
UNION ALL
SELECT 'Shipment: ShipDate < OrderDate',
       COUNT_BIG(*), 0,
       CASE WHEN COUNT_BIG(*) = 0 THEN 'PASS' ELSE 'FAIL' END
FROM dist.Shipment sh
JOIN dist.CustomerOrder co ON co.CustomerOrderID = sh.CustomerOrderID
WHERE sh.ShipDate < co.OrderDate
UNION ALL
SELECT 'Shipment: ActualDelivery < ShipDate  (D2, injected)',
       COUNT_BIG(*),
       (SELECT COUNT_BIG(*) FROM gen.InjectedDefect WHERE RuleCode = 'D2_DeliveryBeforeShip'),
       CASE WHEN COUNT_BIG(*) = (SELECT COUNT_BIG(*) FROM gen.InjectedDefect
                                 WHERE RuleCode = 'D2_DeliveryBeforeShip')
            THEN 'PASS' ELSE 'REVIEW' END
FROM dist.Shipment WHERE ActualDeliveryDate < ShipDate
UNION ALL
SELECT 'Ledger: future-dated  (D4, injected)',
       COUNT_BIG(*),
       (SELECT COUNT_BIG(*) FROM gen.InjectedDefect WHERE RuleCode = 'D4_FutureDated'),
       CASE WHEN COUNT_BIG(*) = (SELECT COUNT_BIG(*) FROM gen.InjectedDefect
                                 WHERE RuleCode = 'D4_FutureDated')
            THEN 'PASS' ELSE 'REVIEW' END
FROM inv.InventoryTransaction WHERE TransactionDateUtc > SYSUTCDATETIME();
GO

/*==============================================================================
  3. Ledger vs balance reconciliation.
     inv.InventoryBalance was folded up from inv.InventoryTransaction, so the
     two MUST agree except for the deliberately duplicated rows (T9), which
     were inserted after the fold. This is the check Phase 11 will run for real.
==============================================================================*/
SELECT '3. Ledger / balance reconciliation' AS Section;

;WITH led AS (
    SELECT WarehouseID, ProductID, BatchID, SUM(Quantity) AS LedgerQty
    FROM inv.InventoryTransaction
    /* NOT EXISTS, not NOT IN: a single NULL on the right of NOT IN would
       silently return zero rows and turn this check into a no-op. */
    WHERE NOT EXISTS (SELECT 1 FROM gen.InjectedDefect d
                      WHERE d.RuleCode = 'T9_DuplicateTransaction'
                        AND TRY_CAST(d.BusinessKey AS BIGINT) = InventoryTransactionID)
    GROUP BY WarehouseID, ProductID, BatchID
)
SELECT
    COUNT_BIG(*)                                                      AS BalanceRowsChecked,
    SUM(CASE WHEN ABS(ISNULL(led.LedgerQty,0) - ib.OnHandQuantity) > 0.001
             THEN 1 ELSE 0 END)                                       AS Mismatches,
    CASE WHEN SUM(CASE WHEN ABS(ISNULL(led.LedgerQty,0) - ib.OnHandQuantity) > 0.001
                       THEN 1 ELSE 0 END) = 0
         THEN 'PASS' ELSE 'FAIL' END                                  AS Verdict
FROM inv.InventoryBalance ib
LEFT JOIN led ON led.WarehouseID = ib.WarehouseID
             AND led.ProductID   = ib.ProductID
             AND ISNULL(led.BatchID, -1) = ISNULL(ib.BatchID, -1);
GO

/*==============================================================================
  4. Business plausibility — do the KPIs the model exists to serve come out in
     a believable range? Numbers outside these bands mean the generation is
     technically valid but commercially nonsense, which is worse.
==============================================================================*/
SELECT '4. Business plausibility' AS Section;

SELECT 'Supplier on-time delivery %' AS Metric,
       CAST(100.0 * SUM(CASE WHEN gr.ReceiptDate <= po.ExpectedDeliveryDate THEN 1 ELSE 0 END)
            / NULLIF(COUNT_BIG(*),0) AS DECIMAL(5,1)) AS Value,
       '70 - 90' AS PlausibleRange
FROM [proc].GoodsReceipt gr
JOIN [proc].PurchaseOrder po ON po.PurchaseOrderID = gr.PurchaseOrderID
WHERE po.ExpectedDeliveryDate IS NOT NULL
UNION ALL
SELECT 'Order line fill rate %',
       CAST(100.0 * SUM(CASE WHEN ShippedQuantity >= OrderedQuantity THEN 1 ELSE 0 END)
            / NULLIF(COUNT_BIG(*),0) AS DECIMAL(5,1)),
       '80 - 95'
FROM dist.CustomerOrderLine
WHERE LineStatus IN ('Shipped','PartiallyShipped')
UNION ALL
SELECT 'Shipment on-time delivery %',
       CAST(100.0 * SUM(CASE WHEN ActualDeliveryDate <= PromisedDeliveryDate THEN 1 ELSE 0 END)
            / NULLIF(COUNT_BIG(*),0) AS DECIMAL(5,1)),
       '70 - 92'
FROM dist.Shipment
WHERE ActualDeliveryDate IS NOT NULL AND PromisedDeliveryDate IS NOT NULL
UNION ALL
SELECT 'Cancelled order %',
       CAST(100.0 * SUM(CASE WHEN OrderStatus = 'Cancelled' THEN 1 ELSE 0 END)
            / NULLIF(COUNT_BIG(*),0) AS DECIMAL(5,1)),
       '1 - 6'
FROM dist.CustomerOrder
UNION ALL
SELECT 'Balance rows with negative on-hand %',
       CAST(100.0 * SUM(CASE WHEN OnHandQuantity < 0 THEN 1 ELSE 0 END)
            / NULLIF(COUNT_BIG(*),0) AS DECIMAL(5,1)),
       '0 - 15  (in-transit + unposted receipts)'
FROM inv.InventoryBalance
UNION ALL
SELECT 'Expired batches %',
       CAST(100.0 * SUM(CASE WHEN ExpiryDate < CAST(SYSUTCDATETIME() AS DATE) THEN 1 ELSE 0 END)
            / NULLIF(COUNT_BIG(*),0) AS DECIMAL(5,1)),
       '10 - 60  (a 3-year window ages out early lots)'
FROM inv.Batch
UNION ALL
SELECT 'Shipments with no tracking events % (T3)',
       CAST(100.0 * SUM(CASE WHEN e.ShipmentID IS NULL THEN 1 ELSE 0 END)
            / NULLIF(COUNT_BIG(*),0) AS DECIMAL(5,1)),
       '2 - 5'
FROM dist.Shipment sh
LEFT JOIN (SELECT DISTINCT ShipmentID FROM dist.DeliveryEvent) e
       ON e.ShipmentID = sh.ShipmentID;
GO

/*==============================================================================
  5. Seasonality — the Oct-Jan respiratory spike must actually be visible,
     otherwise the demand and forecast pages in Phase 10 have nothing to show.
==============================================================================*/
SELECT '5. Seasonality check (vaccines + PPE, monthly demand)' AS Section;

SELECT
    MONTH(co.OrderDate)                                  AS OrderMonth,
    CAST(SUM(col.OrderedQuantity) AS DECIMAL(18,0))      AS SeasonalCategoryQty
FROM dist.CustomerOrderLine col
JOIN dist.CustomerOrder co  ON co.CustomerOrderID = col.CustomerOrderID
JOIN master.Product p       ON p.ProductID        = col.ProductID
JOIN master.ProductSubcategory sc ON sc.SubcategoryID = p.SubcategoryID
JOIN master.ProductCategory    c  ON c.CategoryID     = sc.CategoryID
WHERE c.CategoryCode IN ('VACC','PPE')
  AND co.OrderStatus <> 'Cancelled'
GROUP BY MONTH(co.OrderDate)
ORDER BY OrderMonth;
GO

/*==============================================================================
  6. Data-quality injection — achieved rate vs the configured rate.
==============================================================================*/
SELECT '6. DQ injection: configured vs achieved' AS Section;

;WITH eligible (RuleCode, ParamName, Universe) AS (SELECT * FROM (VALUES
    ('M1_NullUnitCost',        'DQ_M1_NullUnitCostPct',       (SELECT COUNT_BIG(*) FROM master.Product)),
    ('M2_NullSubcategory',     'DQ_M2_NullSubcategoryPct',    (SELECT COUNT_BIG(*) FROM master.Product)),
    ('M4_DuplicateEntity',     'DQ_M4_DuplicateEntityPct',    (SELECT COUNT_BIG(*) FROM master.Product)),
    ('M7_MessyCasing',         'DQ_M7_MessyCasingPct',        (SELECT COUNT_BIG(*) FROM master.Customer)),
    ('R1_OrphanSupplierRef',   'DQ_R1_OrphanSupplierPct',     (SELECT COUNT_BIG(*) FROM master.Supplier)),
    ('D1_BadExpiry',           'DQ_D1_BadExpiryPct',          (SELECT COUNT_BIG(*) FROM inv.Batch)),
    ('D2_DeliveryBeforeShip',  'DQ_D2_DeliveryBeforeShipPct', (SELECT COUNT_BIG(*) FROM dist.Shipment)),
    ('D4_FutureDated',         'DQ_D4_FutureDatedPct',        (SELECT COUNT_BIG(*) FROM inv.InventoryTransaction)),
    ('T9_DuplicateTransaction','DQ_T9_DuplicateTxnPct',       (SELECT COUNT_BIG(*) FROM inv.InventoryTransaction))
    ) AS v(rc, pn, u))
SELECT
    e.RuleCode,
    CAST(pm.NumericValue AS DECIMAL(6,2))                              AS ConfiguredPct,
    ISNULL(inj.Cnt, 0)                                                 AS DefectsInjected,
    CAST(100.0 * ISNULL(inj.Cnt,0) / NULLIF(e.Universe,0) AS DECIMAL(6,2)) AS AchievedPct,
    CASE WHEN ISNULL(inj.Cnt,0) = 0 THEN 'FAIL - nothing injected'
         WHEN ABS(100.0 * ISNULL(inj.Cnt,0) / NULLIF(e.Universe,0) - pm.NumericValue)
              <= 0.5 + pm.NumericValue * 0.5 THEN 'PASS'
         ELSE 'REVIEW' END                                             AS Verdict
FROM eligible e
JOIN gen.Parameter pm ON pm.ParameterName = e.ParamName
LEFT JOIN (SELECT RuleCode, COUNT_BIG(*) AS Cnt FROM gen.InjectedDefect GROUP BY RuleCode) inj
       ON inj.RuleCode = e.RuleCode
ORDER BY e.RuleCode;
GO

/*==============================================================================
  7. Run log — what ran and how big each step was.
==============================================================================*/
SELECT '7. Generation run log' AS Section;
SELECT RunLogID, StepName, TargetTable, RowsAffected, CompletedUtc
FROM gen.RunLog ORDER BY RunLogID;
GO

PRINT 'Validation complete. Review any FAIL rows before starting Phase 3.';
GO
