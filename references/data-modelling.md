# Data Modelling in SurrealDB

## DEFINE TABLE

### Schema Modes

```surql
-- SCHEMAFULL: only explicitly defined fields accepted (recommended for production)
DEFINE TABLE user SCHEMAFULL;

-- SCHEMALESS: any fields accepted, defined fields still enforce types (default)
DEFINE TABLE log SCHEMALESS;
```

**In newer SurrealDB versions**, inserting undefined fields into a SCHEMAFULL table returns an error
(previously they were silently dropped). Check the version in use for exact behavior.

### Table Types

```surql
DEFINE TABLE person TYPE NORMAL;                            -- only normal records (no relations)
DEFINE TABLE follows TYPE RELATION FROM user TO user;       -- only graph edges
DEFINE TABLE follows TYPE RELATION IN user OUT post|video;  -- union of target tables
DEFINE TABLE anything TYPE ANY;                             -- both normal and relational (default)

-- ENFORCED prevents relations to non-existent records
DEFINE TABLE assigned_to TYPE RELATION IN tag OUT sticky ENFORCED;
```

### Computed Table Views

Auto-maintained materialized aggregations:

```surql
DEFINE TABLE avg_product_review TYPE NORMAL AS
  SELECT count() AS number_of_reviews,
         math::mean(<float> rating) AS avg_review,
         ->product.id AS product_id
  FROM review
  GROUP BY product_id;
```

**Comparison with PostgreSQL:** PostgreSQL requires `CREATE MATERIALIZED VIEW` with manual
`REFRESH MATERIALIZED VIEW`. SurrealDB views update automatically on data changes.

### DROP Tables (Event Sourcing Pattern)

Prevent storing raw records — only computed views survive:

```surql
DEFINE TABLE reading DROP;
DEFINE TABLE daily_totals AS
  SELECT math::sum(value) AS total, date FROM reading GROUP BY date;

-- Inserts feed the view, but raw `reading` records are discarded
CREATE reading SET value = 42, date = time::now();
```

### CHANGEFEED

Track all modifications for CDC-style integrations:

```surql
DEFINE TABLE user CHANGEFEED 3d;                   -- keep 3 days of changes
DEFINE TABLE user CHANGEFEED 3d INCLUDE ORIGINAL;  -- include pre-change state
```

### Idempotent Schema Migrations

```surql
DEFINE TABLE user OVERWRITE SCHEMAFULL;           -- always recreate
DEFINE INDEX idx_email IF NOT EXISTS ON user FIELDS email UNIQUE;  -- skip if exists
```

---

## DEFINE FIELD

### Primitive Types

```surql
DEFINE FIELD email    ON TABLE user TYPE string;
DEFINE FIELD age      ON TABLE user TYPE int;
DEFINE FIELD score    ON TABLE user TYPE float;
DEFINE FIELD balance  ON TABLE user TYPE decimal;    -- arbitrary precision
DEFINE FIELD active   ON TABLE user TYPE bool;
DEFINE FIELD created  ON TABLE user TYPE datetime;
DEFINE FIELD ttl      ON TABLE user TYPE duration;
DEFINE FIELD data     ON TABLE user TYPE bytes;
DEFINE FIELD uid      ON TABLE user TYPE uuid;
```

### Optional Fields

```surql
DEFINE FIELD biography ON TABLE user TYPE option<string>;   -- can be NONE
DEFINE FIELD avatar    ON TABLE user TYPE option<bytes>;
```

### Record References (Links)

```surql
DEFINE FIELD author ON TABLE post TYPE record<user>;              -- required link
DEFINE FIELD author ON TABLE post TYPE option<record<user>>;      -- nullable link
DEFINE FIELD author ON TABLE post TYPE record<user|org>;          -- union of tables
DEFINE FIELD tags   ON TABLE post TYPE array<record<tag>>;        -- array of links
DEFINE FIELD friends ON TABLE person TYPE option<array<record<person>>>;
```

### Collections

```surql
DEFINE FIELD roles ON TABLE user TYPE array<string>;  -- ordered, allows duplicates
DEFINE FIELD tags  ON TABLE post TYPE set<string>;    -- ordered, deduplicated
```

