/*==============================================================================
  File    : 02_master_data.sql
  Schema  : master  (ERP master data)
  Purpose : Master/reference entities — regions, product hierarchy, manufacturers,
            products, suppliers, supplier pricing, warehouses, locations, customers.
  Grain   : Each table = one master entity (see docs/phase-1/04).
  Audit   : Standard audit columns on all mutable tables to support incremental
            extraction (ModifiedDateUtc / RowVersion) and lineage.
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO

/* SSMS turns these on for you; sqlcmd and many drivers do NOT. A PERSISTED
   computed column and a filtered index both refuse to be created unless
   QUOTED_IDENTIFIER and ANSI_NULLS are ON, so setting them explicitly is what
   makes these scripts run identically from SSMS, sqlcmd, CI, or a pipeline. */
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

/*------------------------------------------------------------------------------
  master.Region — geographic hierarchy (self-referencing for Country>Region>Territory)
------------------------------------------------------------------------------*/
IF OBJECT_ID('master.Region') IS NULL
CREATE TABLE master.Region
(
    RegionID          INT            IDENTITY(1,1) NOT NULL,
    RegionCode        VARCHAR(10)    NOT NULL,          -- natural/business key
    RegionName        NVARCHAR(100)  NOT NULL,
    ParentRegionID    INT            NULL,              -- self ref for hierarchy
    CountryCode       CHAR(2)        NOT NULL DEFAULT 'US',
    RegionType        VARCHAR(20)    NOT NULL DEFAULT 'Region', -- Country/Region/Territory
    IsActive          BIT            NOT NULL DEFAULT 1,
    CreatedDateUtc    DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc   DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion        ROWVERSION     NOT NULL,
    IsDeleted         BIT            NOT NULL DEFAULT 0,
    CONSTRAINT PK_Region PRIMARY KEY CLUSTERED (RegionID),
    CONSTRAINT UQ_Region_Code UNIQUE (RegionCode),
    CONSTRAINT FK_Region_Parent FOREIGN KEY (ParentRegionID) REFERENCES master.Region (RegionID)
);
GO

/*------------------------------------------------------------------------------
  master.ProductCategory / master.ProductSubcategory — product hierarchy
------------------------------------------------------------------------------*/
IF OBJECT_ID('master.ProductCategory') IS NULL
CREATE TABLE master.ProductCategory
(
    CategoryID        INT            IDENTITY(1,1) NOT NULL,
    CategoryCode      VARCHAR(20)    NOT NULL,
    CategoryName      NVARCHAR(100)  NOT NULL,          -- Pharmaceuticals, Vaccines, PPE, ...
    IsColdChain       BIT            NOT NULL DEFAULT 0, -- category typically requires cold chain
    IsActive          BIT            NOT NULL DEFAULT 1,
    CreatedDateUtc    DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc   DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion        ROWVERSION     NOT NULL,
    IsDeleted         BIT            NOT NULL DEFAULT 0,
    CONSTRAINT PK_ProductCategory PRIMARY KEY CLUSTERED (CategoryID),
    CONSTRAINT UQ_ProductCategory_Code UNIQUE (CategoryCode)
);
GO

IF OBJECT_ID('master.ProductSubcategory') IS NULL
CREATE TABLE master.ProductSubcategory
(
    SubcategoryID     INT            IDENTITY(1,1) NOT NULL,
    SubcategoryCode   VARCHAR(20)    NOT NULL,
    SubcategoryName   NVARCHAR(100)  NOT NULL,
    CategoryID        INT            NOT NULL,
    IsActive          BIT            NOT NULL DEFAULT 1,
    CreatedDateUtc    DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc   DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion        ROWVERSION     NOT NULL,
    IsDeleted         BIT            NOT NULL DEFAULT 0,
    CONSTRAINT PK_ProductSubcategory PRIMARY KEY CLUSTERED (SubcategoryID),
    CONSTRAINT UQ_ProductSubcategory_Code UNIQUE (SubcategoryCode),
    CONSTRAINT FK_Subcat_Category FOREIGN KEY (CategoryID) REFERENCES master.ProductCategory (CategoryID)
);
GO

