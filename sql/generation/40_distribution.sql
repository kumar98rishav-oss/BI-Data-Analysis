/*==============================================================================
  Phase   : 2 — Generate SQL Server database & data
  File    : 40_distribution.sql
  Purpose : Customer orders, order lines, shipments, shipment lines and
            delivery tracking events.
  Depends : 30_procurement.sql  (needs inv.Batch for lot traceability)

  DESIGN NOTES
    * SEASONALITY IS DELIBERATE (DQ scenario T10). Vaccines, PPE and respiratory
      products spike Oct-Jan; everything else is roughly flat. Without this the
      demand and forecast pages in Phase 10 have nothing to show, and a
      forecast-accuracy KPI over flat data is meaningless.
    * FILL RATE IS GENERATED, NOT DERIVED. Ordered vs shipped quantity is the
      grain the fill-rate KPI reads, so the shortfall distribution is set here
      explicitly: mostly complete, a controlled tail of partials and backorders.
    * ON-TIME DELIVERY likewise: promised vs actual dates carry a deliberate
      ~15% late rate, varying by carrier so the carrier scorecard discriminates.
    * Order priority feeds back into service level - Emergency orders ship
      faster and more completely, because that is what a distributor does.
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
SET NOCOUNT ON;
GO

/*------------------------------------------------------------------------------
  Random-access helper indexes
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.ProductPick') IS NOT NULL DROP TABLE gen.ProductPick;
SELECT
    p.ProductID, p.SellingPrice, p.UnitCost, p.IsBatchTracked, p.TemperatureReq,
    c.CategoryCode,
    ROW_NUMBER() OVER (ORDER BY p.ProductID) AS Seq
INTO gen.ProductPick
FROM master.Product p
LEFT JOIN master.ProductSubcategory sc ON sc.SubcategoryID = p.SubcategoryID
LEFT JOIN master.ProductCategory    c  ON c.CategoryID     = sc.CategoryID
WHERE p.ProductStatus = 'Active';
CREATE UNIQUE CLUSTERED INDEX CX_ProductPick ON gen.ProductPick (Seq);
GO

/*------------------------------------------------------------------------------
  Ambient-only pool. A DC with no refrigeration cannot fulfil a vaccine order,
  so warehouses without cold-chain capability draw their order lines from here.
  Contiguous Seq of its own, so the same modulo pick works against either pool.
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.ProductPickAmbient') IS NOT NULL DROP TABLE gen.ProductPickAmbient;
SELECT ProductID, SellingPrice, UnitCost, IsBatchTracked, TemperatureReq, CategoryCode,
       ROW_NUMBER() OVER (ORDER BY ProductID) AS Seq
INTO gen.ProductPickAmbient
FROM gen.ProductPick
WHERE TemperatureReq = 'Ambient';
CREATE UNIQUE CLUSTERED INDEX CX_ProductPickAmbient ON gen.ProductPickAmbient (Seq);
GO

IF OBJECT_ID('gen.CustomerPick') IS NOT NULL DROP TABLE gen.CustomerPick;
SELECT CustomerID, FacilityType, RegionID,
       ROW_NUMBER() OVER (ORDER BY CustomerID) AS Seq
INTO gen.CustomerPick
FROM master.Customer
WHERE CustomerStatus = 'Active';
CREATE UNIQUE CLUSTERED INDEX CX_CustomerPick ON gen.CustomerPick (Seq);
GO

/*------------------------------------------------------------------------------
  gen.WarehouseLot — which lots each warehouse actually holds, and from when.

  Built from goods receipts, because a DC can only ship a lot it received.
  Picking the lot from a global date cadence instead (the obvious shortcut)
  produces warehouses issuing stock they never took delivery of, which shows up
  immediately as mass negative on-hand in the balance table.
------------------------------------------------------------------------------*/
IF OBJECT_ID('gen.WarehouseLot') IS NOT NULL DROP TABLE gen.WarehouseLot;
SELECT gr.WarehouseID, grl.ProductID, grl.BatchID,
       MIN(gr.ReceiptDate) AS AvailableFrom
