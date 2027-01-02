defmodule AshEnterprise.Promotion.Slot do
  @moduledoc """
  A named implementation point that serves one current implementation and changes only
  by promotion — the `AshPromotion.Slot` fragment instantiated on the platform base, in
  table `promotion_slots`.

  ## Who may do what (ADR 0059, the package's I10)

    * `promote`, `rollback` and `purge_now` are the **platform operator's**
      (`AshEnterprise.Security.Checks.SlotOperator`): a slot serves the whole host, so a
      tenant's grants, however broad, do not reach them. They are **human-only** too:
      neither engine bypass nor the system-actor bypass reaches them. Their
      `AshAgent.Effects` declare `approval: :confirm` — over ACP the act routes as a
      governed invocation the person confirms, and the invocation runs as them.
      `promoted_by_id` is the person, or the invocation that ran for one.
    * `build_shadow`, `purge`, `record_reading` and `demote_by_guard` are
      **machinery-only**: the `oban` system actor reaches them, and no grant row does.
    * The scheduled sweeps run as the scheduler.
    * `open` is the platform operator's alone, and human-only like the cutover: no system
      actor and no engine opens a slot. `AshEnterprise.Promotion.AgentGate` opens
      `agent.gate` at its first recorded call, as trusted server code with authorization
      off.
    * The reads go through the grant union like everything else.

  ## The sweeps

  The fragment ships three scheduled sweeps with hardcoded crons and no actor
  (`actor_persister :none` — the DSL cannot read config), so neither the scheduler's read
  of the slots nor the job has anyone the platform's policies know.
  `AshEnterprise.Security.Checks.ScheduledTrigger` admits them, a call with no actor that
  `ash_oban` marked as its own: in the grant union for that read, and in the sweeps' own
  policy for the sweeps, which are machinery-only. The queues are this host's
  (`config :ash_enterprise, Oban`), same as every trigger's.

  The purge sweep releases nothing here. What a slot served before is kept until the
  platform operator purges it (`AshEnterprise.Promotion.Validations.PurgeIsAskedFor`), and
  no promotion can follow until then: a slot holds one retired candidate.

  Each sweep writes the slot from inside an update of the same slot, which the platform's
  version lock refuses; `AshEnterprise.Promotion.Changes.KeepSweepWrites` ends that outer
  update without a write of its own.
  """

  @cutover [:promote, :rollback, :purge_now]
  @sweeps [:sweep_reading, :sweep_purge, :sweep_trim]

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Promotion,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    human_only: [:open, :promote, :rollback, :purge_now],
    machinery_only: [
      :build_shadow,
      :purge,
      :record_reading,
      :demote_by_guard,
      :sweep_reading,
      :sweep_purge,
      :sweep_trim
    ],
    extra_grants: [
      {AshEnterprise.Security.Checks.ScheduledTrigger, actions: [:read]},
      # The read too: the acts name a slot the operator has to be able to see.
      {AshEnterprise.Security.Checks.SlotOperator,
       actions: [:read, :open, :promote, :rollback, :purge_now]}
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

  # Beside the grant union, as the approval posture's own policy is on
  # `AshEnterprise.Accounts.Organization`: which people an act on the whole host belongs to
  # is not a question of rows, so a tenant's `:global` write does not answer it.
  policies do
    policy action(@cutover) do
      authorize_if {AshEnterprise.Security.Checks.SlotOperator, actions: @cutover}
    end

    policy action(:open) do
      authorize_if {AshEnterprise.Security.Checks.SlotOperator, actions: [:open]}
    end

    policy action(@sweeps) do
      authorize_if {AshEnterprise.Security.Checks.ScheduledTrigger, actions: @sweeps}
    end
  end

  validations do
    validate AshEnterprise.Promotion.Validations.PurgeIsAskedFor,
      on: [:update],
      where: action_is(:purge)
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
      where: action_is(@sweeps)

    # The DMN gate file lands only through its PR (ADR 0102, W5 PR C): the
    # person's promote or rollback raises the Attention entry naming the
    # table's digest and the file to change, never editing the file itself.
    change AshEnterprise.Promotion.Changes.RaiseLandingEntry,
      on: [:update],
      where: action_is([:promote, :rollback])

    change AshEnterprise.Promotion.Changes.SayRefusals,
      on: [:update],
      where: action_is([:promote, :rollback, :purge_now])
  end

  actions do
    update :purge_now do
      description """
      Release what the slot served before its last switch (the `purge <slot>` verb,
      confirm-gated). Nothing else releases it, and after it there is no rollback. While
      something still uses it nothing is released, and the act is refused in words that
      say to try again.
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

    # It ends the way back, so nothing undoes it.
    action :purge_now,
      kind: :execute,
      destructive?: true,
      open_world?: false,
      approval: :confirm,
      intent: :approve,
      edits: [{AshEnterprise.Promotion.Candidate, [:update]}]
  end
end
