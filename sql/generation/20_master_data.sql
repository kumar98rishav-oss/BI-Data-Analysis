/*==============================================================================
  Phase   : 2 — Generate SQL Server database & data
  File    : 20_master_data.sql
  Purpose : Seed the master/reference entities in the `master` schema.
  Depends : 10_generation_framework.sql

  DESIGN NOTES
    * Reference data that a human would recognise (regions, categories,
      subcategories, warehouse cities) is written as explicit VALUES lists.
      Generated gibberish in a dimension makes every downstream Power BI page
      look fake, and these tables are small enough that hand-authoring them
      costs nothing.
    * High-cardinality entities (products, suppliers, customers) are generated
      set-based from the tally table, with attributes CORRELATED rather than
      independent: a vaccine subcategory gets a cold-chain temperature
      requirement and a short shelf life, not a random draw. Uncorrelated
      attributes are the tell-tale sign of fake data.
    * This script is CLEAN. Data-quality defects are injected later, by
      70_inject_dq.sql, so that the defect rate is a controlled, auditable
      step rather than something smeared through generation.
    * Every step is idempotent: re-running skips tables that already have rows.
==============================================================================*/
USE HC_SupplyChain_OLTP;
GO
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
SET NOCOUNT ON;
GO

/*------------------------------------------------------------------------------
  Precondition: the tally table must be populated. Without it every generator
  below quietly produces zero rows and still reports success.
------------------------------------------------------------------------------*/
IF NOT EXISTS (SELECT 1 FROM gen.Numbers)
BEGIN
    RAISERROR('gen.Numbers is empty - run 10_generation_framework.sql first. Continuing would generate zero rows.', 16, 1);
    RETURN;
END;

DECLARE @Seed BIGINT = CAST(gen.fn_Num('Seed') AS BIGINT) * 1000;
PRINT 'Master data generation starting...';

