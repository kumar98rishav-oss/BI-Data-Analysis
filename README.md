# MediSupply Analytics — Healthcare Supply Chain Analytics Platform

An end-to-end, industry-grade **Healthcare Product Supply Chain Analytics Platform** built on
the Microsoft data stack: **SQL Server → Microsoft Fabric (Data Factory, Lakehouse, OneLake) →
Medallion (Bronze/Silver/Gold) → Power BI semantic model & executive dashboard.**

This is a portfolio project designed to look and behave like something a real healthcare /
pharmaceutical distribution company would run. It is deliberately **not** a toy dataset or a
single-page "random charts" report.

> **Domain scope:** This is a **supply-chain operational analytics** project. It contains
> **no patient data / PHI**. All "healthcare" context lives in products, batches, cold-chain,
> criticality, and distribution to facilities — never in patients.

---

## Target technology stack

| Layer | Technology |
|---|---|
| Source / OLTP | SQL Server, T-SQL |
| Ingestion / Orchestration | Microsoft Fabric Data Factory (Pipelines) |
| Storage | OneLake / Fabric Lakehouse (Delta tables) |
| Transformation | Medallion architecture — Bronze → Silver → Gold, T-SQL / SQL analytics endpoint |
| Modeling | Dimensional star schema, SCD, surrogate keys |
| Semantic model | Power BI (Import / Direct Lake) |
| Metrics | DAX |
| Delivery | Executive Power BI dashboard (multi-page) |

---

## Architecture (target)

```
 SQL Server OLTP  ──▶  Fabric Data Factory  ──▶  Lakehouse (OneLake)
 (operational)         (Copy + orchestration)     │
                                                   ├── Bronze  (raw, source-preserved)
                                                   ├── Silver  (clean, conformed, validated)
                                                   └── Gold    (dimensional star schema)
                                                              │
                                                     Power BI Semantic Model (Direct Lake)
                                                              │
                                                     Executive Supply Chain Dashboard
```

---

## Project roadmap

This project is built **incrementally, one phase at a time.** See
[`docs/00-project-roadmap.md`](docs/00-project-roadmap.md) for the full plan.

| Phase | Title | Status |
|---|---|---|
| 1 | Business & Source System Design | ✅ Complete — deployed & verified |
| **2** | **Generate SQL Server database and realistic data** | ✅ **In review** |
| 3 | Connect SQL Server to Microsoft Fabric | ⏳ |
| 4 | Bronze ingestion pipeline | ⏳ |
| 5 | Silver transformation layer | ⏳ |
| 6 | Gold dimensional model | ⏳ |
| 7 | Incremental loading | ⏳ |
| 8 | Power BI semantic model | ⏳ |
| 9 | DAX measures | ⏳ |
| 10 | Power BI dashboard | ⏳ |
| 11 | Testing & reconciliation | ⏳ |
| 12 | Performance optimization | ⏳ |
| 13 | Documentation | ⏳ |
| 14 | GitHub / portfolio presentation | ⏳ |
| 15 | Resume bullets & interview prep | ⏳ |

---

## Phase 1 deliverables

All Phase 1 documentation lives under [`docs/phase-1/`](docs/phase-1/):

1. [Business scenario & operating model](docs/phase-1/01-business-scenario.md)
2. [Stakeholders & business requirements](docs/phase-1/02-stakeholders-and-requirements.md)
3. [Source systems](docs/phase-1/03-source-systems.md)
4. [Operational data model (tables, grain, relationships, ERD)](docs/phase-1/04-operational-data-model.md)
5. [Source data dictionary](docs/phase-1/05-source-data-dictionary.md)
6. [Data volume strategy](docs/phase-1/06-data-volume-strategy.md)
7. [Data quality scenarios](docs/phase-1/07-data-quality-scenarios.md)
8. [Business rules](docs/phase-1/08-business-rules.md)
9. [KPI dictionary / requirements](docs/phase-1/09-kpi-dictionary.md)

The **operational (OLTP) schema DDL** — the concrete artifact of the source-system design — lives
under [`sql/oltp/`](sql/oltp/). It is normalized, transactional, and intentionally **not** a star
schema (the star schema is built later in the Gold layer, Phase 6).

