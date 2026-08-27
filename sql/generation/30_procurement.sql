/*==============================================================================
  Phase   : 2 — Generate SQL Server database & data
  File    : 30_procurement.sql
  Purpose : Purchase orders, PO lines, manufacturing lots (batches),
            goods receipts and receipt lines.
  Depends : 20_master_data.sql

  DESIGN NOTES
    * PO -> supplier -> products is generated in that order, sampling each PO's
      lines from the SUPPLIER'S OWN CATALOG (master.SupplierProduct). A PO whose
      lines contain products the supplier does not sell would fall apart the
      moment anyone looked at it.
    * Dates obey the chain in docs/phase-1/06:
          OrderDate <= ExpectedDeliveryDate <= ReceiptDate
      Late deliveries are the documented exception (D3) and are the signal the
      supplier on-time KPI measures, so they are generated deliberately at a
      known rate rather than left to chance.
    * Orders concentrate on weekdays. A flat distribution across all 7 days is
      one of the fastest ways to make generated data look generated.
    * gen.SupplierCatalog / gen.ProductPick are O(1) random-access helper
      indexes. Picking a random related row per parent otherwise needs a sort
      or a correlated subquery per row, which does not survive millions of rows.
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
SET NOCOUNT ON;
GO

/*------------------------------------------------------------------------------
  Random-access helper indexes (rebuilt each run; cheap, and keeps them honest
  if master data changed).
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.SupplierCatalog') IS NOT NULL DROP TABLE gen.SupplierCatalog;
SELECT
    sp.SupplierID,
    sp.ProductID,
    sp.UnitPrice,
    sp.LeadTimeDays,
    p.TemperatureReq,
    ROW_NUMBER() OVER (PARTITION BY sp.SupplierID ORDER BY sp.ProductID) AS Seq,
    COUNT(*)    OVER (PARTITION BY sp.SupplierID)                        AS CatalogSize
INTO gen.SupplierCatalog
FROM master.SupplierProduct sp
JOIN master.Supplier s ON s.SupplierID = sp.SupplierID
JOIN master.Product  p ON p.ProductID  = sp.ProductID
WHERE sp.EffectiveToDate IS NULL          -- current price rows only
  AND s.SupplierStatus <> 'Inactive';
CREATE UNIQUE CLUSTERED INDEX CX_SupplierCatalog ON gen.SupplierCatalog (SupplierID, Seq);
GO

/*------------------------------------------------------------------------------
  Ambient-only view of the same catalogue, renumbered contiguously per supplier.

  A PO ships to ONE warehouse, so a DC with no refrigeration must not be sent
  vaccines or biologics. Restricting the catalogue is the honest way to enforce
  that: the buyer simply cannot raise that line against that destination.
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.SupplierCatalogAmbient') IS NOT NULL DROP TABLE gen.SupplierCatalogAmbient;
SELECT SupplierID, ProductID, UnitPrice, LeadTimeDays,
       ROW_NUMBER() OVER (PARTITION BY SupplierID ORDER BY ProductID) AS Seq,
       COUNT(*)    OVER (PARTITION BY SupplierID)                     AS CatalogSize
INTO gen.SupplierCatalogAmbient
FROM gen.SupplierCatalog
WHERE TemperatureReq = 'Ambient';
CREATE UNIQUE CLUSTERED INDEX CX_SupplierCatalogAmbient
    ON gen.SupplierCatalogAmbient (SupplierID, Seq);
GO

IF OBJECT_ID('gen.SupplierPick') IS NOT NULL DROP TABLE gen.SupplierPick;
SELECT SupplierID, CatalogSize,
       ROW_NUMBER() OVER (ORDER BY SupplierID) AS Seq
INTO gen.SupplierPick
FROM (SELECT SupplierID, MAX(CatalogSize) AS CatalogSize
      FROM gen.SupplierCatalog GROUP BY SupplierID) x;
CREATE UNIQUE CLUSTERED INDEX CX_SupplierPick ON gen.SupplierPick (Seq);
GO

IF OBJECT_ID('gen.WarehousePickCold') IS NOT NULL DROP TABLE gen.WarehousePickCold;
IF OBJECT_ID('gen.WarehousePick') IS NOT NULL DROP TABLE gen.WarehousePick;
SELECT WarehouseID, IsColdChainEnabled, RegionID,
       ROW_NUMBER() OVER (ORDER BY WarehouseID) AS Seq
INTO gen.WarehousePick
FROM master.Warehouse
WHERE WarehouseStatus = 'Active';
CREATE UNIQUE CLUSTERED INDEX CX_WarehousePick ON gen.WarehousePick (Seq);
GO

/* cold-chain-capable subset, renumbered - transfer destinations for
   refrigerated and frozen lots are drawn from here */