/*==============================================================================
  1. master.Region — 1 country > 5 regions > 24 territories = 30 rows
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM master.Region)
BEGIN
    INSERT master.Region (RegionCode, RegionName, ParentRegionID, CountryCode, RegionType)
    VALUES ('USA', N'United States', NULL, 'US', 'Country');

    INSERT master.Region (RegionCode, RegionName, ParentRegionID, CountryCode, RegionType)
    SELECT v.code, v.name, p.RegionID, 'US', 'Region'
    FROM (VALUES ('NE', N'Northeast'), ('SE', N'Southeast'), ('MW', N'Midwest'),
                 ('SW', N'Southwest'), ('WE', N'West')) AS v(code, name)
    CROSS JOIN (SELECT RegionID FROM master.Region WHERE RegionCode = 'USA') AS p
    ORDER BY v.code
    OPTION (MAXDOP 1);

    INSERT master.Region (RegionCode, RegionName, ParentRegionID, CountryCode, RegionType)
    SELECT v.code, v.name, p.RegionID, 'US', 'Territory'
    FROM (VALUES
        ('NE-BOS', N'Boston Metro',      'NE'), ('NE-NYC', N'New York Metro',    'NE'),
        ('NE-PHL', N'Philadelphia',      'NE'), ('NE-PIT', N'Pittsburgh',        'NE'),
        ('NE-BUF', N'Upstate New York',  'NE'),
        ('SE-ATL', N'Atlanta Metro',     'SE'), ('SE-MIA', N'South Florida',     'SE'),
        ('SE-CLT', N'Carolinas',         'SE'), ('SE-NSH', N'Tennessee Valley',  'SE'),
        ('SE-BHM', N'Gulf Coast',        'SE'),
        ('MW-CHI', N'Chicago Metro',     'MW'), ('MW-DET', N'Michigan',          'MW'),
        ('MW-MSP', N'Upper Midwest',     'MW'), ('MW-STL', N'Missouri Valley',   'MW'),
        ('MW-CLE', N'Ohio Valley',       'MW'),
        ('SW-DFW', N'Dallas-Fort Worth', 'SW'), ('SW-HOU', N'Houston Metro',     'SW'),
        ('SW-PHX', N'Arizona',           'SW'), ('SW-DEN', N'Colorado Front Range','SW'),
        ('SW-ABQ', N'New Mexico',        'SW'),
        ('WE-LAX', N'Southern California','WE'), ('WE-SFO', N'Bay Area',         'WE'),
        ('WE-SEA', N'Pacific Northwest', 'WE'), ('WE-LAS', N'Nevada',            'WE')
    ) AS v(code, name, parent)
    JOIN master.Region p ON p.RegionCode = v.parent
    ORDER BY v.code
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Seed regions', 'master.Region', @@ROWCOUNT;
END;

/*==============================================================================
  2. master.ProductCategory / ProductSubcategory — healthcare taxonomy
     IsColdChain drives product temperature requirements downstream.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM master.ProductCategory)
BEGIN
    INSERT master.ProductCategory (CategoryCode, CategoryName, IsColdChain)
    VALUES ('PHARM', N'Pharmaceuticals',        0),
           ('VACC',  N'Vaccines',               1),
           ('BIOL',  N'Biologics',              1),
           ('PPE',   N'Personal Protective Equipment', 0),
           ('SURG',  N'Surgical Supplies',      0),
           ('DIAG',  N'Diagnostics & Reagents', 1),
           ('DEVIC', N'Medical Devices',        0),
           ('IVSOL', N'IV & Infusion Solutions',0),
           ('WOUND', N'Wound Care',             0),
           ('LAB',   N'Laboratory Consumables', 0);
    EXEC gen.usp_LogStep 'Seed categories', 'master.ProductCategory', @@ROWCOUNT;
END;

IF NOT EXISTS (SELECT 1 FROM master.ProductSubcategory)
BEGIN
    INSERT master.ProductSubcategory (SubcategoryCode, SubcategoryName, CategoryID)
    SELECT v.code, v.name, c.CategoryID
    FROM (VALUES
        ('PH-ANALG', N'Analgesics',            'PHARM'), ('PH-ANTIB', N'Antibiotics',          'PHARM'),
        ('PH-CARDI', N'Cardiovascular',        'PHARM'), ('PH-ONCOL', N'Oncology',             'PHARM'),
        ('PH-ANEST', N'Anaesthetics',          'PHARM'), ('PH-PSYCH', N'Psychotherapeutics',   'PHARM'),
        ('PH-RESPI', N'Respiratory',           'PHARM'), ('PH-ENDOC', N'Endocrine & Diabetes', 'PHARM'),
        ('VA-INFLU', N'Influenza Vaccines',    'VACC'),  ('VA-PAEDI', N'Paediatric Vaccines',  'VACC'),
        ('VA-TRAVL', N'Travel Vaccines',       'VACC'),  ('VA-COVID', N'COVID-19 Vaccines',    'VACC'),
        ('BI-INSUL', N'Insulins',              'BIOL'),  ('BI-MONOC', N'Monoclonal Antibodies','BIOL'),
        ('BI-BLOOD', N'Blood Products',        'BIOL'),  ('BI-CELLT', N'Cell Therapies',       'BIOL'),
        ('PP-GLOVE', N'Examination Gloves',    'PPE'),   ('PP-MASKS', N'Masks & Respirators',  'PPE'),
        ('PP-GOWNS', N'Isolation Gowns',       'PPE'),   ('PP-EYEPR', N'Eye Protection',       'PPE'),
        ('PP-FOOTW', N'Protective Footwear',   'PPE'),
        ('SU-SUTUR', N'Sutures & Staplers',    'SURG'),  ('SU-DRAPE', N'Surgical Drapes',      'SURG'),
        ('SU-INSTR', N'Surgical Instruments',  'SURG'),  ('SU-IMPLT', N'Implants',             'SURG'),
        ('SU-ELECT', N'Electrosurgical',       'SURG'),
        ('DI-RAPID', N'Rapid Test Kits',       'DIAG'),  ('DI-REAGN', N'Analyser Reagents',    'DIAG'),
        ('DI-MOLEC', N'Molecular Assays',      'DIAG'),  ('DI-BLOODG',N'Blood Gas Cartridges', 'DIAG'),
        ('DE-INFUS', N'Infusion Pumps',        'DEVIC'), ('DE-MONIT', N'Patient Monitors',     'DEVIC'),
        ('DE-VENTL', N'Ventilators',           'DEVIC'), ('DE-CATHE', N'Catheters',            'DEVIC'),
        ('DE-ENDOS', N'Endoscopy',             'DEVIC'), ('DE-MOBIL', N'Mobility Aids',        'DEVIC'),
        ('IV-CRYST', N'Crystalloid Solutions', 'IVSOL'), ('IV-COLLD', N'Colloid Solutions',    'IVSOL'),
        ('IV-ADMIN', N'Administration Sets',   'IVSOL'), ('IV-IRRIG', N'Irrigation Fluids',    'IVSOL'),
        ('WO-DRESS', N'Advanced Dressings',    'WOUND'), ('WO-BANDG', N'Bandages & Tapes',     'WOUND'),
        ('WO-NPWT',  N'Negative Pressure Therapy','WOUND'), ('WO-ANTIS',N'Antiseptics',        'WOUND'),
        ('LA-SPECI', N'Specimen Collection',   'LAB'),   ('LA-PIPET', N'Pipettes & Tips',      'LAB'),
        ('LA-CULTR', N'Culture Media',         'LAB'),   ('LA-SLIDE', N'Slides & Coverslips',  'LAB'),
        ('LA-SAFET', N'Lab Safety',            'LAB'),   ('LA-STORE', N'Sample Storage',       'LAB')
    ) AS v(code, name, cat)
    JOIN master.ProductCategory c ON c.CategoryCode = v.cat
    ORDER BY v.code
    OPTION (MAXDOP 1);
    EXEC gen.usp_LogStep 'Seed subcategories', 'master.ProductSubcategory', @@ROWCOUNT;
END;

/*==============================================================================
  3. master.Manufacturer — generated from a name vocabulary so the values look
     like companies rather than 'Manufacturer 47'.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM master.Manufacturer)
BEGIN
    DECLARE @MfrCount INT = CAST(gen.fn_Num('ManufacturerCount') AS INT);

    ;WITH stem(i, w) AS (SELECT * FROM (VALUES
        (0,N'Meridian'),(1,N'Caldwell'),(2,N'Northstar'),(3,N'Vantage'),(4,N'Helix'),
        (5,N'Corvus'),(6,N'Ardent'),(7,N'Lumen'),(8,N'Prescott'),(9,N'Brightwell'),
        (10,N'Ashcroft'),(11,N'Tessera'),(12,N'Kestrel'),(13,N'Solace'),(14,N'Windermere'),
        (15,N'Ravenna'),(16,N'Thornbury'),(17,N'Quillon'),(18,N'Marisol'),(19,N'Everton')
        ) AS v(i,w)),
    tail(j, w) AS (SELECT * FROM (VALUES
        (0,N'Pharmaceuticals'),(1,N'Biotech'),(2,N'Medical'),(3,N'Life Sciences'),
        (4,N'Healthcare'),(5,N'Labs'),(6,N'Therapeutics'),(7,N'Diagnostics'),
        (8,N'MedTech'),(9,N'Surgical')) AS v(j,w)),
    ctry(k, c) AS (SELECT * FROM (VALUES
        (0,'US'),(1,'US'),(2,'US'),(3,'DE'),(4,'CH'),(5,'IE'),(6,'IN'),(7,'JP'),(8,'GB'),(9,'FR')) AS v(k,c))
    INSERT master.Manufacturer (ManufacturerCode, ManufacturerName, CountryCode)
    SELECT
        CONCAT('MFR-', RIGHT('0000' + CAST(n.N AS VARCHAR(5)), 4)),
        CONCAT(s.w, N' ', t.w),
        ctry.c
    FROM gen.Numbers n
    CROSS APPLY gen.Rand(n.N, @Seed + 201) r1
    CROSS APPLY gen.Rand(n.N, @Seed + 202) r2
    CROSS APPLY gen.Rand(n.N, @Seed + 203) r3
    JOIN stem s ON s.i = (r1.R / 1000) % 20
    JOIN tail t ON t.j = ((r2.R / 1000) + n.N) % 10          -- +N guarantees uniqueness spread
    JOIN ctry   ON ctry.k = (r3.R / 1000) % 10
    WHERE n.N <= @MfrCount
    ORDER BY n.N
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate manufacturers', 'master.Manufacturer', @@ROWCOUNT;
END;

/*==============================================================================
  4. master.Product — the SKU master.
     Attributes are DERIVED from the subcategory's category, not drawn
     independently:
       cold-chain category -> Refrigerated/Frozen + short shelf life
       vaccines/biologics  -> higher criticality skew
       unit of measure     -> plausible for the category (VIAL, BOX, EA...)
       SellingPrice        -> UnitCost * margin, so gross margin is sane
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM master.Product)
BEGIN
    DECLARE @ProductCount INT = CAST(gen.fn_Num('ProductCount') AS INT);
    DECLARE @SubCount     INT = (SELECT COUNT(*) FROM master.ProductSubcategory);
    DECLARE @MfrTotal     INT = (SELECT COUNT(*) FROM master.Manufacturer);

    ;WITH form(i, w) AS (SELECT * FROM (VALUES
        (0,N'Injection'),(1,N'Tablet'),(2,N'Solution'),(3,N'Kit'),(4,N'Suspension'),
        (5,N'Cartridge'),(6,N'Pack'),(7,N'Set'),(8,N'Ampoule'),(9,N'Sterile Pack')) AS v(i,w)),
    strength(i, w) AS (SELECT * FROM (VALUES
        (0,N'5 mg'),(1,N'10 mg'),(2,N'25 mg'),(3,N'50 mg'),(4,N'100 mg'),
        (5,N'250 mg'),(6,N'500 mg'),(7,N'1 g'),(8,N'2 mL'),(9,N'10 mL')) AS v(i,w)),
    src AS (
        SELECT
            n.N,
            sub.SubcategoryID,
            sub.SubcategoryName,
            cat.CategoryCode,
            cat.IsColdChain,
            (r2.R / 1000) % 100 AS pCrit,
            (r3.R / 1000) % 100 AS pTemp,
            (r4.R / 1000) % 100 AS pStatus,
            (r5.R / 1000) % 10  AS iForm,
            (r6.R / 1000) % 10  AS iStrength,
            (r7.R / 1000) % 100 AS pCost,
            (r8.R / 1000) % 100 AS pShelf,
            (r9.R / 1000) % 100 AS pLead,
            CASE WHEN @MfrTotal = 0 THEN NULL
                 ELSE ((r10.R / 1000) % @MfrTotal) + 1 END AS MfrOrdinal
        FROM gen.Numbers n
        CROSS APPLY gen.Rand(n.N, @Seed + 301) r1
        CROSS APPLY gen.Rand(n.N, @Seed + 302) r2
        CROSS APPLY gen.Rand(n.N, @Seed + 303) r3
        CROSS APPLY gen.Rand(n.N, @Seed + 304) r4
        CROSS APPLY gen.Rand(n.N, @Seed + 305) r5
        CROSS APPLY gen.Rand(n.N, @Seed + 306) r6
        CROSS APPLY gen.Rand(n.N, @Seed + 307) r7
        CROSS APPLY gen.Rand(n.N, @Seed + 308) r8
        CROSS APPLY gen.Rand(n.N, @Seed + 309) r9
        CROSS APPLY gen.Rand(n.N, @Seed + 310) r10
        JOIN (SELECT SubcategoryID, SubcategoryName, CategoryID,
                     ROW_NUMBER() OVER (ORDER BY SubcategoryID) AS rn
              FROM master.ProductSubcategory) sub
             ON sub.rn = ((r1.R / 1000) % @SubCount) + 1
        JOIN master.ProductCategory cat ON cat.CategoryID = sub.CategoryID
        WHERE n.N <= @ProductCount
    ),
    mfr AS (SELECT ManufacturerID, ROW_NUMBER() OVER (ORDER BY ManufacturerID) AS rn
            FROM master.Manufacturer)
    INSERT master.Product
        (SKU, ProductName, SubcategoryID, ManufacturerID, UnitOfMeasure, UnitCost,
         SellingPrice, Criticality, TemperatureReq, StorageRequirement, ShelfLifeDays,
         IsControlled, IsBatchTracked, ReorderLevel, SafetyStock, MinOrderQuantity,
         StandardLeadTimeDays, ProductStatus)
    SELECT
        CONCAT('SKU-', RIGHT('000000' + CAST(s.N AS VARCHAR(7)), 6)),
        CONCAT(s.SubcategoryName, N' ', f.w, N' ', st.w),
        s.SubcategoryID,
        m.ManufacturerID,
        /* unit of measure follows the category */
        CASE s.CategoryCode
            WHEN 'VACC'  THEN 'VIAL' WHEN 'BIOL'  THEN 'VIAL'
            WHEN 'PPE'   THEN 'BOX'  WHEN 'LAB'   THEN 'BOX'
            WHEN 'IVSOL' THEN 'ML'   WHEN 'DIAG'  THEN 'KIT'
            ELSE 'EA' END,
        /* cost: cold-chain and devices are expensive, PPE and lab are cheap */
        CAST(CASE
            WHEN s.CategoryCode IN ('BIOL','DEVIC') THEN 180.0 + s.pCost * 34.0
            WHEN s.CategoryCode IN ('VACC','DIAG')  THEN  24.0 + s.pCost *  6.5
            WHEN s.CategoryCode IN ('PPE','LAB')    THEN   1.2 + s.pCost *  0.55
            ELSE                                          6.0 + s.pCost *  2.4
        END AS DECIMAL(19,4)),
        /* selling price = cost * margin (22%-58%), so gross margin is realistic */
        CAST(CASE
            WHEN s.CategoryCode IN ('BIOL','DEVIC') THEN 180.0 + s.pCost * 34.0
            WHEN s.CategoryCode IN ('VACC','DIAG')  THEN  24.0 + s.pCost *  6.5
            WHEN s.CategoryCode IN ('PPE','LAB')    THEN   1.2 + s.pCost *  0.55
            ELSE                                          6.0 + s.pCost *  2.4
        END * (1.22 + (s.pCost % 37) * 0.0097) AS DECIMAL(19,4)),
        /* criticality: life-sustaining categories skew Critical/High */
        CASE
            WHEN s.CategoryCode IN ('VACC','BIOL','IVSOL')
                 THEN CASE WHEN s.pCrit < 30 THEN 'Critical' WHEN s.pCrit < 65 THEN 'High'
                           WHEN s.pCrit < 90 THEN 'Medium'   ELSE 'Low' END
            WHEN s.CategoryCode IN ('PHARM','SURG','DEVIC')
                 THEN CASE WHEN s.pCrit < 12 THEN 'Critical' WHEN s.pCrit < 40 THEN 'High'
                           WHEN s.pCrit < 82 THEN 'Medium'   ELSE 'Low' END
            ELSE      CASE WHEN s.pCrit <  4 THEN 'Critical' WHEN s.pCrit < 20 THEN 'High'
                           WHEN s.pCrit < 70 THEN 'Medium'   ELSE 'Low' END
        END,
        /* temperature follows the category's cold-chain flag */
        CASE WHEN s.IsColdChain = 1
             THEN CASE WHEN s.pTemp < 18 THEN 'Frozen' ELSE 'Refrigerated' END
             ELSE 'Ambient' END,
        CASE WHEN s.IsColdChain = 1
             THEN CASE WHEN s.pTemp < 18 THEN N'-20C freezer' ELSE N'2-8C refrigerated' END
             ELSE N'Ambient, keep dry' END,
        /* shelf life: cold-chain biologics expire fast, devices barely at all */
        CASE
            WHEN s.CategoryCode IN ('VACC','BIOL') THEN 180 + (s.pShelf % 20) * 9
            WHEN s.CategoryCode = 'DIAG'           THEN 270 + (s.pShelf % 20) * 12
            WHEN s.CategoryCode IN ('DEVIC','SURG')THEN 1095 + (s.pShelf % 20) * 55
            ELSE                                        540 + (s.pShelf % 30) * 24
        END,
        /* controlled substances concentrate in analgesics/anaesthetics/psych */
        CASE WHEN s.SubcategoryName IN (N'Analgesics', N'Anaesthetics', N'Psychotherapeutics')
                  AND s.pCrit < 55 THEN 1 ELSE 0 END,
        /* devices are serialised, not lot-tracked; everything else is lot-tracked */
        CASE WHEN s.CategoryCode = 'DEVIC' AND s.pTemp < 40 THEN 0 ELSE 1 END,
        CAST(40 + (s.pCost % 25) * 18 AS DECIMAL(18,3)),      -- ReorderLevel
        CAST(20 + (s.pCost % 25) *  9 AS DECIMAL(18,3)),      -- SafetyStock
        CAST(CASE WHEN s.CategoryCode IN ('PPE','LAB') THEN 50 ELSE 10 END AS DECIMAL(18,3)),
        CASE WHEN s.pLead < 55 THEN 7 + (s.pLead % 8)
             WHEN s.pLead < 85 THEN 21 + (s.pLead % 15)
             ELSE 45 + (s.pLead % 30) END,                    -- StandardLeadTimeDays
        /* a realistic master has a tail of inactive and discontinued SKUs */
        CASE WHEN s.pStatus < 88 THEN 'Active'
             WHEN s.pStatus < 96 THEN 'Inactive' ELSE 'Discontinued' END
    FROM src s
    JOIN form f      ON f.i  = s.iForm
    JOIN strength st ON st.i = s.iStrength
    LEFT JOIN mfr m  ON m.rn = s.MfrOrdinal
    ORDER BY s.N
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate products', 'master.Product', @@ROWCOUNT;
END;

