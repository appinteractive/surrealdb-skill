# SurrealDB Rust SDK

> Examples target the `surrealdb` crate v2+. SDK APIs change between major versions —
> verify method signatures against the installed version.

## Dependencies

```toml
[dependencies]
surrealdb = "2"
tokio = { version = "1", features = ["full"] }
serde = { version = "1", features = ["derive"] }
futures = "0.3"  # for live query streams
```

## Connection Setup

### Remote WebSocket

```rust
use surrealdb::engine::remote::ws::Ws;
use surrealdb::opt::auth::Root;
use surrealdb::Surreal;

#[tokio::main]
async fn main() -> surrealdb::Result<()> {
    let db = Surreal::new::<Ws>("127.0.0.1:8000").await?;
    db.signin(Root { username: "root", password: "secret" }).await?;
    db.use_ns("myapp").use_db("production").await?;
    Ok(())
}
```

### Secure WebSocket (TLS)

```rust
use surrealdb::engine::remote::ws::Wss;
let db = Surreal::new::<Wss>("my.surrealdb.cloud:443").await?;
```

### Embedded In-Memory

```rust
use surrealdb::engine::local::Mem;
let db = Surreal::new::<Mem>(()).await?;
```

### Embedded with RocksDB Persistence

```rust
use surrealdb::engine::local::RocksDb;
let db = Surreal::new::<RocksDb>("path/to/database").await?;
```

### Dynamic Connection (Runtime Protocol Selection)

```rust
use surrealdb::engine::any::connect;

let db = connect("ws://localhost:8000").await?;
// or
let db = connect("memory").await?;
// or
let db = connect("rocksdb://path/to/db").await?;
```

### Connection with Timeout

```rust
use surrealdb::opt::Config;
use std::time::Duration;

let config = Config::default().query_timeout(Duration::from_millis(5000));
let db = Surreal::new::<Ws>(("127.0.0.1:8000", config)).await?;
```

---

## Data Modelling with Structs

```rust
use serde::{Deserialize, Serialize};
use surrealdb::RecordId;

#[derive(Debug, Serialize, Deserialize)]
struct User {
    name: String,
    email: String,
    age: Option<i32>,
    marketing: bool,
}

// For responses that include `id`
#[derive(Debug, Deserialize)]
struct Record {
    id: RecordId,
}

// Nested structs
#[derive(Debug, Serialize, Deserialize)]
struct Address {
    street: String,
    city: String,
    zip: String,
}

#[derive(Debug, Serialize, Deserialize)]
struct UserWithAddress {
    name: String,
    email: String,
    address: Address,
}
```

---

## CRUD Operations

### Create

```rust
// Create with auto-generated ID
let created: Option<Record> = db.create("user")
    .content(User {
        name: "Alice".into(),
        email: "alice@example.com".into(),
        age: Some(30),
        marketing: false,
    })
    .await?;

// Create with specific ID
let alice: Option<Record> = db.create(("user", "alice"))
    .content(User {
        name: "Alice".into(),
        email: "alice@example.com".into(),
        age: Some(30),
        marketing: false,
    })
    .await?;
```

### Select

```rust
// Select all records from a table
let users: Vec<User> = db.select("user").await?;

// Select a single record
let alice: Option<User> = db.select(("user", "alice")).await?;
```

### Update (Full Replace)

```rust
let updated: Option<Record> = db.update(("user", "alice"))
    .content(User {
        name: "Alice Updated".into(),
        email: "alice-new@example.com".into(),
        age: Some(31),
        marketing: true,
    })
    .await?;
```

### Update (Merge — Partial Update)

```rust
#[derive(Debug, Serialize)]
struct MarketingUpdate {
    marketing: bool,
}

let merged: Option<Record> = db.update(("user", "alice"))
    .merge(MarketingUpdate { marketing: true })
    .await?;
```

### Upsert

```rust
let upserted: Option<Record> = db.upsert(("user", "alice"))
    .content(User {
        name: "Alice".into(),
        email: "alice@example.com".into(),
        age: Some(30),
        marketing: true,
    })
    .await?;
```

### Delete

```rust
// Delete a specific record
let deleted: Option<Record> = db.delete(("user", "alice")).await?;

// Delete all records in a table
let all_deleted: Vec<Record> = db.delete("user").await?;
```

