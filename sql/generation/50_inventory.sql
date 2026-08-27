/*==============================================================================
  Phase   : 2 — Generate SQL Server database & data
  File    : 50_inventory.sql
  Purpose : Stock adjustments, inter-warehouse transfers, the inventory ledger,
            and the current on-hand balance snapshot.
  Depends : 40_distribution.sql

  WHY THE LEDGER COMES LAST
    inv.InventoryTransaction is DERIVED, not invented. Every ledger row points
    at the document that caused it (RefDocType / RefDocID): a goods receipt, a
    shipment, an adjustment, a transfer. That is what a real WMS ledger looks
    like, and it is what makes the Phase 11 reconciliation test
    (SUM(ledger) == balance) a genuine test rather than a tautology.

    Generating the ledger independently would have been easier and completely
    worthless: nothing would tie a movement to a business event, and every
    traceability and reconciliation demo downstream would be fiction.

  BATCHING
    The ledger is the largest table in the model (millions of rows on the full
    profile). Inserts are chunked by @BatchSize so the transaction log and
    tempdb stay bounded and the run is resumable, per the guardrail in
    docs/phase-1/06-data-volume-strategy.md.
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
SET NOCOUNT ON;
GO

DECLARE @Seed      BIGINT = CAST(gen.fn_Num('Seed') AS BIGINT) * 1000;
DECLARE @Start     DATE   = CAST(gen.fn_Txt('StartDate') AS DATE);
DECLARE @End       DATE   = CAST(gen.fn_Txt('EndDate')   AS DATE);
DECLARE @BatchSize INT    = CAST(gen.fn_Num('BatchSize') AS INT);

PRINT 'Inventory generation starting...';

/*==============================================================================
  1. inv.StockAdjustment
     Seeded FROM goods receipt lines, so every adjustment targets a
     warehouse/product/batch combination that genuinely received stock. An
     adjustment against stock that never arrived is the kind of detail that
     makes generated data fall apart under inspection.

     Expiry write-offs are targeted at lots that have actually expired, which
     is what makes the expiry-loss KPI in Phase 9 mean something.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM inv.StockAdjustment)
BEGIN
    DECLARE @AdjCount INT = CAST(gen.fn_Num('StockAdjustmentCount') AS INT);

    ;WITH cand AS (
        SELECT grl.GoodsReceiptLineID, gr.WarehouseID, grl.ProductID, grl.BatchID,
               gr.ReceiptDate, grl.ReceivedQuantity,
               b.ExpiryDate, b.BatchStatus,
               /* fully-ordered rank: ReceiptNumber+ProductID can tie when a PO
                  repeats a product on two lines, and an ambiguous rank makes
                  the sample non-reproducible */
               ROW_NUMBER() OVER (ORDER BY gr.ReceiptNumber, grl.ProductID,
                                           grl.GoodsReceiptLineID) AS rn,
               COUNT(*)    OVER ()                                 AS total
        FROM [proc].GoodsReceiptLine grl
        JOIN [proc].GoodsReceipt gr ON gr.GoodsReceiptID = grl.GoodsReceiptID
        LEFT JOIN inv.Batch b     ON b.BatchID         = grl.BatchID
        WHERE grl.ReceivedQuantity > 0
    ),
    picked AS (
        SELECT c.*, (r1.R / 1000) % 100 AS pReason, (r2.R / 1000) % 100 AS pQty,
               (r3.R / 1000) % 200 AS pDays
        FROM cand c
        CROSS APPLY gen.Rand(c.rn, @Seed + 1001) r1
        CROSS APPLY gen.Rand(c.rn, @Seed + 1002) r2
        CROSS APPLY gen.Rand(c.rn, @Seed + 1003) r3
        /* take an evenly spaced sample rather than the first N rows, so
           adjustments are spread across the whole history */
        WHERE c.total > 0
          AND c.rn % (CASE WHEN c.total / NULLIF(@AdjCount, 0) < 1
                           THEN 1 ELSE c.total / @AdjCount END) = 0
    )
    INSERT inv.StockAdjustment
        (WarehouseID, ProductID, BatchID, AdjustmentDate, QuantityDelta,
         ReasonCode, UnitCost, ApprovedBy)
    SELECT TOP (@AdjCount)
        p.WarehouseID,
        p.ProductID,
        p.BatchID,
        adj.AdjustmentDate,
        /* expiry and damage are write-offs (negative); cycle counts go both ways */
        CAST(CASE WHEN rc.ReasonCode IN ('Expiry','Damage','Theft','Recall')
                       THEN -1 * (1 + (p.pQty % 20)) * 0.05 * p.ReceivedQuantity
                  WHEN p.pQty % 2 = 0
                       THEN  (1 + (p.pQty % 8)) * 0.01 * p.ReceivedQuantity
                  ELSE  -1 * (1 + (p.pQty % 8)) * 0.01 * p.ReceivedQuantity
             END AS DECIMAL(18,3)),
        rc.ReasonCode,
        pr.UnitCost,
        CONCAT(N'inv_sup', RIGHT('00' + CAST((p.rn % 15) + 1 AS VARCHAR(3)), 2))
    FROM picked p
    JOIN master.Product pr ON pr.ProductID = p.ProductID
    CROSS APPLY (SELECT CASE
            /* a lot that has genuinely expired gets written off for Expiry */
            WHEN p.ExpiryDate IS NOT NULL AND p.ExpiryDate < CAST(SYSUTCDATETIME() AS DATE)
                 AND p.pReason < 45                 THEN 'Expiry'
            WHEN p.BatchStatus = 'Recalled'
                 AND p.pReason < 70                 THEN 'Recall'
            WHEN p.pReason < 44                     THEN 'CycleCount'
            WHEN p.pReason < 66                     THEN 'Damage'
            WHEN p.pReason < 78                     THEN 'Correction'
            WHEN p.pReason < 84                     THEN 'Theft'
            ELSE 'Other' END AS ReasonCode) rc
    CROSS APPLY (SELECT CASE
            WHEN DATEADD(DAY, 15 + p.pDays, p.ReceiptDate) > @End
                 THEN @End ELSE DATEADD(DAY, 15 + p.pDays, p.ReceiptDate)
        END AS AdjustmentDate) adj
    ORDER BY p.rn
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate stock adjustments', 'inv.StockAdjustment', @@ROWCOUNT;
END;

