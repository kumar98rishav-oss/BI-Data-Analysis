# Phase 1.5 — Source Data Dictionary (OLTP)

Column-level reference for `HC_SupplyChain_OLTP`. The authoritative definition is the DDL in
[`sql/oltp/`](../../sql/oltp/); this dictionary adds business meaning, notes, and DQ flags.

**Legend:** 🔑 = primary key · 🔗 = foreign key · ⭐ = natural/business key · ⚠️ = intentionally
allows dirty data (see [07-data-quality-scenarios.md](07-data-quality-scenarios.md)).

**Audit columns** (on all mutable tables, omitted from per-table lists below to reduce noise):
`CreatedDateUtc`, `ModifiedDateUtc` (primary watermark), `RowVersion` (rowversion), `IsDeleted`
(soft delete). The append-only ledger/event tables carry only `CreatedDateUtc`.

---

## `master` schema

### master.Region
| Column | Type | Notes |
|---|---|---|
| RegionID 🔑 | INT IDENTITY | Surrogate key |
| RegionCode ⭐ | VARCHAR(10) | Unique business code |
| RegionName | NVARCHAR(100) | Display name |
| ParentRegionID 🔗 | INT | Self-ref → Region (hierarchy) |
| CountryCode | CHAR(2) | ISO country |
| RegionType | VARCHAR(20) | Country/Region/Territory |
| IsActive | BIT | |

### master.ProductCategory / master.ProductSubcategory
| Column | Type | Notes |
|---|---|---|
| CategoryID / SubcategoryID 🔑 | INT IDENTITY | |
| CategoryCode / SubcategoryCode ⭐ | VARCHAR(20) | Unique |
| CategoryName / SubcategoryName | NVARCHAR(100) | Pharma, Vaccines, PPE, Surgical, Diagnostics, Devices, Lab, IV/Infusion, Emergency, Chronic |
| IsColdChain (category) | BIT | Category typically needs cold chain |
| CategoryID 🔗 (subcat) | INT | → ProductCategory |

### master.Manufacturer
| Column | Type | Notes |
|---|---|---|
| ManufacturerID 🔑 | INT | |
| ManufacturerCode ⭐ | VARCHAR(20) | |
| ManufacturerName | NVARCHAR(150) | Who **makes** the product |
| CountryCode | CHAR(2) | |

### master.Product ⭐ SKU
| Column | Type | Notes |
|---|---|---|
| ProductID 🔑 | INT | |
| SKU ⭐ | VARCHAR(30) | Unique stock-keeping unit |
| ProductName | NVARCHAR(200) | |
| SubcategoryID 🔗 ⚠️ | INT NULL | Some items uncategorized |
| ManufacturerID 🔗 | INT NULL | |
| UnitOfMeasure | VARCHAR(15) | EA/BOX/VIAL/ML… |
| UnitCost ⚠️ | DECIMAL(19,4) NULL | May be NULL for new items |
| SellingPrice | DECIMAL(19,4) NULL | |
| Criticality | VARCHAR(10) | Critical/High/Medium/Low |
| TemperatureReq | VARCHAR(20) | Ambient/Refrigerated/Frozen |
| StorageRequirement | VARCHAR(50) | Free text |
| ShelfLifeDays | INT NULL | Drives batch expiry |
| IsControlled | BIT | Controlled substance |
| IsBatchTracked | BIT | Most healthcare = 1 |
| ReorderLevel | DECIMAL(18,3) | Low-stock threshold |
| SafetyStock | DECIMAL(18,3) | Buffer |
| MinOrderQuantity | DECIMAL(18,3) | |
| StandardLeadTimeDays | INT | |
| ProductStatus | VARCHAR(15) | Active/Inactive/Discontinued |

### master.Supplier
| Column | Type | Notes |
|---|---|---|
| SupplierID 🔑 | INT | SCD2 candidate in Gold |
| SupplierCode ⭐ | VARCHAR(20) | |
| SupplierName | NVARCHAR(200) | |
| RegionID 🔗 ⚠️ | INT NULL | Missing region occurs |
| CountryCode | CHAR(2) | |
| OnTimeTargetPct | DECIMAL(5,2) | SLA target |
| QualityRating | DECIMAL(3,1) | 1.0–5.0 |
| PaymentTermsDays | INT | |
| SupplierStatus | VARCHAR(15) | Active/OnHold/Inactive |

