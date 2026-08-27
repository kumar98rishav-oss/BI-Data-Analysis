# Phase 1.1 — Business Scenario & Operating Model

## The company: **MediSupply Distribution Group (MSDG)**

MediSupply Distribution Group is a mid-to-large **healthcare product distributor**. It does **not
manufacture** products and it does **not treat patients**. It sits in the middle of the healthcare
supply chain as a **wholesale distributor / third-party logistics (3PL) partner**:

```
 Manufacturers / Suppliers  ──▶  MediSupply (buy, store, distribute)  ──▶  Healthcare facilities
 (pharma, device, PPE makers)     (regional distribution centers)          (hospitals, clinics,
                                                                             pharmacies, labs)
```

MSDG purchases medical and pharmaceutical products from hundreds of suppliers, holds them in a
network of regional **distribution centers (DCs)**, and fulfills orders from thousands of
**healthcare facilities** — hospitals, clinics, retail and hospital pharmacies, diagnostic labs,
long-term care homes, and government health programs — across several regions.

Its economic model is classic distribution: **buy at cost, hold inventory, sell at a margin,**
and win on **service level and reliability** (fill rate, on-time delivery, cold-chain integrity,
and product availability for critical items). In healthcare, a stockout of a critical product is
not just lost margin — it can mean a delayed surgery or an unmet prescription, so **availability
and traceability matter as much as cost.**

### What makes it *healthcare* distribution (not generic distribution)

1. **Cold chain** — vaccines and biologics require 2–8 °C or frozen storage; temperature
   excursions can destroy an entire batch.
2. **Batch/lot traceability & expiry** — products are tracked by manufacturing batch with expiry
   dates. Near-expiry and expired stock is a major write-off and recall risk.
3. **Product criticality** — some items (e.g., emergency-care drugs, IV fluids) are life-critical;
   others (e.g., general PPE) are not. Safety stock and reorder policy differ accordingly.
4. **Controlled products** — certain pharmaceuticals require extra handling, authorization, and
   audit trails.
5. **Regulatory expectations** — recalls, quarantine of failed goods receipts, and complete
   audit trails are business-as-usual.

---

## Supply-chain operating model

MSDG runs a standard **plan → source → make(receive) → deliver → return** distribution cycle
(no "make", since it does not manufacture):

### 1. Plan (Demand)
A demand-planning function forecasts demand by product and region on a monthly cycle, using
historical consumption. Forecasts feed replenishment decisions (reorder levels, safety stock).
Forecasts are **imperfect** — a key analytics theme is forecast accuracy vs actual demand.

### 2. Source (Procurement)
Buyers raise **Purchase Orders (POs)** to suppliers based on reorder points, safety stock, and
forecast. Each supplier has negotiated prices, lead times, and minimum order quantities. Supplier
**reliability varies** — late deliveries and partial fulfillment are common and are tracked for
supplier scorecards.

### 3. Receive (Inbound / Goods Receipt)
Products arrive at a DC and are recorded as **Goods Receipts** against the PO. Received stock is
assigned a **batch/lot** with a manufacturing and expiry date. Some receipts are short, some are
rejected on QA (damaged / cold-chain breach), some arrive late. Received quantity updates the
**inventory ledger and balances.**

### 4. Store (Inventory)
Stock is held by **warehouse → location (zone/aisle/bin) → product → batch.** Inventory changes
are recorded as an append-only **transaction ledger** (receipts, issues, adjustments, transfers,
returns). Physical counts create **stock adjustments** when the system and shelf disagree.
Inter-DC **transfers** rebalance stock across the network.

### 5. Deliver (Outbound / Distribution)
Facilities place **Customer Orders**. Orders are allocated against available inventory, picked,
and **shipped** (one or more shipments per order). Shipments generate **delivery events** (picked
up, in transit, delivered, failed). Orders may be fully filled, **partially filled**,
**backordered**, or **cancelled**. Outbound performance drives **fill rate** and **on-time
delivery** KPIs.

### 6. Return / Adjust
Damaged goods, recalls, and expiry write-offs flow back as returns and adjustments.

---

## The physical & organizational network