/*==============================================================================
  2. inv.WarehouseTransfer — network rebalancing.
     From/To must differ (CK_Xfer_Different), so the destination is picked by
     rotating through the warehouse list rather than drawing independently and
     hoping.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM inv.WarehouseTransfer)
BEGIN
    DECLARE @XferCount INT = CAST(gen.fn_Num('WarehouseTransferCount') AS INT);
    DECLARE @WhTotal   INT = (SELECT COUNT(*) FROM gen.WarehousePick);

    IF @WhTotal >= 2
    BEGIN
        DECLARE @ColdTotal INT = (SELECT COUNT(*) FROM gen.WarehousePickCold);

        ;WITH cand AS (
            SELECT grl.GoodsReceiptLineID, gr.WarehouseID AS FromWh, grl.ProductID,
                   grl.BatchID, gr.ReceiptDate, grl.ReceivedQuantity,
                   p.TemperatureReq,
                   ROW_NUMBER() OVER (ORDER BY gr.ReceiptNumber DESC, grl.ProductID,
                                               grl.GoodsReceiptLineID) AS rn
            FROM [proc].GoodsReceiptLine grl
            JOIN [proc].GoodsReceipt gr ON gr.GoodsReceiptID = grl.GoodsReceiptID
            JOIN master.Product p       ON p.ProductID       = grl.ProductID
            WHERE grl.ReceivedQuantity > 0
        ),
        picked AS (
            SELECT c.*,
                   (r1.R / 1000) % 100 AS pStatus,
                   (r2.R / 1000) % 100 AS pQty,
                   (r3.R / 1000) % 60  AS pDays,
                   (r4.R / 1000) % @WhTotal AS pHop
            FROM cand c
            CROSS APPLY gen.Rand(c.rn, @Seed + 1011) r1
            CROSS APPLY gen.Rand(c.rn, @Seed + 1012) r2
            CROSS APPLY gen.Rand(c.rn, @Seed + 1013) r3
            CROSS APPLY gen.Rand(c.rn, @Seed + 1014) r4
        )
        INSERT inv.WarehouseTransfer
            (TransferNumber, FromWarehouseID, ToWarehouseID, ProductID, BatchID,
             TransferQuantity, ShipDate, ReceiveDate, TransferStatus)
        SELECT TOP (@XferCount)
            CONCAT('TRF-', RIGHT('00000000' + CAST(p.GoodsReceiptLineID AS VARCHAR(9)), 8)),
            p.FromWh,
            dest.WarehouseID,
            p.ProductID,
            p.BatchID,
            CAST(tq.Q AS DECIMAL(18,3)),
            sd.ShipDate,
            /* InTransit transfers have no receive date yet - that is the point */
            CASE WHEN st.TransferStatus = 'Completed'
                 THEN DATEADD(DAY, 1 + (p.pDays % 5), sd.ShipDate) END,
            st.TransferStatus
        FROM picked p
        /* Destination rules:
             - the rotation offset is forced into 1..N-1, so dest can never land
               back on src and CK_Xfer_Different holds by construction rather
               than by filtering rows out afterwards;
             - a refrigerated or frozen lot may only move to a cold-chain
               warehouse, so those rotate within the cold-capable subset. */
        JOIN gen.WarehousePick src ON src.WarehouseID = p.FromWh
        OUTER APPLY (SELECT d.WarehouseID FROM gen.WarehousePick d
                     WHERE p.TemperatureReq = 'Ambient' AND @WhTotal > 1
                       AND d.Seq = ((src.Seq - 1 + 1 + (p.pHop % (@WhTotal - 1))) % @WhTotal) + 1) dAmb
        OUTER APPLY (SELECT d.WarehouseID FROM gen.WarehousePickCold d
                     JOIN gen.WarehousePickCold sc ON sc.WarehouseID = p.FromWh
                     WHERE p.TemperatureReq <> 'Ambient' AND @ColdTotal > 1
                       AND d.Seq = ((sc.Seq - 1 + 1 + (p.pHop % (@ColdTotal - 1))) % @ColdTotal) + 1) dCold
        CROSS APPLY (SELECT ISNULL(dAmb.WarehouseID, dCold.WarehouseID) AS WarehouseID) dest
        CROSS APPLY (SELECT CASE WHEN p.pStatus < 86 THEN 'Completed'
                                 WHEN p.pStatus < 96 THEN 'InTransit'
                                 ELSE 'Cancelled' END AS TransferStatus) st
        CROSS APPLY (SELECT CASE
                WHEN DATEADD(DAY, 10 + p.pDays, p.ReceiptDate) > @End
                     THEN @End ELSE DATEADD(DAY, 10 + p.pDays, p.ReceiptDate)
            END AS ShipDate) sd
        CROSS APPLY (SELECT CASE WHEN p.ReceivedQuantity * 0.25 < 1 THEN 1
                                 ELSE p.ReceivedQuantity * (0.10 + (p.pQty % 30) / 100.0)
                            END AS Q) tq
        WHERE dest.WarehouseID IS NOT NULL
          AND dest.WarehouseID <> p.FromWh
        ORDER BY p.rn
        OPTION (MAXDOP 1);

        EXEC gen.usp_LogStep 'Generate warehouse transfers', 'inv.WarehouseTransfer', @@ROWCOUNT;
    END;