### master.SupplierProduct (associative, effective-dated)
| Column | Type | Notes |
|---|---|---|
| SupplierProductID 🔑 | INT | |
| SupplierID 🔗 | INT | |
| ProductID 🔗 | INT | |
| SupplierSKU | VARCHAR(40) | Vendor's code |
| UnitPrice | DECIMAL(19,4) | **Price changes** captured via effective dates |
| LeadTimeDays | INT | |
| MinOrderQuantity | DECIMAL(18,3) | |
| IsPreferred | BIT | Primary source flag |
| EffectiveFromDate / EffectiveToDate | DATE | ToDate NULL = current |

### master.Warehouse
| Column | Type | Notes |
|---|---|---|
| WarehouseID 🔑 | INT | |
| WarehouseCode ⭐ | VARCHAR(15) | |
| WarehouseName | NVARCHAR(150) | |
| RegionID 🔗 | INT | |
| WarehouseType | VARCHAR(20) | DC/Hub/CrossDock |
| IsColdChainEnabled | BIT | Cold-chain capable |
| StorageCapacityUnits | DECIMAL(18,2) | For utilization |
| WarehouseStatus | VARCHAR(15) | |

### master.WarehouseLocation
| Column | Type | Notes |
|---|---|---|
| LocationID 🔑 | INT | |
| WarehouseID 🔗 | INT | |
| LocationCode ⭐ | VARCHAR(30) | Unique within WH |
| Zone/Aisle/Bin | VARCHAR(20) | |
| StorageType | VARCHAR(20) | Ambient/Refrigerated/Frozen |

### master.Customer
| Column | Type | Notes |
|---|---|---|
| CustomerID 🔑 | INT | SCD candidate |
| CustomerCode ⭐ | VARCHAR(20) | |
| FacilityName | NVARCHAR(200) | |
| FacilityType | VARCHAR(30) | Hospital/Clinic/Pharmacy/Lab/LTC/Government/Other |
| RegionID 🔗 ⚠️ | INT NULL | |
| City | NVARCHAR(100) | |
| CreditTermsDays | INT | |
| CustomerStatus | VARCHAR(15) | |

---

## `proc` schema

