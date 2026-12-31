# ADR 0100 — The Library offers exact versions, and an offer grants nothing

- **Status:** accepted, built for decisions (2026-12-30: the records, the lookup, the grants and the pages)
- **Date:** 2026-12-29
- **Related:** [ADR 0003](0003-attribute-multitenancy.md) (tenancy), [ADR 0043](0043-automation-authority-is-a-grant.md)
  (automation authority is a grant), [ADR 0059](0059-version-number-is-an-optimistic-lock.md) (human-only actions),
  [ADR 0070](0070-upstream-first-placement.md) (upstream-first placement),
  [ADR 0087](0087-the-platform-base-ships-as-a-package.md) (the platform base is a package),
  [ADR 0097](0097-reactions-are-declared.md) (reactions are declared),
  [ADR 0099](0099-a-person-reviews-a-criterion-and-never-their-own-approval.md) (the approver does not review)

## Context

The artifact registry (`AshEnterprise.Artifacts`) lists what a person may read: decisions, agent versions, processes
and more, each with its version and, for most, a content hash. It cannot say which of them somebody recommends for
reuse, who checked that, or that a recommendation was taken back. Publishing does not say it either: a published
decision is in use where it was written, which is no claim that it suits anyone else.

Checked on 2026-12-29, against `main` and the pinned packages. `ash_versions` gained the exact lookup and pinned
dependencies the same day ([ash_versions#18](https://github.com/lukegalea/ash_versions/pull/18)); this application's pin
predates it.

| Part | Expressible | Needs a host swap | Missing upstream | Evidence |
|---|---|---|---|---|
| List versions as the viewer | yes | | | `AshVersions.Registry.discover/2` |
| Find one by type, key and version | | | `ash_versions` | as pinned, `get/4` takes a row id only |
| Dependencies with a version and a hash | | | `ash_versions` | as pinned, `references` returns `{kind, name}` |
| Nominate, review, offer, withdraw | | | `ash_platform` | no such resource in any package |
| React to an offer | yes | | | Ash signals, `ash_oban` delivery (ADR 0097) |
| Who may do it | yes | | | the grant union |

The first two types are **decisions** and **agent versions**, whose rows are versioned and hashed today. They are not
equally ready:

- **Decisions are.** The compiler refuses a table that imports another, so a decision uses nothing else. What the
  registry lists for one today is its inputs, which are what a caller supplies and not something to pin. The lookup leaves
  them out.
- **Agent versions are not yet.** Each names a model profile by name only, and tools by name and digest with no version.
  Under decision 6 every agent version is refused until those are pinned.

A saved surface is further off: it has no version and can be deleted.

## Decision

1. **Two records, and no copy.** A *nomination* proposes one exact version. An *offer* recommends a version whose
   nomination was accepted. Each names the version by **type, key, version and content hash**. Neither holds the
   artifact, its text or its settings. The artifact stays where it is, under its own policies.

2. **Four acts, each its own grant.** The union of grants is unchanged: no `forbid_if`, and no check that queries.

   | Act | Moves | Grant that allows it |
   |---|---|---|
   | nominate | nomination: → `nominated` | `create` on the nomination |
   | review | nomination: `nominated` → `accepted` or `declined` | `write` on the nomination |
   | offer | offer: → `offered` | `create` on the offer, and `read` on the nomination |
   | withdraw | offer: `offered` → `withdrawn` | `write` on the offer |

   Every end state is final. A declined version, or one whose offer was withdrawn, is nominated again to be offered
   again. A nomination is offered at most once (a unique index), and of two people reviewing at once, one succeeds.

3. **Review, offer and withdraw are a person's acts.** They are `human_only`, and the package refuses an automation
   principal or a system actor itself. An agent acting for a person may nominate; the nomination is that person's.

4. **The reviewer is not the nominator.** The action refuses it, not a policy, because who nominated is on the row (as
   in ADR 0099). It compares everyone involved: the person, and the operator when one acts on another's behalf.
   The person who offers may be either of them, since a second person has already accepted it.

5. **Nothing is reviewed without evidence.** A nomination says when to use the version, which committed test shows it
   working, and one case where it must not be used. A review carries a written note. The action checks that they are
   there. Whether they are good enough is what the reviewer decides.

6. **Every dependency is pinned, all the way down.** The version's dependencies are recorded with it, each with a
   version and a content hash, and so are theirs. A dependency with no version or no hash refuses the nomination. So
   does one that cannot be read, or an artifact that cannot say what it depends on: not known is not none.

   **For a tool and a model profile the fingerprint is the version** (amended 2026-12-31). Both are declared in code or
   by the deployment and keep no numbered versions, so the reference has the same value as version and as hash. A
   tool's is the digest of its declaration that the agent version was written with. A model profile's is the digest a
   release manifest pins ([ADR 0058](0058-agent-quality-and-releases.md)): its name, the model behind it and the zone.
   Both are worked out again at each step (decision 7), so a changed tool, or a deployment that serves another model,
   refuses the act. An agent version whose profile this deployment does not serve is refused, and so is one whose
   answer is a type of this application's own, which has no fingerprint. Neither a tool nor a profile can be nominated
   by itself. A fingerprint covers what is declared: a tool whose code changes behind the same inputs and effects
   keeps it.

7. **The version is looked up again at each step.** Nominating, reviewing and offering each resolve the version as the
   person acting. If its hash or its dependencies differ from the nomination's, the act is refused. A person who
   cannot read the version cannot nominate, review or offer it. The lookup compares the hash stored with the version and
   does not compute it again, so a row edited without updating its hash goes unnoticed. That is why only types whose
   published rows cannot be edited may be offered.

8. **An offer never grants permission.** It adds no path to any union: reading an offer does not let anyone read, run
   or publish the version it names, or its dependencies. The Library has no action that runs, installs or activates
   anything. Someone who sees an offer they cannot use asks for the right in the ordinary way.

9. **After a withdrawal,** the offer leaves the list of what is available. Its own page still opens and says it was
   withdrawn, when, and why. Work already pinned to that version keeps running, because taking back a recommendation must
   not break someone's process. New use through the Library stops. Stopping the version itself is its owner's act
   (`retire`), and is not the Library's.

10. **One tenant.** Nominations and offers belong to the tenant they were made in, and name only versions read there.
    A write with no tenant is refused. Offering across tenants, or from a shared baseline, is a later decision: it
    needs its own answer for who reviews on whose behalf, and what a withdrawal does in a tenant that did not make it.

11. **Four signals.** `nominated`, `reviewed`, `offered` and `withdrawn` are Ash signals emitted `:after_action`, inside
    the transaction, so an act that rolls back told nobody. Each carries the ids and the exact reference, never a
    person, a note or a reason.
    - **Who may listen:** resources of the same application, for telling reviewers, building an index or updating a
      report. A listener must not grant anything, run the version or decide a review.
    - **How:** an inline listener that fails undoes the act, so inline is only for what must commit with it. Everything
      else is queued with `AshOban.Signals`, names its own actor, reads the current state before it acts (an offer may
      have been withdrawn meanwhile), and has a regular catch-up pass, because a signal is not replayed.

12. **Placement (ADR 0070).** The records, their states, the checks and the signals have no product noun and go in
    `ash_platform`, as `AshPlatform.Library` fragments. This application supplies the tables, base, tenancy, grants
    and pages, and the module that looks a version up. That module (`AshEnterprise.Library.Versions`)
    reads `AshEnterprise.Artifacts` and accepts only a published version it found with its hash confirmed. An
    unverified, ambiguous or unreadable one is refused, and so is a draft or a retired one. This application does not take `ash_studio` for this.

## Does it consume ActorContext?

Yes, through the inherited policies: each act is an ordinary grant in the context built once per request. The rules that
need a row (who nominated, what the version is now) are in the actions, so no check queries.

## Questions the owner settled

The owner accepted every recommendation below with the record, on 2026-12-30.

| Question | Recommendation |
|---|---|
| May an agent nominate? | Yes, acting for a person, who then cannot review it |
| May the nominator make the offer after someone else's review? | Yes; two people were involved |
| Tools and model profiles are outside the registry, so no agent version can be offered. Start with decisions alone, or let this application's lookup vouch for them? | Start with decisions alone. Pin tools and model profiles next, then offer agent versions. On 2026-12-31 the owner accepted a fingerprint as the version of both, and agent versions are offered |
| Must a dependency be offered itself? | Not in the first version; show which are |
| Does a withdrawal stop work already pinned to the version? | No; `retire` does that |
| Offers across tenants | Not until a second tenant asks |

## Consequences

- A person can find what a colleague checked, and see exactly which version that was.
- An offer cannot drift: a changed version needs a new nomination.
- One person working alone cannot offer anything. That is the point, and a small tenant will feel it.
- A dependency that keeps no versions cannot be offered, nor can anything that uses it, until it gains them.
- The package fragments are merged ([ash_platform#56](https://github.com/lukegalea/ash_platform/pull/56)), and this
  application's records are `AshEnterprise.Library.Nomination` and `AshEnterprise.Library.Offer`. The pages are
  `/app/library`, `/app/library/nominations` and `/app/library/nominate`. Decisions and agent versions can be offered, and the
  nominate page gives the reason for every other type. Nothing listens to the four signals yet.

## Reversal

Drop the two resources and their tables, and the listeners. Nothing else refers to an offer: work pins the version, not the
offer, so removing the Library changes what is recommended and nothing that runs.