/*------------------------------------------------------------------------------
  master.Manufacturer — who MAKES the product (distinct from who SELLS it)
------------------------------------------------------------------------------*/
IF OBJECT_ID('master.Manufacturer') IS NULL
CREATE TABLE master.Manufacturer
(
    ManufacturerID    INT            IDENTITY(1,1) NOT NULL,
    ManufacturerCode  VARCHAR(20)    NOT NULL,
    ManufacturerName  NVARCHAR(150)  NOT NULL,
    CountryCode       CHAR(2)        NULL,
    IsActive          BIT            NOT NULL DEFAULT 1,
    CreatedDateUtc    DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc   DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion        ROWVERSION     NOT NULL,
    IsDeleted         BIT            NOT NULL DEFAULT 0,
    CONSTRAINT PK_Manufacturer PRIMARY KEY CLUSTERED (ManufacturerID),
    CONSTRAINT UQ_Manufacturer_Code UNIQUE (ManufacturerCode)
);
GO

/*------------------------------------------------------------------------------
  master.Product — the SKU master (healthcare attributes)
  SCD Type 2 candidate in Gold (category, criticality, storage can change).
------------------------------------------------------------------------------*/
IF OBJECT_ID('master.Product') IS NULL
CREATE TABLE master.Product
(
    ProductID           INT           IDENTITY(1,1) NOT NULL,
    SKU                 VARCHAR(30)   NOT NULL,          -- natural key
    ProductName         NVARCHAR(200) NOT NULL,
    SubcategoryID       INT           NULL,              -- NULL allowed -> DQ: uncategorized items exist
    ManufacturerID      INT           NULL,
    UnitOfMeasure       VARCHAR(15)   NOT NULL DEFAULT 'EA',  -- EA, BOX, VIAL, ML, ...
    UnitCost            DECIMAL(19,4) NULL,               -- may be NULL for new items -> DQ
    SellingPrice        DECIMAL(19,4) NULL,
    Criticality         VARCHAR(10)   NOT NULL DEFAULT 'Medium', -- Critical/High/Medium/Low
    TemperatureReq      VARCHAR(20)   NOT NULL DEFAULT 'Ambient',  -- Ambient/Refrigerated/Frozen
    StorageRequirement  VARCHAR(50)   NULL,               -- e.g. 'Keep dry', '2-8C'
    ShelfLifeDays       INT           NULL,               -- used to derive expiry from mfg date
    IsControlled        BIT           NOT NULL DEFAULT 0, -- controlled substance handling
    IsBatchTracked      BIT           NOT NULL DEFAULT 1, -- most healthcare items are lot-tracked
    ReorderLevel        DECIMAL(18,3) NULL,
    SafetyStock         DECIMAL(18,3) NULL,
    MinOrderQuantity    DECIMAL(18,3) NULL,
    StandardLeadTimeDays INT          NULL,
    ProductStatus       VARCHAR(15)   NOT NULL DEFAULT 'Active', -- Active/Inactive/Discontinued
    CreatedDateUtc      DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc     DATETIME2(3)  NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion          ROWVERSION    NOT NULL,
    IsDeleted           BIT           NOT NULL DEFAULT 0,
    CONSTRAINT PK_Product PRIMARY KEY CLUSTERED (ProductID),
    CONSTRAINT UQ_Product_SKU UNIQUE (SKU),
    CONSTRAINT FK_Product_Subcat FOREIGN KEY (SubcategoryID) REFERENCES master.ProductSubcategory (SubcategoryID),
    CONSTRAINT FK_Product_Manufacturer FOREIGN KEY (ManufacturerID) REFERENCES master.Manufacturer (ManufacturerID),
    CONSTRAINT CK_Product_Criticality CHECK (Criticality IN ('Critical','High','Medium','Low')),
    CONSTRAINT CK_Product_TempReq CHECK (TemperatureReq IN ('Ambient','Refrigerated','Frozen')),
    CONSTRAINT CK_Product_Status CHECK (ProductStatus IN ('Active','Inactive','Discontinued'))
);
GO

