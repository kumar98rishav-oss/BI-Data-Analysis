/*==============================================================================
  File    : 04_inventory.sql
  Schema  : inv  (WMS inventory)
  Purpose : Batches, the inventory movement ledger, current balances,
            stock adjustments, and inter-warehouse transfers.
  Grains  : Batch                = one manufacturing lot of one product
            InventoryTransaction = one stock movement (signed qty) -- APPEND ONLY
            InventoryBalance     = current balance for WH x Product x Batch
            StockAdjustment      = one adjustment for WH x Product x Batch
            WarehouseTransfer    = one inter-warehouse transfer of a product
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/*------------------------------------------------------------------------------
  inv.Batch — lot with manufacturing/expiry dates for traceability & expiry KPIs.
  Business date rule: ExpiryDate = ManufactureDate + Product.ShelfLifeDays (approx).
------------------------------------------------------------------------------*/
IF OBJECT_ID('inv.Batch') IS NULL
CREATE TABLE inv.Batch
(
    BatchID             INT           IDENTITY(1,1) NOT NULL,
    BatchNumber         VARCHAR(40)   NOT NULL,
    ProductID           INT           NOT NULL,
    ManufactureDate     DATE          NULL,
    ExpiryDate          DATE          NULL,              -- NULL for non-batch-tracked / DQ
    ManufacturedQuantity DECIMAL(18,3) NULL,
    SupplierID          INT           NULL,              -- source supplier (nullable -> DQ)
    HomeWarehouseID     INT           NULL,              -- where first received
    BatchStatus         VARCHAR(15)   NOT NULL DEFAULT 'Available', -- Available/Quarantine/Expired/Recalled/Depleted
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    IsDeleted           BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_Batch PRIMARY KEY CLUSTERED (BatchID),
    CONSTRAINT UQ_Batch UNIQUE (ProductID, BatchNumber),
    CONSTRAINT FK_Batch_Product   FOREIGN KEY (ProductID)       REFERENCES master.Product (ProductID),
    CONSTRAINT FK_Batch_Supplier  FOREIGN KEY (SupplierID)      REFERENCES master.Supplier (SupplierID),
    CONSTRAINT FK_Batch_Warehouse FOREIGN KEY (HomeWarehouseID) REFERENCES master.Warehouse (WarehouseID),
    CONSTRAINT CK_Batch_Status CHECK (BatchStatus IN ('Available','Quarantine','Expired','Recalled','Depleted'))
    -- NOTE: intentionally NO CHECK forcing ExpiryDate > ManufactureDate at source,
    --       because real feeds contain bad dates. Silver detects/quarantines these.
);
GO

-- Deferred FK from goods receipt line -> batch (batch table now exists)
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = 'FK_GRL_Batch')
    ALTER TABLE [proc].GoodsReceiptLine
        ADD CONSTRAINT FK_GRL_Batch FOREIGN KEY (BatchID) REFERENCES inv.Batch (BatchID);
GO

/*------------------------------------------------------------------------------
  inv.InventoryTransaction — the append-only ledger (HIGHEST VOLUME TABLE).
  Every movement is one row with a signed quantity. Never updated.
  RefDocType/RefDocID make each row self-documenting (why it happened).
  Watermark for incremental = InventoryTransactionID (monotonic).
------------------------------------------------------------------------------*/
IF OBJECT_ID('inv.InventoryTransaction') IS NULL
CREATE TABLE inv.InventoryTransaction
(
    InventoryTransactionID BIGINT     IDENTITY(1,1) NOT NULL,  -- BIGINT: millions of rows
    TransactionDateUtc  DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    TransactionType     VARCHAR(20)   NOT NULL,   -- Receipt/Issue/AdjustmentIn/AdjustmentOut/TransferIn/TransferOut/Return
    WarehouseID         INT           NOT NULL,
    ProductID           INT           NOT NULL,
    BatchID             INT           NULL,
    Quantity            DECIMAL(18,3) NOT NULL,    -- signed: + increases on-hand, - decreases
    UnitCost            DECIMAL(19,4) NULL,        -- moving/standard cost at time of movement
    RefDocType          VARCHAR(20)   NULL,        -- GoodsReceipt/Shipment/Adjustment/Transfer
    RefDocID            INT           NULL,        -- id in the referenced table
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    CONSTRAINT PK_InventoryTransaction PRIMARY KEY CLUSTERED (InventoryTransactionID),
    CONSTRAINT FK_InvTxn_Warehouse FOREIGN KEY (WarehouseID) REFERENCES master.Warehouse (WarehouseID),
    CONSTRAINT FK_InvTxn_Product   FOREIGN KEY (ProductID)   REFERENCES master.Product (ProductID),
    CONSTRAINT FK_InvTxn_Batch     FOREIGN KEY (BatchID)     REFERENCES inv.Batch (BatchID),
    CONSTRAINT CK_InvTxn_Type CHECK (TransactionType IN
        ('Receipt','Issue','AdjustmentIn','AdjustmentOut','TransferIn','TransferOut','Return'))
);
GO