/*==============================================================================
  5. master.Supplier
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM master.Supplier)
BEGIN
    DECLARE @SupplierCount INT = CAST(gen.fn_Num('SupplierCount') AS INT);
    DECLARE @TerrCount     INT = (SELECT COUNT(*) FROM master.Region WHERE RegionType = 'Territory');

    ;WITH stem(i, w) AS (SELECT * FROM (VALUES
        (0,N'Atlas'),(1,N'Sterling'),(2,N'Pinnacle'),(3,N'Cobalt'),(4,N'Harbour'),
        (5,N'Redwood'),(6,N'Sentinel'),(7,N'Juniper'),(8,N'Granite'),(9,N'Beacon'),
        (10,N'Clearview'),(11,N'Fairmont'),(12,N'Halcyon'),(13,N'Ironwood'),(14,N'Larkspur'),
        (15,N'Nimbus'),(16,N'Orchard'),(17,N'Peregrine'),(18,N'Sable'),(19,N'Wexford')) AS v(i,w)),
    tail(j, w) AS (SELECT * FROM (VALUES
        (0,N'Medical Supply'),(1,N'Distribution'),(2,N'Health Partners'),(3,N'Wholesale'),
        (4,N'Logistics'),(5,N'Sciences'),(6,N'Trading'),(7,N'Group'),
        (8,N'Supply Chain'),(9,N'Industries')) AS v(j,w)),
    terr AS (SELECT RegionID, ROW_NUMBER() OVER (ORDER BY RegionID) AS rn
             FROM master.Region WHERE RegionType = 'Territory')
    INSERT master.Supplier
        (SupplierCode, SupplierName, RegionID, CountryCode, ContactEmail,
         OnTimeTargetPct, QualityRating, PaymentTermsDays, SupplierStatus)
    SELECT
        CONCAT('SUP-', RIGHT('00000' + CAST(n.N AS VARCHAR(6)), 5)),
        CONCAT(s.w, N' ', t.w),
        terr.RegionID,
        'US',
        LOWER(CONCAT('orders@', REPLACE(s.w, N' ', N''), CAST(n.N AS VARCHAR(6)), '.example.com')),
        /* SLA targets cluster at the round numbers a contract would actually use */
        CAST(CASE WHEN (r4.R / 1000) % 100 < 55 THEN 95.00
                  WHEN (r4.R / 1000) % 100 < 80 THEN 98.00
                  WHEN (r4.R / 1000) % 100 < 93 THEN 90.00
                  ELSE 99.00 END AS DECIMAL(5,2)),
        CAST(2.5 + ((r5.R / 1000) % 26) * 0.1 AS DECIMAL(3,1)),   -- 2.5 - 5.0
        CASE WHEN (r6.R / 1000) % 100 < 60 THEN 30
             WHEN (r6.R / 1000) % 100 < 85 THEN 45
             WHEN (r6.R / 1000) % 100 < 96 THEN 60 ELSE 15 END,
        CASE WHEN (r7.R / 1000) % 100 < 90 THEN 'Active'
             WHEN (r7.R / 1000) % 100 < 97 THEN 'OnHold' ELSE 'Inactive' END
    FROM gen.Numbers n
    CROSS APPLY gen.Rand(n.N, @Seed + 401) r1
    CROSS APPLY gen.Rand(n.N, @Seed + 402) r2
    CROSS APPLY gen.Rand(n.N, @Seed + 403) r3
    CROSS APPLY gen.Rand(n.N, @Seed + 404) r4
    CROSS APPLY gen.Rand(n.N, @Seed + 405) r5
    CROSS APPLY gen.Rand(n.N, @Seed + 406) r6
    CROSS APPLY gen.Rand(n.N, @Seed + 407) r7
    JOIN stem s ON s.i = (r1.R / 1000) % 20
    JOIN tail t ON t.j = ((r2.R / 1000) + n.N) % 10
    JOIN terr   ON terr.rn = ((r3.R / 1000) % @TerrCount) + 1
    WHERE n.N <= @SupplierCount
    ORDER BY n.N
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate suppliers', 'master.Supplier', @@ROWCOUNT;
END;

