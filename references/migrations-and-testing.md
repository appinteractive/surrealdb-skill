# Migrations, Seeding & Testing with SurrealKit

[SurrealKit](https://github.com/surrealdb/surrealkit) is the official CLI from the
SurrealDB team for managing schema, seed data, and tests as code in a project.
It replaces ad-hoc workflows like "remember which `DEFINE` statements you ran" or
shelling out a custom Node script that fires off CREATEs.

It has two operating modes that map to two stages of a project's life:

| Mode | Use when | Source of truth | Reversible? |
|------|---------|-----------------|-------------|
| **`sync`** | Local dev, ephemeral envs, CI test DBs | The files under `database/schema/` | Yes — re-running `sync` reconciles to whatever the files say |
| **`rollout`** | Shared / staging / production databases | Versioned, timestamped manifests under `database/rollouts/` | Yes — supports `start`/`complete`/`rollback` |

Pick `sync` for fast iteration. Pick `rollout` the moment a database is shared
with another human or a deployed app — you want the audit trail and the staged
plan/apply/complete flow.

## Installing

```bash
cargo install surrealkit
# or grab a prebuilt binary from https://github.com/surrealdb/surrealkit/releases
```

## Project Layout

`surrealkit init` creates a `database/` directory in the project root:

```
database/
├── schema/             # *.surql files — DEFINE TABLE/FIELD/INDEX/FUNCTION/ACCESS/EVENT
├── seeds/              # *.surql files used by `surrealkit seed` (CREATE/INSERT statements)
├── rollouts/           # generated TOML manifests for the rollout flow (production)
├── tests/
│   ├── config.toml     # actors + defaults shared by all suites
│   ├── fixtures/       # *.surql setup scripts referenced from suites
│   └── suites/         # *.toml — one file per test suite
└── snapshots/          # internal state surrealkit uses to diff
surrealkit.toml         # project-level config (template variables, env defaults)
.env                    # connection settings for the local CLI
```

Plus, in the project root:

```env
# .env  (for the CLI; do not commit secrets)
SURREALDB_HOST=http://localhost:8000
SURREALDB_NS=development
SURREALDB_DB=myapp
SURREALDB_USER=root
SURREALDB_PASSWORD=root
```

`DATABASE_*` is accepted as a fallback for frameworks (e.g. Next.js, SvelteKit)
that restrict the `SURREALDB_` prefix in client bundles.

## Local Dev Workflow (Sync)

`sync` diffs the union of the `.surql` files in `database/schema/` against the
running database and applies whatever statements are needed to make the DB match.
It is **declarative** — you don't write the migration, you write the desired
final shape and SurrealKit figures out the diff.

```bash
# one-shot apply
surrealkit sync

# auto-resync on save (ideal during active schema work)
surrealkit sync --watch
```

Schema files can be organized however you like — one file per table, grouped by
feature, or one big file. SurrealKit treats them as a single concatenated input.

```surql
-- database/schema/user.surql
DEFINE TABLE user SCHEMAFULL;
DEFINE FIELD email ON user TYPE string ASSERT string::is_email($value);
DEFINE INDEX idx_user_email ON user FIELDS email UNIQUE;
```

A typical local loop looks like this:

```bash
git pull
surrealkit sync          # bring local DB up to whatever main has
surrealkit seed          # repopulate dev fixtures
# edit database/schema/*.surql, run app
surrealkit test          # before pushing
git commit -am "add invitations table"
```

## Production Workflow (Rollout)

For a shared database, the file diff approach isn't safe — you need staged,
auditable changes. Rollouts give you that.

The first time you point SurrealKit at an existing prod database, capture the
current state as the starting point:

```bash
surrealkit rollout baseline
```

After that, every change goes through plan → start → complete:

```bash
# 1. Generate a manifest from the diff between schema files and current DB
surrealkit rollout plan --name add_user_indexes
# → database/rollouts/20260302153045__add_user_indexes.toml

# 2. Sanity-check the manifest
surrealkit rollout lint  20260302153045__add_user_indexes

# 3. Apply the non-destructive parts (new tables, new fields, new indexes)
surrealkit rollout start 20260302153045__add_user_indexes

# 4. Deploy the application code that depends on the new schema

# 5. Apply destructive parts (DROP old field, REMOVE old index)
surrealkit rollout complete 20260302153045__add_user_indexes

# Anything wrong? Roll back what's been applied:
surrealkit rollout rollback 20260302153045__add_user_indexes

# See where every rollout stands
surrealkit rollout status
```

The split between `start` and `complete` is what makes zero-downtime migrations
possible: between those two commands, both the old and new schema work, so you
can ship application code that writes to the new field while still tolerating
records that haven't been backfilled yet.

The manifest filename pattern is `YYYYMMDDHHmmss__<name>.toml`. Keep the
manifests in version control alongside the schema files.

## Seeding

```bash
surrealkit seed
```

Seeds live in `database/seeds/` as `.surql` files containing `CREATE` /
`INSERT` / `RELATE` statements. SurrealKit runs them in lexical order, so prefix
files (`01_users.surql`, `02_posts.surql`) when ordering matters.

```surql
-- database/seeds/01_users.surql
CREATE user:alice CONTENT { email: "alice@example.com", name: "Alice" };
CREATE user:bob   CONTENT { email: "bob@example.com",   name: "Bob"   };

-- database/seeds/02_relations.surql
RELATE user:alice->follows->user:bob SET since = time::now();
```

Seeds are intended for onboarding (one command and a new dev has a working
local database) and for setting up test fixtures. They are **not** a substitute
for production data migrations — those go through `rollout`.

## Testing

`surrealkit test` runs declarative suites against a fresh, isolated namespace
per run, so tests can't pollute each other or your dev DB.

```bash
# all suites
surrealkit test

# just the security suite, with machine-readable output for CI
surrealkit test --suite '*security*' --json-out database/tests/report.json

# narrow further
surrealkit test --suite users --case 'guest_*' --tag smoke
```

Useful flags:

| Flag | Purpose |
|------|---------|
| `--suite <glob>` / `--case <glob>` | Filter what runs |
| `--tag <tag>` (repeatable) | Filter by tag declared on the suite |
| `--fail-fast` | Stop on first failure |
| `--parallel <N>` | Run suites concurrently |
| `--json-out <path>` | Emit a JSON report (CI) |
| `--no-setup` / `--no-sync` / `--no-seed` | Skip pre-test steps |
| `--keep-db` | Keep the ephemeral DB after the run for debugging |

The CLI exits non-zero on any test failure, so it drops into GitHub Actions /
GitLab CI cleanly.

### Actors

Tests run as a named "actor". Define them once in `database/tests/config.toml`
and reference them by name from each case.

```toml
# database/tests/config.toml
[defaults]
timeout_ms = 10000
base_url = "http://localhost:8000"

# Full root access — usually for setup/seed cases
[actors.root]
kind = "root"

# Database-level user
[actors.reader]
kind = "database"
namespace = "app"
database = "main"
username_env = "TEST_DB_READER_USER"
password_env = "TEST_DB_READER_PASS"

# A record-access user that signs up via DEFINE ACCESS
[actors.viewer]
kind = "record"
access = "app_access"
signup_params = { email = "viewer@example.com", password = "viewer-password" }
signin_params = { email = "viewer@example.com", password = "viewer-password" }

# Pre-issued JWT
[actors.jwt_actor]
kind = "token"
token_env = "TEST_API_JWT"

# Custom HTTP headers (e.g. tenant routing)
[actors.tenant_a]
kind = "headers"
headers = { "x-tenant-id" = "tenant_a" }
```

The five actor kinds: `root`, `database`, `record`, `token`, `headers`.
Putting credentials in env vars (`username_env` / `password_env` /
`token_env`) keeps them out of the repo.

### Test Case Kinds

A suite is a `.toml` file with a name and a list of `[[cases]]`:

```toml
# database/tests/suites/security.toml
name = "security_smoke"
tags = ["smoke", "security"]

[[cases]]
name = "guest_cannot_create_order"
kind = "sql_expect"
actor = "guest"
sql = "CREATE order CONTENT { total: 10 };"
allow = false
error_contains = "permission"

[[cases]]
name = "owner_can_create_order"
kind = "sql_expect"
actor = "viewer"
sql = "CREATE order CONTENT { total: 10 };"
allow = true
```

The five built-in case kinds:

#### `sql_expect`
Runs a SurrealQL statement and asserts whether it should succeed.

```toml
[[cases]]
name = "owner_reads_own_post"
kind = "sql_expect"
actor = "viewer"
sql  = "SELECT * FROM post WHERE author = $auth.id;"
allow = true
```

Fields: `name`, `actor`, `sql`, `allow`, `error_contains` (substring the error
should contain when `allow = false`).

#### `permissions_matrix`
Asserts a row of the `(actor, table, action) → allow` matrix in a compact form.
Avoids writing one `sql_expect` per CRUD action.

```toml
[[cases]]
name = "reader_permissions_on_order"
kind = "permissions_matrix"
actor = "reader"
table = "order"
record_id = "perm_test"

[[cases.rules]]
action = "select"
allow  = true

[[cases.rules]]
action = "update"
allow  = false
error_contains = "permission"
```

#### `api_request`
Hits the SurrealDB HTTP endpoints (or a custom API gateway) as the actor and
asserts on the response.

```toml
[[cases]]
name = "orders_api_returns_200"
kind = "api_request"
actor = "root"
method = "GET"
path = "/api/orders"
expected_status = 200

[[cases.body_assertions]]
path = "0.id"
exists = true
```

#### `schema_metadata`
Asserts on `INFO FOR DB` / `INFO FOR TABLE` style metadata — useful for pinning
that an index, field, or access method exists with the expected shape.

#### `schema_behavior`
Asserts schema-driven behaviors like ASSERT clauses, DEFAULT expressions, and
type coercions actually fire as documented.

### Fixtures

Heavy setup that's shared across cases lives in
`database/tests/fixtures/*.surql` and gets referenced from the suite. Pattern:
the suite preloads a fixture, then runs cases against it.

## Template Variables

Both `surrealkit.toml` and the CLI `--var KEY=VALUE` flag expose values that
schema, seed, and test files can reference. Use this to parameterize per-env:

```toml
# surrealkit.toml
[variables]
schema_prefix = "myapp"
default_tenant = "tenant_a"
```

```surql
-- references {{ schema_prefix }} during sync/seed/rollout
DEFINE TABLE {{ schema_prefix }}_user SCHEMAFULL;
```

```bash
surrealkit sync --var schema_prefix=staging
```

Anything in the env as `SURREALKIT_VAR_<KEY>` is also picked up automatically —
handy for CI without committing values.

## CI Integration

A minimal GitHub Actions step:

```yaml
- name: Start SurrealDB
  run: |
    nohup surreal start --user root --pass root memory &
    sleep 1

- name: Sync schema and seed
  run: |
    surrealkit sync
    surrealkit seed

- name: Run tests
  run: surrealkit test --json-out database/tests/report.json

- uses: actions/upload-artifact@v4
  if: always()
  with:
    name: surrealkit-tests
    path: database/tests/report.json
```

Because tests run in ephemeral namespaces, you can `--parallel` them safely on
CI runners.

## DO / DON'T

### DO

- **Use `sync` for local + CI, `rollout` for shared databases.** The two-mode
  split is intentional — sync is fast but destructive, rollout is auditable.
- **Commit `database/schema/`, `database/seeds/`, `database/tests/`, and
  `database/rollouts/` to git.** They are part of the application, not generated.
- **Run `surrealkit rollout baseline` before your first prod rollout.**
  Without it, the first plan tries to recreate everything that already exists.
- **Use the `start` → `complete` split for zero-downtime migrations.** Ship
  application code that tolerates both schemas in between.
- **Drive permission tests with `permissions_matrix`** rather than 4× `sql_expect`
  per table — it's the literal shape of the thing you're asserting.
- **Pin secrets via `*_env` fields** in `actors`, never inline.
- **Run `surrealkit test` in CI on every PR.** Schema regressions and broken
  permission rules are exactly the kind of thing humans miss in review.

### DON'T

- **Don't hand-write migration SQL files** ("V1__create_users.surql",
  "V2__add_index.surql") and apply them manually. Use `rollout plan` so the
  diff is computed against actual DB state.
- **Don't run `sync` against a shared database.** It will happily drop a field
  that's been removed from the file. Production = `rollout`.
- **Don't `surrealkit rollout complete` immediately after `start`.** The whole
  point of the two phases is letting the deploy in between catch up. If
  there's no app deploy needed, the migration probably wasn't risky enough to
  bother splitting — but in that case it's still cheap to keep the habit.
- **Don't put real test data in `database/seeds/`.** Seeds are for ergonomics
  (a working app on first checkout). Use `database/tests/fixtures/` for
  test-specific setup.
- **Don't skip `--json-out` in CI.** A JSON report is what makes failures
  diagnosable from a build log six hours after the fact.

## When NOT to Reach for SurrealKit

- **Embedded `surrealdb` (in-process Rust/JS).** SurrealKit talks to a running
  server via the network. For embedded mode, run schema definitions through
  the SDK at startup.
- **One-off prototypes / notebooks.** A `DEFINE TABLE ...` block at the top of
  a script is fine; you don't need a `database/` tree for ten lines of schema.
- **Data migrations beyond schema shape.** Backfilling 50M rows belongs in a
  separate, idempotent, restartable job — not a rollout manifest.
