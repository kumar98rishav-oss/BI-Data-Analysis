# Phase 1.4 — Operational (OLTP) Data Model

This is the **source / transactional model** — normalized (broadly 3NF), optimized for
**recording transactions**, not for analytics. The analytical **star schema is built later** in the
Gold layer (Phase 6). Designing these as two different models on purpose is a core skill this
project demonstrates.

- **Database:** `HC_SupplyChain_OLTP`
- **Schemas:** `master`, `proc`, `inv`, `dist`, `demand`, `config`
- **DDL:** see [`sql/oltp/`](../../sql/oltp/)
- **Full column-level dictionary:** [05-source-data-dictionary.md](05-source-data-dictionary.md)

Design conventions:
- Surrogate integer identity PK per table (`<Table>ID`), plus a **natural/business key**
  (`SKU`, `PONumber`, etc.) where one exists.
- FKs enforce referential integrity **in the operational store**; the medallion layer must still
  *re-validate* because real feeds break RI (orphans) — see [07-data-quality-scenarios.md](07-data-quality-scenarios.md).
- Audit columns (`CreatedDateUtc`, `ModifiedDateUtc`, `RowVersion`, `IsDeleted`) on operational tables.
- Money as `DECIMAL(19,4)`, quantities as `DECIMAL(18,3)` (some products dispense in fractional UOM).

---

## Entity-relationship diagram (logical)

```mermaid
erDiagram
    Region ||--o{ Warehouse : "located in"
    Region ||--o{ Customer : "served in"
    Region ||--o{ Supplier : "based in"

    ProductCategory ||--o{ ProductSubcategory : has
    ProductSubcategory ||--o{ Product : classifies
    Manufacturer ||--o{ Product : makes

    Supplier ||--o{ SupplierProduct : offers
    Product  ||--o{ SupplierProduct : "offered by"

    Warehouse ||--o{ WarehouseLocation : contains

    Supplier ||--o{ PurchaseOrder : receives
    Warehouse ||--o{ PurchaseOrder : "ship-to"
    PurchaseOrder ||--o{ PurchaseOrderLine : has
    Product ||--o{ PurchaseOrderLine : "ordered as"

    PurchaseOrder ||--o{ GoodsReceipt : "received via"
    GoodsReceipt ||--o{ GoodsReceiptLine : has
    PurchaseOrderLine ||--o{ GoodsReceiptLine : fulfills
    Product ||--o{ GoodsReceiptLine : "received as"
    Batch ||--o{ GoodsReceiptLine : "assigned to"

    Product ||--o{ Batch : "manufactured as"
    Warehouse ||--o{ Batch : "stored in"

    Warehouse ||--o{ InventoryTransaction : "at"
    Product   ||--o{ InventoryTransaction : "of"
    Batch     ||--o{ InventoryTransaction : "of"

    Warehouse ||--o{ InventoryBalance : "at"
    Product   ||--o{ InventoryBalance : "of"
    Batch     ||--o{ InventoryBalance : "of"

    Warehouse ||--o{ StockAdjustment : "at"
    Product   ||--o{ StockAdjustment : "of"
    Batch     ||--o{ StockAdjustment : "of"

    Warehouse ||--o{ WarehouseTransfer : "from/to"
    Product   ||--o{ WarehouseTransfer : "of"

    Customer ||--o{ CustomerOrder : places
    Warehouse ||--o{ CustomerOrder : "fulfilled from"
    CustomerOrder ||--o{ CustomerOrderLine : has
    Product ||--o{ CustomerOrderLine : "ordered as"

    CustomerOrder ||--o{ Shipment : "shipped via"
    Shipment ||--o{ ShipmentLine : has
    CustomerOrderLine ||--o{ ShipmentLine : ships
    Batch ||--o{ ShipmentLine : "picked from"
    Shipment ||--o{ DeliveryEvent : "tracked by"

    Product ||--o{ DemandHistory : "actual for"
    Region  ||--o{ DemandHistory : "in"
    Product ||--o{ DemandForecast : "forecast for"
    Region  ||--o{ DemandForecast : "in"
```

---

## Table-by-table: purpose, why it exists, and grain

For every **transactional** table the **grain is stated explicitly** (mandatory). "Grain" = what
one row represents.

### Schema `master` — master data

| Table | Why it exists | Grain (one row = …) |
|---|---|---|
| `master.Region` | Geographic hierarchy for warehouses, customers, suppliers, demand; drives regional KPIs and RLS. | one geographic region/territory. |
| `master.ProductCategory` | Top-level healthcare classification (Pharma, PPE, Vaccines…). | one product category. |
| `master.ProductSubcategory` | Finer classification under a category; supports drill-down. | one subcategory within a category. |
| `master.Manufacturer` | Who makes the product (distinct from who supplies it). Supports recall/quality analysis. | one manufacturer. |
| `master.Product` | The SKU master with all healthcare attributes (criticality, temp, shelf life, reorder/safety stock, lead time…). Central to every fact. | one sellable/stockable product (SKU). |
| `master.Supplier` | Vendors MSDG buys from; carries reliability targets and status. **SCD Type 2 candidate.** | one supplier. |
| `master.SupplierProduct` | Associative: which supplier sells which product, at what price/lead time/MOQ. Enables **price-change** history and multi-sourcing. | one supplier–product offer (optionally effective-dated). |
| `master.Warehouse` | Distribution centers; cold-chain capability, capacity, region. **SCD candidate.** | one distribution center / warehouse. |
| `master.WarehouseLocation` | Bin/zone/aisle within a warehouse; supports location-level storage & counts. | one storage location (zone/aisle/bin) in a warehouse. |
| `master.Customer` | Healthcare facilities MSDG delivers to (hospital, clinic, pharmacy, lab, LTC). **SCD candidate.** | one healthcare facility / ship-to account. |

