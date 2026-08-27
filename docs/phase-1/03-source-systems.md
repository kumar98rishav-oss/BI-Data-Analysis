# Phase 1.3 — Source Systems

In a real healthcare distributor the data originates from several operational systems. For this
project we **consolidate them into a single SQL Server operational database** (`HC_SupplyChain_OLTP`)
that faithfully represents those systems, organized into **schemas** that map to the real source
systems. This is a realistic and common pattern — many mid-market distributors run an integrated
ERP where these modules already share one database — and it keeps the project practical for a
Fabric trial while still teaching multi-source ingestion (each schema is treated as a distinct
source in the pipeline).

## Source systems represented

| # | Source system (real world) | What it generates | OLTP schema | Refresh characteristics |
|---|---|---|---|---|
| 1 | **ERP – Master Data Management** | Products, categories, suppliers, supplier pricing, warehouses, customers, regions | `master` | Low change rate; SCD candidates. Changes tracked by `ModifiedDateUtc`. |
| 2 | **ERP – Procurement / Purchasing** | Purchase orders, PO lines, goods receipts | `proc` | High insert rate; status updates on existing rows. |
| 3 | **WMS – Warehouse Management System** | Batches, inventory ledger, balances, stock adjustments, transfers | `inv` | **Very high volume** (ledger). Append-mostly. |
| 4 | **OMS – Order/Distribution Management** | Customer orders, order lines, shipments, shipment lines, delivery events | `dist` | High insert rate; status transitions; late-arriving events. |
| 5 | **Demand Planning System** | Demand history (actuals), demand forecasts | `demand` | Monthly batch; forecast versions. |
| 6 | **Config / Policy** | Business-rule thresholds (near-expiry days, overstock multiplier, etc.) | `config` | Rarely changes; reference data. |

> **Why model them as one database with schemas?** (interview point)
> It mirrors an integrated ERP/WMS/OMS suite while remaining runnable in a personal Fabric trial.
> The **medallion Bronze layer** still treats each schema/table as an independent source, so the
> ingestion design (per-table watermarks, per-table incremental strategy) is identical to a true
> multi-database landscape. It demonstrates the concepts without needing five servers.

## Extraction characteristics per source (drives Phase 4/7 incremental design)

Not every table supports the same extraction strategy — a key design point.

| Source table type | Change pattern | Incremental strategy (preview of Phase 7) |
|---|---|---|
| **Master (Product, Supplier, Customer, Warehouse)** | Slow-changing, updates in place, soft deletes | Watermark on `ModifiedDateUtc` + SCD handling in Gold |
| **Supplier pricing (SupplierProduct)** | Price changes over time | Effective-dated rows; watermark on `ModifiedDateUtc` |
| **Procurement (PO / PO Line / Receipt)** | Insert + status updates | Watermark on `ModifiedDateUtc` (row version) |
| **Inventory ledger (InventoryTransaction)** | Append-only, immutable | Watermark on `TransactionID` / `TransactionDateUtc` — never updated → cheapest incremental |
| **Inventory balance** | Overwrites current state | Full reload of current balances (small, one row per WH/Product/Batch) or CDC |
| **Orders / Shipments** | Insert + status updates + late events | Watermark on `ModifiedDateUtc`; delivery events append-only on `EventID` |
| **Demand history / forecast** | Batch inserts by period + new forecast versions | Watermark on load period / `CreatedDateUtc` |
| **Config** | Tiny, rare change | Full reload every run |

## Audit / change-tracking columns (present on operational tables)

To enable incremental extraction and lineage, operational tables carry standard audit columns:

- `CreatedDateUtc` — insert timestamp.
- `ModifiedDateUtc` — last update timestamp (**primary watermark** for mutable tables).
- `RowVersion` (`rowversion`/`timestamp`) — monotonic change marker for reliable change detection.
- `IsDeleted` (bit) — **soft delete** flag (real systems rarely hard-delete master data; we detect
  and carry deletes into Gold rather than losing them).
- `SourceSystem` (where useful) — provenance tag.

The append-only ledger (`inv.InventoryTransaction`) and event tables (`dist.DeliveryEvent`) use an
ever-increasing surrogate key as the watermark because rows are **never updated** — the cheapest,
most reliable incremental pattern.

## Extraction ownership (RACI-lite)

| Concern | Owner |
|---|---|
| Source availability & connectivity | Fabric Data Factory connection / (on-prem data gateway if needed) — Phase 3 |
| Raw landing (source-preserved) | Bronze pipeline — Phase 4 |
| Cleaning / conforming | Silver — Phase 5 |
| Business model | Gold — Phase 6 |
| Incremental correctness | Watermark control table — Phase 7 |
