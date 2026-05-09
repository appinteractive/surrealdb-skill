# Performance and Optimization in SurrealDB

## Query Optimization

### Use EXPLAIN to Verify Index Usage

Every WHERE query should use an index. Verify with EXPLAIN:

```surql
-- Good: uses index
SELECT * FROM user WHERE email = 'alice@example.com' EXPLAIN FULL;
-- Output: { operation: "Iterate Index", detail: { plan: { index: "idx_email" } } }

-- Bad: full table scan
SELECT * FROM user WHERE name CONTAINS 'alice' EXPLAIN FULL;
-- Output: { operation: "Iterate Table" }
```

**Rule of thumb:** If EXPLAIN shows `"Iterate Table"`, add an index or restructure the query.

### Record ID Lookups Are Free

Direct record access by ID is always O(1) — no index needed:

```surql
-- Fastest possible query: direct address
SELECT * FROM user:alice;

-- Also fast: ID range scan
SELECT * FROM user:1..1000;
```

### Record ID Ranges Outperform WHERE Filters

```surql
-- Fast: ID range (native key ordering)
SELECT * FROM log:['2024-01-01']..['2024-12-31'];

-- Slower: WHERE filter (requires index or table scan)
SELECT * FROM log WHERE date >= d'2024-01-01' AND date <= d'2024-12-31';
```

Design record IDs to enable range queries when the access pattern is known upfront.

### Use IN Ranges Instead of Compound Conditions

```surql
-- Faster
SELECT * FROM person WHERE age IN 18..=65;

-- Slower
SELECT * FROM person WHERE age >= 18 AND age <= 65;
```

### Avoid N+1 with FETCH

```surql
-- Bad: N+1 pattern (each post triggers a separate author lookup)
SELECT * FROM post;
-- Then for each post: SELECT * FROM user WHERE id = post.author

-- Good: eager load with FETCH
SELECT * FROM post FETCH author;

-- Good: selective field fetch
SELECT title, author.name, author.email FROM post;
```

### TEMPFILES for Large Sorted Results

When sorting huge datasets, trade speed for memory:

```surql
SELECT * FROM large_table ORDER BY score DESC TEMPFILES;
```

### Subqueries and LET for Reuse

```surql
-- Avoid computing the same value twice
LET $avg = (SELECT math::mean(price) AS avg FROM product GROUP ALL).avg;
SELECT name, price FROM product WHERE price > $avg;
```

---

## Schema Design for Performance

### Choose SCHEMAFULL for Production

SCHEMAFULL tables reject unknown fields, preventing:
- Typos silently creating new fields
- Unbounded schema growth
- Missing validation on new fields

```surql
DEFINE TABLE user SCHEMAFULL;
-- All fields must be explicitly defined
```

### Use Computed Table Views for Aggregations

Instead of running aggregate queries repeatedly:

```surql
-- Auto-maintained view (updates on every write to `order`)
DEFINE TABLE daily_revenue AS
  SELECT math::sum(total) AS revenue, time::floor(created, 1d) AS day
  FROM order
  GROUP BY day;

-- Instant query against the view
SELECT * FROM daily_revenue WHERE day > d'2024-01-01';
```

### DROP Tables for Write-Heavy Event Streams

When raw records are never queried individually:

```surql
DEFINE TABLE metric DROP;  -- raw records are discarded after processing
DEFINE TABLE metric_hourly AS
  SELECT math::mean(value) AS avg, math::max(value) AS peak,
         time::floor(ts, 1h) AS hour
  FROM metric GROUP BY hour;
```

### Design Record IDs for Access Patterns

```surql
-- Time-series: array IDs enable range scans
CREATE sensor_reading:['sensor-1', d'2024-03-15T10:00:00Z'] SET value = 23.5;
SELECT * FROM sensor_reading:['sensor-1', NONE]..=['sensor-1', time::now()];

-- Multi-tenant: include tenant in ID for natural partitioning
CREATE doc:['tenant-a', ulid()] SET title = "Report";
SELECT * FROM doc:['tenant-a', NONE]..=['tenant-a', NONE];

-- Natural keys for deduplication
CREATE product:SKU-12345 SET name = "Widget";  -- upsert-friendly
```

---

## Indexing Strategy

### When to Create Indexes

| Scenario | Index Type | Example |
|----------|-----------|---------|
| Unique field lookup | `UNIQUE` | Email, username, API key |
| Filtered queries | Standard | Status, category, date fields |
| COUNT aggregation | `COUNT` | Dashboard counters |
| Text search | `FULLTEXT` | Article body, product description |
| Vector similarity | `HNSW` | Embeddings, recommendations |
| Composite filter | Composite | `FIELDS category, status` |