INTO gen.WarehouseLot
FROM [proc].GoodsReceiptLine grl
JOIN [proc].GoodsReceipt gr ON gr.GoodsReceiptID = grl.GoodsReceiptID
WHERE grl.BatchID IS NOT NULL
  AND grl.ReceivedQuantity - grl.RejectedQuantity > 0
GROUP BY gr.WarehouseID, grl.ProductID, grl.BatchID;
CREATE CLUSTERED INDEX CX_WarehouseLot
    ON gen.WarehouseLot (WarehouseID, ProductID, AvailableFrom);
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

DECLARE @CustCount INT = (SELECT COUNT(*) FROM gen.CustomerPick);
DECLARE @ProdCount INT = (SELECT COUNT(*) FROM gen.ProductPick);
DECLARE @AmbCount  INT = (SELECT COUNT(*) FROM gen.ProductPickAmbient);
DECLARE @WhCount   INT = (SELECT COUNT(*) FROM gen.WarehousePick);

PRINT 'Distribution generation starting...';

/*==============================================================================
  1. dist.CustomerOrder
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM dist.CustomerOrder)
BEGIN
    DECLARE @OrderCount INT = CAST(gen.fn_Num('CustomerOrdersPerDay') AS INT) * @Days;

    ;WITH raw AS (
        SELECT n.N,
               (r1.R / 1000) % @Days             AS DayOffset,
               ((r2.R / 1000) % @CustCount) + 1  AS CustSeq,
               ((r3.R / 1000) % @WhCount)   + 1  AS WhSeq,
               (r4.R / 1000) % 100              AS pStatus,
               (r5.R / 1000) % 100              AS pPriority,
               (r6.R / 1000) % 100              AS pWeekday,
               (r7.R / 1000) % 100              AS pLead
        FROM gen.Numbers n
        CROSS APPLY gen.Rand(n.N, @Seed + 901) r1
        CROSS APPLY gen.Rand(n.N, @Seed + 902) r2
        CROSS APPLY gen.Rand(n.N, @Seed + 903) r3
        CROSS APPLY gen.Rand(n.N, @Seed + 904) r4
        CROSS APPLY gen.Rand(n.N, @Seed + 905) r5
        CROSS APPLY gen.Rand(n.N, @Seed + 906) r6
        CROSS APPLY gen.Rand(n.N, @Seed + 907) r7
        WHERE n.N <= @OrderCount
    )
    INSERT dist.CustomerOrder
        (OrderNumber, CustomerID, FulfillWarehouseID, OrderDate, RequestedDeliveryDate,
         OrderPriority, OrderStatus, TotalOrderAmount)
    SELECT
        CONCAT('SO-', RIGHT('000000000' + CAST(raw.N AS VARCHAR(10)), 9)),
        cp.CustomerID,
        wp.WarehouseID,
        od.OrderDate,
        /* Emergency orders want it tomorrow; standard orders give a week */
        DATEADD(DAY, CASE WHEN raw.pPriority < 8  THEN 1
                          WHEN raw.pPriority < 30 THEN 2 + (raw.pLead % 3)
                          ELSE 5 + (raw.pLead % 9) END, od.OrderDate),
        CASE WHEN raw.pPriority <  8 THEN 'Emergency'
             WHEN raw.pPriority < 30 THEN 'High'
             ELSE 'Standard' END,
        /* Orders near the end of the window are legitimately still in flight */
        CASE
            WHEN raw.pStatus <  3 THEN 'Cancelled'
            WHEN DATEDIFF(DAY, od.OrderDate, @End) < 10
                 THEN CASE WHEN raw.pStatus < 40 THEN 'Open'
                           WHEN raw.pStatus < 65 THEN 'Allocated'
                           ELSE 'Shipped' END
            WHEN raw.pStatus <  7 THEN 'Backordered'
            WHEN raw.pStatus < 19 THEN 'Shipped'
            ELSE 'Delivered'
        END,
        NULL                                        -- rolled up from lines below
    FROM raw
    JOIN gen.CustomerPick  cp ON cp.Seq = raw.CustSeq
    JOIN gen.WarehousePick wp ON wp.Seq = raw.WhSeq
    CROSS APPLY (SELECT DATEADD(DAY, raw.DayOffset, @Start) AS RawDate) rd
    CROSS APPLY (SELECT DATEDIFF(DAY, '1900-01-01', rd.RawDate) % 7 AS Dow) dw
    CROSS APPLY (SELECT CASE
                     WHEN dw.Dow = 6 AND raw.pWeekday < 85 THEN DATEADD(DAY, 1, rd.RawDate)
                     WHEN dw.Dow = 5 AND raw.pWeekday < 70 THEN DATEADD(DAY, 2, rd.RawDate)
                     ELSE rd.RawDate END AS OrderDate) od
    ORDER BY raw.N
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate customer orders', 'dist.CustomerOrder', @@ROWCOUNT;
END;

