# Thesis 1 — Model your domain, derive the rest

> Declarative wins specifically where concerns cross-cut, and that is exactly where enterprise pain lives.

## The claim, stated narrowly

"Declarative is better than imperative" is not a useful statement. Plenty of declarative systems are worse than the
imperative code they replaced, usually because they made the easy 80% terse and the remaining 20% impossible.

The narrow claim is this: **declarative descriptions win when one fact must produce many consequences.**

An imperative codebase expresses a fact by writing its consequences out, one at a time, in the places they apply.
"Invoices are owned by a user" becomes a column in a migration, a field in a struct, a check in the controller, a clause
in the list query, a column in the CSV export, a filter in the report, and an assertion in the tests. Seven edits, all
of which must agree, forever.

A declarative codebase states the fact once and generates the consequences. The consequences cannot disagree with each
other, because they have one source.

The ratio of consequences to facts is what determines whether this pays off. In a small CRUD application it is close to
one, and declarative machinery is pure overhead. In enterprise software it is large — and it is largest for exactly the
concerns listed in [the index](00-index.md): ownership, hierarchy, audit, lifecycle, tenancy, exposure.

## One fact, one owner

The narrow claim has a rule inside it: **each fact is stated once, by whoever owns it. Everything else is derived from
that statement, or links to it.**

It covers more than code. A package's purpose, a decision's status, a screenshot and the meaning of "customer" are all
facts, and each one drifts the moment it is typed in a second place. So:

- **Derive it** when a machine can: the migration, the API contract, the domain map's tables, a status in a README.
- **Check the derived copy.** A generated file that is committed has a `--check` in CI, because a derived artifact that
  can drift from its source will.
- **Link to it** when it is prose. One page explains an idea in full; the others give it a sentence.

This is also what makes the rest of the argument safe. Zero, one, many
([ADR 0070](../adr/0070-upstream-first-placement.md)) is this rule applied to code: the second copy is the signal to
lower the foundation. And an agent that reads the declaration reads what the application runs, not somebody's summary
of it.

One owner does not mean one database. A legacy system can own a fact for years while the new application reads it. What
it rules out is two systems that both believe they own it.

## Name the contexts first

A model is only shared if the words are. "Account" means a login to the security team, a customer to sales and a ledger
line to finance. One `Account` resource that tries to be all three serves none of them.

Domain-driven design has the tools for this, and this repository uses them by name:

- A **bounded context** is where one set of words has one meaning. Each context here is an Ash domain, a package seam or
  a substrate, with a one-sentence mission.
- Its **ubiquitous language** is the handful of terms people, code, processes and agents all use for the same thing.
- A **context map** says how contexts relate: who conforms to whom, and where a translation happens.

[The domain map](../DOMAIN-MAP.md) is that map, and it is the front door to this repository. It obeys the rule above. The
missions, terms and edges are written once, in `docs/domain-map.json`, because no tool can know them. The resources,
relationships and decision statuses are read from the code and the records. CI fails when a domain has no context
([ADR 0085](../adr/0085-the-domain-map-is-generated.md)).

Start here in an existing enterprise too. Before anything is migrated or automated, the map of who owns which fact, and
what each group calls it, is the cheapest useful thing you can make ([thesis 9](09-automation-and-missions.md)).

## What Ash actually derives

An Ash resource is not an ORM model with annotations. It is a description complete enough that the following are
*generated* rather than written:

| From the resource description | Ash derives |
|---|---|
| attributes, relationships, identities | the Postgres schema **and the migration to get there** (`mix ash.codegen`) |
| actions | the code interface, the transaction boundaries, the validation pipeline |
| actions + `AshJsonApi` | a spec-compliant JSON:API, **plus its OpenAPI document** |
| actions + `AshGraphql` | the GraphQL schema, queries, mutations, subscriptions, Relay support |
| actions + `AshAi` | LLM tool definitions with JSON schemas, exposed over MCP |
| resource + `AshAdmin` | a working admin UI, with no per-resource configuration |
| resource + `AshPaperTrail` / `AshEvents` | version tables or a central event log |
| resource + `AshStateMachine` | guarded transitions **and a Mermaid diagram of them** |
| policies | enforcement at the action layer — for *every* caller, including the ones written later |
| everything | ER diagrams, class diagrams and policy flowcharts (`clarity` + `ash_diagram`) |

The migration point deserves emphasis because it inverts the usual relationship. In most stacks the database schema is
the source of truth and the code mirrors it, so the two drift and the migration is written by hand. In Ash the resource
is the source of truth and the migration is *computed as a diff* against the current state. `mix ash.codegen --check`
then makes drift a build failure rather than a production incident — which is why it runs in CI and in a Claude Code
hook in this repository.

## Where the leverage actually comes from

Not from terseness. A resource file is not dramatically shorter than the schema plus controller it replaces.

The leverage is that **policies are enforced at the action layer, not the transport layer.**

This is the single most consequential architectural property of Ash for enterprise work. In a conventional Phoenix
application, authorization lives in the controller or the LiveView. It follows that:

- The GraphQL endpoint added in year two needs its own authorization.
- The CSV export needs its own.
- The nightly reconciliation job needs its own, and typically skips it "because it runs as the system".
- The MCP server exposing the app to an LLM needs its own — and this is the one that will be written fastest and
  reviewed least.

Each is a separate implementation of the same rules, and the security incident comes from whichever one was written
last.

In Ash, `Ash.read(Invoice, actor: actor)` consults the resource's policies regardless of who is calling. The REST API,
the GraphQL resolver, the LiveView, the batch job, and the LLM tool call all pass through the same gate, because the
gate is *below* all of them. [Thesis 5](05-agents-are-users.md) is a direct consequence: an agent is safe to expose not
because we wrote careful agent-specific guardrails, but because there was no path that bypassed the existing ones.

## The honest cost

**The learning curve is real.** Ash has its own vocabulary — resources, domains, actions, changes, preparations,
calculations, aggregates, policies, checks — and the mapping to Ecto concepts is not one-to-one. A developer fluent in
Phoenix is not immediately productive.

**Errors surface at a distance.** Spark builds resources through heavy macro expansion, and it cannot always point at
the source line responsible. A misplaced option in a DSL block produces an error about the block. This also degrades
Dialyzer's usefulness, which [thesis 7](07-what-we-do-not-have.md) discusses rather than glosses over.

**Escaping the abstraction costs more than not having it.** When a query genuinely needs hand-written SQL, you are
writing a manual action or a custom expression, which is more work than it would have been in bare Ecto. Ash provides
these escape hatches and they work, but the cost is real and it is paid at the worst moment — under deadline, on the
hard query.

**The generated surfaces are opinionated.** The derived JSON:API is a *good* JSON:API, not the one your existing
integration partner already parses.

The bet is that these costs are paid once and early, while the cross-cutting benefits compound with every resource
added over years. That bet is bad for a small application with a short life. It is the reason this repository exists for
the other kind.

## Why this is a *reference* application rather than a library

Because the derivation is only as good as the description, and the descriptions are yours.

Nothing here can be `mix deps.get`-ed. What is provided is a worked example of descriptions that are complete enough to
derive from: a base resource that declares the cross-cutting facts once ([thesis 4](04-batteries-are-inherited.md)), an
entity model borrowed from people who have already made the mistakes ([thesis 2](02-schema-commons.md)), and an
authorization model expressed as data rather than branches ([thesis 3](03-authorization-is-data.md)).

Clone it, delete what you do not need, and keep the shape.