| Entity | Approx. scale | Notes |
|---|---|---|
| Regions | 5–8 | e.g., North, South, East, West, Central + export |
| Distribution centers | 20–100 | Some cold-chain enabled, some ambient-only |
| Suppliers | 300–1,000 | Pharma, device, PPE, lab, diagnostics manufacturers |
| Products (SKUs) | 5,000–20,000 | Across ~10 healthcare categories |
| Healthcare customers | 5,000–50,000 | Hospitals, clinics, pharmacies, labs, LTC |
| History | 2–3 years | Enough for seasonality, YoY, trends |

---

## Why an analytics platform is being built (the pain)

Today MSDG runs its operations on a SQL Server-based ERP/WMS-style transactional system. It is
good at **recording** transactions but poor at **answering business questions.** Management pain:

1. **No single source of truth.** Inventory, procurement, and distribution numbers come from
   different exports and don't reconcile. Every meeting starts by arguing about whose spreadsheet
   is right.
2. **Reactive, not proactive.** Stockouts and expiries are discovered *after* they hurt — a
   hospital complains, or stock is written off — instead of being flagged in advance.
3. **Supplier performance is anecdotal.** Everyone "knows" some suppliers are unreliable, but
   there's no objective, consistent scorecard (on-time %, fill rate, lead-time variance) to drive
   negotiations or supplier changes.
4. **Working capital is tied up.** Millions sit in slow-moving and overstocked inventory while
   other items stock out. No clear view of inventory value, turnover, or days of inventory.
5. **Expiry write-offs are large and surprising.** No forward view of batches approaching expiry
   by value and location, so write-offs spike unpredictably.
6. **Forecast quality is unknown.** Planners forecast, but nobody measures forecast accuracy, so
   the same errors repeat.
7. **Slow, manual reporting.** Analysts spend days building the same Excel reports; by the time
   they're ready the data is stale.

## Why *now*, and why *Microsoft Fabric*

- The data already lives in **SQL Server** — a natural source.
- Management wants **governed, refreshable, self-service** analytics, not more spreadsheets.
- **Microsoft Fabric** unifies ingestion (Data Factory), storage (OneLake/Lakehouse), transformation
  (medallion), and reporting (Power BI) in one governed platform — reducing tool sprawl and giving
  a clean lineage from source to dashboard.
- A **medallion (Bronze/Silver/Gold)** architecture lets us preserve raw source data, clean and
  validate it, and expose a business-ready star schema — the industry-standard pattern.

## What decisions the platform must support

The dashboard must move users from **What happened? → Why did it happen? → What needs action?**
Concretely, it must help management decide:

1. Which products are **at risk of stockout** and must be reordered now?
2. Which **suppliers** are causing delays and should be put on review or replaced?
3. Where is **excess / overstock** inventory sitting, and how much working capital is trapped?
4. How much inventory value is at **expiry risk**, by batch, product, and location?
5. Which **warehouses** have poor fulfillment / delivery performance?
6. Which products / categories / regions have **rising demand** and need more stock?
7. Where is **forecast accuracy** poor, so planning can be corrected?
8. What is **driving inventory cost** and how do we improve turnover?
9. What are the **biggest supply-chain risks** right now (critical stockouts, single-source
   suppliers, cold-chain items near expiry)?

These questions define the KPIs (see [09-kpi-dictionary.md](09-kpi-dictionary.md)) and the
dashboard pages (Phase 10).

---

## One-paragraph version (for interviews)

> *MediSupply Distribution Group is a healthcare product distributor that buys medical and
> pharmaceutical products from hundreds of suppliers, stores them in a network of regional
> distribution centers, and fulfills orders from thousands of hospitals, clinics, pharmacies and
> labs. Its transactional data lives in SQL Server. Management can't get a reliable, forward-looking
> view of inventory, supplier performance, expiry risk, forecast accuracy, and fulfillment, so we're
> building an end-to-end analytics platform on Microsoft Fabric — ingesting SQL Server into a
> Bronze/Silver/Gold Lakehouse, modeling a Gold star schema, and delivering an executive Power BI
> dashboard that tells them what happened, why, and what needs action.*
