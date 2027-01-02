# Runbook: keeping the process versions events start, across the `ash_bpmn` upgrade

Written 2027-01-01. Code: `AshEnterprise.Process.EventStarts`, `AshEnterprise.Release`. Tests:
`test/ash_enterprise/process/event_starts_test.exs`. The decision is
[ADR 0029](../adr/0029-process-configuration-is-tenant-data.md).

Run this once, when a deployment moves to a build whose `ash_bpmn` is `b674aff` or later. Before it, an event starts
the latest version the organization itself published. From it on, an event starts the organization's
`Process.Binding`, or the platform's baseline without one. The step writes a Binding where the two would differ.

Run every command from the new build, which need not be started for it, against the database of the deployment. In a
source checkout, `mix ash_enterprise.bpmn.event_starts` does the same with `--apply`, `--check` and `--rollback ID`,
and `mix run --no-start -e '...'` takes the one call it has no option for.

## Ahead of time

```bash
bin/ash_enterprise eval "AshEnterprise.Release.bind_event_starts()"
```

It writes nothing. While a row is counted as "to be settled by a person", `apply` refuses. Somebody of that organization
decides each one, in one of three ways:

- **Choose the version to run**, for a `platform_differs` or `no_own_copy` row. The row prints the ids: `runs=` is the
  version events start today, `would_run=` the platform's. Give the one that should run, and the id of the person who
  decided, who must be an active person of the organization:

  ```bash
  bin/ash_enterprise eval \
    'AshEnterprise.Release.choose_event_start("<organization id>", "<version id>", "<person id>")'
  ```

  It prints what it recorded, or why it wrote nothing. To change the choice, run it again with the other version.
  **Starts by key run the chosen version at once, on the old build too**; events follow it from the upgrade on.
- **Disable the subscription**, as that person on `/app/triggers`, where the process should not start.
- **Publish the decision again**, for an `undetermined` row, which has no key to choose for: as one table, with a hit
  policy other than COLLECT and plain strings as its `process_key` entries. Or disable its subscription. The step reads
  a decision only where it can be sure of every process it may name, so some that name none are listed here as well.

Then run the report again. Rows listed "for information" block nothing. They start nothing until a person enables a
subscription, publishes a draft or drives failed events again, and each line says what that would do after the upgrade:
start another version than today, start one that cannot be told from here, or start today's only until the platform
publishes a version of its own.

## The deploy

1. **Back up** the database: [backup-and-restore.md](backup-and-restore.md).
2. **Stop** the application, so nobody publishes in between.
3. **Apply**, and keep what it prints. The `written` lines carry the ids a rollback takes, and appear as each
   organization is committed.

   ```bash
   bin/ash_enterprise eval "AshEnterprise.Release.bind_event_starts(apply: true)"
   ```

4. **Check.** It must end with status 0. It fails on a start that would change with nobody known to have chosen it.
   Starts a person or a release chose to change are listed apart and do not fail it: read them, above all one marked
   `goes_back_to_an_older_version_of_its_own`, where the newest version the organization published stops starting.

   ```bash
   bin/ash_enterprise eval "AshEnterprise.Release.check_event_starts()"
   ```

   The check compares with how events started before the upgrade, so it belongs to this deploy only. Afterwards a
   version published and not yet chosen is a difference to it, and not a fault.

5. **Start** the new build, after its migrations: [deploy-and-rollback.md](deploy-and-rollback.md).

## When something is wrong

- `apply` refused: nothing was written. Settle the rows and run it again, or start the old build.
- `apply` stopped part of the way: the organizations before it keep their rows. Run it again once the cause is gone;
  it writes only what is missing.
- **To go back to the old build**, roll the rows back first. Its events ignore them, but its starts by key do not: they
  would stay at the version written, whatever is published later. With the application stopped, give the ids `apply`
  printed:

  ```bash
  bin/ash_enterprise eval 'AshEnterprise.Release.rollback_event_starts(["<id>", "<id>"])'
  ```

  A row that somebody changed since is kept, with the reason. So is a version recorded with `choose_event_start`: that
  is a person's choice, and is changed by choosing again.
- **After a rollback, do not start the new build.** Its events would start the platform's process where the
  organization published its own. Run `apply` and the check again first.
