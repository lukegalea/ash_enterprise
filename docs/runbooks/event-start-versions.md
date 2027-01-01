# Runbook: keeping the process versions events start, across the `ash_bpmn` upgrade

Written 2027-01-01. Code: `AshEnterprise.Process.EventStarts`, `AshEnterprise.Release`. Tests:
`test/ash_enterprise/process/event_starts_test.exs`. The decision is
[ADR 0029](../adr/0029-process-configuration-is-tenant-data.md).

Run this once, when a deployment moves to a build whose `ash_bpmn` is `b674aff` or later. Before it, an event starts
the latest version the organization itself published. From it on, an event starts the organization's
`Process.Binding`, or the platform's baseline without one. The step writes a Binding where the two would differ.

Run every command from the new build, which need not be started for it, against the database of the deployment. In a
source checkout, `mix ash_enterprise.bpmn.event_starts` does the same with `--apply`, `--check` and `--rollback ID`.

## Ahead of time

```bash
bin/ash_enterprise eval "AshEnterprise.Release.bind_event_starts()"
```

It writes nothing. Settle every row it counts as "to be settled by a person": while there is one, `apply` refuses.
Rows listed "for information" block nothing. They say which disabled subscriptions, and which failed events of retired
ones, would start another version if a person acts on them after the upgrade.

## The deploy

1. **Back up** the database: [backup-and-restore.md](backup-and-restore.md).
2. **Stop** the application, so nobody publishes in between.
3. **Apply**, and keep what it prints. The `written` lines carry the ids a rollback takes, and appear as each
   organization is committed.

   ```bash
   bin/ash_enterprise eval "AshEnterprise.Release.bind_event_starts(apply: true)"
   ```

4. **Check.** It must end with status 0. It fails on a start that would change with nobody known to have chosen it.
   Starts a person or a release chose to change are listed apart and do not fail it: read them.

   ```bash
   bin/ash_enterprise eval "AshEnterprise.Release.check_event_starts()"
   ```

   The check compares with how events started before the upgrade, so it belongs to this deploy only. Afterwards a
   version published and not yet chosen is a difference to it, and not a fault.

5. **Start** the new build, after its migrations: [deploy-and-rollback.md](deploy-and-rollback.md).

## Afterwards

Publishing and putting in use are two acts. An organization that holds a version, by this step or by choice, keeps it
when somebody publishes a later one: events start the later one only once a person presses "Use this version" on
`/app/versions`. The process catalogue marks each such row. Tell the people who publish recipes before the deploy.

## When the new build ran without it

At every start the application makes the same comparison (`AshEnterprise.Process.EventStartCheck`) and logs one error
when an organization published a process, holds no version of it, and its events start the platform's: "events start the
platform's process where the organization published its own", with the organization ids and the keys. It says nothing
about a key somebody chose a version for, a person or a release, and it never stops the start. When the comparison
itself cannot run, on a database that is not migrated for example, it logs a warning instead.

The error has two causes, and the log cannot tell them apart:

- **The step was skipped.** The organization's own process no longer runs for its events.
- **The organization published a version since**, while it follows the platform's process. That is no fault: the
  version waits to be chosen.

Settle either one on `/app/versions`, as a person of that organization: "Use this version" on the version that should
run. To stay on the platform's process and end the message, choose the organization's own version and then the
platform's: from then on the choice is recorded, and a newer platform version waits to be chosen too.

What doing it late can repair, and what it cannot:

| | |
|---|---|
| Events from now on | Repaired, by the choice on the page. `apply` also writes it where the two processes have the same content, but it refuses as long as one row in the whole deployment is undecided. After the upgrade that is usual: every organization with a recipe on a baseline has such a row. So use the page. |
| Cases already started on the platform's process | Not repaired. A case keeps the version it started on, to its end. |
| Events already handled | Not repaired. Each was recorded as started, and is not started again. |
| Steps of a recipe whose grant covers the organization's own version | They did not run in those cases, and do not run there later. New cases on the organization's version run them again. |

To find those cases, read the organization's instances of the key that started since the deploy and whose definition
belongs to the platform.

## When something is wrong

- `apply` refused: nothing was written. Settle the rows and run it again, or start the old build.
- `apply` stopped part of the way: the organizations before it keep their rows. Run it again once the cause is gone;
  it writes only what is missing.
- To undo it, with the application stopped, give the ids it printed:

  ```bash
  bin/ash_enterprise eval 'AshEnterprise.Release.rollback_event_starts(["<id>", "<id>"])'
  ```

  A row that somebody changed since is kept, with the reason. The old build ignores these rows for events, so it can
  start with or without them.
