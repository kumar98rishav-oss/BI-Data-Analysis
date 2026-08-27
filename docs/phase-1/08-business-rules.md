# Phase 1.8 — Business Rules

These are the **operational definitions** that turn raw data into decisions. They are deliberately
written as *business* rules (with limitations noted), not blind textbook formulas. Thresholds are
**configurable** via `config.BusinessRuleParameter` so the business can tune them without code
changes.

Notation: `OnHand`, `Allocated`, `Available = OnHand - Allocated`.

---

### BR-STOCK-1 · Stockout
**Definition:** A product at a warehouse is **in stockout** when it cannot meet required demand.
**Rule:** `Available <= 0` for the WH×Product **OR** `Available < SafetyStock` when a safety
threshold applies.
**Grain:** WH × Product (× as-of date for snapshots).
**Why two clauses:** a hard stockout (`<=0`) is unambiguous; the safety-threshold clause catches
"about to fail" for **critical** items where running below safety stock is operationally a stockout.
**Limitation:** true stockout is time-and-demand dependent; a daily snapshot may miss intra-day
stockouts. We report **stockout at snapshot** and note the granularity.

### BR-STOCK-2 · Low Stock (reorder trigger)
**Rule:** `Available < Product.ReorderLevel` (and not already on an open PO covering the gap).
**Grain:** WH × Product. **Action:** appears on the reorder list.

### BR-STOCK-3 · Overstock / Excess
**Rule:** `OnHand > Product.ReorderLevel × OverstockMultiplier` (default multiplier = 3, from config)
**AND** slow-moving (see BR-STOCK-4). Both conditions avoid flagging fast-movers that legitimately
hold high stock.
**Grain:** WH × Product. **Limitation:** multiplier is a heuristic; tune per category.

### BR-STOCK-4 · Slow-Moving
**Rule:** no `Issue` transactions in the last `SlowMovingDays` (default 180), while `OnHand > 0`.
**Grain:** WH × Product.

### BR-EXP-1 · Near Expiry
**Rule:** `Batch.ExpiryDate <= Today + NearExpiryDays` and `Batch.ExpiryDate >= Today` and
`OnHand(batch) > 0`. `NearExpiryDays` default 90 globally, **180 for Critical** items (config-scoped).
**Grain:** Batch (WH × Product × Batch). **Why scoped:** critical items need earlier warning.

### BR-EXP-2 · Expired
**Rule:** `Batch.ExpiryDate < Today` and `OnHand(batch) > 0` (or batch `Status = Expired`).
**Grain:** Batch. **Action:** write-off / quarantine; drives expired-value KPI.

### BR-SUP-1 · Supplier On-Time Delivery
**Rule:** a receipt is on-time when `GoodsReceipt.ReceiptDate <= PO.ExpectedDeliveryDate +
OnTimeToleranceDays` (default tolerance 0).
**On-Time % =** on-time receipts ÷ total receipts (in scope).
**Grain:** per receipt; aggregated by supplier/period.
**Limitation:** requires a promised date; receipts with missing `ExpectedDeliveryDate` are excluded
(reported separately), not counted as on-time.