/*==============================================================================
  6. master.SupplierProduct — multi-sourcing with price history.
     Fan-out = SuppliersPerProduct. Exactly one row per product is IsPreferred.
     Effective-dated: the first source also gets a superseded historical price
     row, which is DQ scenario M5 (a legitimate renegotiation, not an error).
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM master.SupplierProduct)
BEGIN
    DECLARE @Fanout    INT  = CAST(gen.fn_Num('SuppliersPerProduct') AS INT);
    DECLARE @SupTotal  INT  = (SELECT COUNT(*) FROM master.Supplier);
    DECLARE @Start     DATE = CAST(gen.fn_Txt('StartDate') AS DATE);

    ;WITH prod AS (
        SELECT ProductID, UnitCost, StandardLeadTimeDays, MinOrderQuantity,
               ROW_NUMBER() OVER (ORDER BY ProductID) AS prn
        FROM master.Product
    ),
    sup AS (SELECT SupplierID, ROW_NUMBER() OVER (ORDER BY SupplierID) AS srn FROM master.Supplier),
    pair AS (
        SELECT p.ProductID, p.UnitCost, p.StandardLeadTimeDays, p.MinOrderQuantity,
               k.N AS SlotNo,
               /* spread sources across suppliers; the offset by slot stops every
                  product from picking the same supplier set */
               ((( (r.R / 1000) + (k.N - 1) * 977 ) % @SupTotal) + 1) AS srn,
               (r2.R / 1000) % 100 AS pPrice,
               (r3.R / 1000) % 100 AS pLead
        FROM prod p
        JOIN gen.Numbers k ON k.N <= @Fanout
        CROSS APPLY gen.Rand(p.prn * 31 + k.N, @Seed + 501) r
        CROSS APPLY gen.Rand(p.prn * 31 + k.N, @Seed + 502) r2
        CROSS APPLY gen.Rand(p.prn * 31 + k.N, @Seed + 503) r3
    )
    INSERT master.SupplierProduct
        (SupplierID, ProductID, SupplierSKU, UnitPrice, LeadTimeDays,
         MinOrderQuantity, IsPreferred, EffectiveFromDate, EffectiveToDate)
    SELECT
        s.SupplierID,
        pair.ProductID,
        CONCAT('V', RIGHT('00000' + CAST(s.SupplierID AS VARCHAR(6)), 5),
               '-', RIGHT('000000' + CAST(pair.ProductID AS VARCHAR(7)), 6)),
        /* each supplier quotes within +/-18% of the standard cost */
        CAST(ISNULL(pair.UnitCost, 10.0) * (0.82 + pair.pPrice * 0.0036) AS DECIMAL(19,4)),
        CASE WHEN pair.pLead < 70 THEN ISNULL(pair.StandardLeadTimeDays, 14)
             ELSE ISNULL(pair.StandardLeadTimeDays, 14) + 3 + (pair.pLead % 12) END,
        pair.MinOrderQuantity,
        CASE WHEN pair.SlotNo = 1 THEN 1 ELSE 0 END,
        @Start,
        NULL
    FROM pair
    JOIN sup s ON s.srn = pair.srn
    ORDER BY pair.ProductID, pair.SlotNo
    OPTION (MAXDOP 1);

    DECLARE @spRows INT = @@ROWCOUNT;

    /* M5 - price history: supersede ~25% of preferred rows with a renegotiation.
       The OLD row is closed off; the NEW row carries the new price. */
    ;WITH pick AS (
        SELECT sp.SupplierProductID, sp.SupplierID, sp.ProductID, sp.SupplierSKU,
               sp.UnitPrice, sp.LeadTimeDays, sp.MinOrderQuantity,
               /* ordered by the BUSINESS key, not SupplierProductID: identity
                  values are assigned in physical insert order, so keying the
                  draw off them would pick a different set of rows each run */
               ROW_NUMBER() OVER (ORDER BY sp.SupplierID, sp.ProductID) AS rn
        FROM master.SupplierProduct sp
        WHERE sp.IsPreferred = 1
    ),
    chosen AS (
        SELECT pick.*, (r.R / 1000) % 100 AS pDraw, (r2.R / 1000) % 100 AS pMove
        FROM pick
        CROSS APPLY gen.Rand(pick.rn, @Seed + 504) r
        CROSS APPLY gen.Rand(pick.rn, @Seed + 505) r2
        WHERE (r.R / 1000) % 100 < 25
    )
    INSERT master.SupplierProduct
        (SupplierID, ProductID, SupplierSKU, UnitPrice, LeadTimeDays,
         MinOrderQuantity, IsPreferred, EffectiveFromDate, EffectiveToDate)
    SELECT SupplierID, ProductID, SupplierSKU,
           CAST(UnitPrice * (0.94 + pMove * 0.0028) AS DECIMAL(19,4)),  -- -6% .. +22%
           LeadTimeDays, MinOrderQuantity, 1,
           DATEADD(DAY, 200 + (pDraw * 4), @Start),
           NULL
    FROM chosen
    ORDER BY SupplierID, ProductID
    OPTION (MAXDOP 1);

    /* close the superseded rows */
    UPDATE old
    SET old.EffectiveToDate = DATEADD(DAY, -1, nw.EffectiveFromDate),
        old.IsPreferred     = 0,
        old.ModifiedDateUtc = SYSUTCDATETIME()
    FROM master.SupplierProduct old
    JOIN master.SupplierProduct nw
      ON  nw.ProductID  = old.ProductID
      AND nw.SupplierID = old.SupplierID
      AND nw.SupplierProductID > old.SupplierProductID
    WHERE old.EffectiveToDate IS NULL;

    EXEC gen.usp_LogStep 'Generate supplier-product sourcing (incl. price history)',
                         'master.SupplierProduct', @spRows;
