# SurrealDB vs Traditional Databases

Side-by-side comparisons showing why SurrealDB does things differently and when
traditional databases might still be the better choice.

## Record Links vs JOINs

### The Problem in PostgreSQL

Every relationship requires a foreign key column and a JOIN to resolve:

```sql
-- Schema
CREATE TABLE users (id SERIAL PRIMARY KEY, name TEXT);
CREATE TABLE posts (id SERIAL PRIMARY KEY, title TEXT, author_id INT REFERENCES users(id));

-- Query: get post with author name
SELECT p.title, u.name AS author_name
FROM posts p
JOIN users u ON p.author_id = u.id
WHERE p.id = 1;

-- 3-level deep: post -> author -> company
SELECT p.title, u.name, c.name AS company
FROM posts p
JOIN users u ON p.author_id = u.id
JOIN companies c ON u.company_id = c.id
WHERE p.id = 1;
```

### How SurrealDB Solves It

Record links are native pointers — dot notation replaces JOINs:

```surql
-- Schema
DEFINE TABLE user SCHEMAFULL;
DEFINE FIELD name ON TABLE user TYPE string;
DEFINE FIELD company ON TABLE user TYPE record<company>;

DEFINE TABLE post SCHEMAFULL;
DEFINE FIELD title ON TABLE post TYPE string;
DEFINE FIELD author ON TABLE post TYPE record<user>;

-- Query: get post with author name (no JOIN)
SELECT title, author.name FROM post:1;

-- 3-level deep (no multi-table JOIN)
SELECT title, author.name, author.company.name FROM post:1;

-- Expand full records with FETCH
SELECT * FROM post FETCH author, author.company;
```

**Why this matters:**
- Eliminates JOIN complexity — reads like object traversal
- No ON clause mistakes — the link IS the relationship
- Scales to any depth without adding JOIN clauses
- `record<user>` is type-checked at the schema level

**When PostgreSQL JOINs are better:**
- Complex analytical queries with multiple aggregations across tables
- LEFT/RIGHT/CROSS JOIN semantics with nuanced NULL handling
- Decades of query optimizer refinements for complex JOIN trees

---

## Graph Traversals vs Recursive CTEs

### The Problem in PostgreSQL

Finding "friends of friends" requires recursive CTEs — verbose and error-prone:

```sql
-- Schema
CREATE TABLE follows (from_id INT, to_id INT);

-- Friends of friends (depth 2)
WITH RECURSIVE friend_chain AS (
    SELECT f.to_id AS user_id, 1 AS depth
    FROM follows f WHERE f.from_id = 1

    UNION ALL

    SELECT f.to_id, fc.depth + 1
    FROM friend_chain fc
    JOIN follows f ON f.from_id = fc.user_id
    WHERE fc.depth < 2  -- must manually limit depth
)
SELECT DISTINCT u.name, fc.depth
FROM friend_chain fc
JOIN users u ON u.id = fc.user_id;
```

### How SurrealDB Solves It

Graph traversal is built into the query language:

```surql
-- Friends of friends (one line)
SELECT ->follows->user->follows->user.name AS friends_of_friends FROM user:alice;

-- With depth control
SELECT @.{1..3}->follows->user.name AS network FROM user:alice;

-- Filter at each hop
SELECT ->(follows WHERE since > d'2024-01-01')->user->(follows)->user.name
FROM user:alice;

-- Edge metadata is accessible inline
SELECT ->(follows WHERE notifications = true)->user.name FROM user:alice;
```

**Why this matters:**
- Arrow syntax is 10x more readable than recursive CTEs
- No manual depth tracking — `@.{1..3}` handles it
- Filtering at each traversal hop is natural
- Edge data (metadata) is a first-class concept
- No risk of infinite loops from missing termination conditions

**When PostgreSQL is better:**
- You need UNION semantics (combining traversal results with other queries)
- Your graph is very deep and you need fine-grained cycle detection
- PostgreSQL AGE extension provides property graph support with Cypher queries

---

