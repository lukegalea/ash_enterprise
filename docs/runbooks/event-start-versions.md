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
  The command cannot check who made the choice. Whoever runs it names the person, so name the one who decided. In the
  audit log the change is the system actor's, and the person is only a field of the row (`bound_by_id`).
  **Starts by key run the chosen version at once, on the old build too**; events follow it from the upgrade on.
- **Disable the subscription**, as that person on `/app/triggers`, where the process should not start.
- **Publish the decision again**, for an `undetermined` row, which has no key to choose for: as one table, with a hit
  policy other than COLLECT and plain strings as its `process_key` entries. Or disable its subscription. The step reads
  a decision only where it can be sure of every process it may name, so some that name none are listed here as well.
- **Take a COLLECT route through the step by hand.** It stays `undetermined` whatever is chosen. Its events do not
  start the processes its table names: they start the **subscription's own process**, once for each event, and nothing
  where it has none. So that is the one process to choose a version of. To keep such a route:

  1. Find its versions. The row prints `tenant=`, `decision=` and `subscriptions=`, but no version ids. This reads them,
     and writes nothing:

     ```bash
     PGOPTIONS='-c default_transaction_read_only=on' psql "${DATABASE_URL/#ecto:/postgresql:}" \
       -v tenant='<tenant>' -v subscription='<one of subscriptions>' <<'SQL'
     SELECT s.process_key, d.version, d.id AS version_id,
            CASE WHEN d.organization_id = s.organization_id THEN 'own' ELSE 'platform' END AS published_by
     FROM bpmn_subscriptions s
     JOIN bpmn_definitions d ON d.key = s.process_key AND d.status = 'published'
      AND (d.organization_id = s.organization_id
           OR d.organization_id = (SELECT id FROM organizations WHERE unique_name = 'platform'))
     WHERE s.organization_id = :'tenant' AND s.key = :'subscription' AND s.status = 'published'
     ORDER BY published_by, d.version DESC;
     SQL
     ```

     The first `own` line is the version its events start today. No line at all means that the subscription has no
     process of its own, or that nobody published it: there is nothing to choose.
  2. Choose one of these ids with `choose_event_start`, as above.
  3. Disable its subscription on `/app/triggers` just before step 2 of the deploy. `apply` no longer refuses over it,
     and it is listed for information. Write down which ones you disabled for this.
  4. Enable it again directly after step 5. From then on it starts the chosen version.

  **Always count the events in between as lost**, and those from just before that were not swept yet. One that a sweep
  passes while the subscription is disabled starts nothing, leaves no row to drive again, and does not start later. But
  not every event is passed by then: one that is still unswept when the subscription is enabled does start. So **wait
  for the first sweep after enabling, up to a minute**, before you start anything by hand, or a case can start twice.
  Then look in the audit log for the events it listens to in that time, and start by hand only what has no case yet.

  To have the table choose the process instead, publish the decision again as the bullet before says. That changes which
  processes its events start.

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

## Afterwards

Publishing and putting in use are two acts. An organization that holds a version, by this step or by choice, keeps it
when somebody publishes a later one: events start the later one only once a person presses "Use this version" on
`/app/versions`. The process catalogue marks each such row. Tell the people who publish recipes before the deploy.

Once the new build runs, a version is chosen on that page and no longer with `choose_event_start`: the page says what the
choice changes, and refuses when something else has been put in use meanwhile.

## When the new build ran without it

At every start the application makes the same comparison (`AshEnterprise.Process.EventStartCheck`) and logs one error
when an organization published a process, holds no version of it, and its events start the platform's: "events start the
platform's process where the organization published its own", with the organization ids and the keys. It never stops the
start. When the comparison itself cannot run, on a database that is not migrated for example, it logs a warning instead.

A second message, a warning, names the keys where a Binding holds another version than the organization's newest and
neither a person nor an active release is recorded as having chosen it. Setup code writes such a Binding, and so does
`apply`. Where the newest version was published since, this is no fault: it waits to be chosen. Otherwise, look at which
version is in use on `/app/versions` and choose the one that should be.

The log leaves out:

- a key a person or an active release chose a version for;
- **a decision route whose processes cannot be read from its table**, because no key can be named. Its events may
  start another process than before;
- **a key the organization published nothing under.** If the platform published it, the organization's events started
  nothing before the upgrade and start the platform's process now.

`bind_event_starts()` is the full list, with these rows too. It writes nothing, and can be run while the application runs:

```bash
bin/ash_enterprise eval "AshEnterprise.Release.bind_event_starts()"
```

The error has two causes, and the log cannot tell them apart:

- **The step was skipped.** The organization's own process no longer runs for its events.
- **The organization published a version since**, while it follows the platform's process. That is no fault: the
  version waits to be chosen.

Settle either one on `/app/versions`, as a person of that organization: "Use this version" on the version that should
run. To stay on the platform's process and end the message, choose the organization's own version and then the
platform's: from then on the choice is recorded, and a newer platform version waits to be chosen too. That switches
twice: an event that is handled between the two starts a case on the organization's own version, and that case stays on
it. Do the two directly after each other, at a quiet moment.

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
- **To go back to the old build**, roll the rows back first. Its events ignore them, but its starts by key do not: they
  would stay at the version written, whatever is published later. With the application stopped, give the ids `apply`
  printed:

  ```bash
  bin/ash_enterprise eval 'AshEnterprise.Release.rollback_event_starts(["<id>", "<id>"])'
  ```

  A row that somebody changed since is kept, with the reason. So is a version recorded with `choose_event_start`: that
  is a person's choice, and is changed by choosing again.
- **Once the old build runs again, enable the subscriptions that were disabled for this step**, on `/app/triggers`: the
  rollback does not do it, and until then their events start nothing. What is said above of the events in between, and of
  waiting for the first sweep, holds here too. On the old build they start the newest version the organization itself
  published.
- **After a rollback, do not start the new build.** Its events would start the platform's process where the
  organization published its own. Run `apply` and the check again first.