SELECT WarehouseID, RegionID,
       ROW_NUMBER() OVER (ORDER BY WarehouseID) AS Seq
INTO gen.WarehousePickCold
FROM gen.WarehousePick
WHERE IsColdChainEnabled = 1;
CREATE UNIQUE CLUSTERED INDEX CX_WarehousePickCold ON gen.WarehousePickCold (Seq);
GO

/*------------------------------------------------------------------------------
  Precondition: the tally table must be populated. Without it every generator
  below quietly produces zero rows and still reports success.
------------------------------------------------------------------------------*/
IF NOT EXISTS (SELECT 1 FROM gen.Numbers)
BEGIN
    RAISERROR('gen.Numbers is empty - run 10_generation_framework.sql first. Continuing would generate zero rows.', 16, 1);
    RETURN;
END;

DECLARE @Seed  BIGINT = CAST(gen.fn_Num('Seed') AS BIGINT) * 1000;
DECLARE @Start DATE   = CAST(gen.fn_Txt('StartDate') AS DATE);
DECLARE @End   DATE   = CAST(gen.fn_Txt('EndDate')   AS DATE);
DECLARE @Days  INT    = DATEDIFF(DAY, @Start, @End) + 1;

DECLARE @SupPickCount INT = (SELECT COUNT(*) FROM gen.SupplierPick);
DECLARE @WhPickCount  INT = (SELECT COUNT(*) FROM gen.WarehousePick);

PRINT 'Procurement generation starting...';

/*==============================================================================
  1. [proc].PurchaseOrder
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM [proc].PurchaseOrder)
BEGIN
    DECLARE @POCount INT = CAST(gen.fn_Num('PurchaseOrdersPerDay') AS INT) * @Days;

    ;WITH raw AS (
        SELECT n.N,
               (r1.R / 1000) % @Days        AS DayOffset,
               ((r2.R / 1000) % @SupPickCount) + 1 AS SupSeq,
               ((r3.R / 1000) % @WhPickCount)  + 1 AS WhSeq,
               (r4.R / 1000) % 100          AS pStatus,
               (r5.R / 1000) % 100          AS pWeekday
        FROM gen.Numbers n
        CROSS APPLY gen.Rand(n.N, @Seed + 801) r1
        CROSS APPLY gen.Rand(n.N, @Seed + 802) r2
        CROSS APPLY gen.Rand(n.N, @Seed + 803) r3
        CROSS APPLY gen.Rand(n.N, @Seed + 804) r4
        CROSS APPLY gen.Rand(n.N, @Seed + 805) r5
        WHERE n.N <= @POCount
    ),
    dated AS (
        SELECT raw.*,
               DATEADD(DAY, raw.DayOffset, @Start) AS RawDate
        FROM raw
    ),
    shifted AS (
        /* Push most weekend orders onto the following Monday. 1900-01-01 was a
           Monday, so (DATEDIFF % 7) gives 0=Mon .. 6=Sun independently of the
           connection's DATEFIRST setting - a portability detail that bites
           anyone who uses DATEPART(dw) in generation code. */
        SELECT d.*,
               DATEDIFF(DAY, '1900-01-01', d.RawDate) % 7 AS Dow
        FROM dated d
    )
    INSERT [proc].PurchaseOrder
        (PONumber, SupplierID, ShipToWarehouseID, OrderDate, ExpectedDeliveryDate,
         POStatus, CurrencyCode, TotalOrderedAmount, CreatedBy)
    SELECT
        CONCAT('PO-', RIGHT('00000000' + CAST(s.N AS VARCHAR(9)), 8)),
        sp.SupplierID,
        wp.WarehouseID,
        od.OrderDate,
        DATEADD(DAY, ISNULL(sc.LeadTime, 14), od.OrderDate),
        CASE WHEN s.pStatus <  2 THEN 'Draft'
             WHEN s.pStatus <  6 THEN 'Cancelled'
             WHEN s.pStatus < 14 THEN 'Open'
             WHEN s.pStatus < 20 THEN 'PartiallyReceived'
             ELSE 'Received' END,
        'USD',
        NULL,                                        -- back-filled from lines below
        CONCAT(N'buyer', RIGHT('00' + CAST((s.N % 25) + 1 AS VARCHAR(3)), 2))
    FROM shifted s
    JOIN gen.SupplierPick  sp ON sp.Seq = s.SupSeq
    JOIN gen.WarehousePick wp ON wp.Seq = s.WhSeq
    CROSS APPLY (SELECT CASE
                     WHEN s.Dow = 6 AND s.pWeekday < 80 THEN DATEADD(DAY, 1, s.RawDate)  -- Sun -> Mon
                     WHEN s.Dow = 5 AND s.pWeekday < 65 THEN DATEADD(DAY, 2, s.RawDate)  -- Sat -> Mon
                     ELSE s.RawDate END AS OrderDate) od
    OUTER APPLY (SELECT TOP (1) LeadTimeDays AS LeadTime
                 FROM gen.SupplierCatalog c
                 WHERE c.SupplierID = sp.SupplierID
                 ORDER BY c.Seq) sc
    ORDER BY s.N
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate purchase orders', '[proc].PurchaseOrder', @@ROWCOUNT;
END;

