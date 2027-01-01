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
