defmodule AshEnterprise.Process do
  @moduledoc """
  Which version of a process or decision a tenant runs.

  `AshEnterprise.Bpmn` holds processes, decisions' rules live in `AshEnterprise.Decisions`,
  and since the trigger-engine adoption the event-triggered dispatch itself — subscriptions,
  the cursor and the dispatch ledger — lives there too, instantiated from `ash_bpmn`'s
  trigger resources. This domain holds the one thing that remains irreducibly *host* policy:
  the `Binding`, which says which definition of a given key a tenant runs, so the platform
  can ship a baseline and a tenant can diverge from it deliberately rather than by forking it
  forever. Resolution is `Resolver`; the engine reads pinned definitions through
  `DefinitionLoader`.

  ## What starts, and who chooses it

  A start by key, an event's start and a call activity's child all ask
  `DefinitionLoader.resolve/3` (over `Resolver`): the tenant's `Binding`, else the platform's
  baseline, else the tenant's own latest published version. So a tenant that runs only
  baselines starts them for its events, and publishing a version does not switch a tenant that
  follows a baseline or has chosen one. A person chooses on the versions page (`Version`,
  `Binding.use_version`), which says what the choice does before they confirm it.

  Also the three host callbacks the process engine requires — `AssignmentResolver`,
  `ActionInvoker` and `DecisionResolver` — which are the seams that keep business logic out of
  the diagram, and `TaskNotices`, the engine's `AshBpmn.TaskNotifier`, which tells the people a
  task's reminder, escalation or expiry names and keeps one `TaskNotice` per firing and person.

  The design, and the measurements the event dispatch rests on, are in
  `docs/plans/event-triggered-processes.md`; the replacement of the prototype's trigger
  pipeline by the library's engine is TRD §10.
  """

  use Ash.Domain,
    otp_app: :ash_enterprise,
    extensions: [AshAdmin.Domain]

  admin do
    show? true
  end

  resources do
    resource AshEnterprise.Process.Binding
    # The versions there are to choose from, worked out when they are read. No table.
    resource AshEnterprise.Process.Version
    # The people a task's timer told, one row per firing and person (`TaskNotices`).
    resource AshEnterprise.Process.TaskNotice
  end
end