/*------------------------------------------------------------------------------
  inv.InventoryBalance — current on-hand snapshot per WH x Product x Batch.
  Fast-read state (operationally maintained from the ledger).
  Analytical history (FactInventorySnapshot) is built in Gold, not here.
------------------------------------------------------------------------------*/
IF OBJECT_ID('inv.InventoryBalance') IS NULL
CREATE TABLE inv.InventoryBalance
(
    InventoryBalanceID  BIGINT        IDENTITY(1,1) NOT NULL,
    WarehouseID         INT           NOT NULL,
    ProductID           INT           NOT NULL,
    BatchID             INT           NULL,
    OnHandQuantity      DECIMAL(18,3) NOT NULL DEFAULT 0,
    AllocatedQuantity   DECIMAL(18,3) NOT NULL DEFAULT 0,   -- reserved for open orders
    AvailableQuantity   AS (OnHandQuantity - AllocatedQuantity) PERSISTED,
    AverageUnitCost     DECIMAL(19,4) NULL,
    AsOfDateUtc         DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    CONSTRAINT PK_InventoryBalance PRIMARY KEY CLUSTERED (InventoryBalanceID),
    CONSTRAINT UQ_InventoryBalance UNIQUE (WarehouseID, ProductID, BatchID),
    CONSTRAINT FK_InvBal_Warehouse FOREIGN KEY (WarehouseID) REFERENCES master.Warehouse (WarehouseID),
    CONSTRAINT FK_InvBal_Product   FOREIGN KEY (ProductID)   REFERENCES master.Product (ProductID),
    CONSTRAINT FK_InvBal_Batch     FOREIGN KEY (BatchID)     REFERENCES inv.Batch (BatchID)
);
GO

/*------------------------------------------------------------------------------
  inv.StockAdjustment — reason-coded corrections / write-offs (incl. expiry)
------------------------------------------------------------------------------*/
IF OBJECT_ID('inv.StockAdjustment') IS NULL
CREATE TABLE inv.StockAdjustment
(
    StockAdjustmentID   INT           IDENTITY(1,1) NOT NULL,
    WarehouseID         INT           NOT NULL,
    ProductID           INT           NOT NULL,
    BatchID             INT           NULL,
    AdjustmentDate      DATE          NOT NULL,
    QuantityDelta       DECIMAL(18,3) NOT NULL,        -- signed
    ReasonCode          VARCHAR(30)   NOT NULL,        -- CycleCount/Damage/Expiry/Theft/Correction/Recall
    UnitCost            DECIMAL(19,4) NULL,
    ApprovedBy          NVARCHAR(50)  NULL,
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    IsDeleted           BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_StockAdjustment PRIMARY KEY CLUSTERED (StockAdjustmentID),
    CONSTRAINT FK_Adj_Warehouse FOREIGN KEY (WarehouseID) REFERENCES master.Warehouse (WarehouseID),
    CONSTRAINT FK_Adj_Product   FOREIGN KEY (ProductID)   REFERENCES master.Product (ProductID),
    CONSTRAINT FK_Adj_Batch     FOREIGN KEY (BatchID)     REFERENCES inv.Batch (BatchID),
    CONSTRAINT CK_Adj_Reason CHECK (ReasonCode IN
        ('CycleCount','Damage','Expiry','Theft','Correction','Recall','Other'))
);
GO

/*------------------------------------------------------------------------------
  inv.WarehouseTransfer — inter-DC movement (ship + receive lifecycle)
------------------------------------------------------------------------------*/
IF OBJECT_ID('inv.WarehouseTransfer') IS NULL
CREATE TABLE inv.WarehouseTransfer
(
    WarehouseTransferID INT           IDENTITY(1,1) NOT NULL,
    TransferNumber      VARCHAR(25)   NOT NULL,
    FromWarehouseID     INT           NOT NULL,
    ToWarehouseID       INT           NOT NULL,
    ProductID           INT           NOT NULL,
    BatchID             INT           NULL,
    TransferQuantity    DECIMAL(18,3) NOT NULL,
    ShipDate            DATE          NULL,
    ReceiveDate         DATE          NULL,             -- NULL while in transit
    TransferStatus      VARCHAR(15)   NOT NULL DEFAULT 'InTransit', -- InTransit/Completed/Cancelled
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    IsDeleted           BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_WarehouseTransfer PRIMARY KEY CLUSTERED (WarehouseTransferID),
    CONSTRAINT UQ_WarehouseTransfer_Number UNIQUE (TransferNumber),
    CONSTRAINT FK_Xfer_From FOREIGN KEY (FromWarehouseID) REFERENCES master.Warehouse (WarehouseID),
    CONSTRAINT FK_Xfer_To   FOREIGN KEY (ToWarehouseID)   REFERENCES master.Warehouse (WarehouseID),
    CONSTRAINT FK_Xfer_Product FOREIGN KEY (ProductID)    REFERENCES master.Product (ProductID),
    CONSTRAINT FK_Xfer_Batch   FOREIGN KEY (BatchID)      REFERENCES inv.Batch (BatchID),
    CONSTRAINT CK_Xfer_Different CHECK (FromWarehouseID <> ToWarehouseID),
    CONSTRAINT CK_Xfer_Status CHECK (TransferStatus IN ('InTransit','Completed','Cancelled'))
);
GO

PRINT 'inv schema tables created.';
GO
