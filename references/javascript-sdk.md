# SurrealDB JavaScript/TypeScript SDK

> Examples target the `surrealdb` npm package v2+. SDK APIs change between major versions —
> verify method signatures against the installed version.

## Installation

```bash
npm install surrealdb
```

## Connection Setup

### WebSocket (Stateful — Recommended)

```typescript
import { Surreal } from "surrealdb";

const db = new Surreal();
await db.connect("wss://localhost:8000");
await db.use({ namespace: "myapp", database: "production" });
await db.signin({ username: "root", password: "secret" });
```

### HTTP (Stateless)

```typescript
await db.connect("https://localhost:8000");
```

| Transport | Stateful | Live Queries | Session | Use Case |
|-----------|----------|-------------|---------|----------|
| WebSocket | Yes | Yes | Persistent | Real-time apps, long-lived connections |
| HTTP | No | No | Per-request | Serverless, edge functions, REST APIs |

### Embedded Protocols

```typescript
await db.connect("mem://");        // in-memory
await db.connect("indxdb://mydb"); // browser IndexedDB
await db.connect("rocksdb://path"); // file-system (Node.js)
```

### Connection with Reconnection

```typescript
await db.connect("wss://localhost:8000", {
    namespace: "myapp",
    database: "production",
    authentication: { username: "root", password: "secret" },
    reconnect: {
        enabled: true,
        attempts: -1,              // unlimited retries
        retryDelay: 1000,          // initial delay (ms)
        retryDelayMax: 30000,      // max delay (ms)
        retryDelayMultiplier: 2,   // exponential backoff
        retryDelayJitter: 0.1,     // 10% jitter
    }
});
```

### Connection Status Monitoring

```typescript
console.log(db.status);       // "disconnected" | "connecting" | "connected" | "reconnecting"
console.log(db.isConnected);  // boolean

db.subscribe('connected', () => console.log('Connected'));
db.subscribe('disconnected', () => console.log('Disconnected'));
```

---

## Authentication

```typescript
// Root
await db.signin({ username: "root", password: "root" });

// Namespace-level
await db.signin({ namespace: "myapp", username: "ns_admin", password: "pass" });

// Database-level
await db.signin({ namespace: "myapp", database: "prod", username: "db_admin", password: "pass" });

// Record-level signup
const tokens = await db.signup({
    namespace: "myapp",
    database: "prod",
    access: "user_access",
    variables: { email: "user@example.com", password: "secret" }
});

// Record-level signin
const tokens = await db.signin({
    namespace: "myapp",
    database: "prod",
    access: "user_access",
    variables: { email: "user@example.com", password: "secret" }
});

// Use access token
await db.authenticate(tokens.access);

// Refresh token
const newTokens = await db.authenticate({ access: tokens.access, refresh: tokens.refresh });

// Invalidate (logout)
await db.invalidate();
```

---

## CRUD Operations

### Create

```typescript
import { Table, RecordId } from "surrealdb";

// Create with auto-generated ID
const users = await db.create<User>(new Table("user")).content({
    name: "Alice",
    email: "alice@example.com",
    age: 30,
});

// Create with specific ID
const alice = await db.create<User>(new RecordId("user", "alice")).content({
    name: "Alice",
    email: "alice@example.com",
    age: 30,
});
```

### Select

```typescript
// Select all
const allUsers = await db.select<User>(new Table("user"));

// Select one
const alice = await db.select<User>(new RecordId("user", "alice"));

// Select with fields
const names = await db.select<User>(new Table("user")).fields("name", "age");

// Select range
import { RecordIdRange, BoundIncluded, BoundExcluded } from "surrealdb";
const range = new RecordIdRange("user", new BoundIncluded(1), new BoundExcluded(100));
const ranged = await db.select<User>(range);
```

### Update

```typescript
// Full replace
const replaced = await db.update<User>(new RecordId("user", "alice")).content({
    name: "Alice Updated",
    email: "alice-new@example.com",
    age: 31,
});

// Merge (partial update)
const merged = await db.update<User>(new RecordId("user", "alice")).merge({
    age: 31,
});

// JSON Patch
const patched = await db.update<User>(new RecordId("user", "alice")).patch([
    { op: "replace", path: "/age", value: 31 },
    { op: "add", path: "/skills", value: ["typescript", "rust"] },
]);
```

### Insert (Bulk)

```typescript
// Single
const product = await db.insert<Product>(new Table("product"), {
    name: "Widget",
    price: 9.99,
});

// Bulk
const products = await db.insert<Product>(new Table("product"), [
    { name: "Widget A", price: 9.99 },
    { name: "Widget B", price: 14.99 },
    { name: "Widget C", price: 19.99 },
]);
```

### Upsert

```typescript
const user = await db.upsert<User>(new RecordId("user", "alice")).content({
    name: "Alice",
    email: "alice@example.com",
    age: 30,
});
```

### Delete

```typescript
await db.delete(new RecordId("user", "alice"));
await db.delete(new Table("user"));  // delete all
```

### Relate (Graph Edges)