```
sql/oltp/
├── 01_database_and_schemas.sql   Database + schema containers
├── 02_master_data.sql            Products, suppliers, warehouses, customers, regions…
├── 03_procurement.sql            Purchase orders, goods receipts
├── 04_inventory.sql              Batches, inventory ledger, balances, adjustments, transfers
├── 05_distribution.sql           Customer orders, shipments, delivery events
├── 06_demand_config.sql          Demand history, forecasts, business-rule config
└── 07_indexes_and_constraints.sql  Supporting indexes & FK constraints
```

> **Note:** Phase 1 delivers the **schema design (DDL)** only. Realistic data generation
> (millions of rows, reproducible, with controlled data-quality issues) is **Phase 2**.

---

## Phase 2 deliverables

Reproducible data generation. Design notes: [`docs/phase-2/01-generation-design.md`](docs/phase-2/01-generation-design.md).

```
sql/generation/
├── 10_generation_framework.sql   Parameter store, run log, tally table, deterministic PRNG
├── 20_master_data.sql            Regions, taxonomy, products, suppliers, warehouses, customers
├── 30_procurement.sql            POs, PO lines, manufacturing lots, goods receipts
├── 40_distribution.sql           Orders, order lines, shipments, tracking events
├── 50_inventory.sql              Adjustments, transfers, the ledger, balances
├── 60_demand.sql                 Demand actuals + versioned forecasts
├── 70_inject_dq.sql              Controlled data-quality defects + answer key
├── 80_validate.sql               Validation suite with PASS/FAIL verdicts
└── 90_reset.sql                  Empty everything, reseed identities
```

**Quick start** (after `sql/oltp/01..07`):

```sql
-- run 10 first, then optionally switch profile, then 20 .. 80
EXEC gen.usp_SetProfile @Profile = 'full';   -- default is 'small'
```

| | `small` (default) | `full` |
|---|---|---|
| Products / customers | 2,000 / 3,000 | 10,000 / 20,000 |
| Approx. rows | ~1.8M | ~15M |
| Fits SQL Server Express (10 GB cap) | yes | no — use Developer Edition |

Three properties the scripts are built to guarantee, each verified by `80_validate.sql`:

- **Reproducible.** One seed drives every value; `RAND()`/`NEWID()` are never used. Two builds
  from a dropped database produce identical checksums across all 25 tables.
- **Coherent.** The inventory ledger is derived from real documents, so `SUM(ledger) = balance`
  by construction. Dates obey the Phase 1 chain. Cold-chain product never reaches a warehouse
  that cannot store it.
- **Realistically flawed.** Every data-quality scenario in `docs/phase-1/07` is injected at a
  configured rate and logged to `gen.InjectedDefect` — an answer key the Silver layer can be
  scored against in Phase 11.

---

## Naming conventions (project-wide)

| Object | Convention | Example |
|---|---|---|
| OLTP database | `HC_SupplyChain_OLTP` | |
| OLTP schemas | domain-based | `master`, `proc`, `inv`, `dist`, `demand`, `config` |
| OLTP tables | Singular PascalCase | `master.Product`, `proc.PurchaseOrderLine` |
| Surrogate PK | `<Table>ID` (INT/BIGINT IDENTITY) | `ProductID` |
| Natural / business key | `<Entity>Code` or `<Entity>Number` | `SKU`, `PONumber` |
| Bronze tables | `Bronze_<Source>` | `Bronze_Product` |
| Silver tables | `Silver_<Entity>` | `Silver_Product` |
| Gold dims / facts | `Dim<Name>` / `Fact<Name>` | `DimProduct`, `FactInventorySnapshot` |
| Audit columns | `CreatedDateUtc`, `ModifiedDateUtc`, `RowVersion`, `IsDeleted` | |

---

## Status

**Phase 2 is submitted for review.** Phase 1 is complete: the schema is deployed and verified
(27 tables, 51 foreign keys). Phase 2 adds the generation suite under `sql/generation/`,
executed end to end and validated.

No further phases begin until Phase 2 is explicitly approved. Review the scripts and
[`docs/phase-2/01-generation-design.md`](docs/phase-2/01-generation-design.md), then approve to
unlock **Phase 3 — Connect SQL Server to Microsoft Fabric.**
