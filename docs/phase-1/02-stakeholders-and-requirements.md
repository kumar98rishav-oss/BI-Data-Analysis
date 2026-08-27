# Phase 1.2 — Stakeholders & Business Requirements

## Stakeholders

Analytics is only useful if a named person makes a decision with it. Below are the stakeholders,
what they care about, and the primary KPIs / dashboard pages that serve them.

| Stakeholder | Role in the business | Key questions they ask | Primary page(s) |
|---|---|---|---|
| **VP / Director of Supply Chain** | Owns end-to-end supply chain performance | "Are we hitting service levels? Where is the biggest risk to availability and cost?" | Executive Overview |
| **Inventory / Replenishment Manager** | Keeps the right stock in the right DC | "What's about to stock out? What's overstocked? What must I reorder?" | Inventory Health, Product/Batch Risk |
| **Procurement / Sourcing Manager** | Manages suppliers and POs | "Which suppliers are late or under-filling? Who do I renegotiate or replace?" | Procurement & Supplier Performance |
| **Demand / Supply Planner** | Forecasts demand | "Where is my forecast wrong? Which items/regions are trending up?" | Demand & Forecast |
| **Distribution / Warehouse Operations Manager** | Runs the DCs and outbound | "Which DC is under-performing on fulfillment and delivery?" | Warehouse & Distribution |
| **Quality / Compliance Manager** | Batch, expiry, cold-chain, recalls | "What's near expiry or expired? What cold-chain items are at risk?" | Product/Batch Risk |
| **Finance / FP&A** | Working capital & margin | "How much cash is in inventory? What's the write-off exposure?" | Executive Overview, Inventory Health |
| **Data / BI team (us)** | Build & maintain the platform | "Is data fresh, complete, and reconciling?" | (Ops/DQ monitoring) |

> **Note on RLS:** Regional managers should see **their region only**; corporate roles see all.
> This drives a **row-level security** design in the Power BI model (Phase 8), keyed on Region.

---

## Business requirements

Requirements are grouped and given IDs so they trace to KPIs, model objects, and test cases later.

### Functional — analytical (what the platform must let users see/do)

| ID | Requirement | Rationale |
|---|---|---|
| **BR-01** | Show current **inventory value and quantity** by product, category, warehouse, region, batch. | Core working-capital and availability view. |
| **BR-02** | Identify products in **stockout / low-stock** vs reorder level and safety stock. | Prevent availability failures. |
| **BR-03** | Identify **overstock** and slow-moving inventory and quantify trapped working capital. | Free up cash. |
| **BR-04** | Quantify **near-expiry and expired** inventory by value, batch, product, DC. | Reduce write-offs, manage recalls. |
| **BR-05** | Measure **supplier performance**: on-time %, fill rate, lead time & variance, spend. | Objective supplier scorecards. |
| **BR-06** | Measure **order fulfillment**: fill rate, backorders, on-time delivery by DC/region. | Service-level management. |
| **BR-07** | Compare **forecast vs actual demand** and report forecast accuracy by product/region. | Improve planning. |
| **BR-08** | Show **demand trends & seasonality** and growth by product/category/region. | Anticipate demand. |
| **BR-09** | Provide **time intelligence**: MTD/QTD/YTD, prior period, YoY %, rolling 3/12 month. | Standard exec reporting. |
| **BR-10** | Surface **critical alerts** (critical-product stockouts, cold-chain near-expiry, top late suppliers). | Drive action, not just reporting. |
| **BR-11** | Support **drill-down**: region → warehouse → product → batch; category → subcategory → product. | What → why → action. |

### Non-functional (how the platform must behave)

| ID | Requirement | Target / Note |
|---|---|---|
| **NFR-01** | **Single source of truth** — all pages reconcile to the same Gold layer. | No conflicting spreadsheets. |
| **NFR-02** | **Data freshness** — refreshed at least daily (overnight batch). | Operational decisions on ~1-day-old data. |
| **NFR-03** | **Incremental loading** — only new/changed records processed each run. | Scales to millions of rows. |
| **NFR-04** | **Auditability & lineage** — every row traceable to source + load; audit columns everywhere. | Governance & debugging. |
| **NFR-05** | **Data quality handling** — known DQ issues detected, and corrected / quarantined / reported per rule. | Trustworthy numbers. |
| **NFR-06** | **Performance** — dashboard interactions responsive; model built on a star schema. | Executive usability. |
| **NFR-07** | **Security** — least-privilege workspace roles; RLS by region; environment separation (Dev/Test/Prod). | Governance. |
| **NFR-08** | **Reproducibility** — the whole dataset can be regenerated from scripts. | Portfolio/demo reliability. |
| **NFR-09** | **No PHI** — supply-chain data only; no patient-identifiable data anywhere. | Compliance & scope discipline. |

### Out of scope (explicitly)

- Patient/clinical data of any kind (PHI).
- Real-time / streaming ingestion (batch is sufficient for these decisions).
- Route optimization / carrier TMS optimization (we report delivery performance, not optimize routes).
- Financial GL / accounting close (we report inventory value & write-off exposure, not the ledger).
- ML demand forecasting as a *build* (we **consume** the planning system's forecast and measure its
  accuracy; we do not train models — Python is intentionally not required).

---

## Requirement → KPI → decision traceability (sample)

| Requirement | KPI(s) | Decision it supports |
|---|---|---|
| BR-02 | Stockout Rate, Days of Inventory, Low-Stock flag | Reorder now / adjust safety stock |
| BR-04 | Expiring Inventory Value, Expiry Risk % | Prioritize discounting / return / recall |
| BR-05 | Supplier On-Time %, Fill Rate, Lead-Time Variance | Renegotiate / replace supplier |
| BR-06 | Fill Rate, On-Time Delivery %, Backorder Qty | Fix under-performing DC |
| BR-07 | Forecast Accuracy, Forecast Variance | Correct planning assumptions |

This traceability is what separates an "industry" project from a "student" one: **every KPI exists
because a stakeholder makes a decision with it.**
