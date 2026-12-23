# Thesis 9 — Automate the known path; give the unknown one a mission

> When you can draw the path, declare it and let the platform walk it. When you can only state the goal, give an agent a
> contract and check the result. Both act through the same governed actions.

"Automation" and "agent" are often used as two names for one thing, or as an old thing and its replacement. They are
different tools for different problems, and an enterprise needs both.

## The question that separates them

**Can you write down the path before the work starts?**

| | An automation | A mission |
|---|---|---|
| You declare | the path: steps, branches, waits and who acts | the goal: criteria, scope, budget and who approved it |
| What varies | the data that flows through it | the route taken to the goal |
| Who picks the next step | the declaration | the agent, inside its limits |
| It is done when | the path ends | its criteria are met, and unknown is never a pass |
| When it is stuck | the declared timer, escalation or error branch | it waits for a person, or for more budget |
| You review | the diagram and its decision tables, once per version | the contract before, the evidence after |
| Good for | approvals, renewals, offboarding, reconciliation | investigations, migrations, code changes, open research |

A trigger that starts a process, a nightly job, a decision table and a BPMN process are all automations. "Automation"
here means that whole family. The domain map also has a context named
[Automation](../DOMAIN-MAP.md), which is one narrow part of it: the occurrences a tenant's recipes react to.

## A model inside an automation does not make it an agent

A process step may ask a model a question: is this clause a limitation of liability? Which of these five categories
fits this message? The path is still declared, and the model answers one typed question at one point on it. Its answer is
an observation, and a decision table decides what the process does with it
([thesis 8](08-models-observe-declarations-decide.md)).

So "deterministic or not" is not the line between the two. An automation with a judgment in it is still an automation,
because nobody but its author chose the route.

## A mission is a contract, not a prompt

An agent in a loop with tools and a sentence of instruction has no way to be wrong. It stops when it says it is done.
A mission ([ADR 0089](../adr/0089-missions-goal-bound-agent-work.md)) replaces the sentence with terms that something
else can check:

- **A goal** held as acceptance criteria, each with a version.
- **A scope**: which records, actions or files it may change.
- **An envelope**: tokens, tool calls and a deadline.
- **An approval** by a person, bound to a digest of the goal and the envelope. Change either one and it needs approving
  again.
- **A done-check** the agent does not control: recorded facts first, then judged criteria. Missing evidence is
  `insufficient`, which never passes.

The model still plans, and it is often good at it. What it does not do is mark its own work, widen its own scope or
approve its own result. The record says which parts of this are built.

## One floor under both

A process step and an agent's tool call reach the system the same way: an Ash action, under the actor's grants, into the
same audit trail. A consequential act is one governed invocation whoever asked for it
([ADR 0055](../adr/0055-consequential-acts-are-governed-invocations.md)). There is no agent path with its own rules
([thesis 5](05-agents-are-users.md)).

That shared floor is what lets the two nest:

- **A process can start an agent run.** The run is one step; the process waits, then routes on how it ended.
- **An agent's act can start a process**, and any act of an agent's that needs approval waits for a person's decision,
  as anyone else's does.

## Work moves from missions to automations

A mission is the more expensive way to do something. It costs tokens, a person's approval and a review each time. It is
worth that while the path is unknown.

After the third mission of the same kind, the path is usually known. Its steps are on record, and so are the points
where a person had to step in. That is the time to draw the process, put its decisions in a table and leave a model only
where language still has to be read. The mission's criteria become the process's tests.

This is the same movement as [thesis 8's spectrum](08-models-observe-declarations-decide.md#the-spectrum), one level up,
and the same rule as [zero, one, many](../adr/0070-upstream-first-placement.md): once is an exception, and a repeat is a
missing declaration. A person makes that move today. Nothing here turns a finished mission into a process by itself.

## Starting inside an enterprise that already has software

Almost nobody starts empty. There is an ERP, a CRM with fifteen years of custom fields, a scheduler nobody dares touch
and an approval that happens by email. Replacing them first is how these programmes fail.

1. **Map the contexts.** Name the parts of the business, their words and who owns which fact
   ([thesis 1](01-model-your-domain.md#name-the-contexts-first)). This needs no code and is useful on its own.
2. **Wrap, do not replace.** Describe one legacy table as a resource with `ash_strangler`, or bring a system's records in
   through a declared mapping. The old application keeps working and stays the system of record.
3. **Govern what you wrapped.** Policies, audit and approvals now apply to the old data, for people and agents alike.
4. **Automate the known paths** in that one context.
5. **Give missions the unknown ones**: the investigation, the backlog of exceptions, the next table to map.
6. **Cut over a context when it has earned it**, or never. A context can stay wrapped for good.

At each step every fact has exactly one system of record. Before cutover it is the legacy system; after it, the new one.
It is never both.

## The honest cost

**Two tools need a judgement about which to use.** Teams will write a mission for something that was a decision table all
along, because prose is quicker to write than a table. The question at the top of this page is the check.

**Criteria are hard to write.** A goal that cannot be stated as something checkable is not ready to be a mission. That is
useful to find out before the tokens are spent, and it is still work.

**The contract slows the first run.** Someone has to approve the goal and the envelope. For a question whose answer
changes nothing, an ordinary agent run without a mission is the right tool, and it exists.

## Further reading

- [ADR 0089 — missions: goal-bound agent work](../adr/0089-missions-goal-bound-agent-work.md), including its build order
- [ADR 0030 — events trigger processes](../adr/0030-events-trigger-processes.md)
- [ADR 0031 — the legacy estate is projected, not cut over](../adr/0031-the-legacy-estate-is-projected-not-cut-over.md)
- [Thesis 5](05-agents-are-users.md) for the shared action layer, and
  [thesis 8](08-models-observe-declarations-decide.md) for what a model's answer may do
