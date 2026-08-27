# Project Roadmap — MediSupply Analytics Platform

This project is built **incrementally**. Each phase produces reviewable artifacts (docs, SQL,
pipelines, model, report) and is approved before the next begins. This prevents "big bang" work
that is hard to review and keeps every design decision traceable.

## Guiding principle

At every stage we ask one question:

> **"Would this design make sense in a real healthcare supply-chain company?"**

If the answer is no, the design is improved before moving on. We prefer business-driven design,
clear table grain, realistic transactions, controlled (not random) data-quality problems,
reproducible data generation, proper dimensional modeling, incremental ingestion, auditability,
performance, and explainability.

## Phases

| # | Phase | Primary Deliverable | Skills Demonstrated |
|---|---|---|---|
| **1** | Business & Source System Design | Business scenario, OLTP schema (DDL), data dictionary, DQ scenarios, business rules, KPI dictionary | Requirements analysis, OLTP/normalized modeling, T-SQL DDL |
| 2 | Generate SQL Server database & data | Reproducible data-generation scripts / stored procs, ~millions of rows, controlled DQ issues | T-SQL, set-based generation, tally/numbers tables, referential integrity |
| 3 | Connect SQL Server to Fabric | Connection + gateway design, source extraction strategy | Fabric, Data Factory, connectivity |
| 4 | Bronze ingestion pipeline | Copy pipelines, raw Delta tables, audit columns, watermark scaffolding | Fabric pipelines, Lakehouse, ingestion |
| 5 | Silver transformation | Cleaning, dedup, standardization, DQ handling, conformed entities (T-SQL) | T-SQL, data quality, business validation |
| 6 | Gold dimensional model | Star schema (dims + facts), grain definitions, surrogate keys, SCD | Dimensional modeling, star schema, SCD |
| 7 | Incremental loading | Per-table incremental strategy, watermark table, MERGE/upsert | Incremental load, change detection, MERGE |
| 8 | Power BI semantic model | Relationships, cardinality, date table, folders | Semantic modeling, star schema in PBI |
| 9 | DAX measures | Full measure library with time intelligence | DAX |
| 10 | Power BI dashboard | 6+ page executive dashboard | Report design, UX, storytelling |
| 11 | Testing & reconciliation | Test cases (SQL, pipeline, Gold, PBI) | QA, reconciliation, validation |
| 12 | Performance optimization | Indexing, Delta/Direct Lake, model tuning | Performance engineering |
| 13 | Documentation | Full doc set (architecture → limitations) | Technical writing, governance |
| 14 | GitHub / portfolio | Repo polish, diagrams, screenshots | Presentation |
| 15 | Resume & interview prep | Resume bullets, Q&A bank | Communication |

## Phase-gate rule

Each phase ends with **STOP → wait for explicit approval.** We do not skip phases and do not
deliver the whole project as one giant drop. This mirrors how real delivery teams work in
sprints with review gates.

## Where we are now

**Phase 2 — Generate SQL Server database & data — submitted for review.**

Phase 1 is complete: the OLTP schema is deployed and verified (27 tables, 51 foreign keys).
Phase 2 delivers the reproducible generation suite in `sql/generation/`, with design notes in
[`docs/phase-2/01-generation-design.md`](phase-2/01-generation-design.md).
