/*==============================================================================
  Phase   : 2 — Generate SQL Server database & data
  File    : 90_reset.sql
  Purpose : Empty every generated table so 10-80 can be re-run from scratch.

  NOT part of the normal run order. Use it when you want to regenerate with a
  different seed or profile.

  Deletes run in reverse dependency order because the foreign keys are real and
  stay enforced - TRUNCATE is not available on a table with an inbound FK, and
  dropping the constraints to work around that would defeat the point of having
  them.

  On the FULL profile this is slow (millions of rows, fully logged). If you are
  starting completely over, dropping and recreating the database from the Phase
  1 scripts is faster:

      USE master;
      ALTER DATABASE HC_SupplyChain_OLTP SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
      DROP DATABASE HC_SupplyChain_OLTP;
      -- then re-run sql/oltp/01..07, then sql/generation/10..80

  Identity columns are reseeded so a fresh run produces the same surrogate keys
  as the last one - part of the reproducibility contract.
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
SET NOCOUNT ON;
GO

PRINT 'Resetting generated data...';

/*---- transactional, most dependent first ------------------------------------*/
DELETE FROM demand.DemandForecast;
DELETE FROM demand.DemandHistory;

DELETE FROM dist.DeliveryEvent;
DELETE FROM dist.ShipmentLine;
DELETE FROM dist.Shipment;
DELETE FROM dist.CustomerOrderLine;
DELETE FROM dist.CustomerOrder;

DELETE FROM inv.InventoryBalance;
DELETE FROM inv.InventoryTransaction;
DELETE FROM inv.WarehouseTransfer;
DELETE FROM inv.StockAdjustment;

DELETE FROM [proc].GoodsReceiptLine;
DELETE FROM [proc].GoodsReceipt;
DELETE FROM [proc].PurchaseOrderLine;
DELETE FROM [proc].PurchaseOrder;

DELETE FROM inv.Batch;          -- after receipt lines and shipment lines release it

/*---- master data ------------------------------------------------------------*/
DELETE FROM master.SupplierProduct;
DELETE FROM master.WarehouseLocation;
DELETE FROM master.Customer;
DELETE FROM master.Warehouse;
DELETE FROM master.Product;
DELETE FROM master.Supplier;
DELETE FROM master.Manufacturer;
DELETE FROM master.ProductSubcategory;
DELETE FROM master.ProductCategory;

/* Region self-references itself, so children must go before parents */
DELETE FROM master.Region WHERE RegionType = 'Territory';
DELETE FROM master.Region WHERE RegionType = 'Region';
DELETE FROM master.Region;

/*---- generation bookkeeping -------------------------------------------------*/
IF OBJECT_ID('gen.InjectedDefect')  IS NOT NULL DELETE FROM gen.InjectedDefect;
IF OBJECT_ID('gen.RunLog')          IS NOT NULL DELETE FROM gen.RunLog;
IF OBJECT_ID('gen.SupplierCatalog') IS NOT NULL DROP TABLE gen.SupplierCatalog;
IF OBJECT_ID('gen.SupplierPick')    IS NOT NULL DROP TABLE gen.SupplierPick;
IF OBJECT_ID('gen.WarehousePick')   IS NOT NULL DROP TABLE gen.WarehousePick;
IF OBJECT_ID('gen.ProductPick')     IS NOT NULL DROP TABLE gen.ProductPick;
IF OBJECT_ID('gen.CustomerPick')    IS NOT NULL DROP TABLE gen.CustomerPick;
IF OBJECT_ID('gen.WarehouseLot')    IS NOT NULL DROP TABLE gen.WarehouseLot;
IF OBJECT_ID('gen.WarehousePickCold')      IS NOT NULL DROP TABLE gen.WarehousePickCold;
IF OBJECT_ID('gen.ProductPickAmbient')     IS NOT NULL DROP TABLE gen.ProductPickAmbient;
IF OBJECT_ID('gen.SupplierCatalogAmbient') IS NOT NULL DROP TABLE gen.SupplierCatalogAmbient;
GO

/*---- reseed identities so the next run reproduces the same keys --------------*/
DBCC CHECKIDENT ('master.Region',              RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('master.ProductCategory',     RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('master.ProductSubcategory',  RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('master.Manufacturer',        RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('master.Product',             RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('master.Supplier',            RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('master.SupplierProduct',     RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('master.Warehouse',           RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('master.WarehouseLocation',   RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('master.Customer',            RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('[proc].PurchaseOrder',         RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('[proc].PurchaseOrderLine',     RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('[proc].GoodsReceipt',          RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('[proc].GoodsReceiptLine',      RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('inv.Batch',                  RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('inv.InventoryTransaction',   RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('inv.InventoryBalance',       RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('inv.StockAdjustment',        RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('inv.WarehouseTransfer',      RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('dist.CustomerOrder',         RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('dist.CustomerOrderLine',     RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('dist.Shipment',              RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('dist.ShipmentLine',          RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('dist.DeliveryEvent',         RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('demand.DemandHistory',       RESEED, 0) WITH NO_INFOMSGS;
DBCC CHECKIDENT ('demand.DemandForecast',      RESEED, 0) WITH NO_INFOMSGS;
GO

PRINT 'Reset complete. Re-run sql/generation/10 .. 80 to regenerate.';
GO
