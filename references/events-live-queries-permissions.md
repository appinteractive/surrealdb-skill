# Events, Live Queries, and Permissions

## DEFINE EVENT

Database-level triggers that execute SurrealQL on data changes.

### Syntax

```surql
DEFINE EVENT @name ON TABLE @table
  [ASYNC [RETRY @n] [MAXDEPTH @n]]
  WHEN @condition
  THEN @action;
```

### Available Variables in Events

| Variable | Description |
|----------|-------------|
| `$event` | Event type: `"CREATE"`, `"UPDATE"`, or `"DELETE"` |
| `$before` | Record state before the change (NONE on CREATE) |
| `$after` | Record state after the change (NONE on DELETE) |
| `$value` | The record itself |
| `$input` | The input data provided by the user |

### Examples

**Audit logging:**
```surql
DEFINE EVENT audit_email ON TABLE user
  WHEN $before.email != $after.email
  THEN (
    CREATE audit_log SET
      table = "user",
      record = $value.id,
      field = "email",
      old_value = $before.email ?? '',
      new_value = $after.email ?? '',
      changed_at = time::now()
  );
```

**Cascade notifications:**
```surql
DEFINE EVENT new_comment ON TABLE comment
  WHEN $event = "CREATE"
  THEN {
    LET $post = (SELECT author FROM post WHERE id = $after.post);
    CREATE notification SET
      user = $post[0].author,
      type = "new_comment",
      message = "Someone commented on your post",
      read = false,
      created = time::now();
  };
```

**Multi-action event:**
```surql
DEFINE EVENT order_placed ON TABLE order
  WHEN $event = "CREATE"
  THEN {
    UPDATE inventory SET stock -= $after.quantity WHERE id = $after.product;
    RELATE $after.customer->purchased->$after.product SET
      quantity = $after.quantity,
      ordered_at = time::now();
    CREATE log SET action = "order_placed", order = $after.id;
  };
```

### ASYNC Events

Execute outside the triggering transaction (non-blocking):

```surql
DEFINE EVENT send_welcome ON TABLE user
  ASYNC RETRY 3 MAXDEPTH 5
  WHEN $event = "CREATE"
  THEN {
    -- Long-running: send email, call external API, etc.
    CREATE email_queue SET
      to = $after.email,
      template = "welcome",
      scheduled = time::now();
  };
```

- `RETRY N` — retry up to N times on failure
- `MAXDEPTH N` (0-16, default 3) — limits cascading event triggers to prevent infinite loops

### Important Notes

- Events execute **without permission checks** — even when triggered by authenticated users
- Events triggered by a transaction only execute if the transaction **commits successfully**
- Use `MAXDEPTH` to prevent infinite event chains (event A triggers event B triggers event A...)

**Comparison with PostgreSQL:** PostgreSQL triggers (`CREATE TRIGGER ... AFTER INSERT`) are similar
but use PL/pgSQL functions. SurrealDB events use SurrealQL directly — no separate language. ASYNC
events have no PostgreSQL equivalent; PostgreSQL triggers are always synchronous within the
transaction. For async behavior in PostgreSQL, use `pg_notify` + external worker.

---

## LIVE SELECT

Real-time subscriptions that push changes over WebSocket.

### Basic Usage

```surql
-- Subscribe to all changes on a table
LIVE SELECT * FROM person;
-- Returns a UUID: u'cf447091-9463-4d75-b32a-08513eb2a07c'

-- With filtering (only matching changes are pushed)
LIVE SELECT * FROM person WHERE age > 18;

-- Specific fields only
LIVE SELECT name, email FROM person;

-- With FETCH for related records
LIVE SELECT * FROM post WHERE published = true FETCH author;

-- DIFF mode: JSON Patch format (minimal bandwidth)
LIVE SELECT DIFF FROM person;

-- Kill a subscription
KILL u'cf447091-9463-4d75-b32a-08513eb2a07c';
```

### Notification Format

On **CREATE/UPDATE**, the full record (or diff) is pushed:
```json
{ "action": "CREATE", "result": { "id": "person:alice", "name": "Alice", "age": 30 } }
```

On **DELETE**, only the record ID is sent:
```json
{ "action": "DELETE", "result": { "id": "person:alice" } }
```

### Limitations

- Requires **WebSocket** connection (not available over HTTP)
- Currently **single-node only** (multi-node support in development)
- Only publishes for **committed transactions** (no partial notifications)

### Comparison with PostgreSQL LISTEN/NOTIFY