### Insert (Bulk)

```rust
let users: Vec<Record> = db.insert("user")
    .content(vec![
        User { name: "Alice".into(), email: "alice@example.com".into(), age: Some(30), marketing: false },
        User { name: "Bob".into(), email: "bob@example.com".into(), age: Some(25), marketing: true },
    ])
    .await?;
```

---

## Raw Queries

### Simple Query

```rust
let mut result = db.query("SELECT * FROM user WHERE age > 18").await?;
let users: Vec<User> = result.take(0)?;  // take result of first statement
```

### Parameterized Query

```rust
let mut result = db
    .query("SELECT * FROM type::table($table) WHERE marketing = $marketing")
    .bind(("table", "user"))
    .bind(("marketing", true))
    .await?;
let users: Vec<User> = result.take(0)?;
```

### Multi-Statement Query

```rust
let mut result = db.query("
    CREATE user:alice CONTENT { name: 'Alice', email: 'alice@example.com', age: 30, marketing: false };
    CREATE user:bob CONTENT { name: 'Bob', email: 'bob@example.com', age: 25, marketing: true };
    SELECT * FROM user;
").await?;

// Take each statement's result by index
let alice: Option<Record> = result.take(0)?;
let bob: Option<Record> = result.take(1)?;
let all_users: Vec<User> = result.take(2)?;
```

### Error Handling for Multi-Statement

```rust
let mut result = db.query("
    LET $x = 9;
    LET $x: string = 9;  -- type error
    SELECT * FROM user;
").await?;

// Separate errors from successes
let errors = result.take_errors();
for (idx, err) in errors {
    eprintln!("Statement {} failed: {}", idx, err);
}
```

---

## Transactions

```rust
let mut result = db.query("
    BEGIN TRANSACTION;
    UPDATE account:alice SET balance += 100.00;
    UPDATE account:bob SET balance -= 100.00;
    COMMIT TRANSACTION;
").await?;
```

---

## Live Queries (Streaming)

```rust
use futures::StreamExt;
use surrealdb::Notification;

#[derive(Debug, Deserialize)]
struct User {
    id: RecordId,
    name: String,
    email: String,
}

// Subscribe to changes
let mut stream = db.select("user").live().await?;

while let Some(result) = stream.next().await {
    match result {
        Ok(notification) => {
            // notification.action: Action::Create | Action::Update | Action::Delete
            // notification.data: User (deserialized)
            println!("Action: {:?}", notification.action);
            println!("Data: {:?}", notification.data);
        }
        Err(e) => eprintln!("Error: {}", e),
    }
}

// Range-based live query
let mut stream = db.select("account").range("a"..="g").live().await?;
```

---

## Framework Integration Patterns

### Axum

```rust
use axum::{extract::Path, Json, Router, routing::get};
use std::sync::LazyLock;
use surrealdb::engine::remote::ws::Ws;
use surrealdb::Surreal;

static DB: LazyLock<Surreal<surrealdb::engine::remote::ws::Client>> = LazyLock::new(Surreal::init);

async fn get_user(Path(id): Path<String>) -> Result<Json<Option<User>>, StatusCode> {
    let user: Option<User> = DB.select(("user", &id)).await
        .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    Ok(Json(user))
}

async fn create_user(Json(data): Json<User>) -> Result<Json<Option<Record>>, StatusCode> {
    let record: Option<Record> = DB.create("user").content(data).await
        .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
    Ok(Json(record))
}

#[tokio::main]
async fn main() {
    DB.connect::<Ws>("127.0.0.1:8000").await.unwrap();
    DB.signin(Root { username: "root", password: "secret" }).await.unwrap();
    DB.use_ns("myapp").use_db("production").await.unwrap();

    let app = Router::new()
        .route("/users/:id", get(get_user))
        .route("/users", axum::routing::post(create_user));

    let listener = tokio::net::TcpListener::bind("0.0.0.0:3000").await.unwrap();
    axum::serve(listener, app).await.unwrap();
}
```

### Key Points for Web Frameworks

- The `Surreal` client is `Clone + Send + Sync` — share one instance via app state or `LazyLock`
- No external connection pool needed — the SDK manages connections internally
- Use `LazyLock` or `OnceCell` for global static instances
- Same pattern works for Actix, Rocket, and Poem
