# ADR 0088 — Host applications extend the platform through declared extension points

- **Status:** accepted, not built (2026-12-04)
- **Date:** 2026-12-04
- **Related:** [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement),
  [ADR 0085](0085-the-domain-map-is-generated.md) (the domain map is generated),
  [ADR 0087](0087-the-platform-base-ships-as-a-package.md) (the platform base ships as a package)

## Context

ADR 0087 moved the platform base into `ash_platform`, where the host declares its base, its system actors, its actor
context and its privilege catalogue instead of the package naming them. What sits above the base, in this
application's own layer, still works the other way: a set of core modules each keep a hard-coded list of this
application's resources, domains, integrations or kinds, and a new domain is added by editing that list.

That is fine for a single application. It is not fine for an application someone builds on. A host that adds a domain
of its own on top of this one (its own resources, an integration, a page) has to edit these core files, so it can only
fork, and every edit is a merge conflict waiting for the next change to the same list. The extensions are small: a
door, a privilege entry, a data class, a scheduler key, a webhook handler, a fact kind. The cost is that they land in
shared files.

The registries, at this repository's main on 2026-12-04:

| Registry | Where | What a host adds to it |
|---|---|---|
| Domain list | `config :ash_enterprise, :ash_domains` (read by the seeder, the data inventory, the outbound catalogue, the standards review, Mix helpers and the telemetry) | its domains |
| Surfaces and doors | `AshEnterprise.Surfaces` (`@surfaces`), `AshEnterprise.Surfaces.Doors` | its pages, menu groups and door predicates |
| Privilege catalogue lists | `AshEnterprise.Security.Privilege` (`@operator_only`, `@owner_only`, `@authority_domains`), `Platform.Seeder` (`additionally_governed/0`) | its operator-only and owner-only resources, and governed resources outside its domains |
| Starter roles | `AshEnterprise.Platform.Seeder` (`@data_steward_grants`, `@qa_grants`, `@on_call_grants` and their `ensure_*` functions) | roles its tenants start with |
| Data classes | `AshEnterprise.Zones.Types.DataClass`, `AshEnterprise.Governance.DataFlows` (`@data_classes`, `@rows`) | its classes and flows |
| Privacy registries | the erasure residuals (`Erasure.Changes.ErasePerson`), the data inventory (`Governance.DataInventory`), greenmask exclusions | how its rows are erased, inventoried and masked |
| Sync scheduler keys | `AshEnterprise.Integration.SyncScheduler` (`@integrations`), `Integration.Console`, `Canonical.Projections.Pending` | its integrations |
| Provider maps | `AshEnterprise.Integration.LinkedAccount`, `AshEnterpriseWeb.Plugs.ProviderWebhooks` (`@providers`), `Acp.Commands` (`@providers`) | its providers and webhook handlers |
| Business-event derivation | `AshEnterprise.BusinessEvents.Derivation` (`@streams`, `@declaration`), `BusinessEvents.Recorder` | its fact kinds and what they carry |
| Process service tasks | `AshEnterprise.Process.ActionInvoker` (`@registry`) | the actions its processes call |
| Assistant tools | `AshEnterprise.Assistant.Composer` (`@catalogue`) and the assistant's tool list | its lookups |
| Document kinds | `config :ash_enterprise, AshEnterprise.Documents.Paper` (kinds) | the documents it issues |
| Provenance explainers | `AshEnterprise.Provenance.Registry` (`@pairs`, `@package_explainers`) | how its records are explained |
| Scheduled jobs | the `Oban.Plugins.Cron` crontab in `config/config.exs` | its schedules |

Some of these are already halfway there: the document kinds and the crontab are configuration, and greenmask and the
data inventory read declarations on each resource. The rest are module attributes.

## Decision

**Each registry becomes an extension point that a host supplies entries to. This application's own entries are
supplied the same way, as the first host.**

1. **Declare at the thing where the thing can carry it.** When an entry is a fact about one resource (its data class,
   how it is erased, whether it is owner-only or operator-only, how its records are explained), the resource declares
   it, in a section of its own DSL, and the registry is derived by reading the declarations over the host's domains.
   ADR 0085's generated domain map and the greenmask blocks are the precedent.

2. **Otherwise, a list of modules in configuration, each implementing a behaviour.** When an entry is not about one
   resource (a page, a provider, an integration's scheduler key, a fact kind, a starter role, an assistant tool), the
   host names modules under one configuration key per registry, and each module implements that registry's behaviour.
   The core reads the configured modules; it does not name them.

3. **The core's own entries move out of the core module.** After a registry is converted, its core module holds the
   machinery and no entries. This application's entries live in its own declaration modules or resource DSL, exactly
   where a second host's would. A test that enumerates a registry asserts over what is declared, not over a literal
   copy of it.

4. **Migrations stay with each host.** Extending a registry never adds a column to a table this application owns. A
   host's resources have the host's own tables, and the host generates its own migrations with `mix ash.codegen`. A
   converted registry changes no schema: `mix ash.codegen --check` reports nothing for the conversion.

5. **One registry per change, behaviour unchanged.** Each conversion is its own pull request, keeps this application's
   behaviour and tests as they were, and says which shape (1 or 2) it took and why. The order is the one hosts feel
   most: the domain list, surfaces and doors, the privilege catalogue lists and data classes first; then the privacy
   registries, scheduler keys and provider maps; then business-event derivation, assistant tools and document kinds.

6. **What is generic goes further down.** A registry whose machinery has no product noun in it is a candidate for
   `ash_platform` or the owning `ash_*` package (ADR 0070's ladder); the conversion here does not decide that, but it
   leaves the machinery free of this application's entries so that the move is a rename.

7. **No extension point without a caller.** A registry is converted when a host needs to add to it, not in advance of
   one, and a behaviour has only the callbacks its current entries use.

## Consequences

- A host adds a domain by depending on this application and declaring its entries, instead of editing shared files.
  The number of core files a host modifies is the measure of how far this has gone.
- Each registry gets one more indirection: reading what is declared instead of a literal. A reader finds the entries
  by the configuration key or the DSL section the registry's moduledoc names.
- Enumerating tests become tests of the derivation, which is the thing that can break.
- This application's main stays deployable after every conversion, because each keeps behaviour and tests unchanged.

## Reversal

Each conversion is independent. To reverse one, fold the declared entries back into the core module's attribute and
read the attribute again. Nothing in the schema moves either way.