## Schema Flexibility

### SQLite: Everything is Flexible (Too Flexible)

```sql
-- SQLite uses type affinity, not strict types
CREATE TABLE user (name TEXT, age INTEGER);
INSERT INTO user VALUES ('Alice', 'not a number');  -- silently accepted!
SELECT typeof(age) FROM user;  -- returns "text" for that row
```

### PostgreSQL: Everything is Strict

```sql
CREATE TABLE user (
    name TEXT NOT NULL,
    age INTEGER,
    metadata JSONB  -- flexible, but separate query syntax
);

-- Strict fields enforced
INSERT INTO user (name, age) VALUES ('Alice', 'text');  -- ERROR

-- JSONB requires different operators
SELECT metadata->>'key' FROM user;
SELECT * FROM user WHERE metadata @> '{"role": "admin"}';
```

### SurrealDB: Choose Per Table, Mix Per Field

```surql
-- Strict table
DEFINE TABLE user SCHEMAFULL;
DEFINE FIELD name ON TABLE user TYPE string;
DEFINE FIELD age  ON TABLE user TYPE int;

-- Flexible sub-object within strict table
DEFINE FIELD metadata ON TABLE user FLEXIBLE TYPE object;
DEFINE FIELD metadata.role ON TABLE user TYPE string;  -- this sub-field IS enforced
-- Other metadata.* fields are accepted freely

-- Validation beyond types
DEFINE FIELD email ON TABLE user TYPE string ASSERT string::is_email($value);
DEFINE FIELD status ON TABLE user TYPE "active" | "suspended" | "deleted";
```

**Why this matters:**
- Hybrid approach: strict where it matters, flexible where needed
- No JSONB column with separate query syntax — nested objects are native
- `FLEXIBLE TYPE object` lets specific sub-fields be enforced while allowing others
- Literal types (`"active" | "suspended"`) replace PostgreSQL ENUMs with no migration hassle
- `ASSERT` supports arbitrary expressions, not just SQL CHECK constraints

---

## Embedded Mode vs SQLite

| Aspect | SurrealDB Embedded | SQLite |
|--------|-------------------|--------|
| **Binary size** | ~20-40MB | ~1MB |
| **Language** | Rust-native, WASM for JS | C with bindings |
| **Data model** | Relational + Document + Graph | Relational only |
| **Concurrency** | MVCC, snapshot isolation | WAL mode (concurrent reads, single writer) |
| **Graph queries** | Native `->edge->node` | Recursive CTEs only |
| **Real-time** | LIVE SELECT | Not available |
| **Schema** | SCHEMAFULL or SCHEMALESS | Type affinity (weak typing) |
| **Maturity** | Young (v1.0 in 2023) | Decades of production use |
| **Ecosystem** | Growing | Most deployed DB in the world |
| **Browser** | Via WASM (IndexedDB backend) | Via WASM (sql.js) |

**Choose SurrealDB Embedded when:**
- The application needs graph queries or document flexibility
- Real-time change notifications are required
- Multi-model data (relational + document + graph) in one engine
- Schema needs to evolve rapidly

**Choose SQLite when:**
- Minimal binary footprint is critical
- The workload is purely relational
- Maximum ecosystem compatibility is needed
- Battle-tested reliability is the top priority

---

## Real-Time: LIVE SELECT vs PostgreSQL LISTEN/NOTIFY

### PostgreSQL: Manual Trigger + String Payload

```sql
-- Step 1: Create a trigger function
CREATE OR REPLACE FUNCTION notify_user_change()
RETURNS TRIGGER AS $$
BEGIN
    PERFORM pg_notify('user_changes',
        json_build_object('action', TG_OP, 'id', NEW.id)::text
    );
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Step 2: Attach trigger
CREATE TRIGGER user_change_trigger
AFTER INSERT OR UPDATE OR DELETE ON users
FOR EACH ROW EXECUTE FUNCTION notify_user_change();

-- Step 3: Listen (in application code)
LISTEN user_changes;
-- Receives: {"action": "INSERT", "id": 42}  (string, max 8000 bytes)
```

