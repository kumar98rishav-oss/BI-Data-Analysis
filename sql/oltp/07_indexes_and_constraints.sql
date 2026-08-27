/*==============================================================================
  File    : 07_indexes_and_constraints.sql
  Purpose : Supporting nonclustered indexes for the OLTP workload.
  Notes   : PKs (clustered) and UNIQUE/FK constraints are defined in 02-06.
            These indexes target the most common operational access paths and
            the join/filter columns the medallion extraction will use.
            Index STRATEGY (why each) is documented in
            docs/phase-1/06-data-volume-strategy.md and revisited in Phase 12.
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/*---- master lookups ---------------------------------------------------------*/
IF OBJECT_ID('master.Product') IS NOT NULL AND NOT EXISTS
   (SELECT 1 FROM sys.indexes WHERE name='IX_Product_Subcategory' AND object_id=OBJECT_ID('master.Product'))
   CREATE NONCLUSTERED INDEX IX_Product_Subcategory ON master.Product (SubcategoryID) INCLUDE (ProductStatus, Criticality);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_Product_Modified' AND object_id=OBJECT_ID('master.Product'))
   CREATE NONCLUSTERED INDEX IX_Product_Modified ON master.Product (ModifiedDateUtc);  -- watermark extraction
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_Supplier_Region' AND object_id=OBJECT_ID('master.Supplier'))
   CREATE NONCLUSTERED INDEX IX_Supplier_Region ON master.Supplier (RegionID);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_SupplierProduct_Product' AND object_id=OBJECT_ID('master.SupplierProduct'))
   CREATE NONCLUSTERED INDEX IX_SupplierProduct_Product ON master.SupplierProduct (ProductID) INCLUDE (SupplierID, UnitPrice, IsPreferred);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_Customer_Region' AND object_id=OBJECT_ID('master.Customer'))
   CREATE NONCLUSTERED INDEX IX_Customer_Region ON master.Customer (RegionID);
GO

/*---- procurement ------------------------------------------------------------*/
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_PO_Supplier_Date' AND object_id=OBJECT_ID('[proc].PurchaseOrder'))
   CREATE NONCLUSTERED INDEX IX_PO_Supplier_Date ON [proc].PurchaseOrder (SupplierID, OrderDate) INCLUDE (POStatus, ExpectedDeliveryDate);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_PO_Modified' AND object_id=OBJECT_ID('[proc].PurchaseOrder'))
   CREATE NONCLUSTERED INDEX IX_PO_Modified ON [proc].PurchaseOrder (ModifiedDateUtc);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_POLine_Product' AND object_id=OBJECT_ID('[proc].PurchaseOrderLine'))
   CREATE NONCLUSTERED INDEX IX_POLine_Product ON [proc].PurchaseOrderLine (ProductID) INCLUDE (OrderedQuantity, LineStatus);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_GRL_POLine' AND object_id=OBJECT_ID('[proc].GoodsReceiptLine'))
   CREATE NONCLUSTERED INDEX IX_GRL_POLine ON [proc].GoodsReceiptLine (PurchaseOrderLineID) INCLUDE (ReceivedQuantity, RejectedQuantity, BatchID);
GO

/*---- inventory (high volume) ------------------------------------------------*/
-- Ledger: most queries filter by product/warehouse over a date range; also date-only for extraction.
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_InvTxn_Prod_Wh_Date' AND object_id=OBJECT_ID('inv.InventoryTransaction'))
   CREATE NONCLUSTERED INDEX IX_InvTxn_Prod_Wh_Date ON inv.InventoryTransaction (ProductID, WarehouseID, TransactionDateUtc) INCLUDE (Quantity, TransactionType, BatchID);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_InvTxn_Date' AND object_id=OBJECT_ID('inv.InventoryTransaction'))
   CREATE NONCLUSTERED INDEX IX_InvTxn_Date ON inv.InventoryTransaction (TransactionDateUtc) INCLUDE (WarehouseID, ProductID, Quantity);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_InvBal_Product' AND object_id=OBJECT_ID('inv.InventoryBalance'))
   CREATE NONCLUSTERED INDEX IX_InvBal_Product ON inv.InventoryBalance (ProductID) INCLUDE (WarehouseID, OnHandQuantity, AllocatedQuantity);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_Batch_Expiry' AND object_id=OBJECT_ID('inv.Batch'))
   CREATE NONCLUSTERED INDEX IX_Batch_Expiry ON inv.Batch (ExpiryDate) INCLUDE (ProductID, BatchStatus);  -- near-expiry scans
GO

/*---- distribution -----------------------------------------------------------*/
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_CO_Customer_Date' AND object_id=OBJECT_ID('dist.CustomerOrder'))
   CREATE NONCLUSTERED INDEX IX_CO_Customer_Date ON dist.CustomerOrder (CustomerID, OrderDate) INCLUDE (OrderStatus, FulfillWarehouseID);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_CO_Modified' AND object_id=OBJECT_ID('dist.CustomerOrder'))
   CREATE NONCLUSTERED INDEX IX_CO_Modified ON dist.CustomerOrder (ModifiedDateUtc);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_COLine_Product' AND object_id=OBJECT_ID('dist.CustomerOrderLine'))
   CREATE NONCLUSTERED INDEX IX_COLine_Product ON dist.CustomerOrderLine (ProductID) INCLUDE (OrderedQuantity, ShippedQuantity, LineStatus);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_Shipment_Order' AND object_id=OBJECT_ID('dist.Shipment'))
   CREATE NONCLUSTERED INDEX IX_Shipment_Order ON dist.Shipment (CustomerOrderID) INCLUDE (ShipDate, PromisedDeliveryDate, ActualDeliveryDate, ShipmentStatus);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_DelEvent_Shipment' AND object_id=OBJECT_ID('dist.DeliveryEvent'))
   CREATE NONCLUSTERED INDEX IX_DelEvent_Shipment ON dist.DeliveryEvent (ShipmentID, EventTimestampUtc) INCLUDE (EventType);
GO

/*---- demand -----------------------------------------------------------------*/
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_DemHist_Prod_Period' AND object_id=OBJECT_ID('demand.DemandHistory'))
   CREATE NONCLUSTERED INDEX IX_DemHist_Prod_Period ON demand.DemandHistory (ProductID, DemandYear, DemandMonth) INCLUDE (RegionID, ActualDemandQuantity);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='IX_DemFc_Prod_Period' AND object_id=OBJECT_ID('demand.DemandForecast'))
   CREATE NONCLUSTERED INDEX IX_DemFc_Prod_Period ON demand.DemandForecast (ProductID, ForecastYear, ForecastMonth) INCLUDE (RegionID, ForecastQuantity, ForecastVersion);
GO

PRINT 'Supporting indexes created.';
GO