/*==============================================================================
  2. dist.CustomerOrderLine — the fill-rate grain.
     Quantity carries the seasonal signal; shipped-vs-ordered carries the
     service-level signal.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM dist.CustomerOrderLine)
BEGIN
    DECLARE @OrderLines INT = CAST(gen.fn_Num('OrderLinesPerOrder') AS INT);

    INSERT dist.CustomerOrderLine
        (CustomerOrderID, LineNumber, ProductID, OrderedQuantity,
         AllocatedQuantity, ShippedQuantity, UnitPrice, LineStatus)
    SELECT
        co.CustomerOrderID,
        k.N,
        pp.ProductID,
        q.OrderedQty,
        /* allocation: what the warehouse could reserve */
        CAST(CASE WHEN co.OrderStatus IN ('Open','Cancelled') THEN 0
                  ELSE q.OrderedQty * q.FillRatio END AS DECIMAL(18,3)),
        /* shipped: zero until the order actually ships */
        CAST(CASE WHEN co.OrderStatus IN ('Shipped','Delivered')
                  THEN q.OrderedQty * q.FillRatio ELSE 0 END AS DECIMAL(18,3)),
        pp.SellingPrice,
        CASE
            WHEN co.OrderStatus = 'Cancelled'    THEN 'Cancelled'
            WHEN co.OrderStatus = 'Backordered'  THEN 'Backordered'
            WHEN co.OrderStatus IN ('Open','Allocated') THEN 'Open'
            WHEN q.FillRatio >= 1.0             THEN 'Shipped'
            WHEN q.FillRatio > 0                THEN 'PartiallyShipped'
            ELSE 'Backordered'
        END
    FROM dist.CustomerOrder co
    JOIN gen.Numbers k ON k.N <= @OrderLines
    CROSS APPLY gen.Rand(co.CustomerOrderID * 13 + k.N, @Seed + 911) r1
    CROSS APPLY gen.Rand(co.CustomerOrderID * 13 + k.N, @Seed + 912) r2
    CROSS APPLY gen.Rand(co.CustomerOrderID * 13 + k.N, @Seed + 913) r3
    JOIN master.Warehouse w ON w.WarehouseID = co.FulfillWarehouseID
    /* Draw from the full catalogue at cold-chain sites, ambient-only elsewhere.
       Exactly one of these two applies produces a row. */
    OUTER APPLY (SELECT a.ProductID, a.SellingPrice, a.UnitCost, a.CategoryCode
                 FROM gen.ProductPick a
                 WHERE w.IsColdChainEnabled = 1
                   AND a.Seq = (((r1.R / 1000) + k.N * 11) % @ProdCount) + 1) pCold
    OUTER APPLY (SELECT b.ProductID, b.SellingPrice, b.UnitCost, b.CategoryCode
                 FROM gen.ProductPickAmbient b
                 WHERE w.IsColdChainEnabled = 0
                   AND b.Seq = (((r1.R / 1000) + k.N * 11) % @AmbCount) + 1) pAmb
    CROSS APPLY (SELECT ISNULL(pCold.ProductID,    pAmb.ProductID)    AS ProductID,
                        ISNULL(pCold.SellingPrice, pAmb.SellingPrice) AS SellingPrice,
                        ISNULL(pCold.UnitCost,     pAmb.UnitCost)     AS UnitCost,
                        ISNULL(pCold.CategoryCode, pAmb.CategoryCode) AS CategoryCode) pp
    CROSS APPLY (SELECT
        /* T10 seasonality: respiratory season lifts vaccines, PPE and
           respiratory pharma from October through January. */
        CASE WHEN pp.CategoryCode IN ('VACC','PPE')
                  AND MONTH(co.OrderDate) IN (10,11,12,1) THEN 2.4
             WHEN pp.CategoryCode IN ('VACC','PPE')
                  AND MONTH(co.OrderDate) IN (9,2)        THEN 1.5
             WHEN pp.CategoryCode = 'DIAG'
                  AND MONTH(co.OrderDate) IN (11,12,1)    THEN 1.7
             ELSE 1.0 END AS SeasonFactor) sf
    CROSS APPLY (SELECT
        CAST(CASE WHEN pp.UnitCost < 5   THEN  60 + ((r2.R / 1000) % 30) * 12
                  WHEN pp.UnitCost < 50  THEN  12 + ((r2.R / 1000) % 20) * 4
                  WHEN pp.UnitCost < 300 THEN   3 + ((r2.R / 1000) % 10)
                  ELSE                          1 + ((r2.R / 1000) % 3)
             END * sf.SeasonFactor AS DECIMAL(18,3)) AS OrderedQty,
        /* Fill ratio (not "FillFactor" - FILLFACTOR is a reserved keyword).
           Emergency orders are protected: a distributor robs
           other orders to serve them, which is exactly why service level by
           priority is worth a dashboard page. */
        CASE
            WHEN co.OrderPriority = 'Emergency'
                 THEN CASE WHEN (r3.R / 1000) % 100 < 96 THEN 1.00
                           ELSE 0.70 + ((r3.R / 1000) % 25) / 100.0 END
            WHEN co.OrderPriority = 'High'
                 THEN CASE WHEN (r3.R / 1000) % 100 < 93 THEN 1.00
                           WHEN (r3.R / 1000) % 100 < 99 THEN 0.55 + ((r3.R / 1000) % 40) / 100.0
                           ELSE 0.0 END
            ELSE      CASE WHEN (r3.R / 1000) % 100 < 88 THEN 1.00
                           WHEN (r3.R / 1000) % 100 < 97 THEN 0.40 + ((r3.R / 1000) % 55) / 100.0
                           ELSE 0.0 END
        END AS FillRatio) q
    ORDER BY co.CustomerOrderID, k.N
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate customer order lines', 'dist.CustomerOrderLine', @@ROWCOUNT;

    UPDATE co
    SET TotalOrderAmount = t.Total,
        ModifiedDateUtc  = SYSUTCDATETIME()
    FROM dist.CustomerOrder co
    JOIN (SELECT CustomerOrderID, SUM(LineAmount) AS Total
          FROM dist.CustomerOrderLine GROUP BY CustomerOrderID) t
      ON t.CustomerOrderID = co.CustomerOrderID;

    EXEC gen.usp_LogStep 'Roll up order header totals', 'dist.CustomerOrder', @@ROWCOUNT;