END;

/*==============================================================================
  7. master.Warehouse + master.WarehouseLocation
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM master.Warehouse)
BEGIN
    DECLARE @WhCount INT = CAST(gen.fn_Num('WarehouseCount') AS INT);

    ;WITH city(i, name, terr) AS (SELECT * FROM (VALUES
        ( 1,N'Boston',      'NE-BOS'), ( 2,N'Newark',      'NE-NYC'), ( 3,N'Philadelphia','NE-PHL'),
        ( 4,N'Pittsburgh',  'NE-PIT'), ( 5,N'Albany',      'NE-BUF'), ( 6,N'Atlanta',     'SE-ATL'),
        ( 7,N'Orlando',     'SE-MIA'), ( 8,N'Charlotte',   'SE-CLT'), ( 9,N'Nashville',   'SE-NSH'),
        (10,N'Birmingham',  'SE-BHM'), (11,N'Chicago',     'MW-CHI'), (12,N'Detroit',     'MW-DET'),
        (13,N'Minneapolis', 'MW-MSP'), (14,N'St. Louis',   'MW-STL'), (15,N'Columbus',    'MW-CLE'),
        (16,N'Dallas',      'SW-DFW'), (17,N'Houston',     'SW-HOU'), (18,N'Phoenix',     'SW-PHX'),
        (19,N'Denver',      'SW-DEN'), (20,N'Albuquerque', 'SW-ABQ'), (21,N'Los Angeles', 'WE-LAX'),
        (22,N'Oakland',     'WE-SFO'), (23,N'Seattle',     'WE-SEA'), (24,N'Las Vegas',   'WE-LAS'),
        (25,N'Worcester',   'NE-BOS'), (26,N'Brooklyn',    'NE-NYC'), (27,N'Allentown',   'NE-PHL'),
        (28,N'Savannah',    'SE-ATL'), (29,N'Tampa',       'SE-MIA'), (30,N'Raleigh',     'SE-CLT'),
        (31,N'Memphis',     'SE-NSH'), (32,N'Joliet',      'MW-CHI'), (33,N'Grand Rapids','MW-DET'),
        (34,N'Des Moines',  'MW-MSP'), (35,N'Kansas City', 'MW-STL'), (36,N'Cincinnati',  'MW-CLE'),
        (37,N'Fort Worth',  'SW-DFW'), (38,N'San Antonio', 'SW-HOU'), (39,N'Tucson',      'SW-PHX'),
        (40,N'Portland',    'WE-SEA')) AS v(i,name,terr))
    INSERT master.Warehouse
        (WarehouseCode, WarehouseName, RegionID, WarehouseType,
         IsColdChainEnabled, StorageCapacityUnits, WarehouseStatus)
    SELECT
        CONCAT('WH-', RIGHT('000' + CAST(c.i AS VARCHAR(4)), 3)),
        CONCAT(c.name, N' Distribution Center'),
        rg.RegionID,
        CASE WHEN (r1.R / 1000) % 100 < 62 THEN 'DC'
             WHEN (r1.R / 1000) % 100 < 88 THEN 'Hub' ELSE 'CrossDock' END,
        /* ~55% cold-chain capable: enough capacity for the vaccine/biologic flow */
        CASE WHEN (r2.R / 1000) % 100 < 55 THEN 1 ELSE 0 END,
        CAST(50000 + ((r3.R / 1000) % 40) * 7500 AS DECIMAL(18,2)),
        CASE WHEN (r4.R / 1000) % 100 < 95 THEN 'Active' ELSE 'Inactive' END
    FROM city c
    JOIN master.Region rg ON rg.RegionCode = c.terr
    CROSS APPLY gen.Rand(c.i, @Seed + 601) r1
    CROSS APPLY gen.Rand(c.i, @Seed + 602) r2
    CROSS APPLY gen.Rand(c.i, @Seed + 603) r3
    CROSS APPLY gen.Rand(c.i, @Seed + 604) r4
    WHERE c.i <= @WhCount
    ORDER BY c.i
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate warehouses', 'master.Warehouse', @@ROWCOUNT;
END;