### Schema `proc` — procurement

| Table | Why it exists | Grain (one row = …) |
|---|---|---|
| `proc.PurchaseOrder` | Header of a purchase from a supplier to a ship-to DC; carries order/expected dates and status (incl. cancelled). | **one purchase order (header).** |
| `proc.PurchaseOrderLine` | Line items on a PO; the analytical grain for spend, ordered qty, expected delivery, line status. | **one product line on one purchase order.** |
| `proc.GoodsReceipt` | Header for a physical receipt of goods against a PO at a DC. | **one goods-receipt event (header).** |
| `proc.GoodsReceiptLine` | What was actually received per PO line, incl. received/rejected qty and the **batch** assigned. Drives on-time & fill-rate vs the PO line. | **one product line on one goods receipt (with batch).** |

### Schema `inv` — inventory (WMS)

| Table | Why it exists | Grain (one row = …) |
|---|---|---|
| `inv.Batch` | Lot/batch with manufacturing & expiry dates, source, status (Available/Quarantine/Expired/Recalled). Enables **expiry & traceability** analytics. | **one manufacturing batch/lot of one product.** |
| `inv.InventoryTransaction` | **Append-only ledger** of every stock movement (receipt, issue, adjustment, transfer in/out, return). The truth of inventory movement; **highest-volume table.** | **one stock movement** of a product/batch at a warehouse (signed quantity). |
| `inv.InventoryBalance` | Current on-hand / allocated / available snapshot per WH/Product/Batch (fast reads; derived from the ledger operationally). | **current balance** for one warehouse × product × batch. |
| `inv.StockAdjustment` | Records physical-count corrections / write-offs with a reason; explains ledger adjustment entries. | **one stock adjustment** for a warehouse × product × batch. |
| `inv.WarehouseTransfer` | Movement of stock between DCs (ship + receive dates, status); supports network rebalancing analytics. | **one inter-warehouse transfer** of a product (optionally batch). |

### Schema `dist` — distribution / orders (OMS)

| Table | Why it exists | Grain (one row = …) |
|---|---|---|
| `dist.CustomerOrder` | Header of a customer (facility) order; fulfilling DC, requested delivery date, status (Open/Allocated/Shipped/Delivered/Backordered/Cancelled). | **one customer order (header).** |
| `dist.CustomerOrderLine` | Ordered/allocated/shipped quantities per product; the grain for **fill rate & backorders**. | **one product line on one customer order.** |
| `dist.Shipment` | Header of a physical shipment fulfilling (part of) an order; promised vs actual delivery date → **on-time delivery**. | **one shipment (header).** |
| `dist.ShipmentLine` | What quantity of which order line/batch went on a shipment. | **one product line on one shipment (with batch).** |
| `dist.DeliveryEvent` | Tracking events for a shipment (picked up, in transit, delivered, failed, returned). **Append-only**; some events **missing/late** (a DQ theme). | **one tracking event for one shipment.** |

### Schema `demand` — demand planning

| Table | Why it exists | Grain (one row = …) |
|---|---|---|
| `demand.DemandHistory` | Actual consumed/sold demand by product × region × period, as the planning system sees it (used to compute forecast accuracy alongside forecasts). | **one product × region × month of actual demand.** |
| `demand.DemandForecast` | Forecast quantity by product × region × period and **forecast version** (forecasts get revised). | **one product × region × month × forecast version.** |

### Schema `config` — policy / thresholds

| Table | Why it exists | Grain (one row = …) |
|---|---|---|
| `config.BusinessRuleParameter` | Central, tunable thresholds (near-expiry days, overstock multiplier, on-time tolerance, etc.) so business rules aren't hard-coded. | **one named rule parameter** (optionally scoped by category/criticality). |

---

## Key relationships & referential rules

- `Product.SubcategoryID → ProductSubcategory.SubcategoryID → ProductCategory.CategoryID`
  (category hierarchy).
- `Product.ManufacturerID → Manufacturer` (maker) is **distinct** from
  `PurchaseOrder.SupplierID → Supplier` (seller). One product may be **multi-sourced** via
  `SupplierProduct`.
- `PurchaseOrderLine → PurchaseOrder`; `GoodsReceiptLine → GoodsReceipt` **and** `→ PurchaseOrderLine`
  (so we can compare received vs ordered per line).
- `Batch → Product` (+ where stored `→ Warehouse`); receipts, transactions, balances, and shipment
  lines all reference `Batch` for **full lot traceability and expiry.**
- `InventoryTransaction` references a **RefDocType/RefDocID** pair (e.g., "GoodsReceipt", receiptID)
  so every ledger row explains itself — a realistic self-documenting ledger.
- `CustomerOrderLine → CustomerOrder`; `ShipmentLine → Shipment` **and** `→ CustomerOrderLine`
  (compare shipped vs ordered per line → fill rate, backorder).
- `DeliveryEvent → Shipment`; multiple events per shipment, append-only.

## Why this is deliberately NOT a star schema (interview point)

| OLTP (here) | Star schema (Gold, Phase 6) |
|---|---|
| Normalized, many tables, minimal redundancy | Denormalized dims + narrow facts |
| Optimized for **writes / transactions** | Optimized for **reads / aggregation** |
| Natural keys, FKs, in-place updates | Surrogate keys, SCD history, additive measures |
| One row = one operational event | One row = one measurable business event at a defined grain |
| Answers "what is the state of order X?" | Answers "what is fill rate by region over time?" |

Building both, and being able to explain *why they differ*, is exactly what a BI/data-engineering
interview probes.
