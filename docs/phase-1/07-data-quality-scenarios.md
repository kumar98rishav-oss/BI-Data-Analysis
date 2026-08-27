# Phase 1.7 — Data Quality Scenarios

Real operational data is **not** clean. To make this project credible we inject **controlled,
business-justified** data-quality (DQ) issues — never random corruption. Each issue below is
documented with:

1. **What** the issue is
2. **Why** it exists (business reason)
3. **Where** it is detected (which layer)
4. **How** it is handled: **Correct**, **Quarantine**, or **Report** (and why)

> **Detection layers:** most DQ is detected and handled in **Silver** (clean/conform/validate).
> Bronze preserves the raw defect as-is (source fidelity). Gold assumes clean, conformed input.
> A **DQ audit/quarantine table** in Silver records every rejected/flagged row for reporting.

**Handling policy definitions**
- **Correct** — deterministically fixable (trim, cast, default, standardize) → fix in Silver.
- **Quarantine** — cannot be trusted or safely fixed → divert to a quarantine table, exclude from
  Gold, surface in a DQ report for stewardship.
- **Report** — valid data that represents a *business* problem (late shipment, stockout) → keep it,
  flag it, and surface it as a KPI/alert (it's a finding, not an error).

---

## Master-data issues

| # | Issue | Why it exists | Detect | Handling |
|---|---|---|---|---|
| M1 | **NULL UnitCost** on new products | Item created before costing finalized | Silver (NOT NULL check) | **Report + default**: keep row, flag `CostMissing`; treat cost as 0 for value calc but exclude from cost KPIs until set. |
| M2 | **NULL SubcategoryID** (uncategorized) | Fast product setup skips classification | Silver | **Correct**: map to an `Unknown` subcategory member so facts still join; report count. |
| M3 | **NULL RegionID** on Supplier/Customer | Data-entry gap | Silver | **Correct**: assign `Unknown` region dimension member; report for cleanup. |
| M4 | **Duplicate Product/Supplier** (same entity, two codes) | Mergers, manual re-entry | Silver (fuzzy/business-key dedup) | **Quarantine** the duplicate, keep survivor by rule (most recent / most complete); report. |
| M5 | **Price change** rows (SupplierProduct) | Legit renegotiation over time | Silver | **Correct/keep**: effective-date handling; no error — it's history. |
| M6 | **Supplier change** for a product | Re-sourcing | Silver | Keep; drives multi-source analysis. |
| M7 | **Inconsistent casing / whitespace** in codes/names | Multiple entry systems | Silver | **Correct**: TRIM + standardize case on business keys. |

## Referential-integrity issues (feeds break RI even when the OLTP enforces it)

| # | Issue | Why it exists | Detect | Handling |
|---|---|---|---|---|
| R1 | **Missing supplier reference** on a PO/batch (orphan) | Supplier deleted/merged after PO created; late-arriving master | Silver (anti-join) | **Quarantine** fact row OR route to `Unknown` supplier per severity; report. |
| R2 | **Invalid product reference** on an order/receipt line | Product discontinued & purged, or bad extract | Silver (anti-join) | **Quarantine** line; report. Do **not** silently drop. |
| R3 | **Late-arriving dimension** (fact references a product/customer not yet loaded) | Fact feed faster than dim feed | Silver/Gold | **Correct**: create inferred dimension member (SCD "late-arriving"), backfill when master arrives. |

## Date / temporal issues

| # | Issue | Why it exists | Detect | Handling |
|---|---|---|---|---|
| D1 | **ExpiryDate <= ManufactureDate** or NULL expiry on batch-tracked item | Manual batch entry error | Silver (date rule) | **Quarantine** the batch's expiry (flag `BadExpiry`); recompute from `ManufactureDate + ShelfLifeDays` where possible, else exclude from expiry KPIs; report. |
| D2 | **ActualDeliveryDate < ShipDate** | Clock/entry error | Silver | **Quarantine**/null the actual date; report. |
| D3 | **Late delivery** (Actual > Promised) | Genuine supplier/carrier delay | Silver→Gold | **Report**: keep; this *is* the on-time KPI signal. |
| D4 | **Future-dated transactions** | Entry typo | Silver (> today) | **Quarantine**; report. |

## Transactional / process issues

| # | Issue | Why it exists | Detect | Handling |
|---|---|---|---|---|
| T1 | **Cancelled POs / orders** | Normal business | Silver | **Report/keep**: exclude from fulfillment denominators per KPI rules; keep for cancellation analysis. |
| T2 | **Partial deliveries / backorders** | Supply shortfalls | Silver→Gold | **Report**: drives fill rate & backorder KPIs. |
| T3 | **Missing shipment/delivery events** | Carrier didn't scan | Silver (event completeness) | **Report**: flag shipment as `DeliveryEventIncomplete`; on-time treated as unknown, not on-time. |
| T4 | **Quantity discrepancy** (received ≠ ordered; on-hand ≠ counted) | Shrinkage, miscount, damage | Silver | **Report**: surfaced via StockAdjustment & fill-rate; large gaps flagged. |
| T5 | **Inventory discrepancy** (ledger sum ≠ balance) | Timing / un-posted txn | Silver reconciliation | **Report**: reconciliation check; flag WH×Product mismatches. |
| T6 | **Stockout** (available < required/safety) | Demand > supply | Gold (business rule) | **Report**: KPI/alert, not an error. |
| T7 | **Overstock / slow-moving** | Over-ordering, demand drop | Gold | **Report**: KPI. |
| T8 | **Near-expiry / expired batches** | Slow turns, over-buy | Gold | **Report**: expiry-risk KPI/alert. |
| T9 | **Duplicate transaction rows** (double-posted) | Integration ret/replay | Silver (dedup on business key/hash) | **Correct**: dedup; report count. |
| T10 | **Demand spikes / seasonality** | Flu season, outbreak, tender wins | (kept) | **Report**: expected signal for demand/forecast pages. |
| T11 | **Forecast inaccuracy** | Forecasting is hard | Gold | **Report**: forecast-accuracy KPI. |

## Where DQ handling lives (summary)

```
Bronze : raw, defect preserved (no fixes) ............. source fidelity + auditability
Silver : detect + Correct / Quarantine + DQ audit .... trustworthy conformed data
Gold   : assumes clean; computes business "Report" .... stockout/overstock/expiry KPIs & alerts
```

## DQ audit / quarantine design (built in Phase 5)

- `Silver.DataQualityLog(RunID, SourceTable, BusinessKey, RuleCode, Severity, Action, DetectedAtUtc, Detail)`
  — one row per detected issue; powers a **DQ dashboard** and reconciliation.
- `Silver.Quarantine_<Entity>` — rejected rows held out of Gold, reviewable by stewards.
- Every DQ rule has a **RuleCode** (e.g., `R2_InvalidProductRef`, `D1_BadExpiry`) traceable from
  this document → Silver code → DQ log → report.

## Guardrails (so it stays realistic, not chaotic)

- Inject each issue at a **small, controlled rate** (typically 0.5–5% of eligible rows).
- Every injected defect maps to a **documented business reason** above.
- The **happy-path majority** of data is clean, so KPIs are meaningful and the DQ issues are the
  interesting exceptions — exactly like production.