IF NOT EXISTS (SELECT 1 FROM master.WarehouseLocation)
BEGIN
    DECLARE @LocPerWh INT = CAST(gen.fn_Num('LocationsPerWarehouse') AS INT);

    INSERT master.WarehouseLocation
        (WarehouseID, LocationCode, Zone, Aisle, Bin, StorageType, IsActive)
    SELECT
        w.WarehouseID,
        CONCAT('Z', z.zone, '-A', RIGHT('00' + CAST(z.aisle AS VARCHAR(3)), 2),
               '-B', RIGHT('00' + CAST(z.bin AS VARCHAR(3)), 2)),
        CONCAT('Z', z.zone),
        CONCAT('A', RIGHT('00' + CAST(z.aisle AS VARCHAR(3)), 2)),
        CONCAT('B', RIGHT('00' + CAST(z.bin AS VARCHAR(3)), 2)),
        /* only cold-chain-enabled sites get refrigerated/frozen bins */
        CASE WHEN w.IsColdChainEnabled = 0 THEN 'Ambient'
             WHEN z.zone = 1 THEN 'Refrigerated'
             WHEN z.zone = 2 AND z.aisle <= 2 THEN 'Frozen'
             ELSE 'Ambient' END,
        1
    FROM master.Warehouse w
    CROSS APPLY (
        SELECT n.N,
               ((n.N - 1) / 20) + 1              AS zone,
               (((n.N - 1) % 20) / 5) + 1        AS aisle,
               ((n.N - 1) % 5) + 1               AS bin
        FROM gen.Numbers n WHERE n.N <= @LocPerWh
    ) z
    ORDER BY w.WarehouseID, z.N
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate warehouse locations', 'master.WarehouseLocation', @@ROWCOUNT;
END;