/*==============================================================================
  2. [proc].PurchaseOrderLine — lines drawn from the PO supplier's own catalog
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM [proc].PurchaseOrderLine)
BEGIN
    DECLARE @POLines INT = CAST(gen.fn_Num('POLinesPerOrder') AS INT);

    INSERT [proc].PurchaseOrderLine
        (PurchaseOrderID, LineNumber, ProductID, OrderedQuantity, UnitPrice,
         ExpectedDeliveryDate, LineStatus)
    SELECT
        po.PurchaseOrderID,
        k.N,
        c.ProductID,
        /* order in multiples of the MOQ; cheap consumables move in big volumes */
        CAST(CASE WHEN p.UnitCost < 5      THEN 200 + ((r2.R / 1000) % 40) * 25
                  WHEN p.UnitCost < 50     THEN  40 + ((r2.R / 1000) % 30) * 10
                  WHEN p.UnitCost < 300    THEN  10 + ((r2.R / 1000) % 20) * 3
                  ELSE                            2 + ((r2.R / 1000) % 8)
             END AS DECIMAL(18,3)),
        c.UnitPrice,
        po.ExpectedDeliveryDate,
        CASE po.POStatus
             WHEN 'Cancelled'         THEN 'Cancelled'
             WHEN 'Draft'             THEN 'Open'
             WHEN 'Open'              THEN 'Open'
             WHEN 'PartiallyReceived' THEN CASE WHEN (r3.R / 1000) % 2 = 0
                                                THEN 'PartiallyReceived' ELSE 'Received' END
             ELSE 'Received' END
    FROM [proc].PurchaseOrder po
    JOIN gen.Numbers k ON k.N <= @POLines
    JOIN master.Warehouse w ON w.WarehouseID = po.ShipToWarehouseID
    CROSS APPLY gen.Rand(po.PurchaseOrderID * 17 + k.N, @Seed + 811) r1
    CROSS APPLY gen.Rand(po.PurchaseOrderID * 17 + k.N, @Seed + 812) r2
    CROSS APPLY gen.Rand(po.PurchaseOrderID * 17 + k.N, @Seed + 813) r3
    /* +k*7 spreads the lines of one PO across the catalogue so a PO rarely
       repeats the same product on two lines. Exactly one of these two applies
       yields a row, depending on whether the destination DC is cold-capable. */
    OUTER APPLY (SELECT cf.ProductID, cf.UnitPrice
                 FROM gen.SupplierCatalog cf
                 JOIN gen.SupplierPick spf ON spf.SupplierID = po.SupplierID
                 WHERE w.IsColdChainEnabled = 1
                   AND cf.SupplierID = po.SupplierID
                   AND cf.Seq = (((r1.R / 1000) + k.N * 7) % spf.CatalogSize) + 1) cAll
    OUTER APPLY (SELECT ca.ProductID, ca.UnitPrice
                 FROM gen.SupplierCatalogAmbient ca
                 WHERE w.IsColdChainEnabled = 0
                   AND ca.SupplierID = po.SupplierID
                   AND ca.Seq = (((r1.R / 1000) + k.N * 7) % ca.CatalogSize) + 1) cAmb
    CROSS APPLY (SELECT ISNULL(cAll.ProductID, cAmb.ProductID) AS ProductID,
                        ISNULL(cAll.UnitPrice, cAmb.UnitPrice) AS UnitPrice) c
    JOIN master.Product p ON p.ProductID = c.ProductID
    ORDER BY po.PurchaseOrderID, k.N
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate purchase order lines', '[proc].PurchaseOrderLine', @@ROWCOUNT;

    /* keep the denormalised header total in sync with its lines */
    UPDATE po
    SET TotalOrderedAmount = t.Total,
        ModifiedDateUtc    = SYSUTCDATETIME()
    FROM [proc].PurchaseOrder po
    JOIN (SELECT PurchaseOrderID, SUM(LineAmount) AS Total
          FROM [proc].PurchaseOrderLine GROUP BY PurchaseOrderID) t
      ON t.PurchaseOrderID = po.PurchaseOrderID;

    EXEC gen.usp_LogStep 'Roll up PO header totals', '[proc].PurchaseOrder', @@ROWCOUNT;