END;

/*==============================================================================
  3. dist.Shipment — promised vs actual delivery = the on-time KPI.
     ~10% of orders split into a second shipment, matching the ~1.1
     shipments-per-order ratio in docs/phase-1/06.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM dist.Shipment)
BEGIN
    ;WITH carrier(i, nm) AS (SELECT * FROM (VALUES
        (0,N'Northline Freight'),(1,N'Vantage Express'),(2,N'ColdChain Logistics'),
        (3,N'Redline Courier'),(4,N'Summit Cargo'),(5,N'Interstate Medical Transport')) AS v(i,nm)),
    ship AS (
        SELECT co.CustomerOrderID, co.FulfillWarehouseID, co.OrderDate,
               co.RequestedDeliveryDate, co.OrderPriority, co.OrderStatus,
               s.N AS SplitNo
        FROM dist.CustomerOrder co
        JOIN gen.Numbers s ON s.N <= 2
        CROSS APPLY gen.Rand(co.CustomerOrderID, @Seed + 921) rs
        WHERE co.OrderStatus IN ('Shipped','Delivered')
          AND (s.N = 1 OR (rs.R / 1000) % 100 < 10)     -- second shipment for ~10%
    )
    INSERT dist.Shipment
        (ShipmentNumber, CustomerOrderID, WarehouseID, CarrierName, ShipDate,
         PromisedDeliveryDate, ActualDeliveryDate, ShipmentStatus)
    SELECT
        CONCAT('SHP-', RIGHT('000000000' + CAST(ship.CustomerOrderID AS VARCHAR(10)), 9),
               '-', CAST(ship.SplitNo AS VARCHAR(2))),
        ship.CustomerOrderID,
        ship.FulfillWarehouseID,
        c.nm,
        sd.ShipDate,
        ISNULL(ship.RequestedDeliveryDate, DATEADD(DAY, 3, sd.ShipDate)),
        /* Delivered orders get an actual date; still-Shipped ones do not.
           A missing actual date is not an error - it is an in-flight order. */
        CASE WHEN ship.OrderStatus = 'Delivered' THEN ad.ActualDate END,
        CASE WHEN ship.OrderStatus = 'Delivered' THEN 'Delivered'
             WHEN (r3.R / 1000) % 1000 < 12      THEN 'Failed'
             WHEN (r3.R / 1000) % 1000 < 20      THEN 'Returned'
             ELSE 'Shipped' END
    FROM ship
    CROSS APPLY gen.Rand(ship.CustomerOrderID * 7 + ship.SplitNo, @Seed + 922) r1
    CROSS APPLY gen.Rand(ship.CustomerOrderID * 7 + ship.SplitNo, @Seed + 923) r2
    CROSS APPLY gen.Rand(ship.CustomerOrderID * 7 + ship.SplitNo, @Seed + 924) r3
    JOIN carrier c ON c.i = (r1.R / 1000) % 6
    /* pick/pack takes a day or two; emergencies go same day */
    CROSS APPLY (SELECT DATEADD(DAY,
                     CASE WHEN ship.OrderPriority = 'Emergency' THEN 0
                          ELSE 1 + ((r1.R / 1000) % 3) END
                     + CASE WHEN ship.SplitNo = 2 THEN 2 + ((r1.R / 1000) % 4) ELSE 0 END,
                     ship.OrderDate) AS ShipDate) sd
    /* carrier-level bias: ~15% late overall, but not evenly spread across carriers */
    CROSS APPLY gen.Rand(c.i, @Seed + 925) rc
    CROSS APPLY (SELECT CASE
            WHEN ((r2.R / 1000) % 100) < (80 + (rc.R / 1000) % 12)
                 THEN DATEADD(DAY, 1 + ((r2.R / 1000) % 2), sd.ShipDate)      -- on time
            ELSE      DATEADD(DAY, 4 + ((r2.R / 1000) % 9), sd.ShipDate)      -- late
        END AS ActualDate) ad
    ORDER BY ship.CustomerOrderID, ship.SplitNo
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate shipments', 'dist.Shipment', @@ROWCOUNT;
END;