END;

/*==============================================================================
  3. inv.InventoryTransaction — the append-only ledger.
     One row per movement, each traceable to its source document.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM inv.InventoryTransaction)
BEGIN
    DECLARE @rows BIGINT;

    /*---- 3a. Opening balances ----------------------------------------------
      Every real system starts its history with an opening stock load, and
      without one this dataset would open at zero on-hand and go negative the
      moment the first order shipped. Posted as a Receipt against the earliest
      lot, tagged RefDocType = 'OpeningBalance' so Silver can tell it apart
      from a genuine goods receipt.

      Coverage is deliberately partial (~85% of SKUs per DC) and cold-chain
      products are only stocked at cold-chain-capable sites - a DC without
      refrigeration holding vaccines would be an obvious tell.
    -------------------------------------------------------------------------*/
    INSERT inv.InventoryTransaction
        (TransactionDateUtc, TransactionType, WarehouseID, ProductID, BatchID,
         Quantity, UnitCost, RefDocType, RefDocID)
    SELECT
        CAST(@Start AS DATETIME2(3)),
        'Receipt',
        wp.WarehouseID,
        p.ProductID,
        b.BatchID,
        CAST(3 * ISNULL(p.ReorderLevel, 100)
             + ((r.R / 1000) % 40) * ISNULL(p.SafetyStock, 10) AS DECIMAL(18,3)),
        p.UnitCost,
        'OpeningBalance',
        NULL
    FROM gen.WarehousePick wp
    CROSS JOIN master.Product p
    CROSS APPLY gen.Rand(wp.WarehouseID * 100003 + p.ProductID, @Seed + 1021) r
    LEFT JOIN inv.Batch b
      ON  b.ProductID   = p.ProductID
      AND b.BatchNumber = CONCAT('LOT-', RIGHT('000000' + CAST(p.ProductID AS VARCHAR(7)), 6), '-01')
    WHERE p.ProductStatus = 'Active'
      AND (r.R / 1000) % 100 < 85
      AND (p.TemperatureReq = 'Ambient' OR wp.IsColdChainEnabled = 1)
    ORDER BY wp.WarehouseID, p.ProductID
    OPTION (MAXDOP 1);

    SET @rows = @@ROWCOUNT;
    EXEC gen.usp_LogStep 'Ledger: opening balances', 'inv.InventoryTransaction', @rows;

    /*---- 3b. Receipts (+) : goods actually accepted into stock --------------*/
    INSERT inv.InventoryTransaction
        (TransactionDateUtc, TransactionType, WarehouseID, ProductID, BatchID,
         Quantity, UnitCost, RefDocType, RefDocID)
    SELECT
        CAST(DATEADD(HOUR, 9 + (grl.GoodsReceiptLineID % 8), CAST(gr.ReceiptDate AS DATETIME2(3))) AS DATETIME2(3)),
        'Receipt',
        gr.WarehouseID,
        grl.ProductID,
        grl.BatchID,
        /* net of QA rejections - rejected stock never enters the ledger */
        CAST(grl.ReceivedQuantity - grl.RejectedQuantity AS DECIMAL(18,3)),
        pol.UnitPrice,
        'GoodsReceipt',
        gr.GoodsReceiptID
    FROM [proc].GoodsReceiptLine grl
    JOIN [proc].GoodsReceipt gr       ON gr.GoodsReceiptID      = grl.GoodsReceiptID
    JOIN [proc].PurchaseOrderLine pol ON pol.PurchaseOrderLineID = grl.PurchaseOrderLineID
    WHERE grl.ReceivedQuantity - grl.RejectedQuantity > 0
    ORDER BY gr.GoodsReceiptID, grl.GoodsReceiptLineID
    OPTION (MAXDOP 1);

    SET @rows = @@ROWCOUNT;
    EXEC gen.usp_LogStep 'Ledger: receipts', 'inv.InventoryTransaction', @rows;

    /*---- 3c. Issues (-) : stock shipped to customers, batched ---------------
      The single biggest source. Chunked by ShipmentLineID so the log stays
      bounded on the full profile.
    -------------------------------------------------------------------------*/
    DECLARE @MinID BIGINT = (SELECT MIN(ShipmentLineID) FROM dist.ShipmentLine);
    DECLARE @MaxID BIGINT = (SELECT MAX(ShipmentLineID) FROM dist.ShipmentLine);
    DECLARE @Lo    BIGINT = @MinID;
    DECLARE @Issued BIGINT = 0;

    WHILE @Lo IS NOT NULL AND @Lo <= @MaxID
    BEGIN
        INSERT inv.InventoryTransaction
            (TransactionDateUtc, TransactionType, WarehouseID, ProductID, BatchID,
             Quantity, UnitCost, RefDocType, RefDocID)
        SELECT
            CAST(DATEADD(HOUR, 14 + (sl.ShipmentLineID % 5), CAST(sh.ShipDate AS DATETIME2(3))) AS DATETIME2(3)),
            'Issue',
            sh.WarehouseID,
            sl.ProductID,
            sl.BatchID,
            -1 * sl.ShippedQuantity,          -- signed: issues reduce on-hand
            p.UnitCost,
            'Shipment',
            sh.ShipmentID
        FROM dist.ShipmentLine sl
        JOIN dist.Shipment sh  ON sh.ShipmentID = sl.ShipmentID
        JOIN master.Product p  ON p.ProductID   = sl.ProductID
        WHERE sl.ShipmentLineID >= @Lo
          AND sl.ShipmentLineID <  @Lo + @BatchSize
          AND sl.ShippedQuantity > 0
          AND sh.ShipDate IS NOT NULL
        ORDER BY sl.ShipmentLineID
        OPTION (MAXDOP 1);

        SET @Issued = @Issued + @@ROWCOUNT;
        SET @Lo = @Lo + @BatchSize;
    END;

    EXEC gen.usp_LogStep 'Ledger: customer issues (batched)', 'inv.InventoryTransaction', @Issued;

    /*---- 3d. Returns (+) : failed/returned shipments come back --------------*/
    INSERT inv.InventoryTransaction
        (TransactionDateUtc, TransactionType, WarehouseID, ProductID, BatchID,
         Quantity, UnitCost, RefDocType, RefDocID)
    SELECT
        CAST(DATEADD(DAY, 4, CAST(sh.ShipDate AS DATETIME2(3))) AS DATETIME2(3)),
        'Return',
        sh.WarehouseID,
        sl.ProductID,
        sl.BatchID,
        sl.ShippedQuantity,
        p.UnitCost,
        'Shipment',
        sh.ShipmentID
    FROM dist.ShipmentLine sl
    JOIN dist.Shipment sh ON sh.ShipmentID = sl.ShipmentID
    JOIN master.Product p ON p.ProductID   = sl.ProductID
    WHERE sh.ShipmentStatus IN ('Returned','Failed')
      AND sl.ShippedQuantity > 0
      AND sh.ShipDate IS NOT NULL
    ORDER BY sl.ShipmentLineID
    OPTION (MAXDOP 1);

    SET @rows = @@ROWCOUNT;
    EXEC gen.usp_LogStep 'Ledger: returns', 'inv.InventoryTransaction', @rows;

    /*---- 3e. Adjustments (+/-) ---------------------------------------------*/
    INSERT inv.InventoryTransaction
        (TransactionDateUtc, TransactionType, WarehouseID, ProductID, BatchID,
         Quantity, UnitCost, RefDocType, RefDocID)
    SELECT
        CAST(DATEADD(HOUR, 11, CAST(a.AdjustmentDate AS DATETIME2(3))) AS DATETIME2(3)),
        CASE WHEN a.QuantityDelta >= 0 THEN 'AdjustmentIn' ELSE 'AdjustmentOut' END,
        a.WarehouseID, a.ProductID, a.BatchID,
        a.QuantityDelta,
        a.UnitCost,
        'Adjustment',
        a.StockAdjustmentID
    FROM inv.StockAdjustment a
    ORDER BY a.StockAdjustmentID
    OPTION (MAXDOP 1);

    SET @rows = @@ROWCOUNT;
    EXEC gen.usp_LogStep 'Ledger: stock adjustments', 'inv.InventoryTransaction', @rows;

    /*---- 3f. Transfers : two rows per transfer, out then in ----------------
      TransferIn is only posted once the receiving DC actually books it, so an
      InTransit transfer legitimately shows stock missing from both ends. That
      in-transit gap is a real reconciliation finding (DQ scenario T5), not a
      generation bug.
    -------------------------------------------------------------------------*/
    INSERT inv.InventoryTransaction
        (TransactionDateUtc, TransactionType, WarehouseID, ProductID, BatchID,
         Quantity, UnitCost, RefDocType, RefDocID)
    SELECT
        CAST(DATEADD(HOUR, 10, CAST(t.ShipDate AS DATETIME2(3))) AS DATETIME2(3)),
        'TransferOut', t.FromWarehouseID, t.ProductID, t.BatchID,
        -1 * t.TransferQuantity, p.UnitCost, 'Transfer', t.WarehouseTransferID
    FROM inv.WarehouseTransfer t
    JOIN master.Product p ON p.ProductID = t.ProductID
    WHERE t.TransferStatus <> 'Cancelled' AND t.ShipDate IS NOT NULL

    UNION ALL

    SELECT
        CAST(DATEADD(HOUR, 10, CAST(t.ReceiveDate AS DATETIME2(3))) AS DATETIME2(3)),
        'TransferIn', t.ToWarehouseID, t.ProductID, t.BatchID,
        t.TransferQuantity, p.UnitCost, 'Transfer', t.WarehouseTransferID
    FROM inv.WarehouseTransfer t
    JOIN master.Product p ON p.ProductID = t.ProductID
    WHERE t.TransferStatus = 'Completed' AND t.ReceiveDate IS NOT NULL
    /* ordinal positions: a UNION ALL has no column names to order by */
    ORDER BY 9, 2
    OPTION (MAXDOP 1);

    SET @rows = @@ROWCOUNT;
    EXEC gen.usp_LogStep 'Ledger: warehouse transfers', 'inv.InventoryTransaction', @rows;