### Union and Literal Types

```surql
-- Union type
DEFINE FIELD user_id ON TABLE user TYPE uuid | int;

-- Literal types (enum-like)
DEFINE FIELD size ON TABLE product TYPE "small" | "medium" | "large";

-- Complex literal union
DEFINE FIELD filter ON TABLE settings TYPE
  "None"
  | { type: "Ascii" }
  | { type: "Ngram", from: int, to: int };
```

**Comparison with PostgreSQL:** PostgreSQL uses `CREATE TYPE size AS ENUM ('small','medium','large')`.
SurrealDB literals are inline — no separate type definition needed. Complex tagged unions like the
`filter` example above have no PostgreSQL equivalent without JSONB.

### Nested Objects (Dot Notation)

```surql
DEFINE FIELD address         ON TABLE user TYPE object;
DEFINE FIELD address.street  ON TABLE user TYPE string;
DEFINE FIELD address.city    ON TABLE user TYPE string;
DEFINE FIELD address.zip     ON TABLE user TYPE string;

-- Array element types
DEFINE FIELD scores[0] ON TABLE test TYPE datetime;
DEFINE FIELD scores[1] ON TABLE test TYPE int;
```

### FLEXIBLE Keyword (Schemaless Within Schemafull)

Allow arbitrary sub-fields within a specific object field on a SCHEMAFULL table:

```surql
DEFINE TABLE user SCHEMAFULL;
DEFINE FIELD name     ON TABLE user TYPE string;        -- strictly enforced
DEFINE FIELD metadata ON TABLE user FLEXIBLE TYPE object; -- schemaless sub-object
DEFINE FIELD metadata.user_id ON TABLE user TYPE int;    -- this sub-field IS enforced
-- Other metadata.* sub-fields are accepted without validation
```

**When to use:** API response caching, third-party webhook payloads, user-defined attributes —
anywhere the exact shape varies but certain fields must be guaranteed.

### DEFAULT Values

```surql
DEFINE FIELD locked  ON TABLE user TYPE bool DEFAULT false;
DEFINE FIELD created ON TABLE user TYPE datetime DEFAULT time::now();

-- DEFAULT ALWAYS: reapplied on every CREATE and UPDATE
DEFINE FIELD updated ON TABLE user TYPE datetime DEFAULT ALWAYS time::now();
DEFINE FIELD tags    ON TABLE post TYPE array<object> DEFAULT ALWAYS [];
```

### VALUE Clause (Computed Fields)

Evaluated on every CREATE/UPDATE:

```surql
DEFINE FIELD updated   ON TABLE user VALUE time::now();
DEFINE FIELD email     ON TABLE user TYPE string VALUE string::lowercase($value);
DEFINE FIELD full_name ON TABLE person VALUE first_name + ' ' + last_name;
```

**Comparison with PostgreSQL:** PostgreSQL uses `GENERATED ALWAYS AS (expr) STORED` for computed
columns, but these cannot reference `now()` or other volatile functions. SurrealDB VALUE clauses
can use any expression including time functions.

### READONLY Fields

```surql
DEFINE FIELD created ON TABLE resource VALUE time::now() READONLY;
-- Cannot be changed after initial creation
```

### ASSERT (Validation)

```surql
DEFINE FIELD email ON TABLE user TYPE string
  ASSERT string::is_email($value);

DEFINE FIELD countrycode ON TABLE user TYPE string
  ASSERT $value = /[A-Z]{3}/;

DEFINE FIELD permissions ON TABLE acl TYPE array
  ASSERT array::len($value) > 0
    AND $value ALLINSIDE ["create", "read", "write", "delete"];

-- Block-style with THROW for custom error messages
DEFINE FIELD num ON TABLE data TYPE int ASSERT {
  IF $input % 2 = 0 { RETURN true }
  ELSE { THROW "Number must be even" }
};
```

**Comparison with PostgreSQL:** PostgreSQL uses `CHECK` constraints which are limited to SQL
expressions. SurrealDB ASSERT supports arbitrary logic including regex, array operations, and
custom error messages with THROW.

