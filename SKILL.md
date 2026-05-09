---
name: SurrealDB Expert
description: >-
  This skill should be used when the user asks to "write SurrealQL", "create a SurrealDB schema",
  "define SurrealDB tables", "model data in SurrealDB", "set up SurrealDB relations", "query a graph
  in SurrealDB", "optimize SurrealDB queries", "configure SurrealDB permissions", "set up SurrealDB
  authentication", "use the SurrealDB Rust SDK", "use the SurrealDB JavaScript SDK", "connect to
  SurrealDB from TypeScript", "embed SurrealDB in Rust", "add SurrealDB indexes", "create SurrealDB
  events", "set up live queries", "compare SurrealDB to PostgreSQL", "migrate from PostgreSQL to
  SurrealDB", "set up SurrealDB migrations", "seed a SurrealDB database", "test SurrealDB
  permissions", "use SurrealKit", "configure surrealkit", "add a SurrealDB CI workflow", or any
  work involving SurrealDB/SurrealQL development. Covers data modelling, graph relations, indexes,
  events, permissions, performance, SDK integration, comparisons with PostgreSQL/SQLite, and the
  SurrealKit-based local-dev workflow for migrations, seeding, and testing.
version: 0.2.0
---

# SurrealDB Expert

Comprehensive guidance for developing with SurrealDB — a multi-model database that unifies
relational, document, graph, and time-series paradigms under one query language (SurrealQL).

## Mental Model: How SurrealDB Differs

SurrealDB is **not** PostgreSQL with extra features. The core paradigm shifts:

| Traditional SQL | SurrealDB |
|----------------|-----------|
| Auto-increment integer PKs | Record IDs: `table:id` (e.g., `person:tobie`) |
| Foreign keys + JOINs | Record links: `record<person>` + dot traversal |
| Recursive CTEs for graphs | Native arrows: `->edge->node` |
| Strict schema only | SCHEMAFULL or SCHEMALESS per table |
| Application-level auth | Built-in row-level security with `$auth` |
| External pub/sub (CDC, triggers) | Native `LIVE SELECT` over WebSocket |
| Separate graph DB needed | Graph edges are first-class records via `RELATE` |

**Every record has a composite ID** (`table:identifier`). This eliminates JOINs for linked data —
a field of type `record<user>` is a direct pointer traversable with dot notation:
`article.author.name`.

## Core Workflow

### 1. Define Schema

```surql
-- Strict table with typed fields
DEFINE TABLE user SCHEMAFULL;
DEFINE FIELD email    ON TABLE user TYPE string ASSERT string::is_email($value);
DEFINE FIELD name     ON TABLE user TYPE string;
DEFINE FIELD age      ON TABLE user TYPE option<int>;
DEFINE FIELD created  ON TABLE user TYPE datetime DEFAULT time::now() READONLY;
DEFINE INDEX idx_email ON TABLE user FIELDS email UNIQUE;

-- Graph edge table with constraints
DEFINE TABLE follows TYPE RELATION FROM user TO user;
```

### 2. Create and Link Records

```surql
CREATE user:alice SET name = "Alice", email = "alice@example.com", age = 30;
CREATE user:bob   SET name = "Bob",   email = "bob@example.com";

-- Graph relation with metadata
RELATE user:alice->follows->user:bob SET since = time::now();
```

### 3. Query with Graph Traversal

```surql
-- Who does Alice follow?
SELECT ->follows->user.name AS following FROM user:alice;

-- Who follows Bob? (reverse traversal)
SELECT <-follows<-user.name AS followers FROM user:bob;

-- Friends of friends (multi-hop)
SELECT ->follows->user->follows->user.name AS fof FROM user:alice;
```

## Project Workflow: SurrealKit

