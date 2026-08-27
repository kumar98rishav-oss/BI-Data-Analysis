/*==============================================================================
  File    : 05_distribution.sql
  Schema  : dist  (OMS orders / distribution)
  Purpose : Customer orders, order lines, shipments, shipment lines, delivery events.
  Grains  : CustomerOrder     = one customer order (header)
            CustomerOrderLine = one product line on one order
            Shipment          = one shipment (header)
            ShipmentLine      = one product line on one shipment (with batch)
            DeliveryEvent     = one tracking event for one shipment (APPEND ONLY)
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/*------------------------------------------------------------------------------
  dist.CustomerOrder
  Status: Open/Allocated/Shipped/Delivered/Backordered/Cancelled
------------------------------------------------------------------------------*/
IF OBJECT_ID('dist.CustomerOrder') IS NULL
CREATE TABLE dist.CustomerOrder
(
    CustomerOrderID      INT           IDENTITY(1,1) NOT NULL,
    OrderNumber          VARCHAR(25)   NOT NULL,
    CustomerID           INT           NOT NULL,
    FulfillWarehouseID   INT           NOT NULL,
    OrderDate            DATE          NOT NULL,
    RequestedDeliveryDate DATE         NULL,
    OrderPriority        VARCHAR(10)   NOT NULL DEFAULT 'Standard', -- Emergency/High/Standard
    OrderStatus          VARCHAR(15)   NOT NULL DEFAULT 'Open',
    TotalOrderAmount     DECIMAL(19,4) NULL,
    CreatedDateUtc       DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion           ROWVERSION    NOT NULL,
    IsDeleted            BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_CustomerOrder PRIMARY KEY CLUSTERED (CustomerOrderID),
    CONSTRAINT UQ_CustomerOrder_Number UNIQUE (OrderNumber),
    CONSTRAINT FK_CO_Customer  FOREIGN KEY (CustomerID)         REFERENCES master.Customer (CustomerID),
    CONSTRAINT FK_CO_Warehouse FOREIGN KEY (FulfillWarehouseID) REFERENCES master.Warehouse (WarehouseID),
    CONSTRAINT CK_CO_Priority CHECK (OrderPriority IN ('Emergency','High','Standard')),
    CONSTRAINT CK_CO_Status CHECK (OrderStatus IN
        ('Open','Allocated','Shipped','Delivered','Backordered','Cancelled')),
    CONSTRAINT CK_CO_Dates CHECK (RequestedDeliveryDate IS NULL OR RequestedDeliveryDate >= OrderDate)
);
GO

/*------------------------------------------------------------------------------
  dist.CustomerOrderLine — grain for FILL RATE & BACKORDERS
  OrderedQty >= ShippedQty; shortfall drives backorder & fill rate.
------------------------------------------------------------------------------*/
IF OBJECT_ID('dist.CustomerOrderLine') IS NULL
CREATE TABLE dist.CustomerOrderLine
(
    CustomerOrderLineID  INT           IDENTITY(1,1) NOT NULL,
    CustomerOrderID      INT           NOT NULL,
    LineNumber           INT           NOT NULL,
    ProductID            INT           NOT NULL,
    OrderedQuantity      DECIMAL(18,3) NOT NULL,
    AllocatedQuantity    DECIMAL(18,3) NOT NULL DEFAULT 0,
    ShippedQuantity      DECIMAL(18,3) NOT NULL DEFAULT 0,
    UnitPrice            DECIMAL(19,4) NULL,
    LineAmount           AS (CAST(OrderedQuantity * ISNULL(UnitPrice,0) AS DECIMAL(19,4))) PERSISTED,
    LineStatus           VARCHAR(20)   NOT NULL DEFAULT 'Open', -- Open/PartiallyShipped/Shipped/Backordered/Cancelled
                                                     -- 20, not 15: 'PartiallyShipped' is 16 characters
    CreatedDateUtc       DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion           ROWVERSION    NOT NULL,
    IsDeleted            BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_CustomerOrderLine PRIMARY KEY CLUSTERED (CustomerOrderLineID),
    CONSTRAINT UQ_COLine UNIQUE (CustomerOrderID, LineNumber),
    CONSTRAINT FK_COLine_Order   FOREIGN KEY (CustomerOrderID) REFERENCES dist.CustomerOrder (CustomerOrderID),
    CONSTRAINT FK_COLine_Product FOREIGN KEY (ProductID)       REFERENCES master.Product (ProductID),
    CONSTRAINT CK_COLine_Qty CHECK (OrderedQuantity > 0 AND ShippedQuantity >= 0),
    CONSTRAINT CK_COLine_Status CHECK (LineStatus IN
        ('Open','PartiallyShipped','Shipped','Backordered','Cancelled'))
);
GO