### BR-SUP-2 · Supplier Fill Rate
**Rule:** `SUM(GoodsReceiptLine.ReceivedQuantity) ÷ SUM(matched PurchaseOrderLine.OrderedQuantity)`
for received/closed lines, capped at 100% per line (over-shipment doesn't inflate fill).
**Grain:** PO line; aggregated by supplier/period. **Cancelled** PO lines excluded from denominator.

### BR-SUP-3 · Lead Time & Lead-Time Variance
**Lead Time (actual) =** `GoodsReceipt.ReceiptDate − PurchaseOrder.OrderDate` (days).
**Lead-Time Variance =** `ActualLeadTime − Supplier/Product StandardLeadTimeDays`.
**Grain:** per receipt/line. **Use:** high variance = unreliable supplier, even if average is OK.

### BR-DIST-1 · Order Fill Rate
**Rule:** `SUM(ShippedQuantity) ÷ SUM(OrderedQuantity)` over order lines, per line capped at 100%.
**Grain:** order line. **Cancelled** lines excluded from denominator; **backordered** lines count as
under-filled (shortfall visible).

### BR-DIST-2 · Backorder Quantity
**Rule:** `MAX(OrderedQuantity − ShippedQuantity, 0)` for lines not fully shipped and not cancelled.
**Grain:** order line.

### BR-DIST-3 · On-Time Delivery (outbound)
**Rule:** delivered when `Shipment.ActualDeliveryDate <= Shipment.PromisedDeliveryDate`.
Shipments with **missing delivery events / NULL actual date** are **not** counted on-time — they are
`Unknown` and reported separately (see DQ T3).
**Grain:** shipment; aggregated by DC/region/period.

### BR-INV-1 · Inventory Value
**Rule:** `SUM(OnHandQuantity × AverageUnitCost)` (fallback to `Product.UnitCost` when balance cost
missing). **Grain:** any (WH/Product/Batch/Category). **Note:** cost basis is **average cost** for
consistency; document the choice (vs FIFO/standard).

### BR-INV-2 · Average Inventory
**Rule:** `(BeginningInventoryValue + EndingInventoryValue) / 2` over the period (or average of
daily snapshots when available — more accurate). **Grain:** period × slice.

### BR-INV-3 · Inventory Turnover
**Rule:** `COGS (cost of goods issued/consumed in period) ÷ Average Inventory Value`.
COGS = `SUM(Issue transaction Quantity × UnitCost)` (absolute value of outbound issues).
**Grain:** period × slice. **Limitation:** sensitive to cost method and to the averaging window.

### BR-INV-4 · Days of Inventory (DOI / DSI)
**Rule:** `Average Inventory Value ÷ (COGS ÷ Days in period)` = `Average Inventory / Avg Daily COGS`.
**Interpretation:** how many days current stock would last at current consumption. **Grain:** slice.

### BR-DEM-1 · Actual vs Forecast & Forecast Variance
**Forecast Variance =** `ActualDemand − ForecastQuantity` (signed; +ve = under-forecast).
**Grain:** Product × Region × Month (× forecast version). Compare against the **forecast version
that was current before the period started** (avoid look-ahead bias).

### BR-DEM-2 · Forecast Accuracy
We report accuracy via error, because "accuracy" has no single clean formula:
- **MAPE-style:** `1 − ( SUM(|Actual − Forecast|) ÷ SUM(Actual) )`, aggregated (weighted) rather than
  averaged per item to avoid divide-by-tiny blow-ups.
- **Bias:** `SUM(Actual − Forecast) ÷ SUM(Actual)` — tells *direction* (persistent over/under).
**Limitation (documented):** MAPE is undefined/unstable when `Actual = 0`; intermittent healthcare
demand has many zero months. We therefore (a) aggregate before dividing, (b) also report **WAPE**
(weighted absolute % error) and **bias**, and (c) exclude zero-actual, zero-forecast pairs. This
nuance is a strong interview talking point — we don't pretend one number tells the whole story.

### BR-DEM-3 · Demand Growth
**Rule:** `(DemandThisPeriod − DemandSamePeriodPriorYear) ÷ DemandSamePeriodPriorYear`.
**Grain:** Product/Category/Region × period. Prefer **YoY** over MoM to net out seasonality.

---

## Rule → config parameter map

| Rule | Config parameter | Default |
|---|---|---|
| Overstock (BR-STOCK-3) | `OverstockMultiplier` | 3.0 |
| Slow-moving (BR-STOCK-4) | `SlowMovingDays` | 180 |
| Near-expiry (BR-EXP-1) | `NearExpiryDays` (Global / Critical) | 90 / 180 |
| Supplier on-time (BR-SUP-1) | `OnTimeToleranceDays` | 0 |

## Calculation-layer placement

| Rule type | Computed in |
|---|---|
| Data validation / conforming | **Silver** (T-SQL) |
| Additive base facts (qty, value, ordered/shipped/received) | **Gold** fact tables |
| Ratio/flag KPIs (rates, %, on-time, turnover, expiry-risk) | **Power BI / DAX** (dynamic to filters/time) + some pre-aggregated helper columns in Gold where it aids performance |

Putting **ratios in DAX** (not baked into rows) keeps them correct under any slice/time filter — a
core star-schema principle carried into Phase 9.