/*==============================================================================
  8. master.Customer — healthcare facilities (ship-to).
     Facility-type mix mirrors a real distributor's book: many clinics and
     pharmacies, fewer (but much larger) hospitals.
==============================================================================*/
IF NOT EXISTS (SELECT 1 FROM master.Customer)
BEGIN
    DECLARE @CustCount  INT = CAST(gen.fn_Num('CustomerCount') AS INT);
    DECLARE @TerrTotal  INT = (SELECT COUNT(*) FROM master.Region WHERE RegionType = 'Territory');

    ;WITH place(i, w) AS (SELECT * FROM (VALUES
        (0,N'Riverside'),(1,N'Oakhill'),(2,N'St. Bernard'),(3,N'Lakeview'),(4,N'Fairview'),
        (5,N'Summit'),(6,N'Mercy'),(7,N'Providence'),(8,N'Northgate'),(9,N'Cedar Grove'),
        (10,N'Kingsway'),(11,N'Bayside'),(12,N'Highland'),(13,N'Westbrook'),(14,N'Eastvale'),
        (15,N'Silver Creek'),(16,N'Maplewood'),(17,N'Stonebridge'),(18,N'Glenwood'),(19,N'Ashford')) AS v(i,w)),
    terr AS (SELECT RegionID, RegionName, ROW_NUMBER() OVER (ORDER BY RegionID) AS rn
             FROM master.Region WHERE RegionType = 'Territory'),
    src AS (
        SELECT n.N,
               (r1.R / 1000) % 20  AS iPlace,
               (r2.R / 1000) % 100 AS pType,
               ((r3.R / 1000) % @TerrTotal) + 1 AS trn,
               (r4.R / 1000) % 100 AS pTerms,
               (r5.R / 1000) % 100 AS pStatus
        FROM gen.Numbers n
        CROSS APPLY gen.Rand(n.N, @Seed + 701) r1
        CROSS APPLY gen.Rand(n.N, @Seed + 702) r2
        CROSS APPLY gen.Rand(n.N, @Seed + 703) r3
        CROSS APPLY gen.Rand(n.N, @Seed + 704) r4
        CROSS APPLY gen.Rand(n.N, @Seed + 705) r5
        WHERE n.N <= @CustCount
    )
    INSERT master.Customer
        (CustomerCode, FacilityName, FacilityType, RegionID, City,
         CreditTermsDays, CustomerStatus)
    SELECT
        CONCAT('CUST-', RIGHT('000000' + CAST(s.N AS VARCHAR(7)), 6)),
        CONCAT(p.w, N' ',
               CASE WHEN s.pType < 12 THEN N'General Hospital'
                    WHEN s.pType < 20 THEN N'Regional Medical Center'
                    WHEN s.pType < 48 THEN N'Family Clinic'
                    WHEN s.pType < 68 THEN N'Pharmacy'
                    WHEN s.pType < 80 THEN N'Diagnostic Laboratory'
                    WHEN s.pType < 92 THEN N'Care Home'
                    ELSE N'Health Authority' END,
               N' #', CAST(s.N AS VARCHAR(7))),
        CASE WHEN s.pType < 20 THEN 'Hospital'
             WHEN s.pType < 48 THEN 'Clinic'
             WHEN s.pType < 68 THEN 'Pharmacy'
             WHEN s.pType < 80 THEN 'Lab'
             WHEN s.pType < 92 THEN 'LTC'
             ELSE 'Government' END,
        t.RegionID,
        t.RegionName,
        /* big institutions negotiate longer terms */
        CASE WHEN s.pType < 20 THEN 60
             WHEN s.pType >= 92 THEN 90
             WHEN s.pTerms < 70 THEN 30 ELSE 45 END,
        CASE WHEN s.pStatus < 93 THEN 'Active'
             WHEN s.pStatus < 98 THEN 'Inactive' ELSE 'OnHold' END
    FROM src s
    JOIN place p ON p.i = s.iPlace
    JOIN terr  t ON t.rn = s.trn
    ORDER BY s.N
    OPTION (MAXDOP 1);

    EXEC gen.usp_LogStep 'Generate customers', 'master.Customer', @@ROWCOUNT;
END;

PRINT 'Master data generation complete.';
GO
