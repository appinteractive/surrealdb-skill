# Relations and Graphs in SurrealDB

## Record Links (Simple References)

Record links are fields of type `record<table>` that store a direct pointer to another record.
They replace foreign keys and eliminate JOINs.

### Defining and Using Record Links

```surql
DEFINE TABLE post SCHEMAFULL;
DEFINE FIELD title  ON TABLE post TYPE string;
DEFINE FIELD author ON TABLE post TYPE record<user>;

CREATE user:alice SET name = "Alice";
CREATE post:one SET title = "Hello World", author = user:alice;

-- Dot notation traverses the link automatically
SELECT author.name FROM post:one;
-- Result: [{ author: { name: "Alice" } }]

-- FETCH expands the full linked record
SELECT * FROM post FETCH author;
-- Result: [{ id: post:one, title: "Hello World", author: { id: user:alice, name: "Alice" } }]
```

### Comparison with PostgreSQL JOINs

**SurrealDB:**
```surql
SELECT title, author.name, author.email FROM post WHERE author.active = true;
```

**PostgreSQL equivalent:**
```sql
SELECT p.title, u.name, u.email
FROM posts p
JOIN users u ON p.author_id = u.id
WHERE u.active = true;
```

Key differences:
- No JOIN clause needed — record links are native pointers
- Dot notation replaces `table.column` JOIN syntax
- FETCH replaces `SELECT *` with JOIN for expanding related data
- Multiple levels: `post.author.company.name` (no multi-JOIN needed)
- Type-safe: `record<user>` ensures only valid user records are stored

---

## Graph Relations (RELATE)

Graph relations create **edge records** between two nodes. Edges are themselves records stored
in a table, and can carry metadata.

### RELATE Statement

```surql
-- Basic syntax
RELATE @from_record -> @edge_table -> @to_record;

-- With metadata on the edge
RELATE user:alice->follows->user:bob SET
  since = time::now(),
  notifications = true;

-- Returns the edge record:
-- { id: follows:random_id, in: user:alice, out: user:bob, since: ..., notifications: true }
```

### Edge Table Definition

```surql
-- Typed edge table with constraints
DEFINE TABLE follows TYPE RELATION FROM user TO user;
DEFINE FIELD since ON TABLE follows TYPE datetime DEFAULT time::now();
DEFINE FIELD notifications ON TABLE follows TYPE bool DEFAULT true;

-- Edge with multiple valid targets
DEFINE TABLE likes TYPE RELATION IN user OUT post|video|comment;

-- ENFORCED prevents edges to non-existent records
DEFINE TABLE assigned TYPE RELATION IN employee OUT project ENFORCED;
```

### Multiple Relations at Once

```surql
RELATE [user:alice, user:bob]->likes->post:one;
RELATE user:alice->likes->[post:one, post:two, post:three];
```

### Bidirectional Relations

```surql
RELATE city:calgary<->sister_of<->city:daejeon;

-- Prevent duplicate reverse relations
DEFINE FIELD key ON TABLE sister_of VALUE <string>array::sort([in, out]);
DEFINE INDEX only_one ON TABLE sister_of FIELDS key UNIQUE;
```

### Using CONTENT for Rich Edges

```surql
RELATE user:alice->reviewed->product:widget CONTENT {
  rating: 4.5,
  text: "Great product!",
  verified_purchase: true,
  created: time::now()
};
```

---

## Graph Traversal

### Operators

| Operator | Direction | Meaning |
|----------|-----------|---------|
| `->` | Forward | From `in` to `out` (outgoing edges) |
| `<-` | Backward | From `out` to `in` (incoming edges) |
| `<->` | Both | Either direction |

### Basic Traversal

```surql
-- Forward: who does Alice follow?
SELECT ->follows->user.name AS following FROM user:alice;

-- Backward: who follows Alice?
SELECT <-follows<-user.name AS followers FROM user:alice;

-- Bidirectional: all sister cities
SELECT <->sister_of<->city.name AS sisters FROM city:calgary;
```

### Multi-Hop Traversal

```surql
-- Friends of friends
SELECT ->follows->user->follows->user.name AS friends_of_friends FROM user:alice;

-- Product recommendations: "users who bought X also bought Y"
SELECT ->purchased->product<-purchased<-user->purchased->product AS recommended
FROM user:alice;
```

### Filtering Within Traversal

```surql
-- Filter on edge metadata
SELECT ->(follows WHERE since > d'2024-01-01')->user.name AS recent_follows
FROM user:alice;

-- Filter on target node
SELECT ->follows->(user WHERE age > 18).name AS adult_friends
FROM user:alice;

-- Subquery within traversal
SELECT ->(SELECT rating, text FROM reviewed WHERE rating >= 4)->product AS top_reviews
FROM user:alice;

-- ORDER and LIMIT within traversal
SELECT ->(follows ORDER BY since DESC LIMIT 5)->user AS recent
FROM user:alice;
```

### Recursive Traversal (Depth Control)

```surql
-- Exactly 3 hops deep
SELECT @.{3}->follows->user AS third_degree FROM user:alice;

-- 1 to 5 hops
user:alice.{1..5}->follows->user;

-- Unbounded (ALWAYS use TIMEOUT)
SELECT @.{..}->follows->user FROM user:alice TIMEOUT 5s;
```

### Querying Edge Tables Directly

