# SurrealDB Expert

A [Claude Code Skill](https://docs.claude.com/en/docs/claude-code/skills) that gives Claude
deep, opinionated guidance for building with [SurrealDB](https://surrealdb.com) — covering
SurrealQL, data modelling, graph relations, indexes, permissions, performance, the Rust and
JavaScript SDKs, and the [SurrealKit](https://github.com/surrealdb/surrealkit) local-dev
workflow for migrations, seeding, and testing.

## What it does

When loaded, this skill teaches Claude to:

- Write idiomatic **SurrealQL** — record IDs as natural keys, `record<table>` links instead
  of foreign keys, `RELATE` for graph edges, `FETCH` instead of N+1
- Design **schemas** with `DEFINE TABLE/FIELD/INDEX/EVENT/ACCESS`, including SCHEMAFULL
  vs SCHEMALESS trade-offs and validation via `ASSERT`
- Model **graph relations** and traverse them with `->edge->node` arrow syntax (single-
  and multi-hop), including when to prefer record links over edge tables
- Add the right **indexes** (UNIQUE, COUNT, FULLTEXT, HNSW vector) and verify them with
  `EXPLAIN FULL`
- Configure **row-level permissions**, `DEFINE ACCESS` (RECORD / JWT / BEARER), and the
  `$auth` / `$token` variables
- Use **`LIVE SELECT`** for real-time subscriptions instead of polling
- Integrate the **Rust** (`surrealdb` crate) and **JavaScript / TypeScript** (`surrealdb`
  package) SDKs, including connection setup, typed responses, live streams, transactions,
  and framework integrations (Axum, Actix, etc.)
- Run a clean local-dev loop with **SurrealKit** — `sync` for ephemeral / CI databases and
  the staged `rollout plan` → `start` → `complete` flow for shared / production ones
- Write **permission tests** as TOML suites (the `permissions_matrix` case kind in
  particular) instead of hand-rolling per-action assertions
- Compare SurrealDB against **PostgreSQL** and **SQLite** when migrating or evaluating

## Triggers

Claude loads this skill automatically when a request involves SurrealDB or SurrealQL —
for example: "write SurrealQL", "create a SurrealDB schema", "model X in SurrealDB",
"set up SurrealDB relations", "configure SurrealDB permissions", "use the SurrealDB
Rust/JS SDK", "set up SurrealDB migrations", "use SurrealKit", or "compare SurrealDB to
PostgreSQL". See the `description` field in [`SKILL.md`](./SKILL.md) for the full list.

## Repository layout

```
.
├── SKILL.md                  # entry point loaded by Claude (mental model + workflow + dos/don'ts)
├── examples/
│   └── social-network.surql  # full schema: tables, relations, indexes, events, permissions, views
└── references/               # deep-dive references, loaded on demand
    ├── data-modelling.md
    ├── relations-and-graphs.md
    ├── indexes-and-search.md
    ├── events-live-queries-permissions.md
    ├── performance.md
    ├── rust-sdk.md
    ├── javascript-sdk.md
    ├── migrations-and-testing.md
    └── vs-traditional-databases.md
```

The skill is organised for [progressive disclosure](https://docs.claude.com/en/docs/claude-code/skills#progressive-disclosure):
`SKILL.md` is small and always loaded; the `references/` files are only pulled in when a
task actually needs them.

## Installation

### As a personal Claude Code skill

```bash
mkdir -p ~/.claude/skills
git clone https://github.com/<your-fork>/surrealdb-expert.git ~/.claude/skills/surrealdb-expert
```

Restart your Claude Code session — the skill will appear in the available-skills list and
load automatically when triggered.

### As a project skill

```bash
mkdir -p .claude/skills
git submodule add https://github.com/<your-fork>/surrealdb-expert.git .claude/skills/surrealdb-expert
```

Commit the submodule and the rest of the team gets the same SurrealDB guidance.

### Manual invocation

You can also force-load the skill from any conversation:

```
/skill surrealdb-expert
```

## Versioning

Current version: see the `version` field in [`SKILL.md`](./SKILL.md). Reference files are
versioned together with the skill — bump `version` when changing semantics, not on every
typo fix.

## Contributing

Two rules of thumb when editing:

1. **Keep `SKILL.md` lean.** It is loaded on every triggering turn. New material usually
   belongs in a `references/*.md` file with a one-line pointer added under
   *Additional Resources*.
2. **Prefer SurrealQL examples over prose.** Anyone reading this skill is going to write
   SurrealQL — show them the statement.

## License

MIT — see [`LICENSE`](./LICENSE) if present, otherwise treat as MIT-licensed.