### When NOT to Create Indexes

- **Record ID lookups** — already O(1), no index needed
- **Rarely queried fields** — indexes add write overhead
- **High-write, low-read tables** — every insert updates every index
- **Low-cardinality fields in isolation** — boolean fields with 50/50 distribution won't benefit much

### Build Indexes Without Downtime

```surql
-- Non-blocking build
DEFINE INDEX idx_new ON TABLE big_table FIELDS data CONCURRENTLY;

-- Monitor progress
INFO FOR INDEX idx_new ON big_table;
```

---

## Batch Operations

### Bulk Insert

```surql
-- Multiple records in one INSERT
INSERT INTO product [
  { name: "Widget A", price: 9.99 },
  { name: "Widget B", price: 14.99 },
  { name: "Widget C", price: 19.99 }
];
```

### Bulk Update with Transactions

```surql
BEGIN TRANSACTION;
UPDATE user:alice SET balance += 100;
UPDATE user:bob SET balance -= 100;
COMMIT TRANSACTION;
```

### Bulk Operations with FOR Loops

```surql
FOR $name IN ["Alice", "Bob", "Charlie"] {
  CREATE type::record("user", string::lowercase($name))
    CONTENT { name: $name, created: time::now() };
};
```

---

## Deployment Backend Selection

| Backend | Best For | Persistence | Scalability |
|---------|----------|-------------|-------------|
| `memory` | Testing, CI/CD, ephemeral caches | None* | Single node |
| `surrealkv://` | **Production (recommended)** | Disk | Single node |
| `rocksdb://` | Alternative production | Disk | Single node |
| `tikv://` | High availability, horizontal scaling | Distributed | Multi-node |
| `indxdb://` | Browser-embedded apps | IndexedDB | Single client |

*Memory can persist with AOL + snapshots: `mem://?aol=sync&snapshot=60s`

### Production Configuration

```bash
surreal start \
  --log warn \
  --log-format json \
  --query-timeout 30s \
  --transaction-timeout 60s \
  --slow-log-threshold 100 \
  -A --deny-funcs "crypto::md5, http::post" \
  --deny-net "0.0.0.0/0" --allow-net "api.example.com:443" \
  --deny-guests \
  surrealkv://production.db
```

Key flags:
- `--query-timeout` / `--transaction-timeout` — prevent runaway queries
- `--slow-log-threshold` — log queries slower than N milliseconds
- `-A --deny-funcs/--deny-net` — capability-based security (allow all except denied)
- `--deny-guests` — require authentication for all queries
- `--deny-scripting` — disable JavaScript execution in queries

---

## Common Performance Pitfalls

### Pitfall 1: Missing Indexes

```surql
-- SLOW: full table scan
SELECT * FROM order WHERE status = "pending";

-- FIX: add index
DEFINE INDEX idx_status ON TABLE order FIELDS status;
```

### Pitfall 2: Unbounded Graph Traversal

```surql
-- DANGEROUS: can traverse entire graph
SELECT @.{..}->knows->person FROM person:alice;

-- FIX: always limit depth and add timeout
SELECT @.{1..5}->knows->person FROM person:alice TIMEOUT 5s;
```

### Pitfall 3: N+1 Queries via Record Links

```surql
-- BAD: returns record IDs, client fetches each one
SELECT * FROM post;

-- GOOD: eager load in one query
SELECT * FROM post FETCH author, category;
```

### Pitfall 4: SCHEMALESS Field Drift

```surql
-- Invisible bug: typo creates a new field silently
UPDATE user:alice SET emial = "alice@example.com";  -- "emial" not "email"

-- FIX: use SCHEMAFULL
DEFINE TABLE user SCHEMAFULL;
-- Now the typo is rejected with an error
```

### Pitfall 5: Not Using Computed Views

```surql
-- BAD: running expensive aggregation on every request
SELECT math::sum(amount) AS total FROM order WHERE date > d'2024-01-01';

-- GOOD: pre-computed view
DEFINE TABLE monthly_totals AS
  SELECT math::sum(amount) AS total, time::floor(date, 30d) AS month
  FROM order GROUP BY month;

SELECT * FROM monthly_totals;  -- instant
```

### Pitfall 6: Ignoring PERMISSIONS Default

```surql
-- Tables default to PERMISSIONS NONE
-- Authenticated users get empty results with no error

-- FIX: always define permissions
DEFINE TABLE post SCHEMAFULL
  PERMISSIONS
    FOR select FULL
    FOR create WHERE $auth.id IS NOT NONE
    FOR update, delete WHERE author = $auth.id;
```