```typescript
const edge = await db.relate(
    new RecordId("user", "alice"),
    "follows",
    new RecordId("user", "bob"),
    { since: new Date(), notifications: true }
);
```

---

## Raw Queries

### Simple Query with Parameters

```typescript
const [users] = await db
    .query("SELECT * FROM user WHERE age > $min_age", { min_age: 18 })
    .collect<[User[]]>();
```

### Multi-Statement Query

```typescript
const [created, allUsers] = await db
    .query(`
        CREATE user CONTENT $data;
        SELECT * FROM user;
    `, { data: { name: "Alice", age: 30, email: "alice@example.com" } })
    .collect<[User, User[]]>();
```

### Streaming Large Results

```typescript
const stream = db.query("SELECT * FROM large_table").stream<User>();
for await (const frame of stream) {
    if (frame.isValue()) console.log("Record:", frame.value);
    if (frame.isDone()) console.log("Stats:", frame.stats);
}
```

### Response Metadata

```typescript
const [response] = await db.query("SELECT * FROM user").responses<[User[]]>();
if (response.success) {
    console.log("Results:", response.result);
    console.log("Execution time:", response.stats);
} else {
    console.error("Query failed:", response.error);
}
```

---

## Live Queries

### Async Iterator Pattern

```typescript
import { Table, RecordId } from "surrealdb";

interface User {
    id: RecordId<"user">;
    name: string;
    age: number;
}

const subscription = await db.live<User>(new Table("user"));

for await (const notification of subscription) {
    switch (notification.action) {
        case "CREATE":
            console.log("New user:", notification.result);
            break;
        case "UPDATE":
            console.log("Updated:", notification.result);
            break;
        case "DELETE":
            console.log("Deleted:", notification.result);
            break;
    }
}
```

### Callback Pattern

```typescript
const subscription = await db.live<User>(new Table("user"));
subscription.subscribe((notification) => {
    console.log("Change:", notification.action, notification.result);
});
```

### Filtered Subscription (via Raw Query)

```typescript
// Use raw LIVE SELECT for filtered subscriptions
const [queryUuid] = await db
    .query("LIVE SELECT * FROM user WHERE age > $min_age", { min_age: 18 })
    .collect<[string]>();
```

### Diff Mode (JSON Patch — Minimal Bandwidth)

```typescript
const diffSub = await db.live<User>(new Table("user")).diff();
// Receives JSON Patch operations instead of full records
```

### Watch a Single Record

```typescript
const recordSub = await db.live<User>(new RecordId("user", "alice"));
```

### Cleanup

```typescript
await subscription.kill();
```

---

## TypeScript Typing

### Typed Record IDs

```typescript
interface User {
    id: RecordId<"user">;
    name: string;
    email: string;
    age: number;
    created_at: Date;
}

interface Post {
    id: RecordId<"post">;
    title: string;
    author: RecordId<"user">;  // typed record link
    published: boolean;
}
```

### Generic Query Results

All SDK methods accept generic type parameters:

```typescript
const users = await db.select<User>(new Table("user"));                    // User[]
const alice = await db.select<User>(new RecordId("user", "alice"));        // User | undefined
const [results] = await db.query<[User[]]>("SELECT * FROM user").collect<[User[]]>();
```

### Feature Detection

```typescript
import { Features } from "surrealdb";

if (db.isFeatureSupported(Features.LiveQueries)) {
    // Safe to use live queries
}
```

---

## Common Patterns

### React Hook for Live Data

```typescript
import { useState, useEffect } from "react";
import { Surreal, Table } from "surrealdb";

function useLiveQuery<T>(db: Surreal, table: string) {
    const [data, setData] = useState<T[]>([]);

    useEffect(() => {
        let subscription: any;

        async function subscribe() {
            // Initial fetch
            const initial = await db.select<T>(new Table(table));
            setData(initial);

            // Live updates
            subscription = await db.live<T>(new Table(table));
            subscription.subscribe((notification: any) => {
                setData(prev => {
                    switch (notification.action) {
                        case "CREATE":
                            return [...prev, notification.result];
                        case "UPDATE":
                            return prev.map(item =>
                                (item as any).id === notification.result.id
                                    ? notification.result
                                    : item
                            );
                        case "DELETE":
                            return prev.filter(item =>
                                (item as any).id !== notification.result.id
                            );
                        default:
                            return prev;
                    }
                });
            });
        }

        subscribe();
        return () => { subscription?.kill(); };
    }, [db, table]);

    return data;
}
```

### Server-Side: Next.js API Route

```typescript
import { Surreal } from "surrealdb";

// Shared connection (module-scoped singleton)
let db: Surreal | null = null;

async function getDb(): Promise<Surreal> {
    if (!db) {
        db = new Surreal();
        await db.connect("ws://localhost:8000");
        await db.signin({ username: "root", password: "secret" });
        await db.use({ namespace: "myapp", database: "prod" });
    }
    return db;
}

export async function GET(request: Request) {
    const surreal = await getDb();
    const users = await surreal.select(new Table("user"));
    return Response.json(users);
}
```