| Feature | SurrealDB LIVE SELECT | PostgreSQL LISTEN/NOTIFY |
|---------|----------------------|--------------------------|
| Setup | One statement | Trigger + NOTIFY function |
| Payload | Full record data | String only (max 8000 bytes) |
| Filtering | WHERE clause at DB level | Application-level only |
| Transport | WebSocket (built-in) | PostgreSQL protocol |
| Diff mode | Native JSON Patch | Manual implementation |
| Multi-node | Single-node only (for now) | Works in clusters |
| Scalability | Limited by single-node | Mature, battle-tested |

For production real-time at scale, PostgreSQL users typically add Debezium/CDC + Kafka.
SurrealDB aims to handle it natively but is still single-node for live queries.

---

## Permissions and Access Control

### DEFINE ACCESS (Authentication)

#### Record-Level Access (User Signup/Signin)

```surql
DEFINE ACCESS user_access ON DATABASE TYPE RECORD
  SIGNUP (
    CREATE user SET
      email = $email,
      pass = crypto::argon2::generate($pass),
      created_at = time::now()
  )
  SIGNIN (
    SELECT * FROM user
    WHERE email = $email
    AND crypto::argon2::compare(pass, $pass)
  )
  DURATION FOR TOKEN 15m, FOR SESSION 12h;
```

#### JWT Access

```surql
DEFINE ACCESS api_access ON DATABASE TYPE JWT
  ALGORITHM HS256 KEY "your-secret-key";

-- With custom authenticate logic
DEFINE ACCESS custom_jwt ON DATABASE TYPE RECORD
  WITH JWT ALGORITHM HS512 KEY 'secret'
  AUTHENTICATE {
    IF $auth.id { RETURN $auth.id }
    ELSE IF $token.email {
      RETURN SELECT * FROM user WHERE email = $token.email
    };
  };
```

#### Bearer Access

```surql
DEFINE ACCESS bearer ON DATABASE TYPE BEARER FOR USER;
```

### Authentication Levels

| Level | Scope | Access |
|-------|-------|--------|
| Root | Global | All namespaces, databases, tables |
| Namespace | One namespace | All databases within the namespace |
| Database | One database | Governed by table PERMISSIONS |
| Record | One database | Governed by table PERMISSIONS + `$auth` context |

### Table-Level Permissions

```surql
DEFINE TABLE post SCHEMAFULL
  PERMISSIONS
    FOR select WHERE published = true OR author = $auth.id
    FOR create WHERE $auth.id IS NOT NONE
    FOR update WHERE author = $auth.id
    FOR delete WHERE author = $auth.id OR $auth.role = "admin";

-- PERMISSIONS NONE: deny all (default when not specified)
DEFINE TABLE secret PERMISSIONS NONE;

-- PERMISSIONS FULL: allow all
DEFINE TABLE public_data PERMISSIONS FULL;
```

### Field-Level Permissions

```surql
DEFINE FIELD email ON TABLE user
  PERMISSIONS
    FOR select WHERE id = $auth.id OR $auth.role = "admin"
    FOR update WHERE id = $auth.id;

-- Hide password hash from all queries
DEFINE FIELD pass ON TABLE user
  PERMISSIONS FOR select NONE;
```

### Key Auth Variables

| Variable | Description |
|----------|-------------|
| `$auth` | The authenticated user's full record |
| `$auth.id` | The authenticated user's record ID |
| `$token` | JWT claims (custom fields from the token) |
| `$access` | Name of the access method used to authenticate |
| `$session` | Session metadata |

### Permission Patterns

**Multi-tenant isolation:**
```surql
DEFINE TABLE document SCHEMAFULL
  PERMISSIONS
    FOR select, create, update, delete
      WHERE tenant = $auth.tenant;
```

**Role-based access:**
```surql
DEFINE TABLE admin_settings SCHEMAFULL
  PERMISSIONS
    FOR select WHERE $auth.role IN ["admin", "superadmin"]
    FOR update WHERE $auth.role = "superadmin"
    FOR create, delete NONE;
```

**Graph edge permissions:**
```surql
DEFINE TABLE assigned_to SCHEMAFULL TYPE RELATION IN tag OUT sticky
  PERMISSIONS
    FOR create, select, update, delete
      WHERE in.owner = $auth.id AND out.author = $auth.id;
```

### Important Notes

- **Default permission is NONE** — tables without explicit PERMISSIONS block all non-root access
- Permissions are **not checked** for root, namespace, or database-level authentication
- Permissions are **only evaluated** for record-level (user) authentication
- Events execute **without permission checks** even when triggered by authenticated users
- Use `$auth` to create context-aware row-level security without any middleware