For anything beyond a one-off prototype, manage schema, seed data, and tests
with [**SurrealKit**](https://github.com/surrealdb/surrealkit), the official
CLI. It removes the temptation to hand-roll migrations or `DEFINE` statements
ad hoc, and gives you a real test layer for permission rules — the kind of
thing humans miss in code review.

Two operating modes that map to two stages of a project's life:

| Mode | Use when | Source of truth |
|------|---------|-----------------|
| **`sync`** | Local dev, ephemeral envs, CI test DBs | `database/schema/*.surql` files (declarative) |
| **`rollout`** | Shared / staging / production databases | Versioned manifests under `database/rollouts/` |

Standard project layout (created by `surrealkit init`):

```
database/
├── schema/        # *.surql — DEFINE TABLE/FIELD/INDEX/ACCESS/EVENT
├── seeds/         # *.surql — CREATE/INSERT statements for `surrealkit seed`
├── rollouts/      # generated TOML manifests (production migrations)
├── tests/
│   ├── config.toml    # actors + defaults
│   ├── fixtures/      # *.surql setup files for suites
│   └── suites/        # *.toml — test suites
└── snapshots/     # internal diff state
surrealkit.toml    # project config / template variables
```

Typical local loop:

```bash
git pull
surrealkit sync          # reconcile DB to schema files
surrealkit seed          # repopulate dev fixtures
# edit database/schema/*.surql, optionally run `surrealkit sync --watch`
surrealkit test          # before pushing
```

Production migration loop (zero-downtime by design — non-destructive parts go
first, destructive cleanup goes last, app deploys in between):

```bash
surrealkit rollout plan    --name add_user_indexes
surrealkit rollout start   20260302153045__add_user_indexes
# deploy app
surrealkit rollout complete 20260302153045__add_user_indexes
```

Tests are TOML suites that run as named "actors" (root, db user, record-access
user, JWT, custom headers) in isolated ephemeral namespaces. The
`permissions_matrix` case kind is purpose-built for asserting row-level
access rules — use it instead of writing four `sql_expect` cases per table.

**See `references/migrations-and-testing.md` for the full reference**: every
command and flag, all five test-case kinds with examples, actor configuration,
template variables, and a CI snippet.

## Essential Dos and Don'ts

### DO

- **Use record IDs as natural keys** — `product:SKU123` is better than auto-generated IDs when the domain has natural identifiers
- **Use `record<table>` for references** — direct links avoid JOINs entirely
- **Use SCHEMAFULL in production** — catches field typos and enforces types at the DB level
- **Use `DEFINE TABLE ... TYPE RELATION`** — constrains edge tables so only valid relations exist
- **Use EXPLAIN** — verify queries hit indexes: `SELECT ... EXPLAIN FULL`
- **Use FETCH for eager loading** — `SELECT * FROM post FETCH author` avoids N+1 patterns
- **Use record ID ranges** — `SELECT * FROM log:['2024-01-01']..['2024-12-31']` is faster than WHERE filters
- **Use computed table views** — `DEFINE TABLE stats AS SELECT ...` for auto-maintained aggregations
- **Use OVERWRITE / IF NOT EXISTS** — idempotent schema migrations
- **Use SurrealKit `sync` for local dev, `rollout` for shared databases** — declarative for fast iteration, staged plan/apply/complete for auditable production changes
- **Test permissions with `permissions_matrix` cases** — one TOML block expresses a whole `(actor, table, action) → allow` matrix; far cleaner than per-action `sql_expect`s

### DON'T

- **Don't use JOINs** — SurrealDB has them for SQL compatibility but record links + FETCH are the idiomatic approach
- **Don't store IDs as plain strings** — use `record<table>` type, not `string`, for references
- **Don't skip indexes on WHERE fields** — without an index, every query is a full table scan
- **Don't use SCHEMALESS in production** — it silently accepts typos in field names
- **Don't create relations with CREATE** — use `RELATE` for graph edges; it properly sets `in`/`out` fields
- **Don't poll for changes** — use `LIVE SELECT` for real-time subscriptions
- **Don't forget PERMISSIONS default to NONE** — tables without explicit permissions block all authenticated access
- **Don't nest deep traversals without TIMEOUT** — unbounded `@.{..}->` can hang; always add `TIMEOUT 5s`
- **Don't run `surrealkit sync` against a shared/production database** — sync is destructive (it will drop a field that's been removed from the file). Use `rollout plan` → `start` → `complete` for anything with real data
- **Don't hand-roll versioned migration files** (`V1__create_users.surql`, `V2__add_index.surql`) — let `surrealkit rollout plan` compute the diff against actual DB state instead

## Quick Reference: Key Statements