### REFERENCE (Foreign Key Behavior)

```surql
DEFINE FIELD parent ON TABLE child TYPE record<parent> REFERENCE ON DELETE REJECT;   -- prevent deletion
DEFINE FIELD user   ON TABLE post  TYPE record<user>   REFERENCE ON DELETE CASCADE;  -- delete post too
DEFINE FIELD author ON TABLE comment TYPE record<user> REFERENCE ON DELETE IGNORE;   -- keep dangling
DEFINE FIELD owner  ON TABLE doc    TYPE record<user>  REFERENCE ON DELETE UNSET;    -- set to NONE

-- Custom expression
DEFINE FIELD author ON TABLE post TYPE record<user>
  REFERENCE ON DELETE THEN (UPDATE $this SET author = user:system);
```

---

## Record IDs (Thing Notation)

Every record has a `table:identifier` composite ID. This is the foundation of SurrealDB's
data model — records are directly addressable without a lookup query.

### ID Generation Strategies

```surql
-- Auto-generated random (20-char alphanumeric, default)
CREATE user;                          -- user:ezs644u19mae2p68404j

-- ULID (lexicographically sortable by time)
CREATE log:ulid() SET message = "started";

-- UUID v7 (time-ordered)
CREATE event:uuid() SET type = "click";

-- Custom string ID (natural key)
CREATE person:tobie SET name = "Tobie";
CREATE company:surrealdb SET name = "SurrealDB";

-- Numeric ID
CREATE temperature:17493 SET celsius = 37.5;

-- Backtick for special characters
CREATE article:`8424486b-85b3-4448-ac8d-5d51083391c7`;
```

### Array-Based Composite IDs

Ideal for time-series and range queries:

```surql
CREATE weather:['London', d'2025-02-13T05:00:00Z'] SET temperature = 5.7;
CREATE weather:['Berlin', d'2025-02-13T05:00:00Z'] SET temperature = 2.1;

-- Range query: all London weather
SELECT * FROM weather:['London', NONE]..=['London', time::now()];
```

**Comparison with SQLite/PostgreSQL:** Traditional databases require composite primary keys
(`PRIMARY KEY (city, timestamp)`) and WHERE clauses for range queries. SurrealDB's array IDs
enable direct range access by ID prefix, which is inherently indexed.

### Record ID Ranges

```surql
SELECT * FROM person:1..1000;          -- numeric range
SELECT * FROM person:'a'..='m';        -- string range (inclusive end)
```

### Auto-Increment Pattern

```surql
BEGIN TRANSACTION;
UPSERT counter:person SET num += 1;
CREATE type::record("person", counter:person.num);
COMMIT TRANSACTION;
```

### Programmatic ID Construction

```surql
RETURN type::record("person", "tobie");  -- person:tobie
RETURN record::id(person:tobie);         -- "tobie"
RETURN record::tb(person:tobie);         -- "person"
```

---

## Schema Design Patterns

### Pattern: Hybrid Schema (Recommended Starting Point)

```surql
-- Strict table with one flexible field for extensibility
DEFINE TABLE product SCHEMAFULL;
DEFINE FIELD name     ON TABLE product TYPE string;
DEFINE FIELD price    ON TABLE product TYPE decimal;
DEFINE FIELD category ON TABLE product TYPE string;
DEFINE FIELD attrs    ON TABLE product FLEXIBLE TYPE object;  -- vendor-specific attributes
```

### Pattern: Soft Deletes

```surql
DEFINE FIELD deleted_at ON TABLE user TYPE option<datetime>;
DEFINE TABLE active_users AS
  SELECT * FROM user WHERE deleted_at IS NONE;
```

### Pattern: Versioned Records

```surql
-- Use array IDs for version tracking
CREATE doc:['readme', 1] SET content = "v1 content", created = time::now();
CREATE doc:['readme', 2] SET content = "v2 content", created = time::now();

-- Get latest version
SELECT * FROM doc:['readme', NONE]..=['readme', 99999] ORDER BY id DESC LIMIT 1;
```