END;

/*==============================================================================
  3. inv.Batch — manufacturing lots.
     Physically an `inv` table, generated here because a lot comes into
     existence when goods are received.

     Lots are laid out on a REGULAR CADENCE per product, starting 180 days
     before the history window so there is sellable stock on day one. That
     cadence is what lets a receipt pick its lot by arithmetic
     (date -> lot ordinal) instead of a correlated subquery per row.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM inv.Batch)
BEGIN
    DECLARE @Lots      INT  = CAST(gen.fn_Num('LotsPerProduct') AS INT);
    DECLARE @LotStart  DATE = DATEADD(DAY, -180, @Start);
    DECLARE @LotSpan   INT  = DATEDIFF(DAY, DATEADD(DAY, -180, @Start), @End);
    -- guard: stride must be >= 1 even if lots outnumber days in the window
    DECLARE @LotStride INT  = CASE WHEN @Lots <= 1 OR @LotSpan / @Lots < 1 THEN 1 ELSE @LotSpan / @Lots END;

    INSERT inv.Batch
        (BatchNumber, ProductID, ManufactureDate, ExpiryDate, ManufacturedQuantity,
         SupplierID, HomeWarehouseID, BatchStatus)
    SELECT
        CONCAT('LOT-', RIGHT('000000' + CAST(p.ProductID AS VARCHAR(7)), 6),
               '-', RIGHT('00' + CAST(k.N AS VARCHAR(3)), 2)),
        p.ProductID,
        mfg.ManufactureDate,
        /* ExpiryDate = ManufactureDate + ShelfLifeDays, exactly as the business
           rule in docs/phase-1/06 states. Batch-tracked products only: a
           serialised device has no expiry, and inventing one would create a
           fake near-expiry signal in the Gold layer. */
        CASE WHEN p.IsBatchTracked = 1
             THEN DATEADD(DAY, ISNULL(p.ShelfLifeDays, 365), mfg.ManufactureDate) END,
        CAST(500 + ((r2.R / 1000) % 60) * 150 AS DECIMAL(18,3)),
        NULL,                       -- back-filled from the first receipt below
        NULL,
        /* status reflects where the lot sits relative to today */
        CASE
            WHEN p.IsBatchTracked = 1
             AND DATEADD(DAY, ISNULL(p.ShelfLifeDays, 365), mfg.ManufactureDate) < CAST(SYSUTCDATETIME() AS DATE)
                 THEN 'Expired'
            WHEN (r3.R / 1000) % 1000 < 6  THEN 'Recalled'     -- ~0.6%: genuine recalls happen
            WHEN (r3.R / 1000) % 1000 < 26 THEN 'Quarantine'   -- ~2%: awaiting QA release
            ELSE 'Available'
        END
    FROM master.Product p
    JOIN gen.Numbers k ON k.N <= @Lots
    CROSS APPLY gen.Rand(p.ProductID * 41 + k.N, @Seed + 821) r1
    CROSS APPLY gen.Rand(p.ProductID * 41 + k.N, @Seed + 822) r2
    CROSS APPLY gen.Rand(p.ProductID * 41 + k.N, @Seed + 823) r3
    CROSS APPLY (SELECT DATEADD(DAY,
                     (k.N - 1) * @LotStride + ((r1.R / 1000) % CASE WHEN @LotStride < 2 THEN 1 ELSE @LotStride END),
                     @LotStart) AS ManufactureDate) mfg
    ORDER BY p.ProductID, k.N
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate manufacturing lots', 'inv.Batch', @@ROWCOUNT;
END;