/*==============================================================================
  4. dist.ShipmentLine — lot-level traceability for what actually left the DC.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM dist.ShipmentLine)
BEGIN
    INSERT dist.ShipmentLine
        (ShipmentID, CustomerOrderLineID, ProductID, BatchID, ShippedQuantity)
    SELECT
        sh.ShipmentID,
        col.CustomerOrderLineID,
        col.ProductID,
        ISNULL(held.BatchID, ob.BatchID),
        /* a split order sends part of each line on the second shipment */
        CAST(CASE WHEN sp.Splits = 1 THEN col.ShippedQuantity
                  WHEN sh.ShipmentNumber LIKE '%-1' THEN col.ShippedQuantity * 0.6
                  ELSE col.ShippedQuantity * 0.4 END AS DECIMAL(18,3))
    FROM dist.Shipment sh
    JOIN dist.CustomerOrderLine col ON col.CustomerOrderID = sh.CustomerOrderID
    JOIN (SELECT CustomerOrderID, COUNT(*) AS Splits
          FROM dist.Shipment GROUP BY CustomerOrderID) sp
      ON sp.CustomerOrderID = sh.CustomerOrderID
    /* Ship the most recent lot this warehouse had actually received by the
       ship date. Falls back to lot 01 - the opening-stock lot posted in
       50_inventory.sql - for shipments that predate any receipt. */
    OUTER APPLY (SELECT TOP (1) wl.BatchID
                 FROM gen.WarehouseLot wl
                 WHERE wl.WarehouseID = sh.WarehouseID
                   AND wl.ProductID   = col.ProductID
                   AND wl.AvailableFrom <= ISNULL(sh.ShipDate, @Start)
                 ORDER BY wl.AvailableFrom DESC) held
    LEFT JOIN inv.Batch ob
      ON  ob.ProductID   = col.ProductID
      AND ob.BatchNumber = CONCAT('LOT-', RIGHT('000000' + CAST(col.ProductID AS VARCHAR(7)), 6), '-01')
    WHERE col.ShippedQuantity > 0
    ORDER BY sh.ShipmentID, col.CustomerOrderLineID
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate shipment lines', 'dist.ShipmentLine', @@ROWCOUNT;
END;

