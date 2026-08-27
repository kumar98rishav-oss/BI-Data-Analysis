# Phase 1.6 — Data Volume Strategy

The dataset must be **large enough to demonstrate real BI/data-engineering concepts** (query
performance, incremental loading, aggregations, time-series, Power BI performance, pipeline
orchestration) yet **practical for a personal Microsoft Fabric trial.** These are the target
volumes we design and generate to (generation itself is Phase 2).

## Target row counts

| Entity | Table | Target volume | Rationale |
|---|---|---|---|
| Regions | master.Region | ~30 (incl. hierarchy) | Small dimension; enables regional drill & RLS |
| Categories / Subcategories | master.ProductCategory / Subcategory | ~10 / ~50 | Healthcare taxonomy |
| Manufacturers | master.Manufacturer | ~200 | Realistic supplier/maker spread |
| **Products** | master.Product | **~10,000** | Mid of 5k–20k target; big enough for perf, small enough to inspect |
| **Suppliers** | master.Supplier | **~500** | Mid of 300–1,000 |
| SupplierProduct | master.SupplierProduct | ~40,000 | ~4 sources per product avg (multi-sourcing + price history) |
| **Warehouses** | master.Warehouse | **~40** | Mid of 20–100 |
| WarehouseLocation | master.WarehouseLocation | ~4,000 | ~100 bins/DC |
| **Customers** | master.Customer | **~20,000** | Mid of 5k–50k facilities |
| **PurchaseOrders** | proc.PurchaseOrder | **~150,000** | ~200/day over ~2.5 yr |
| **PurchaseOrderLines** | proc.PurchaseOrderLine | **~600,000** | ~4 lines/PO |
| GoodsReceipt / Line | proc.GoodsReceipt(Line) | ~140k / ~560k | Most POs received (some cancelled/partial) |
| **Batches** | inv.Batch | **~250,000** | Multiple lots per product over time |
| **InventoryTransaction** | inv.InventoryTransaction | **~3–5 million** | Ledger — the "big" table; drives perf/incremental demos |
| InventoryBalance | inv.InventoryBalance | ~300,000 | Current state per WH×Product×Batch (sparse) |
| StockAdjustment | inv.StockAdjustment | ~60,000 | Cycle counts, expiry write-offs, damage |
| WarehouseTransfer | inv.WarehouseTransfer | ~40,000 | Network rebalancing |
| **CustomerOrders** | dist.CustomerOrder | **~500,000** | ~650/day over ~2.5 yr |
| **CustomerOrderLines** | dist.CustomerOrderLine | **~2 million** | ~4 lines/order |
| **Shipments** | dist.Shipment | **~550,000** | ~1.1 shipments/order (splits) |
| ShipmentLines | dist.ShipmentLine | ~2 million | |
| DeliveryEvents | dist.DeliveryEvent | ~2–2.5 million | ~4 events/shipment (some missing → DQ) |
| DemandHistory | demand.DemandHistory | ~360,000 | 10k products × ~3 regions active × 12 mo (sparse) |
| DemandForecast | demand.DemandForecast | ~700,000 | With ≥1 forecast version |

**Total ≈ 15–18 million rows**, dominated by the inventory ledger and order lines — enough to make
indexing, partitioning discussions, incremental loads, and Direct Lake vs Import meaningful,
without overwhelming a trial capacity.

> **Scalability knob:** generation scripts (Phase 2) will be **parameterized** (product count, date
> range, orders/day). A "small" profile (~1–2M rows) for fast iteration and a "full" profile
> (~15M+) for the performance story. Same scripts, different parameters → reproducible.

## History window

- **~2.5–3 years** of transactional history (e.g., 2023-01 → 2025-12), so the model supports
  **YoY**, **seasonality** (flu-season vaccine/PPE spikes), rolling 3/12-month, and trend analysis.
- Master data seeded first; transactions generated forward in time with **logically consistent
  dates** (see date rules below).

## Date consistency rules (enforced by generation, validated in Silver)

```
Batch.ManufactureDate  <=  GoodsReceipt.ReceiptDate  <=  InventoryTransaction.Date  <=  Shipment.ShipDate  <=  DeliveryEvent.Delivered
Batch.ManufactureDate  <=  Batch.ExpiryDate  ( = ManufactureDate + Product.ShelfLifeDays )
PurchaseOrder.OrderDate  <=  ExpectedDeliveryDate  <=  GoodsReceipt.ReceiptDate   (unless the row is an intentional "late delivery")
CustomerOrder.OrderDate  <=  Shipment.ShipDate  <=  Shipment.ActualDeliveryDate   (unless intentional late/failed)
```

Intentional violations are **controlled** (a known %) and documented as DQ scenarios — not random
corruption.

## Indexing & performance strategy (why the indexes in `07_indexes_and_constraints.sql`)

| Table | Access pattern | Index choice |
|---|---|---|
| Product | Join by subcategory; **watermark extract** by ModifiedDateUtc | NC on SubcategoryID; NC on ModifiedDateUtc |
| InventoryTransaction | Filter product+warehouse over date range; date-only extract | Composite NC (ProductID, WarehouseID, TransactionDateUtc); NC on TransactionDateUtc |
| Batch | Near-expiry scans | NC on ExpiryDate INCLUDE (ProductID, BatchStatus) |
| PO / Order | By supplier/customer + date; watermark | Composite NC + NC on ModifiedDateUtc |
| GoodsReceiptLine / ShipmentLine | Join back to PO line / order line | NC on the parent-line FK |

**Partitioning:** for a personal trial we **do not** partition by default (added complexity,
limited benefit at ~5M rows). We document *when* we would: if `InventoryTransaction` grew past
tens of millions, range-partition by `TransactionDateUtc` (monthly) to enable partition
elimination and sliding-window archival. This "know when, not just how" framing is the interview
point (see Phase 12).

**Clustered key choice:** append-only ledger/event tables cluster on their ever-increasing identity
(`InventoryTransactionID`, `DeliveryEventID`) → minimal page splits on insert, ideal for
high-insert workloads and the identity doubles as the incremental watermark.

## Practicality guardrails for Fabric trial

- Keep the "full" load in the low tens of millions, not hundreds of millions.
- Narrow tables (avoid wide free-text) to keep Delta/Parquet files small.
- Generate in **batches** (Phase 2) rather than one giant transaction, to stay within tempdb/log
  limits and to be resumable.