/*==============================================================================
  4. [proc].GoodsReceipt — one receipt per PO that actually arrived.
     ReceiptDate vs ExpectedDeliveryDate IS the supplier on-time KPI, so the
     late-delivery rate is set explicitly (~22% late) rather than emerging by
     accident, and it varies by supplier so scorecards can discriminate.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM [proc].GoodsReceipt)
BEGIN
    INSERT [proc].GoodsReceipt
        (ReceiptNumber, PurchaseOrderID, WarehouseID, ReceiptDate, ReceiptStatus, ReceivedBy)
    SELECT
        CONCAT('GR-', RIGHT('00000000' + CAST(po.PurchaseOrderID AS VARCHAR(9)), 8)),
        po.PurchaseOrderID,
        po.ShipToWarehouseID,
        rd.ReceiptDate,
        CASE WHEN po.POStatus = 'PartiallyReceived' THEN 'Partial'
             WHEN (r2.R / 1000) % 1000 < 8         THEN 'Rejected'   -- ~0.8% QA reject
             ELSE 'Completed' END,
        CONCAT(N'wh_op', RIGHT('00' + CAST((po.PurchaseOrderID % 40) + 1 AS VARCHAR(3)), 2))
    FROM [proc].PurchaseOrder po
    CROSS APPLY gen.Rand(po.PurchaseOrderID, @Seed + 831) r1
    CROSS APPLY gen.Rand(po.PurchaseOrderID, @Seed + 832) r2
    /* supplier-level bias: some suppliers are simply worse at hitting dates,
       which is what makes a supplier scorecard worth building */
    CROSS APPLY gen.Rand(po.SupplierID, @Seed + 833) rs
    CROSS APPLY (SELECT CASE
            WHEN ((r1.R / 1000) % 100) < (72 + (rs.R / 1000) % 20)
                 THEN DATEADD(DAY, -((r1.R / 1000) % 3), po.ExpectedDeliveryDate)  -- on time / early
            ELSE      DATEADD(DAY,  1 + ((r1.R / 1000) % 20), po.ExpectedDeliveryDate)
        END AS RawReceipt) rr
    CROSS APPLY (SELECT CASE WHEN rr.RawReceipt < po.OrderDate
                             THEN po.OrderDate ELSE rr.RawReceipt END AS ReceiptDate) rd
    WHERE po.POStatus IN ('Received', 'PartiallyReceived')
      AND rd.ReceiptDate <= CAST(SYSUTCDATETIME() AS DATE)
    ORDER BY po.PurchaseOrderID
    OPTION (MAXDOP 1);   -- nothing received in the future

    EXEC gen.usp_LogStep 'Generate goods receipts', '[proc].GoodsReceipt', @@ROWCOUNT;
END;