```surql
-- All edges from a specific user
SELECT * FROM follows WHERE in = user:alice;

-- Delete specific edges
DELETE user:alice->follows WHERE out = user:bob RETURN BEFORE;

-- Update edge metadata
UPDATE follows SET notifications = false WHERE in = user:alice AND out = user:bob;
```

---

## Comparison with PostgreSQL Recursive CTEs

### SurrealDB: Friends of Friends

```surql
SELECT
  ->follows->user.name AS direct,
  ->follows->user->follows->user.name AS second_degree,
  ->follows->user->follows->user->follows->user.name AS third_degree
FROM user:alice;
```

### PostgreSQL: Same Query

```sql
-- Direct friends
SELECT u2.name FROM follows f
JOIN users u2 ON f.to_id = u2.id
WHERE f.from_id = 'alice';

-- Friends of friends requires recursive CTE
WITH RECURSIVE friend_chain AS (
  -- Base case: direct friends
  SELECT f.to_id AS user_id, 1 AS depth
  FROM follows f WHERE f.from_id = 'alice'

  UNION ALL

  -- Recursive case
  SELECT f.to_id, fc.depth + 1
  FROM friend_chain fc
  JOIN follows f ON f.from_id = fc.user_id
  WHERE fc.depth < 3
)
SELECT u.name, fc.depth
FROM friend_chain fc
JOIN users u ON u.id = fc.user_id;
```

**Why SurrealDB is better here:**
- Arrow syntax is dramatically more readable than recursive CTEs
- No manual depth tracking — SurrealDB handles it with `@.{1..3}`
- Edge metadata is accessible inline: `->(follows WHERE since > d'2024-01-01')->user`
- Filtering at each hop is natural, not a WHERE clause bolted onto a CTE
- PostgreSQL recursive CTEs are error-prone (infinite loops without proper termination)

---

## When to Use Record Links vs Graph Relations

### Use Record Links (`record<T>`) When:

- The relationship is **one-directional** (post → author)
- There is **no metadata** on the relationship itself
- The relationship is **one-to-one** or **many-to-one**
- Multi-hop traversal is **not needed**
- Performance is critical (direct pointer, no edge table scan)

```surql
DEFINE FIELD author  ON TABLE post TYPE record<user>;
DEFINE FIELD company ON TABLE user TYPE record<company>;
DEFINE FIELD parent  ON TABLE category TYPE option<record<category>>;
```

### Use Graph Relations (`RELATE`) When:

- The relationship is **many-to-many**
- The relationship **carries metadata** (timestamp, weight, type)
- **Multi-hop traversal** is needed (social graphs, recommendation engines)
- **Bidirectional queries** are needed (who follows me? who do I follow?)
- The relationship has its own **lifecycle** (created, updated, deleted independently)

```surql
DEFINE TABLE follows TYPE RELATION FROM user TO user;
DEFINE TABLE reviewed TYPE RELATION FROM user TO product;
DEFINE TABLE member_of TYPE RELATION FROM user TO team;
```

### Hybrid Pattern

Combine both approaches — use record links for ownership and graph relations for interactions:

```surql
-- Record links for ownership
DEFINE FIELD author ON TABLE post TYPE record<user>;
DEFINE FIELD category ON TABLE post TYPE record<category>;

-- Graph relations for interactions
DEFINE TABLE likes TYPE RELATION FROM user TO post;
DEFINE TABLE comments TYPE RELATION FROM user TO post;
RELATE user:alice->likes->post:one;
RELATE user:alice->comments->post:one SET text = "Great post!", created = time::now();
```

---

## Advanced Graph Patterns

### Weighted Edges for Recommendation

```surql
DEFINE TABLE interacted TYPE RELATION FROM user TO product;
DEFINE FIELD weight ON TABLE interacted TYPE float;
DEFINE FIELD type   ON TABLE interacted TYPE "view" | "click" | "purchase";

RELATE user:alice->interacted->product:widget SET weight = 0.1, type = "view";
RELATE user:alice->interacted->product:widget SET weight = 0.5, type = "click";
RELATE user:alice->interacted->product:widget SET weight = 1.0, type = "purchase";

-- Aggregate interaction strength
SELECT out AS product, math::sum(weight) AS score
FROM interacted WHERE in = user:alice
GROUP BY out ORDER BY score DESC LIMIT 10;
```

### Hierarchical/Tree Structures

```surql
DEFINE TABLE reports_to TYPE RELATION FROM employee TO employee;

RELATE employee:alice->reports_to->employee:ceo;
RELATE employee:bob->reports_to->employee:alice;
RELATE employee:charlie->reports_to->employee:alice;

-- Full reporting chain
SELECT @.{1..10}->reports_to->employee.name AS chain FROM employee:charlie;

-- Direct reports
SELECT <-reports_to<-employee.name AS direct_reports FROM employee:alice;
```

### Access Control Graph

```surql
DEFINE TABLE has_role TYPE RELATION FROM user TO role;
DEFINE TABLE has_permission TYPE RELATION FROM role TO permission;

RELATE user:alice->has_role->role:admin;
RELATE role:admin->has_permission->permission:delete_users;

-- Check if user has permission (2-hop traversal)
SELECT ->has_role->role->has_permission->permission
FROM user:alice
WHERE ->has_role->role->has_permission->permission CONTAINS permission:delete_users;
```
