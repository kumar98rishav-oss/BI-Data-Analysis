/*==============================================================================
  Phase   : 2 — Generate SQL Server database & data
  File    : 60_demand.sql
  Purpose : Monthly demand actuals and versioned demand forecasts.
  Depends : 40_distribution.sql

  DESIGN NOTES
    * DemandHistory is AGGREGATED FROM REAL ORDER LINES, never invented
      separately. If actuals disagreed with the orders that produced them, the
      forecast-accuracy KPI in Phase 9 would be measuring nothing, and the
      Silver reconciliation in Phase 11 would fail for a reason that has
      nothing to do with the pipeline.

    * Demand is rolled up to the PARENT region (5 regions), not the territory.
      Planners forecast at the level they can actually staff, and the coarser
      grain keeps the table at the ~360k target in
      docs/phase-1/06-data-volume-strategy.md rather than exploding.

    * A rolling 12-month history window, matching that same target. Planning
      systems keep a rolling window; they do not carry every month forever.

    * TWO FORECAST VERSIONS per period, generated 60 and 30 days out. This is
      the whole point of versioning the forecast: V2 is measurably better than
      V1 because it was made with more information, and being able to show that
      convergence is what makes a forecast-accuracy page interesting.
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
SET NOCOUNT ON;
GO

DECLARE @Seed BIGINT = CAST(gen.fn_Num('Seed') AS BIGINT) * 1000;
DECLARE @End  DATE   = CAST(gen.fn_Txt('EndDate') AS DATE);
/* rolling 12-month history window ending with the last full month generated */
DECLARE @HistFrom DATE = DATEFROMPARTS(YEAR(DATEADD(MONTH, -11, @End)),
                                       MONTH(DATEADD(MONTH, -11, @End)), 1);

PRINT 'Demand generation starting...';

/*==============================================================================
  1. demand.DemandHistory — actual demand as the planning system sees it.
     Cancelled orders are EXCLUDED: a cancelled order is not demand the supply
     chain had to serve, and including it would inflate every forecast built
     on top of it.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM demand.DemandHistory)
BEGIN
    INSERT demand.DemandHistory
        (ProductID, RegionID, DemandYear, DemandMonth, ActualDemandQuantity)
    SELECT
        col.ProductID,
        ISNULL(parent.RegionID, terr.RegionID)  AS RegionID,
        YEAR(co.OrderDate),
        MONTH(co.OrderDate),
        CAST(SUM(col.OrderedQuantity) AS DECIMAL(18,3))
    FROM dist.CustomerOrderLine col
    JOIN dist.CustomerOrder co ON co.CustomerOrderID = col.CustomerOrderID
    JOIN master.Customer    c  ON c.CustomerID       = co.CustomerID
    JOIN master.Region      terr   ON terr.RegionID   = c.RegionID
    LEFT JOIN master.Region parent ON parent.RegionID = terr.ParentRegionID
    WHERE co.OrderStatus <> 'Cancelled'
      AND col.LineStatus <> 'Cancelled'
      AND co.OrderDate >= @HistFrom
      AND co.OrderDate <= @End
    GROUP BY col.ProductID,
             ISNULL(parent.RegionID, terr.RegionID),
             YEAR(co.OrderDate), MONTH(co.OrderDate)
    ORDER BY 1, 2, 3, 4
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Aggregate demand actuals from order lines',
                         'demand.DemandHistory', @@ROWCOUNT;
END;

/*==============================================================================
  2. demand.DemandForecast — two versions per period.

     Forecast error is not uniform noise. It is shaped the way real forecast
     error is shaped:
       - V1 (60 days out) is wider than V2 (30 days out)
       - seasonal categories are harder to call than steady ones
       - low-volume products have proportionally larger error
     A forecast that is uniformly +/-5% everywhere would make the accuracy KPI
     flat and the whole demand-planning story pointless.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM demand.DemandForecast)
BEGIN
    ;WITH ver(v, tag, leadDays, spread) AS (SELECT * FROM (VALUES
        (1, 'V1', 60, 34),      -- two months out: wide
        (2, 'V2', 30, 16)       -- one month out: tighter
        ) AS x(v, tag, leadDays, spread))
    INSERT demand.DemandForecast
        (ProductID, RegionID, ForecastYear, ForecastMonth, ForecastVersion,
         ForecastGeneratedDate, ForecastQuantity, ForecastMethod)
    SELECT
        dh.ProductID,
        dh.RegionID,
        dh.DemandYear,
        dh.DemandMonth,
        ver.tag,
        DATEADD(DAY, -ver.leadDays, DATEFROMPARTS(dh.DemandYear, dh.DemandMonth, 1)),
        CAST(CASE WHEN fq.Q < 0 THEN 0 ELSE fq.Q END AS DECIMAL(18,3)),
        CASE WHEN cat.CategoryCode IN ('VACC','PPE','DIAG') THEN 'Seasonal'
             WHEN dh.ActualDemandQuantity < 50               THEN 'Manual'
             ELSE 'MovingAvg' END
    FROM demand.DemandHistory dh
    CROSS JOIN ver
    JOIN master.Product p ON p.ProductID = dh.ProductID
    LEFT JOIN master.ProductSubcategory sc ON sc.SubcategoryID = p.SubcategoryID
    LEFT JOIN master.ProductCategory   cat ON cat.CategoryID   = sc.CategoryID
    CROSS APPLY gen.Rand(dh.DemandHistoryID * 3 + ver.v, @Seed + 1101) r1
    CROSS APPLY (SELECT
        /* signed error, scaled by version spread and by how hard the series is */
        (((r1.R / 1000) % (ver.spread * 2 + 1)) - ver.spread)
        * CASE WHEN cat.CategoryCode IN ('VACC','PPE','DIAG') THEN 1.6   -- seasonal: harder
               WHEN dh.ActualDemandQuantity < 50              THEN 1.9   -- thin series: noisy
               ELSE 1.0 END AS ErrPct) e
    CROSS APPLY (SELECT dh.ActualDemandQuantity * (1.0 + e.ErrPct / 100.0) AS Q) fq
    ORDER BY dh.DemandHistoryID, ver.v
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate versioned demand forecasts',
                         'demand.DemandForecast', @@ROWCOUNT;
END;

PRINT 'Demand generation complete.';
GO