### proc.PurchaseOrder — grain: one PO header
PurchaseOrderID 🔑 · PONumber ⭐ · SupplierID 🔗 · ShipToWarehouseID 🔗 · OrderDate ·
ExpectedDeliveryDate · POStatus (Draft/Open/PartiallyReceived/Received/**Cancelled**) ·
CurrencyCode · TotalOrderedAmount · CreatedBy.

### proc.PurchaseOrderLine — grain: one product line on one PO
PurchaseOrderLineID 🔑 · PurchaseOrderID 🔗 · LineNumber · ProductID 🔗 · OrderedQuantity ·
UnitPrice · **LineAmount** (computed, persisted) · ExpectedDeliveryDate · LineStatus.

### proc.GoodsReceipt — grain: one receipt event
GoodsReceiptID 🔑 · ReceiptNumber ⭐ · PurchaseOrderID 🔗 · WarehouseID 🔗 · **ReceiptDate**
(actual delivery, drives on-time) · ReceiptStatus (Completed/Partial/Rejected).

### proc.GoodsReceiptLine — grain: one product line on one receipt (with batch)
GoodsReceiptLineID 🔑 · GoodsReceiptID 🔗 · PurchaseOrderLineID 🔗 · ProductID 🔗 · BatchID 🔗 ·
ReceivedQuantity · RejectedQuantity ⚠️ (QA/cold-chain fails).

---

## `inv` schema

### inv.Batch — grain: one lot of one product
BatchID 🔑 · BatchNumber (unique w/ Product) · ProductID 🔗 · ManufactureDate ⚠️ · ExpiryDate ⚠️
(NULL or illogical dates possible) · ManufacturedQuantity · SupplierID 🔗 · HomeWarehouseID 🔗 ·
BatchStatus (Available/Quarantine/Expired/Recalled/Depleted).

### inv.InventoryTransaction — grain: one signed stock movement (APPEND-ONLY, highest volume)
InventoryTransactionID 🔑 (BIGINT, **watermark**) · TransactionDateUtc · TransactionType
(Receipt/Issue/AdjustmentIn/AdjustmentOut/TransferIn/TransferOut/Return) · WarehouseID 🔗 ·
ProductID 🔗 · BatchID 🔗 · **Quantity (signed)** · UnitCost · RefDocType · RefDocID.

### inv.InventoryBalance — grain: current balance per WH × Product × Batch
InventoryBalanceID 🔑 · WarehouseID 🔗 · ProductID 🔗 · BatchID 🔗 · OnHandQuantity ·
AllocatedQuantity · **AvailableQuantity** (computed) · AverageUnitCost · AsOfDateUtc.

### inv.StockAdjustment — grain: one adjustment
StockAdjustmentID 🔑 · WarehouseID 🔗 · ProductID 🔗 · BatchID 🔗 · AdjustmentDate ·
**QuantityDelta (signed)** · ReasonCode (CycleCount/Damage/Expiry/Theft/Correction/Recall/Other) ·
UnitCost · ApprovedBy.

### inv.WarehouseTransfer — grain: one inter-DC transfer
WarehouseTransferID 🔑 · TransferNumber ⭐ · FromWarehouseID 🔗 · ToWarehouseID 🔗 · ProductID 🔗 ·
BatchID 🔗 · TransferQuantity · ShipDate · ReceiveDate ⚠️ (NULL in-transit) · TransferStatus.

---

## `dist` schema

### dist.CustomerOrder — grain: one order header
CustomerOrderID 🔑 · OrderNumber ⭐ · CustomerID 🔗 · FulfillWarehouseID 🔗 · OrderDate ·
RequestedDeliveryDate · OrderPriority (Emergency/High/Standard) · OrderStatus
(Open/Allocated/Shipped/Delivered/**Backordered**/**Cancelled**) · TotalOrderAmount.

### dist.CustomerOrderLine — grain: one product line on one order (fill-rate grain)
CustomerOrderLineID 🔑 · CustomerOrderID 🔗 · LineNumber · ProductID 🔗 · OrderedQuantity ·
AllocatedQuantity · ShippedQuantity · UnitPrice · **LineAmount** (computed) · LineStatus.

### dist.Shipment — grain: one shipment header
ShipmentID 🔑 · ShipmentNumber ⭐ · CustomerOrderID 🔗 · WarehouseID 🔗 · CarrierName · ShipDate ·
PromisedDeliveryDate · ActualDeliveryDate ⚠️ (NULL/missing) · ShipmentStatus.

### dist.ShipmentLine — grain: one product line on one shipment (with batch)
ShipmentLineID 🔑 · ShipmentID 🔗 · CustomerOrderLineID 🔗 · ProductID 🔗 · BatchID 🔗 ·
ShippedQuantity.

### dist.DeliveryEvent — grain: one tracking event (APPEND-ONLY)
DeliveryEventID 🔑 (BIGINT, watermark) · ShipmentID 🔗 · EventType
(PickedUp/InTransit/OutForDelivery/Delivered/Failed/Returned) · EventTimestampUtc ·
EventLocation · Notes.

---

## `demand` schema

### demand.DemandHistory — grain: product × region × month (actuals)
DemandHistoryID 🔑 · ProductID 🔗 · RegionID 🔗 · DemandYear · DemandMonth · ActualDemandQuantity.

### demand.DemandForecast — grain: product × region × month × version
DemandForecastID 🔑 · ProductID 🔗 · RegionID 🔗 · ForecastYear · ForecastMonth · ForecastVersion ·
ForecastGeneratedDate · ForecastQuantity · ForecastMethod.

---

## `config` schema

### config.BusinessRuleParameter — grain: one named parameter (optionally scoped)
ParameterID 🔑 · ParameterName · ScopeType (Global/Category/Criticality) · ScopeValue ·
NumericValue · TextValue · EffectiveFromDate · IsActive. Seeded defaults: `NearExpiryDays`,
`OverstockMultiplier`, `OnTimeToleranceDays`, `SlowMovingDays`.
