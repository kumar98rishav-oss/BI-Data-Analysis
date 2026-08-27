# Phase 1.9 — KPI Dictionary / Requirements

The complete KPI catalog for the platform. Each KPI ties to a business rule
([08-business-rules.md](08-business-rules.md)), a stakeholder decision
([02-stakeholders-and-requirements.md](02-stakeholders-and-requirements.md)), and a target
calculation layer. DAX is implemented in **Phase 9**; formulas here are the *specification*.

**Columns:** Grain = level the KPI is meaningful at · Source = primary Gold table(s) (Phase 6) ·
Layer = where computed (Gold pre-agg vs DAX) · Rule = business-rule ID.

---

## 1. Inventory KPIs

| KPI | Business definition | Formula (spec) | Grain | Source (Gold) | Layer | Rule |
|---|---|---|---|---|---|---|
| Total Inventory Quantity | Units on hand | `SUM(OnHandQuantity)` | WH/Product/Batch/Date | FactInventorySnapshot | DAX | — |
| Inventory Value | Cash tied in stock | `SUM(OnHand × AvgUnitCost)` | any | FactInventorySnapshot | DAX | BR-INV-1 |
| Average Inventory | Avg value over period | avg of daily snapshots | period×slice | FactInventorySnapshot | DAX | BR-INV-2 |
| Stockout Quantity/Count | Shortfall exposure | count WH×Product where `Available<=0 or <SafetyStock` | WH×Product | FactInventorySnapshot | DAX | BR-STOCK-1 |
| Stockout Rate | Availability health | `Stockout SKUs ÷ Active SKUs` | slice | FactInventorySnapshot | DAX | BR-STOCK-1 |
| Low-Stock Count | Reorder pressure | count where `Available<ReorderLevel` | slice | FactInventorySnapshot | DAX | BR-STOCK-2 |
| Overstock Value | Trapped working capital | value where overstock rule true | slice | FactInventorySnapshot | DAX | BR-STOCK-3 |
| Days of Inventory | Coverage days | `AvgInventory ÷ AvgDailyCOGS` | slice | Fact Snapshot + Fact InvTxn | DAX | BR-INV-4 |
| Inventory Turnover | Efficiency | `COGS ÷ AvgInventoryValue` | period×slice | FactInventoryTransaction | DAX | BR-INV-3 |

## 2. Procurement / Supplier KPIs

| KPI | Definition | Formula (spec) | Grain | Source | Layer | Rule |
|---|---|---|---|---|---|---|
| Purchase Order Value | Spend | `SUM(POLine.LineAmount)` | supplier/period | FactPurchaseOrder | DAX | — |
| PO Count | Volume | `DISTINCTCOUNT(PO)` | slice | FactPurchaseOrder | DAX | — |
| Supplier Fill Rate | Delivery completeness | `Received ÷ Ordered` (capped, cancelled excl.) | supplier/period | FactPurchaseOrder(+Receipt) | DAX | BR-SUP-2 |
| Supplier On-Time % | Reliability | `OnTime receipts ÷ receipts` | supplier/period | FactPurchaseOrder(+Receipt) | DAX | BR-SUP-1 |
| Average Lead Time | Responsiveness | `AVG(ReceiptDate − OrderDate)` | supplier/product | FactPurchaseOrder | DAX | BR-SUP-3 |
| Lead-Time Variance | Consistency | `AVG(Actual − StandardLeadTime)` / stdev | supplier | FactPurchaseOrder | DAX | BR-SUP-3 |
| Supplier Risk Score | Composite risk | weighted (low on-time, low fill, high variance, single-source) | supplier | derived | DAX | — |

## 3. Distribution / Fulfillment KPIs

| KPI | Definition | Formula (spec) | Grain | Source | Layer | Rule |
|---|---|---|---|---|---|---|
| Orders | Order volume | `DISTINCTCOUNT(Order)` | slice | FactCustomerOrder | DAX | — |
| Order Value | Revenue exposure | `SUM(OrderLine.LineAmount)` | slice | FactCustomerOrder | DAX | — |
| Shipped Quantity | Throughput | `SUM(ShippedQuantity)` | slice | FactShipment | DAX | — |
| Fulfillment / Fill Rate | Service level | `Shipped ÷ Ordered` (capped, cancelled excl.) | slice | FactCustomerOrder | DAX | BR-DIST-1 |
| Backorder Quantity | Unmet demand | `SUM(max(Ordered−Shipped,0))` | slice | FactCustomerOrder | DAX | BR-DIST-2 |
| On-Time Delivery % | Delivery reliability | `OnTime shipments ÷ delivered shipments` | DC/region/period | FactShipment | DAX | BR-DIST-3 |
| Perfect Order % | Combined quality | on-time AND in-full AND no defect | slice | FactShipment+Order | DAX | — |