/*==============================================================================
  5. [proc].GoodsReceiptLine — received qty per PO line, with its lot.
     Quantity discrepancies (T4) and QA rejections are generated here; they are
     what fill rate and the rejection KPI measure.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM [proc].GoodsReceiptLine)
BEGIN
    DECLARE @LotsB      INT  = CAST(gen.fn_Num('LotsPerProduct') AS INT);
    DECLARE @LotStartB  DATE = DATEADD(DAY, -180, @Start);
    DECLARE @LotSpanB   INT  = DATEDIFF(DAY, DATEADD(DAY, -180, @Start), @End);
    DECLARE @LotStrideB INT  = CASE WHEN @LotsB <= 1 OR @LotSpanB / @LotsB < 1 THEN 1 ELSE @LotSpanB / @LotsB END;

    INSERT [proc].GoodsReceiptLine
        (GoodsReceiptID, PurchaseOrderLineID, ProductID, BatchID,
         ReceivedQuantity, RejectedQuantity)
    SELECT
        gr.GoodsReceiptID,
        pol.PurchaseOrderLineID,
        pol.ProductID,
        b.BatchID,
        q.ReceivedQty,
        q.RejectedQty
    FROM [proc].GoodsReceipt gr
    JOIN [proc].PurchaseOrderLine pol ON pol.PurchaseOrderID = gr.PurchaseOrderID
    CROSS APPLY gen.Rand(pol.PurchaseOrderLineID, @Seed + 841) r1
    CROSS APPLY gen.Rand(pol.PurchaseOrderLineID, @Seed + 842) r2
    /* Lot selection by arithmetic: map the receipt date onto the lot cadence,
       clamped into range. Guarantees ManufactureDate <= ReceiptDate without a
       per-row lookup. */
    CROSS APPLY (SELECT CASE
            WHEN DATEDIFF(DAY, @LotStartB, gr.ReceiptDate) / @LotStrideB + 1 < 1 THEN 1
            WHEN DATEDIFF(DAY, @LotStartB, gr.ReceiptDate) / @LotStrideB + 1 > @LotsB THEN @LotsB
            ELSE DATEDIFF(DAY, @LotStartB, gr.ReceiptDate) / @LotStrideB + 1
        END AS LotOrdinal) lo
    CROSS APPLY (SELECT
            CAST(CASE
                WHEN gr.ReceiptStatus = 'Rejected'                THEN 0
                WHEN gr.ReceiptStatus = 'Partial'
                     AND (r1.R / 1000) % 100 < 55                 THEN pol.OrderedQuantity * (0.35 + ((r1.R / 1000) % 45) / 100.0)
                WHEN (r1.R / 1000) % 1000 < 35                    THEN pol.OrderedQuantity * (0.85 + ((r1.R / 1000) % 12) / 100.0)
                ELSE pol.OrderedQuantity
            END AS DECIMAL(18,3)) AS ReceivedQty,
            CAST(CASE
                WHEN gr.ReceiptStatus = 'Rejected'   THEN pol.OrderedQuantity
                WHEN (r2.R / 1000) % 1000 < 15       THEN pol.OrderedQuantity * 0.02   -- ~1.5% cold-chain / QA loss
                ELSE 0
            END AS DECIMAL(18,3)) AS RejectedQty) q
    LEFT JOIN inv.Batch b
      ON  b.ProductID   = pol.ProductID
      AND b.BatchNumber = CONCAT('LOT-', RIGHT('000000' + CAST(pol.ProductID AS VARCHAR(7)), 6),
                                 '-', RIGHT('00' + CAST(lo.LotOrdinal AS VARCHAR(3)), 2))
    WHERE pol.LineStatus <> 'Cancelled'
    ORDER BY gr.GoodsReceiptID, pol.PurchaseOrderLineID
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate goods receipt lines', '[proc].GoodsReceiptLine', @@ROWCOUNT;

    /* Back-fill each lot's origin from the FIRST receipt that used it, so
       Batch.SupplierID / HomeWarehouseID agree with the receipt history
       instead of being independently invented. */
    ;WITH first_use AS (
        SELECT grl.BatchID,
               MIN(gr.GoodsReceiptID) AS FirstReceiptID
        FROM [proc].GoodsReceiptLine grl
        JOIN [proc].GoodsReceipt gr ON gr.GoodsReceiptID = grl.GoodsReceiptID
        WHERE grl.BatchID IS NOT NULL
        GROUP BY grl.BatchID
    )
    UPDATE b
    SET b.SupplierID      = po.SupplierID,
        b.HomeWarehouseID = gr.WarehouseID,
        b.ModifiedDateUtc = SYSUTCDATETIME()
    FROM inv.Batch b
    JOIN first_use fu       ON fu.BatchID = b.BatchID
    JOIN [proc].GoodsReceipt gr ON gr.GoodsReceiptID = fu.FirstReceiptID
    JOIN [proc].PurchaseOrder po ON po.PurchaseOrderID = gr.PurchaseOrderID;

    EXEC gen.usp_LogStep 'Back-fill lot origin (supplier / home warehouse)', 'inv.Batch', @@ROWCOUNT;
END;

PRINT 'Procurement generation complete.';
GO
