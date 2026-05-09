# Indexes and Search in SurrealDB

## Index Types Overview

| Type | Keyword | Use Case |
|------|---------|----------|
| Standard | *(none)* | Speed up WHERE/ORDER BY on specific fields |
| Unique | `UNIQUE` | Enforce uniqueness + speed up lookups |
| Count | `COUNT` | Instant `count()` with GROUP ALL |
| Full-Text | `FULLTEXT` | Text search with BM25 scoring |
| Vector/HNSW | `HNSW` | Approximate nearest-neighbor similarity search |

---

## Standard Index

```surql
DEFINE INDEX idx_age ON TABLE user FIELDS age;
DEFINE INDEX idx_name_age ON TABLE user FIELDS name, age;  -- composite
```

Speeds up queries that filter or sort by indexed fields. Without an index, every query
performs a full table scan.

## Unique Index

```surql
DEFINE INDEX idx_email ON TABLE user FIELDS email UNIQUE;

-- Composite unique constraint
DEFINE INDEX idx_tenant_slug ON TABLE product FIELDS tenant, slug UNIQUE;
```

Enforces uniqueness at the database level and provides fast lookups.

**Comparison with PostgreSQL:** Same semantics as `CREATE UNIQUE INDEX`. SurrealDB unique
indexes also support composite keys.

## Count Index

Optimizes `count()` with `GROUP ALL` — returns instantly without scanning:

```surql
DEFINE INDEX person_count ON TABLE person COUNT;

-- This becomes O(1) instead of O(n)
SELECT count() AS total FROM person GROUP ALL;
```

**When to use:** Dashboard counters, pagination totals, analytics aggregations.

## Full-Text Search Index

### Step 1: Define an Analyzer

```surql
-- Tokenizers: blank, class, camel, punct
-- Filters: ascii, lowercase, uppercase, edgengram(min,max), ngram(min,max), snowball(lang)

DEFINE ANALYZER english TOKENIZERS class FILTERS lowercase, snowball(english);
DEFINE ANALYZER autocomplete TOKENIZERS class FILTERS lowercase, edgengram(2, 10);
DEFINE ANALYZER code_analyzer TOKENIZERS class, camel FILTERS lowercase, ascii;
```

### Step 2: Create the Index

```surql
DEFINE INDEX idx_title ON TABLE article FIELDS title
  FULLTEXT ANALYZER english BM25 HIGHLIGHTS;

DEFINE INDEX idx_body ON TABLE article FIELDS body
  FULLTEXT ANALYZER english BM25;
```

**Note:** In older SurrealDB versions, the syntax was `SEARCH ANALYZER` instead of `FULLTEXT ANALYZER`.
Check the version in use and adjust accordingly.

### Step 3: Query with search::score() and search::highlight()

```surql
SELECT
  title,
  search::score(1) AS relevance,
  search::highlight('<b>', '</b>', 1) AS highlighted_title
FROM article
WHERE title @1@ 'database performance'
ORDER BY relevance DESC;
```

The `@N@` operator matches against the Nth indexed field. `search::score(N)` returns BM25 relevance.

### Testing Analyzers

```surql
RETURN search::analyze("english", "Looking at some running cats");
-- Output: ["look", "at", "some", "run", "cat"]

RETURN search::analyze("autocomplete", "surreal");
-- Output: ["su", "sur", "surr", "surre", "surrea", "surreal"]
```

**Comparison with PostgreSQL:** PostgreSQL uses `tsvector`/`tsquery` with `to_tsvector()` and
`@@` operator. SurrealDB's approach is more declarative — define analyzer + index, then use `@@`
in queries. PostgreSQL has more mature full-text features (dictionaries, thesaurus, phrase search).

---

## Vector / HNSW Index

For approximate nearest-neighbor (ANN) similarity search on embeddings.