## 4. Demand & Forecast KPIs

| KPI | Definition | Formula (spec) | Grain | Source | Layer | Rule |
|---|---|---|---|---|---|---|
| Actual Demand | Consumption | `SUM(ActualDemandQuantity)` | Product×Region×Month | FactDemand | DAX | — |
| Forecast Demand | Plan | `SUM(ForecastQuantity)` (current version) | Product×Region×Month | FactDemand | DAX | — |
| Forecast Variance | Error (signed) | `Actual − Forecast` | slice | FactDemand | DAX | BR-DEM-1 |
| Forecast Accuracy (WAPE) | Plan quality | `1 − Σ|A−F| ÷ ΣA` | slice | FactDemand | DAX | BR-DEM-2 |
| Forecast Bias | Systematic error | `Σ(A−F) ÷ ΣA` | slice | FactDemand | DAX | BR-DEM-2 |
| Demand Growth (YoY) | Trend | `(This − PriorYear) ÷ PriorYear` | slice | FactDemand | DAX | BR-DEM-3 |

## 5. Expiry / Batch-Risk KPIs

| KPI | Definition | Formula (spec) | Grain | Source | Layer | Rule |
|---|---|---|---|---|---|---|
| Expiring Quantity | Units near expiry | `SUM(OnHand)` where near-expiry | Batch | FactInventorySnapshot+DimBatch | DAX | BR-EXP-1 |
| Expiring Inventory Value | $ at expiry risk | `SUM(OnHand×Cost)` near-expiry | Batch/slice | FactInventorySnapshot | DAX | BR-EXP-1 |
| Expired Inventory Value | $ already lost | `SUM(OnHand×Cost)` expired | Batch/slice | FactInventorySnapshot | DAX | BR-EXP-2 |
| Expiry Risk % | Share at risk | `ExpiringValue ÷ InventoryValue` | slice | FactInventorySnapshot | DAX | BR-EXP-1 |

## 6. Time-Intelligence KPIs (apply to most measures above)

| KPI | Definition | DAX pattern (Phase 9) |
|---|---|---|
| MTD / QTD / YTD | Period-to-date | `TOTALMTD` / `TOTALQTD` / `TOTALYTD` (or `DATESYTD`) |
| Previous Month / Year | Prior period | `CALCULATE(x, DATEADD(Date,-1,MONTH/YEAR))` |
| YoY % | Growth | `(This − PriorYear) ÷ PriorYear` |
| Rolling 3 / 12 Month | Smoothed trend | `CALCULATE(x, DATESINRANGE(...))` |

All time intelligence relies on a proper **DimDate** and a single active date relationship per fact
(role-playing dates handled via inactive relationships + `USERELATIONSHIP` — Phase 8).

---

## KPI → dashboard page map (Phase 10 preview)

| Page | Headline KPIs |
|---|---|
| Executive Overview | Inventory Value, Stockout Rate, On-Time Delivery %, Supplier Fill Rate, Forecast Accuracy, Expiry Risk % |
| Inventory Health | Inventory Value, Stockout/Low-Stock Count, Overstock Value, Days of Inventory, Aging/Expiry |
| Procurement & Supplier | PO Value, Supplier On-Time %, Fill Rate, Lead Time & Variance, Supplier Risk |
| Demand & Forecast | Actual vs Forecast, Forecast Accuracy/Bias, Demand Growth |
| Warehouse & Distribution | Fill Rate, On-Time Delivery %, Backorder Qty, Shipped Qty by DC |
| Product / Batch Risk | Expiring/Expired Value, Expiry Risk %, Critical-product stockouts, high-value batch risk |

## KPI design principles applied

1. **Every KPI answers a stakeholder question** (traceable to §2 requirements).
2. **Ratios computed in DAX**, not baked into rows — correct under any filter/time context.
3. **Denominator hygiene** — cancelled/invalid rows excluded explicitly; "unknown" ≠ "good"
   (e.g., missing delivery events are not counted as on-time).
4. **Documented limitations** — especially forecast accuracy (zero-demand months, MAPE instability).
5. **Configurable thresholds** — near-expiry, overstock, on-time tolerance come from
   `config.BusinessRuleParameter`, not hard-coded.