/*------------------------------------------------------------------------------
  master.Supplier — vendors MSDG buys from. SCD Type 2 candidate (name, region, rating).
------------------------------------------------------------------------------*/
IF OBJECT_ID('master.Supplier') IS NULL
CREATE TABLE master.Supplier
(
    SupplierID         INT            IDENTITY(1,1) NOT NULL,
    SupplierCode       VARCHAR(20)    NOT NULL,
    SupplierName       NVARCHAR(200)  NOT NULL,
    RegionID           INT            NULL,              -- NULL possible -> DQ: missing region
    CountryCode        CHAR(2)        NULL,
    ContactEmail       NVARCHAR(150)  NULL,
    OnTimeTargetPct    DECIMAL(5,2)   NULL DEFAULT 95.00, -- SLA target for scorecards
    QualityRating      DECIMAL(3,1)   NULL,               -- 1.0 - 5.0
    PaymentTermsDays   INT            NULL DEFAULT 30,
    SupplierStatus     VARCHAR(15)    NOT NULL DEFAULT 'Active', -- Active/OnHold/Inactive
    CreatedDateUtc     DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc    DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion         ROWVERSION     NOT NULL,
    IsDeleted          BIT            NOT NULL DEFAULT 0,
    CONSTRAINT PK_Supplier PRIMARY KEY CLUSTERED (SupplierID),
    CONSTRAINT UQ_Supplier_Code UNIQUE (SupplierCode),
    CONSTRAINT FK_Supplier_Region FOREIGN KEY (RegionID) REFERENCES master.Region (RegionID),
    CONSTRAINT CK_Supplier_Status CHECK (SupplierStatus IN ('Active','OnHold','Inactive'))
);
GO

/*------------------------------------------------------------------------------
  master.SupplierProduct — associative: supplier offers a product (price/lead/MOQ).
  Effective-dated to support PRICE CHANGES and supplier switching over time.
------------------------------------------------------------------------------*/
IF OBJECT_ID('master.SupplierProduct') IS NULL
CREATE TABLE master.SupplierProduct
(
    SupplierProductID  INT            IDENTITY(1,1) NOT NULL,
    SupplierID         INT            NOT NULL,
    ProductID          INT            NOT NULL,
    SupplierSKU        VARCHAR(40)    NULL,
    UnitPrice          DECIMAL(19,4)  NULL,
    LeadTimeDays       INT            NULL,
    MinOrderQuantity   DECIMAL(18,3)  NULL,
    IsPreferred        BIT            NOT NULL DEFAULT 0,
    EffectiveFromDate  DATE           NOT NULL DEFAULT CAST(SYSUTCDATETIME() AS DATE),
    EffectiveToDate    DATE           NULL,              -- NULL = current
    CreatedDateUtc     DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc    DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion         ROWVERSION     NOT NULL,
    IsDeleted          BIT            NOT NULL DEFAULT 0,
    CONSTRAINT PK_SupplierProduct PRIMARY KEY CLUSTERED (SupplierProductID),
    CONSTRAINT FK_SP_Supplier FOREIGN KEY (SupplierID) REFERENCES master.Supplier (SupplierID),
    CONSTRAINT FK_SP_Product  FOREIGN KEY (ProductID)  REFERENCES master.Product (ProductID)
);
GO

