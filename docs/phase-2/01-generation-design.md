# Phase 2.1 — Data Generation Design

Phase 1 produced an empty, correctly-shaped source system. Phase 2 fills it with data that a
healthcare supply-chain analyst would recognise as their own — and does so **reproducibly**, so
the dataset is a build artifact rather than a one-off accident.

## The three requirements, and how each is met

| Requirement (roadmap Phase 2) | How it is met |
|---|---|
| **Reproducible** | One seed drives every value. `RAND()` and `NEWID()` are never used — they are non-deterministic and would break the guarantee. Identity assignment is pinned with `ORDER BY` + `OPTION (MAXDOP 1)` on every insert. Verified: two builds from a dropped database produce identical checksums on all 25 tables. |
| **Millions of rows** | ~15M on the `full` profile, ~1.8M on `small`. Same scripts, one parameter. |
| **Controlled DQ issues** | Every defect in `docs/phase-1/07` is injected at a configured rate, in a separate final step, and recorded in an answer key. |
| **Set-based T-SQL** | A tally table, window functions and range joins. No cursors, no row-by-row loops — the only `WHILE` in the codebase is a batching loop over the ledger, and it is there for log management, not iteration. |

## Run order

```
sql/oltp/01 .. 07          -- Phase 1: schema (must exist first)
sql/generation/10          -- framework: parameters, tally, PRNG, run log
sql/generation/20          -- master data
sql/generation/30          -- procurement + manufacturing lots
sql/generation/40          -- distribution
sql/generation/50          -- inventory ledger + balances
sql/generation/60          -- demand history + forecasts
sql/generation/70          -- inject data-quality defects
sql/generation/80          -- validate
sql/generation/90          -- reset (not part of a normal run)
```

The order is a dependency order, not a preference. Two points are worth calling out because they
are where a naive build goes wrong:

**Distribution runs before inventory.** The ledger is derived from documents — receipts, shipments,
adjustments, transfers — so every shipment must exist before the issue that records it. Generating
the ledger first would mean inventing movements with nothing behind them.

**Defects are injected last.** Generation produces clean data; `70_inject_dq.sql` then damages a
measured slice of it. Smearing corruption through generation would make the defect count
unknowable, and an unknowable defect count cannot be used to grade the Silver layer.

## Profiles

```sql
EXEC gen.usp_SetProfile @Profile = 'small';   -- ~1.8M rows  (default)
EXEC gen.usp_SetProfile @Profile = 'full';    -- ~15M rows
EXEC gen.usp_SetProfile @Profile = 'full', @Seed = 99, @StartDate = '2022-01-01';
```

`small` is the default on purpose. It is the safe choice on SQL Server Express, which caps a
database at 10 GB — an accidental 15M-row run there is a wasted afternoon.

| Profile | Products | Customers | Orders/day | Approx. total rows | Use |
|---|---|---|---|---|---|
| `small` | 2,000 | 3,000 | 60 | ~1.8M | Fast iteration, Express, CI |
| `full` | 10,000 | 20,000 | 456 | ~15M | Performance story, Fabric demo |

## The deterministic PRNG

`gen.Rand(@n, @stream)` is a two-round linear congruential generator, written as an **inline
table-valued function** so the optimizer expands it into the calling query. A scalar UDF would
impose a per-row function call, which SQL Server 2017 cannot inline and which is ruinous at
millions of rows.

Two rounds rather than one: a single LCG round leaves adjacent inputs visibly correlated, which
shows up as stripes in the generated data. Callers take digits from the middle of the result
(`R / 1000 % k`) because LCG low bits are the weak ones.

Each caller passes a distinct `@stream`, so two attributes derived from the same row get
independent values while the whole dataset still hangs off one seed.

## What makes the data look real

Generated data usually fails on the same tell: every attribute drawn independently. This dataset
correlates them deliberately.

- **Product attributes follow the category.** A vaccine gets a cold-chain temperature requirement,
  a short shelf life, a VIAL unit of measure and a criticality skewed toward Critical/High. PPE is
  cheap, ambient and sold by the box. Devices are expensive and not lot-tracked.
- **Cold chain is enforced end to end.** A DC without refrigeration is never sent refrigerated
  stock on a PO, never has it ordered from it, and is never a transfer destination for it. Verified
  at zero violations.
- **Orders concentrate on weekdays.** A flat distribution across all seven days is one of the
  fastest ways to make generated data look generated.
- **Seasonality is real.** Vaccines, PPE and diagnostics spike from October to January. Measured
  on the generated data: ~2.5× January over June.
- **Emergency orders are protected.** They ship same-day and fill at ~96%, because that is what a
  distributor actually does — which is also why service level by priority is worth a dashboard page.
- **Supplier and carrier performance varies by supplier and carrier**, so a scorecard has something
  to discriminate between.
- **POs are drawn from the supplier's own catalogue.** A PO containing products its supplier does
  not sell falls apart the moment anyone looks at it.

## The inventory ledger is derived, not invented

Every row in `inv.InventoryTransaction` points at the document that caused it via
`RefDocType` / `RefDocID`:

