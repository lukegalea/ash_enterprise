defmodule AshEnterprise.Promotion.Slot do
  @moduledoc """
  A named implementation point that serves one current implementation and changes only
  by promotion — the `AshPromotion.Slot` fragment instantiated on the platform base, in
  table `promotion_slots`.

  ## Who may do what (ADR 0059, the package's I10)

    * `promote` and `rollback` are **human-only**: neither engine bypass nor the
      system-actor bypass reaches them, so only the caller's own grants authorize one,
      and their `AshAgent.Effects` declare `approval: :confirm` — over ACP the act
      routes as a governed invocation the person confirms, and the invocation runs as
      them. `promoted_by_id` is the person, or the invocation that ran for one.
    * `build_shadow`, `purge`, `record_reading` and `demote_by_guard` are
      **machinery-only**: the `oban` system actor reaches them, and no grant row does.
      A person asks for a purge now through `purge_now`, which runs the machinery sweep
      act as the system actor.
    * `open` and the reads go through the grant union like everything else.

  ## The sweeps

  The fragment ships three scheduled sweeps with hardcoded crons and no actor
  (`actor_persister :none` — the DSL cannot read config), so neither the scheduler's read
  of the slots nor the job has anyone the grant union knows. `extra_grants:` adds the one
  path that admits them: a call `ash_oban` marked as its own, for the three sweep actions
  and that read (`AshEnterprise.Security.Checks.ScheduledTrigger`). Nothing else may set
  the mark, and it opens no other action. The queues are this host's
  (`config :ash_enterprise, Oban`), same as every trigger's.

  Each sweep writes the slot from inside an update of the same slot, which the platform's
  version lock refuses; `AshEnterprise.Promotion.Changes.KeepSweepWrites` ends that outer
  update without a write of its own.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Promotion,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    human_only: [:promote, :rollback, :purge_now],
    machinery_only: [:build_shadow, :purge, :record_reading, :demote_by_guard],
    extra_grants: [
      {AshEnterprise.Security.Checks.ScheduledTrigger,
       actions: [:read, :sweep_reading, :sweep_purge, :sweep_trim]}
    ],
    extra_extensions: [AshAgent.Effects],
    fragments: [AshPromotion.Slot]

  # The package's own host wiring: its validations and the host differ read
  # inserted_at (newest shadow run first), beside the platform's created_on.
  attributes do
    create_timestamp :inserted_at, public?: true
    update_timestamp :updated_at, public?: true
  end

  postgres do
    table "promotion_slots"
    repo AshEnterprise.Repo
  end

  changes do
    # Both acts write the candidates, in no tenant's chain, before the slot's own event in
    # the person's. An outcome recorded meanwhile takes the two audit locks tenant first.
    change AshEnterprise.Audit.Changes.AuditLockFirst,
      on: [:update],
      where: action_is([:promote, :rollback])

    # After the sweep's own hook: an action's changes run before the resource's.
    change AshEnterprise.Promotion.Changes.KeepSweepWrites,
      on: [:update],
      where: action_is([:sweep_reading, :sweep_purge, :sweep_trim])

    # The DMN gate file lands only through its PR (ADR 0102, W5 PR C): the
    # person's promote or rollback raises the Attention entry naming the
    # table's digest and the file to change, never editing the file itself.
    change AshEnterprise.Promotion.Changes.RaiseLandingEntry,
      on: [:update],
      where: action_is([:promote, :rollback])
  end

  actions do
    update :purge_now do
      description """
      The person's go-at purge (the `purge <slot>` verb, confirm-gated): one more
      machinery purge attempt now, as the `oban` system actor. Every refusal is the
      sweep's own telemetry and a warning — `{:in_flight, n}` is an answer, not an
      error — so the act reports the slot as it is and leaves the retry to the sweep.
      """

      accept []
      require_atomic? false

      change AshEnterprise.Promotion.Changes.RunPurgeSweep
    end
  end

  effects do
    # The cutover is a person's recorded act (I10, ADR 0047): confirm-gated over ACP.
    action :promote,
      kind: :execute,
      destructive?: false,
      open_world?: false,
      approval: :confirm,
      intent: :approve,
      edits: [{AshEnterprise.Promotion.Candidate, [:update]}]

    action :rollback,
      kind: :execute,
      destructive?: false,
      open_world?: false,
      approval: :confirm,
      intent: :approve,
      edits: [{AshEnterprise.Promotion.Candidate, [:update]}]

    action :purge_now,
      kind: :execute,
      destructive?: false,
      open_world?: false,
      approval: :confirm,
      intent: :approve,
      edits: [{AshEnterprise.Promotion.Candidate, [:update]}]
  end
end
