/*==============================================================================
  File    : 03_procurement.sql
  Schema  : proc  (ERP procurement)
  Purpose : Purchase orders, PO lines, goods receipts, receipt lines.
  Grains  : PurchaseOrder      = one PO (header)
            PurchaseOrderLine  = one product line on one PO
            GoodsReceipt       = one physical receipt event (header)
            GoodsReceiptLine   = one product line on one goods receipt (with batch)
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/*------------------------------------------------------------------------------
  [proc].PurchaseOrder
  Status lifecycle: Draft -> Open -> PartiallyReceived -> Received / Cancelled
------------------------------------------------------------------------------*/
IF OBJECT_ID('[proc].PurchaseOrder') IS NULL
CREATE TABLE [proc].PurchaseOrder
(
    PurchaseOrderID     INT           IDENTITY(1,1) NOT NULL,
    PONumber            VARCHAR(25)   NOT NULL,          -- natural key
    SupplierID          INT           NOT NULL,
    ShipToWarehouseID   INT           NOT NULL,
    OrderDate           DATE          NOT NULL,
    ExpectedDeliveryDate DATE         NULL,              -- promised date (for on-time calc)
    POStatus            VARCHAR(20)   NOT NULL DEFAULT 'Open',
    CurrencyCode        CHAR(3)       NOT NULL DEFAULT 'USD',
    TotalOrderedAmount  DECIMAL(19,4) NULL,              -- denormalized header total (kept in sync)
    CreatedBy           NVARCHAR(50)  NULL,
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    IsDeleted           BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_PurchaseOrder PRIMARY KEY CLUSTERED (PurchaseOrderID),
    CONSTRAINT UQ_PurchaseOrder_Number UNIQUE (PONumber),
    CONSTRAINT FK_PO_Supplier  FOREIGN KEY (SupplierID)        REFERENCES master.Supplier (SupplierID),
    CONSTRAINT FK_PO_Warehouse FOREIGN KEY (ShipToWarehouseID) REFERENCES master.Warehouse (WarehouseID),
    CONSTRAINT CK_PO_Status CHECK (POStatus IN ('Draft','Open','PartiallyReceived','Received','Cancelled')),
    CONSTRAINT CK_PO_Dates CHECK (ExpectedDeliveryDate IS NULL OR ExpectedDeliveryDate >= OrderDate)
);
GO

/*------------------------------------------------------------------------------
  [proc].PurchaseOrderLine — the analytical grain for procurement spend
------------------------------------------------------------------------------*/
IF OBJECT_ID('[proc].PurchaseOrderLine') IS NULL
CREATE TABLE [proc].PurchaseOrderLine
(
    PurchaseOrderLineID INT           IDENTITY(1,1) NOT NULL,
    PurchaseOrderID     INT           NOT NULL,
    LineNumber          INT           NOT NULL,
    ProductID           INT           NOT NULL,
    OrderedQuantity     DECIMAL(18,3) NOT NULL,
    UnitPrice           DECIMAL(19,4) NULL,
    LineAmount          AS (CAST(OrderedQuantity * ISNULL(UnitPrice,0) AS DECIMAL(19,4))) PERSISTED,
    ExpectedDeliveryDate DATE         NULL,              -- line-level promise can differ from header
    LineStatus          VARCHAR(20)   NOT NULL DEFAULT 'Open', -- Open/PartiallyReceived/Received/Cancelled
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    IsDeleted           BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_PurchaseOrderLine PRIMARY KEY CLUSTERED (PurchaseOrderLineID),
    CONSTRAINT UQ_POLine UNIQUE (PurchaseOrderID, LineNumber),
    CONSTRAINT FK_POLine_PO      FOREIGN KEY (PurchaseOrderID) REFERENCES [proc].PurchaseOrder (PurchaseOrderID),
    CONSTRAINT FK_POLine_Product FOREIGN KEY (ProductID)       REFERENCES master.Product (ProductID),
    CONSTRAINT CK_POLine_Qty CHECK (OrderedQuantity > 0),
    CONSTRAINT CK_POLine_Status CHECK (LineStatus IN ('Open','PartiallyReceived','Received','Cancelled'))
);
GO

/*------------------------------------------------------------------------------
  [proc].GoodsReceipt — a physical inbound receipt against a PO
------------------------------------------------------------------------------*/
IF OBJECT_ID('[proc].GoodsReceipt') IS NULL
CREATE TABLE [proc].GoodsReceipt
(
    GoodsReceiptID      INT           IDENTITY(1,1) NOT NULL,
    ReceiptNumber       VARCHAR(25)   NOT NULL,
    PurchaseOrderID     INT           NOT NULL,
    WarehouseID         INT           NOT NULL,
    ReceiptDate         DATE          NOT NULL,          -- ACTUAL delivery date (on-time vs PO)
    ReceiptStatus       VARCHAR(20)   NOT NULL DEFAULT 'Completed', -- Completed/Partial/Rejected
    ReceivedBy          NVARCHAR(50)  NULL,
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    IsDeleted           BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_GoodsReceipt PRIMARY KEY CLUSTERED (GoodsReceiptID),
    CONSTRAINT UQ_GoodsReceipt_Number UNIQUE (ReceiptNumber),
    CONSTRAINT FK_GR_PO        FOREIGN KEY (PurchaseOrderID) REFERENCES [proc].PurchaseOrder (PurchaseOrderID),
    CONSTRAINT FK_GR_Warehouse FOREIGN KEY (WarehouseID)     REFERENCES master.Warehouse (WarehouseID),
    CONSTRAINT CK_GR_Status CHECK (ReceiptStatus IN ('Completed','Partial','Rejected'))
);
GO

/*------------------------------------------------------------------------------
  [proc].GoodsReceiptLine — received qty per PO line + assigned batch
  (Fill rate / on-time is computed by comparing this to the PO line.)
------------------------------------------------------------------------------*/
IF OBJECT_ID('[proc].GoodsReceiptLine') IS NULL
CREATE TABLE [proc].GoodsReceiptLine
(
    GoodsReceiptLineID  INT           IDENTITY(1,1) NOT NULL,
    GoodsReceiptID      INT           NOT NULL,
    PurchaseOrderLineID INT           NOT NULL,
    ProductID           INT           NOT NULL,
    BatchID             INT           NULL,              -- FK added in 04 (batch created on receipt)
    ReceivedQuantity    DECIMAL(18,3) NOT NULL DEFAULT 0,
    RejectedQuantity    DECIMAL(18,3) NOT NULL DEFAULT 0, -- QA / cold-chain failures
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    IsDeleted           BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_GoodsReceiptLine PRIMARY KEY CLUSTERED (GoodsReceiptLineID),
    CONSTRAINT FK_GRL_Receipt FOREIGN KEY (GoodsReceiptID)      REFERENCES [proc].GoodsReceipt (GoodsReceiptID),
    CONSTRAINT FK_GRL_POLine  FOREIGN KEY (PurchaseOrderLineID) REFERENCES [proc].PurchaseOrderLine (PurchaseOrderLineID),
    CONSTRAINT FK_GRL_Product FOREIGN KEY (ProductID)           REFERENCES master.Product (ProductID),
    CONSTRAINT CK_GRL_Qty CHECK (ReceivedQuantity >= 0 AND RejectedQuantity >= 0)
);
GO

PRINT 'proc schema tables created.';
GO