/*==============================================================================
  5. dist.DeliveryEvent — carrier tracking scans.
     Deliberately incomplete for a slice of shipments (DQ scenario T3): the
     carrier never scanned. Silver must treat those as UNKNOWN on-time status,
     not as on-time, and this is the data that proves it works.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM dist.DeliveryEvent)
BEGIN
    DECLARE @MissingPct DECIMAL(18,4) = gen.fn_Num('DQ_T3_MissingEventsPct');

    ;WITH evt(seq, etype, dayoff) AS (SELECT * FROM (VALUES
        (1, 'PickedUp',       0),
        (2, 'InTransit',      1),
        (3, 'OutForDelivery', 2),
        (4, 'Delivered',      3)) AS v(seq, etype, dayoff))
    INSERT dist.DeliveryEvent
        (ShipmentID, EventType, EventTimestampUtc, EventLocation, Notes)
    SELECT
        sh.ShipmentID,
        CASE WHEN evt.seq = 4 AND sh.ShipmentStatus = 'Failed'   THEN 'Failed'
             WHEN evt.seq = 4 AND sh.ShipmentStatus = 'Returned' THEN 'Returned'
             ELSE evt.etype END,
        CAST(DATEADD(HOUR, 8 + ((r2.R / 1000) % 10),
             CAST(CASE
                 WHEN evt.seq = 4 AND sh.ActualDeliveryDate IS NOT NULL THEN sh.ActualDeliveryDate
                 ELSE DATEADD(DAY, evt.dayoff, sh.ShipDate)
             END AS DATETIME2(3))) AS DATETIME2(3)),
        CONCAT(w.WarehouseName, N' -> ', c.FacilityName),
        CASE WHEN evt.seq = 4 AND sh.ShipmentStatus = 'Failed'
             THEN N'Delivery attempt failed - facility closed' END
    FROM dist.Shipment sh
    JOIN evt ON 1 = 1
    JOIN dist.CustomerOrder co ON co.CustomerOrderID = sh.CustomerOrderID
    JOIN master.Customer    c  ON c.CustomerID       = co.CustomerID
    JOIN master.Warehouse   w  ON w.WarehouseID      = sh.WarehouseID
    CROSS APPLY gen.Rand(sh.ShipmentID, @Seed + 931) r1
    CROSS APPLY gen.Rand(sh.ShipmentID * 5 + evt.seq, @Seed + 932) r2
    WHERE sh.ShipDate IS NOT NULL
      /* T3: for the affected shipments, drop the scans entirely */
      AND (r1.R / 1000) % 1000 >= @MissingPct * 10
      /* a shipment still in transit has not been delivered yet */
      AND (evt.seq < 4 OR sh.ShipmentStatus IN ('Delivered','Failed','Returned'))
    ORDER BY sh.ShipmentID, evt.seq
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate delivery events', 'dist.DeliveryEvent', @@ROWCOUNT;
END;

PRINT 'Distribution generation complete.';
GO