### SurrealDB: One Statement

```surql
-- That's it. Full record data pushed over WebSocket.
LIVE SELECT * FROM user WHERE active = true;
```

| Feature | SurrealDB | PostgreSQL |
|---------|-----------|------------|
| Setup complexity | 1 statement | Trigger function + trigger + LISTEN |
| Payload | Full record object | String only (max 8KB) |
| Filtering | WHERE clause at DB level | Application-level only |
| Transport | WebSocket (built-in) | PostgreSQL wire protocol |
| Diff mode | Native JSON Patch | Manual implementation |
| Multi-node | Single-node only (for now) | Works in clusters |

**When PostgreSQL is better:**
- Multi-node clustering with real-time (SurrealDB LIVE SELECT is single-node only)
- Production systems that need Debezium/CDC + Kafka for event streaming at scale
- Established team expertise with PostgreSQL tooling

---

## Multi-Model: One Engine vs Extensions

### PostgreSQL: Bolt-On Extensions

```sql
-- Relational (native)
SELECT * FROM users JOIN orders ON users.id = orders.user_id;

-- Document (JSONB extension syntax)
SELECT metadata->>'role' FROM users WHERE metadata @> '{"active": true}';

-- Graph (Apache AGE extension, Cypher syntax)
SELECT * FROM cypher('graph', $$ MATCH (u:User)-[:FOLLOWS]->(f:User) RETURN f $$) AS (f agtype);

-- Vector (pgvector extension)
SELECT * FROM items ORDER BY embedding <=> '[0.1, 0.2, 0.3]' LIMIT 10;

-- Time-series (TimescaleDB extension)
SELECT time_bucket('1 hour', time) AS hour, avg(value) FROM metrics GROUP BY hour;
```

Each extension has different syntax, configuration, and limitations.

### SurrealDB: One Query Language

```surql
-- Relational
SELECT title, author.name FROM post;

-- Document (native nested objects)
SELECT metadata.role FROM user WHERE metadata.active = true;

-- Graph (arrow operators)
SELECT ->follows->user.name FROM user:alice;

-- Vector (HNSW index)
SELECT * FROM item WHERE embedding <~10:COSINE:> $query_vec;

-- Time-series (array IDs + computed views)
DEFINE TABLE hourly_metrics AS
  SELECT math::mean(value) AS avg, time::floor(ts, 1h) AS hour
  FROM metric GROUP BY hour;
```

All use SurrealQL. One permission system. One transaction engine.

**Why this matters:**
- No extension installation, version conflicts, or compatibility matrices
- One query language for all data shapes
- Permissions apply uniformly across models
- Transactions span relational, document, and graph operations atomically

**When PostgreSQL extensions are better:**
- Each extension is individually more mature (pgvector, PostGIS, TimescaleDB)
- Larger community, more documentation, more production experience
- Better tooling (pgAdmin, pg_dump, logical replication)

---

## Summary: When to Choose What

| Scenario | Best Choice | Why |
|----------|-------------|-----|
| Social network with graph queries | **SurrealDB** | Native graph traversal, arrow syntax |
| Real-time collaborative app | **SurrealDB** | LIVE SELECT, built-in WebSocket |
| Mixed document + relational data | **SurrealDB** | Multi-model in one engine |
| Mobile/edge embedded DB | **SurrealDB or SQLite** | Depends on data model needs |
| Heavy analytical workloads | **PostgreSQL** | Mature optimizer, parallel query |
| Enterprise with compliance needs | **PostgreSQL** | Decades of audit, tooling, expertise |
| Minimal footprint CLI tool | **SQLite** | 1MB binary, zero configuration |
| Browser-based offline app | **SurrealDB** | WASM + IndexedDB backend |
| High-throughput event streaming | **PostgreSQL + Kafka** | Mature CDC pipeline |
| Rapid prototyping | **SurrealDB** | SCHEMALESS + built-in auth + real-time |