END;

/*==============================================================================
  4. inv.InventoryBalance — current on-hand, folded up from the ledger.

     Deliberately NOT a second invented dataset: balance == SUM(ledger) by
     construction, so the Phase 11 reconciliation starts from a known-good
     state and any later drift is a real finding.

     AllocatedQuantity comes from order lines that are allocated but not yet
     shipped, capped at on-hand so AvailableQuantity cannot go absurd.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM inv.InventoryBalance)
BEGIN
    ;WITH led AS (
        SELECT WarehouseID, ProductID, BatchID,
               SUM(Quantity) AS OnHand,
               /* weighted average cost of the inbound movements only */
               CASE WHEN SUM(CASE WHEN Quantity > 0 THEN Quantity ELSE 0 END) > 0
                    THEN SUM(CASE WHEN Quantity > 0 THEN Quantity * ISNULL(UnitCost,0) ELSE 0 END)
                         / SUM(CASE WHEN Quantity > 0 THEN Quantity ELSE 0 END)
               END AS AvgCost
        FROM inv.InventoryTransaction
        GROUP BY WarehouseID, ProductID, BatchID
    )
    INSERT inv.InventoryBalance
        (WarehouseID, ProductID, BatchID, OnHandQuantity, AllocatedQuantity,
         AverageUnitCost, AsOfDateUtc)
    SELECT
        led.WarehouseID, led.ProductID, led.BatchID,
        CAST(led.OnHand AS DECIMAL(18,3)),
        0,
        CAST(led.AvgCost AS DECIMAL(19,4)),
        SYSUTCDATETIME()
    FROM led
    WHERE led.OnHand <> 0          -- a fully depleted lot leaves no balance row
    ORDER BY led.WarehouseID, led.ProductID, led.BatchID
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Fold ledger into balances', 'inv.InventoryBalance', @@ROWCOUNT;

    /* Apply allocations to the largest lot per warehouse+product, capped at
       on-hand. Real WMS allocation is lot-specific; approximating it here is a
       documented simplification, not an oversight. */
    ;WITH alloc AS (
        SELECT co.FulfillWarehouseID AS WarehouseID, col.ProductID,
               SUM(col.AllocatedQuantity) AS Allocated
        FROM dist.CustomerOrderLine col
        JOIN dist.CustomerOrder co ON co.CustomerOrderID = col.CustomerOrderID
        WHERE co.OrderStatus = 'Allocated'
          AND col.AllocatedQuantity > 0
        GROUP BY co.FulfillWarehouseID, col.ProductID
    ),
    target AS (
        SELECT ib.InventoryBalanceID, ib.OnHandQuantity, a.Allocated,
               ROW_NUMBER() OVER (PARTITION BY ib.WarehouseID, ib.ProductID
                                  ORDER BY ib.OnHandQuantity DESC) AS rn
        FROM inv.InventoryBalance ib
        JOIN alloc a ON a.WarehouseID = ib.WarehouseID AND a.ProductID = ib.ProductID
        WHERE ib.OnHandQuantity > 0
    )
    UPDATE ib
    SET AllocatedQuantity = CAST(CASE WHEN t.Allocated > t.OnHandQuantity
                                      THEN t.OnHandQuantity ELSE t.Allocated END AS DECIMAL(18,3)),
        ModifiedDateUtc   = SYSUTCDATETIME()
    FROM inv.InventoryBalance ib
    JOIN target t ON t.InventoryBalanceID = ib.InventoryBalanceID
    WHERE t.rn = 1;

    EXEC gen.usp_LogStep 'Apply open allocations to balances', 'inv.InventoryBalance', @@ROWCOUNT;

    /*--------------------------------------------------------------------------
      LOT CORRECTIONS.

      Generation assigns each issue to the lot the warehouse was receiving at
      the time; it does not simulate lot-level allocation against live
      availability, which would need a row-by-row running balance and is not
      worth the cost here. The visible artefact is a lot showing negative
      on-hand while a sibling lot of the same product at the same warehouse
      sits positive - a picker took stock from the wrong lot.

      Warehouses fix exactly this with a reason-coded lot correction, so that
      is what is posted: a matched pair of adjustments, out of the surplus lot
      and into the deficit lot, at period end. Real documents, real ledger
      rows, so SUM(ledger) = balance still holds afterwards.

      What it cannot fix is a warehouse+product that is net negative overall -
      genuinely more issued than received. Those are left alone: they are the
      unposted-receipt / in-transit discrepancy of DQ scenario T5, and Silver's
      reconciliation is supposed to find them.
    --------------------------------------------------------------------------*/
    ;WITH neg AS (
        SELECT WarehouseID, ProductID, BatchID, OnHandQuantity,
               ROW_NUMBER() OVER (PARTITION BY WarehouseID, ProductID
                                  ORDER BY OnHandQuantity ASC) AS rn
        FROM inv.InventoryBalance
        WHERE OnHandQuantity < 0 AND BatchID IS NOT NULL
    ),
    pos AS (
        SELECT WarehouseID, ProductID, BatchID, OnHandQuantity,
               ROW_NUMBER() OVER (PARTITION BY WarehouseID, ProductID
                                  ORDER BY OnHandQuantity DESC) AS rn
        FROM inv.InventoryBalance
        WHERE OnHandQuantity > 0 AND BatchID IS NOT NULL
    ),
    pair AS (
        /* biggest deficit against biggest surplus, second against second, ... */
        SELECT neg.WarehouseID, neg.ProductID,
               neg.BatchID AS DeficitBatchID, pos.BatchID AS SurplusBatchID,
               CASE WHEN -neg.OnHandQuantity < pos.OnHandQuantity
                    THEN -neg.OnHandQuantity ELSE pos.OnHandQuantity END AS Qty
        FROM neg
        JOIN pos ON pos.WarehouseID = neg.WarehouseID
                AND pos.ProductID   = neg.ProductID
                AND pos.rn          = neg.rn
    )
    INSERT inv.StockAdjustment
        (WarehouseID, ProductID, BatchID, AdjustmentDate, QuantityDelta,
         ReasonCode, UnitCost, ApprovedBy)
    SELECT p.WarehouseID, p.ProductID, p.DeficitBatchID, @End,
           CAST(p.Qty AS DECIMAL(18,3)), 'Correction', pr.UnitCost, N'lot_correction'
    FROM pair p JOIN master.Product pr ON pr.ProductID = p.ProductID
    WHERE p.Qty > 0
    UNION ALL
    SELECT p.WarehouseID, p.ProductID, p.SurplusBatchID, @End,
           CAST(-p.Qty AS DECIMAL(18,3)), 'Correction', pr.UnitCost, N'lot_correction'
    FROM pair p JOIN master.Product pr ON pr.ProductID = p.ProductID
    WHERE p.Qty > 0
    ORDER BY 1, 2, 3
    OPTION (MAXDOP 1);

    DECLARE @corrections INT = @@ROWCOUNT;
    EXEC gen.usp_LogStep 'Lot corrections raised', 'inv.StockAdjustment', @corrections;

    /* post them to the ledger, so the balance stays reconcilable */
    INSERT inv.InventoryTransaction
        (TransactionDateUtc, TransactionType, WarehouseID, ProductID, BatchID,
         Quantity, UnitCost, RefDocType, RefDocID)
    SELECT CAST(DATEADD(HOUR, 17, CAST(a.AdjustmentDate AS DATETIME2(3))) AS DATETIME2(3)),
           CASE WHEN a.QuantityDelta >= 0 THEN 'AdjustmentIn' ELSE 'AdjustmentOut' END,
           a.WarehouseID, a.ProductID, a.BatchID, a.QuantityDelta, a.UnitCost,
           'Adjustment', a.StockAdjustmentID
    FROM inv.StockAdjustment a
    WHERE a.ApprovedBy = N'lot_correction'
    ORDER BY a.StockAdjustmentID
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Lot corrections posted to ledger', 'inv.InventoryTransaction', @@ROWCOUNT;

    /* and move the balances by the same amounts */
    UPDATE ib
    SET OnHandQuantity  = ib.OnHandQuantity + c.Delta,
        ModifiedDateUtc = SYSUTCDATETIME()
    FROM inv.InventoryBalance ib
    JOIN (SELECT WarehouseID, ProductID, BatchID, SUM(QuantityDelta) AS Delta
          FROM inv.StockAdjustment
          WHERE ApprovedBy = N'lot_correction'
          GROUP BY WarehouseID, ProductID, BatchID) c
      ON c.WarehouseID = ib.WarehouseID
     AND c.ProductID   = ib.ProductID
     AND c.BatchID     = ib.BatchID;

    EXEC gen.usp_LogStep 'Lot corrections applied to balances', 'inv.InventoryBalance', @@ROWCOUNT;
END;

PRINT 'Inventory generation complete.';
GO