/*------------------------------------------------------------------------------
  dist.Shipment — physical shipment; promised vs actual = ON-TIME DELIVERY
------------------------------------------------------------------------------*/
IF OBJECT_ID('dist.Shipment') IS NULL
CREATE TABLE dist.Shipment
(
    ShipmentID           INT           IDENTITY(1,1) NOT NULL,
    ShipmentNumber       VARCHAR(25)   NOT NULL,
    CustomerOrderID      INT           NOT NULL,
    WarehouseID          INT           NOT NULL,
    CarrierName          NVARCHAR(100) NULL,
    ShipDate             DATE          NULL,
    PromisedDeliveryDate DATE          NULL,
    ActualDeliveryDate   DATE          NULL,             -- NULL until delivered / missing event -> DQ
    ShipmentStatus       VARCHAR(15)   NOT NULL DEFAULT 'Shipped', -- Shipped/InTransit/Delivered/Failed/Returned
    CreatedDateUtc       DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion           ROWVERSION    NOT NULL,
    IsDeleted            BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_Shipment PRIMARY KEY CLUSTERED (ShipmentID),
    CONSTRAINT UQ_Shipment_Number UNIQUE (ShipmentNumber),
    CONSTRAINT FK_Ship_Order     FOREIGN KEY (CustomerOrderID) REFERENCES dist.CustomerOrder (CustomerOrderID),
    CONSTRAINT FK_Ship_Warehouse FOREIGN KEY (WarehouseID)     REFERENCES master.Warehouse (WarehouseID),
    CONSTRAINT CK_Ship_Status CHECK (ShipmentStatus IN
        ('Shipped','InTransit','Delivered','Failed','Returned'))
);
GO

/*------------------------------------------------------------------------------
  dist.ShipmentLine — quantity of an order line (and batch) on a shipment
------------------------------------------------------------------------------*/
IF OBJECT_ID('dist.ShipmentLine') IS NULL
CREATE TABLE dist.ShipmentLine
(
    ShipmentLineID       INT           IDENTITY(1,1) NOT NULL,
    ShipmentID           INT           NOT NULL,
    CustomerOrderLineID  INT           NOT NULL,
    ProductID            INT           NOT NULL,
    BatchID              INT           NULL,             -- lot shipped (traceability)
    ShippedQuantity      DECIMAL(18,3) NOT NULL DEFAULT 0,
    CreatedDateUtc       DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion           ROWVERSION    NOT NULL,
    IsDeleted            BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_ShipmentLine PRIMARY KEY CLUSTERED (ShipmentLineID),
    CONSTRAINT FK_ShipLine_Shipment FOREIGN KEY (ShipmentID)          REFERENCES dist.Shipment (ShipmentID),
    CONSTRAINT FK_ShipLine_OrderLine FOREIGN KEY (CustomerOrderLineID) REFERENCES dist.CustomerOrderLine (CustomerOrderLineID),
    CONSTRAINT FK_ShipLine_Product  FOREIGN KEY (ProductID)           REFERENCES master.Product (ProductID),
    CONSTRAINT FK_ShipLine_Batch    FOREIGN KEY (BatchID)             REFERENCES inv.Batch (BatchID),
    CONSTRAINT CK_ShipLine_Qty CHECK (ShippedQuantity >= 0)
);
GO

/*------------------------------------------------------------------------------
  dist.DeliveryEvent — tracking events (APPEND ONLY). Some events missing/late (DQ).
  Watermark for incremental = DeliveryEventID.
------------------------------------------------------------------------------*/
IF OBJECT_ID('dist.DeliveryEvent') IS NULL
CREATE TABLE dist.DeliveryEvent
(
    DeliveryEventID      BIGINT        IDENTITY(1,1) NOT NULL,
    ShipmentID           INT           NOT NULL,
    EventType            VARCHAR(20)   NOT NULL,   -- PickedUp/InTransit/OutForDelivery/Delivered/Failed/Returned
    EventTimestampUtc    DATETIME2(3)  NOT NULL,
    EventLocation        NVARCHAR(150) NULL,
    Notes                NVARCHAR(300) NULL,
    CreatedDateUtc       DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    CONSTRAINT PK_DeliveryEvent PRIMARY KEY CLUSTERED (DeliveryEventID),
    CONSTRAINT FK_DelEvent_Shipment FOREIGN KEY (ShipmentID) REFERENCES dist.Shipment (ShipmentID),
    CONSTRAINT CK_DelEvent_Type CHECK (EventType IN
        ('PickedUp','InTransit','OutForDelivery','Delivered','Failed','Returned'))
);
GO

/*------------------------------------------------------------------------------
  Widen LineStatus on a database created before the fix above.
  CK_COLine_Status permits 'PartiallyShipped' (16 chars), which VARCHAR(15)
  silently made unstorable - the constraint allowed a value the column could
  not hold. Guarded so it is a no-op on a correctly-sized column.
------------------------------------------------------------------------------*/
IF EXISTS (SELECT 1 FROM sys.columns
           WHERE object_id = OBJECT_ID('dist.CustomerOrderLine')
             AND name = 'LineStatus' AND max_length < 20)
BEGIN
    ALTER TABLE dist.CustomerOrderLine ALTER COLUMN LineStatus VARCHAR(20) NOT NULL;
    PRINT 'Widened dist.CustomerOrderLine.LineStatus to VARCHAR(20).';
END;
GO

PRINT 'dist schema tables created.';
GO