/*------------------------------------------------------------------------------
  master.Warehouse — distribution centers. SCD candidate (region, cold-chain).
------------------------------------------------------------------------------*/
IF OBJECT_ID('master.Warehouse') IS NULL
CREATE TABLE master.Warehouse
(
    WarehouseID        INT            IDENTITY(1,1) NOT NULL,
    WarehouseCode      VARCHAR(15)    NOT NULL,
    WarehouseName      NVARCHAR(150)  NOT NULL,
    RegionID           INT            NOT NULL,
    WarehouseType      VARCHAR(20)    NOT NULL DEFAULT 'DC',  -- DC / Hub / CrossDock
    IsColdChainEnabled BIT            NOT NULL DEFAULT 0,
    StorageCapacityUnits DECIMAL(18,2) NULL,
    WarehouseStatus    VARCHAR(15)    NOT NULL DEFAULT 'Active',
    CreatedDateUtc     DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc    DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion         ROWVERSION     NOT NULL,
    IsDeleted          BIT            NOT NULL DEFAULT 0,
    CONSTRAINT PK_Warehouse PRIMARY KEY CLUSTERED (WarehouseID),
    CONSTRAINT UQ_Warehouse_Code UNIQUE (WarehouseCode),
    CONSTRAINT FK_Warehouse_Region FOREIGN KEY (RegionID) REFERENCES master.Region (RegionID)
);
GO

/*------------------------------------------------------------------------------
  master.WarehouseLocation — bin/zone/aisle within a warehouse
------------------------------------------------------------------------------*/
IF OBJECT_ID('master.WarehouseLocation') IS NULL
CREATE TABLE master.WarehouseLocation
(
    LocationID         INT            IDENTITY(1,1) NOT NULL,
    WarehouseID        INT            NOT NULL,
    LocationCode       VARCHAR(30)    NOT NULL,          -- e.g. Z1-A05-B12
    Zone               VARCHAR(20)    NULL,
    Aisle              VARCHAR(20)    NULL,
    Bin                VARCHAR(20)    NULL,
    StorageType        VARCHAR(20)    NULL DEFAULT 'Ambient', -- Ambient/Refrigerated/Frozen
    IsActive           BIT            NOT NULL DEFAULT 1,
    CreatedDateUtc     DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc    DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion         ROWVERSION     NOT NULL,
    IsDeleted          BIT            NOT NULL DEFAULT 0,
    CONSTRAINT PK_WarehouseLocation PRIMARY KEY CLUSTERED (LocationID),
    CONSTRAINT UQ_WhLocation UNIQUE (WarehouseID, LocationCode),
    CONSTRAINT FK_WhLocation_Warehouse FOREIGN KEY (WarehouseID) REFERENCES master.Warehouse (WarehouseID)
);
GO

/*------------------------------------------------------------------------------
  master.Customer — healthcare facilities (ship-to). SCD candidate.
------------------------------------------------------------------------------*/
IF OBJECT_ID('master.Customer') IS NULL
CREATE TABLE master.Customer
(
    CustomerID         INT            IDENTITY(1,1) NOT NULL,
    CustomerCode       VARCHAR(20)    NOT NULL,
    FacilityName       NVARCHAR(200)  NOT NULL,
    FacilityType       VARCHAR(30)    NOT NULL DEFAULT 'Hospital', -- Hospital/Clinic/Pharmacy/Lab/LTC/Government
    RegionID           INT            NULL,              -- NULL possible -> DQ
    City               NVARCHAR(100)  NULL,
    CreditTermsDays    INT            NULL DEFAULT 30,
    CustomerStatus     VARCHAR(15)    NOT NULL DEFAULT 'Active',
    CreatedDateUtc     DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    ModifiedDateUtc    DATETIME2(3)   NOT NULL DEFAULT SYSUTCDATETIME(),
    RowVersion         ROWVERSION     NOT NULL,
    IsDeleted          BIT            NOT NULL DEFAULT 0,
    CONSTRAINT PK_Customer PRIMARY KEY CLUSTERED (CustomerID),
    CONSTRAINT UQ_Customer_Code UNIQUE (CustomerCode),
    CONSTRAINT FK_Customer_Region FOREIGN KEY (RegionID) REFERENCES master.Region (RegionID),
    CONSTRAINT CK_Customer_FacilityType CHECK
        (FacilityType IN ('Hospital','Clinic','Pharmacy','Lab','LTC','Government','Other'))
);
GO

PRINT 'master schema tables created.';
GO