| Statement | Purpose | Example |
|-----------|---------|---------|
| `DEFINE TABLE` | Create table with schema mode | `DEFINE TABLE user SCHEMAFULL` |
| `DEFINE FIELD` | Typed field with validation | `DEFINE FIELD email ... TYPE string ASSERT string::is_email($value)` |
| `DEFINE INDEX` | Standard, UNIQUE, FULLTEXT, HNSW | `DEFINE INDEX idx ON tbl FIELDS f UNIQUE` |
| `DEFINE EVENT` | Triggers on data changes | `DEFINE EVENT log ON TABLE user WHEN $event = "CREATE" THEN (...)` |
| `DEFINE ACCESS` | Auth (RECORD, JWT, BEARER) | `DEFINE ACCESS acct ON DB TYPE RECORD SIGNUP (...) SIGNIN (...)` |
| `RELATE` | Create graph edge | `RELATE user:a->follows->user:b SET since = time::now()` |
| `LIVE SELECT` | Real-time subscription | `LIVE SELECT * FROM user WHERE active = true` |
| `FETCH` | Eager-load record links | `SELECT * FROM post FETCH author, comments` |

## Type System Quick Reference

```surql
-- Primitives
string, int, float, decimal, bool, datetime, duration, bytes, uuid, null

-- Optional (nullable)
option<string>

-- Record link (foreign reference)
record<user>                    -- link to user table
option<record<user>>            -- nullable link
record<post|video>              -- union of tables

-- Collections
array<string>                   -- ordered, allows duplicates
set<string>                     -- ordered, deduplicated

-- Literal / union types
"small" | "medium" | "large"    -- enum-like restriction
string | int                    -- union type

-- Nested objects
object                          -- any object
FLEXIBLE TYPE object            -- schemaless within schemafull
```

## When to Use Record Links vs Graph Relations

| Use Case | Approach | Why |
|----------|----------|-----|
| Post belongs to author | `record<user>` field | Simple ownership, one direction |
| User follows user | `RELATE` edge table | Bidirectional, metadata on edge (since, strength) |
| Order contains products | `array<record<product>>` | Fixed set, no edge metadata needed |
| User likes post | `RELATE` edge table | Many-to-many with possible metadata (timestamp, reaction type) |
| Config points to parent | `record<config>` field | Tree structure, simple parent pointer |
| Social network graph | `RELATE` edge tables | Multi-hop traversal, weighted edges |

## Additional Resources

### Reference Files

For detailed syntax, patterns, and examples, consult:

- **`references/data-modelling.md`** — DEFINE TABLE/FIELD, record IDs, types, nested objects, FLEXIBLE, comparisons with PostgreSQL/SQLite schemas
- **`references/relations-and-graphs.md`** — Record links, RELATE statement, graph traversal (`->`, `<-`, `<->`), multi-hop queries, edge metadata, comparisons with recursive CTEs
- **`references/indexes-and-search.md`** — All index types (UNIQUE, COUNT, FULLTEXT, HNSW), DEFINE ANALYZER, vector search, CONCURRENTLY/DEFER, EXPLAIN usage
- **`references/events-live-queries-permissions.md`** — DEFINE EVENT, LIVE SELECT, DEFINE ACCESS (RECORD/JWT), row-level PERMISSIONS, `$auth`/`$token` variables
- **`references/performance.md`** — Query optimization, EXPLAIN analysis, batch operations, schema design for performance, common pitfalls, deployment backends
- **`references/rust-sdk.md`** — Connection setup, CRUD operations, typed serde responses, live query streams, transactions, framework integrations (Axum/Actix)
- **`references/javascript-sdk.md`** — WebSocket vs HTTP, query methods, live query subscriptions, TypeScript typing, reconnection, authentication patterns
- **`references/vs-traditional-databases.md`** — Side-by-side comparisons with PostgreSQL and SQLite across record links, graphs, schemas, real-time, embedded mode, and multi-model
- **`references/migrations-and-testing.md`** — SurrealKit CLI: `sync` vs `rollout`, project layout, seeds, all five test-case kinds with TOML examples, actor config, template variables, CI integration

### Example Files

- **`examples/social-network.surql`** — Complete social network schema demonstrating tables, relations, indexes, events, permissions, computed views, and graph queries