| Source | Type | Sign |
|---|---|---|
| Opening stock load | `Receipt` (`RefDocType = 'OpeningBalance'`) | + |
| Goods receipt line, net of QA rejections | `Receipt` | + |
| Shipment line | `Issue` | − |
| Failed/returned shipment | `Return` | + |
| Stock adjustment | `AdjustmentIn` / `AdjustmentOut` | ± |
| Warehouse transfer | `TransferOut` / `TransferIn` | ∓ |

`inv.InventoryBalance` is then folded up from the ledger, so `SUM(ledger) = balance` holds by
construction. That is what makes the Phase 11 reconciliation a genuine test rather than a
tautology, and it is why any later drift is a real finding.

**Opening balances matter more than they look.** Without an opening stock load the dataset starts
at zero on-hand and goes negative the moment the first order ships. Every real system starts its
history with one.

## Known simplifications

Stated plainly, because a portfolio project is judged on whether you know where the bodies are.

1. **Lot-level allocation is not simulated.** Issues are assigned to the lot the warehouse was
   receiving at the time, not to a running availability check. The artefact is a lot showing
   negative on-hand beside a sibling lot that is positive — a picker took from the wrong lot.
   Warehouses fix exactly that with a reason-coded correction, so the generator posts one: a
   matched pair of `Correction` adjustments, out of the surplus lot and into the deficit lot.
   Real documents, real ledger rows, reconciliation still holds. This cut negative balance rows
   from 58.5% to 6.6%.
2. **Residual negative balances (~7%) are left alone.** They occur where a warehouse+product is
   net negative overall — genuinely more issued than received. That is the unposted-receipt /
   in-transit discrepancy of DQ scenario T5, and Silver's reconciliation is supposed to find it.
3. **Allocation on balances is approximated.** `AllocatedQuantity` is applied to the largest lot
   per warehouse+product rather than spread lot-by-lot.
4. **Demand history is a rolling 12 months**, matching the Phase 1 target. Planning systems keep a
   rolling window; they do not carry every month forever.
5. **`OPTION (MAXDOP 1)`** is set on identity-bearing inserts. It is the price of reproducible
   surrogate keys. Drop it if key stability does not matter to you and you want the parallelism.

## Measured results

Both profiles were built end to end on SQL Server 2022 and validated by `80_validate.sql`.

| | `small` | `full` |
|---|---|---|
| Total rows | 1,778,302 | 13,808,564 |
| Wall-clock build | ~35 s | ~3 min 50 s |
| Ledger / balance reconciliation | 0 mismatches (71,446 rows) | 0 mismatches (803,446 rows) |
| Date-rule violations beyond those injected | 0 | 0 |
| Cold-chain violations (PO / order / transfer) | 0 | 0 |
| Negative on-hand balance rows | 6.6% | 5.1% |
| Supplier on-time / fill rate / carrier on-time | 81.6% / 91.9% / 74.0% | 80.5% / 91.9% / 74.0% |
| Seasonal lift (Jan vs Jun, vaccines + PPE) | 2.6× | 2.5× |

Reproducibility was verified by building twice from a dropped database and comparing
`CHECKSUM_AGG` over all 25 tables including their surrogate keys — identical both times.

Three tables land well above the Phase 1 target, for reasons that are design consequences rather
than drift, and are left as they are:

- **`inv.StockAdjustment` (276k vs 60k target).** 60k are the configured cycle-count, damage and
  expiry adjustments; the remainder are the lot-correction pairs described above. They are real
  correction documents, and suppressing them would reintroduce the negative balances they exist
  to clear.
- **`inv.InventoryBalance` (803k vs 300k target).** The grain is warehouse × product × lot, and the
  full profile carries 250,000 lots. The Phase 1 estimate assumed a sparser lot spread.
- **`demand.DemandForecast` (723k vs 700k)** and **`master.SupplierProduct` (42.5k vs 40k)** are
  within normal rounding of the target.

`inv.InventoryTransaction` lands at 3.09M against a 3–5M band — inside the range Phase 1 specified.

## Where to look

| File | Contents |
|---|---|
| `sql/generation/10_generation_framework.sql` | `gen` schema, parameter store, run log, tally, PRNG |
| `sql/generation/20_master_data.sql` | Regions, taxonomy, manufacturers, products, suppliers, sourcing, warehouses, customers |
| `sql/generation/30_procurement.sql` | POs, PO lines, lots, goods receipts, receipt lines |
| `sql/generation/40_distribution.sql` | Orders, order lines, shipments, shipment lines, tracking events |
| `sql/generation/50_inventory.sql` | Adjustments, transfers, ledger, balances, lot corrections |
| `sql/generation/60_demand.sql` | Demand actuals, versioned forecasts |
| `sql/generation/70_inject_dq.sql` | Controlled defect injection + answer key |
| `sql/generation/80_validate.sql` | Seven-section validation with PASS/FAIL verdicts |
| `sql/generation/90_reset.sql` | Empty everything and reseed identities |