```surql
-- Basic HNSW index
DEFINE INDEX idx_embedding ON TABLE document FIELDS embedding
  HNSW DIMENSION 1536;  -- OpenAI ada-002 dimensions

-- With all options
DEFINE INDEX idx_vec ON TABLE item FIELDS embedding
  HNSW DIMENSION 768
  DIST COSINE        -- distance metric: COSINE, EUCLIDEAN, MANHATTAN
  TYPE F32           -- element type: F64, F32, I64, I32, I16
  EFC 150            -- exploration factor (default 150)
  M 12;              -- max links per layer (default 12)
```

**Note:** In older SurrealDB versions, vector indexes used `MTREE`. HNSW replaced it in newer releases.
Check the version in use and adjust accordingly.

### Vector Similarity Search

```surql
LET $query_vec = [0.15, 0.25, 0.35, 0.45];

-- K-nearest neighbors with cosine similarity
SELECT content,
  vector::similarity::cosine(embedding, $query_vec) AS similarity
FROM document
WHERE embedding <~10:COSINE:> $query_vec  -- top 10 nearest
ORDER BY similarity DESC;
```

### Available Vector Functions

```surql
vector::similarity::cosine(a, b)     -- cosine similarity (0 to 1)
vector::distance::euclidean(a, b)    -- L2 distance
vector::distance::manhattan(a, b)    -- L1 distance
vector::magnitude(a)                 -- vector length
vector::normalize(a)                 -- unit vector
vector::dot(a, b)                    -- dot product
```

**Comparison with PostgreSQL:** PostgreSQL requires the `pgvector` extension for vector search.
SurrealDB has it built in. Both support HNSW indexes. pgvector is more battle-tested for
production vector workloads; SurrealDB's implementation is newer but integrated natively.

---

## CONCURRENTLY and DEFER

### CONCURRENTLY: Non-Blocking Index Builds

Build indexes without blocking writes:

```surql
DEFINE INDEX big_index ON TABLE large_table FIELDS data CONCURRENTLY;

-- Monitor progress
INFO FOR INDEX big_index ON large_table;
```

Use for production environments where downtime is unacceptable.

### DEFER: Eventual Consistency for High-Ingestion

Index updates are batched rather than applied per-write:

```surql
DEFINE INDEX title_search ON TABLE blog FIELDS title
  FULLTEXT ANALYZER english BM25 HIGHLIGHTS DEFER;
```

Use during bulk data imports or high-throughput ingestion. The index will catch up asynchronously.

---

## EXPLAIN: Query Plan Analysis

Always verify queries use indexes:

```surql
-- Check if a query uses an index
SELECT * FROM user WHERE email = 'alice@example.com' EXPLAIN FULL;
```

**Good output** (uses index):
```
{ detail: { plan: { index: "idx_email", operator: "=", value: "alice@example.com" }, table: "user" }, operation: "Iterate Index" }
```

**Bad output** (full table scan):
```
{ detail: { table: "user" }, operation: "Iterate Table" }
```

### Common EXPLAIN Patterns

```surql
-- Verify compound index usage
SELECT * FROM product WHERE category = 'electronics' AND price < 100 EXPLAIN;

-- Verify ORDER BY uses index
SELECT * FROM log ORDER BY created DESC EXPLAIN;

-- Verify full-text search index
SELECT * FROM article WHERE title @@ 'database' EXPLAIN;
```

---

## Indexing Best Practices

### DO

- **Index all fields used in WHERE clauses** — without an index, every query scans the entire table
- **Use UNIQUE indexes for natural keys** — email, slug, API key
- **Use COUNT index for frequently counted tables** — dashboards, pagination
- **Use EXPLAIN to verify** — always check your indexes are actually being used
- **Use CONCURRENTLY in production** — don't block writes during index creation
- **Use composite indexes for multi-field queries** — `FIELDS category, price` for `WHERE category = X AND price < Y`

### DON'T

- **Don't over-index** — each index adds write overhead; only index fields that are queried
- **Don't index high-cardinality fields rarely queried** — UUID fields only used for direct lookup by record ID don't need a separate index
- **Don't forget: record ID lookups are free** — `SELECT * FROM user:alice` never needs an index; it's a direct address
- **Don't use FULLTEXT index for exact matches** — use a standard or UNIQUE index instead
- **Don't use DEFER in production unless ingesting** — deferred indexes have stale results during updates
