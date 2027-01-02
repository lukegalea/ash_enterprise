defmodule AshEnterprise.Process.Binding do
  @moduledoc """
  Which definition of a given key this tenant runs.

  The platform ships baseline processes and decisions. A tenant may diverge from one — and the
  point of this resource is that diverging is a *deliberate, recorded, reversible act* rather
  than a fork that quietly becomes permanent.

  ## Absence is the default, and that is load-bearing

  **No row means "follow the platform baseline, latest published."**

  So provisioning a tenant writes nothing; a newly published baseline is live in every tenant
  that has not diverged, immediately; and reverting a customization is *deleting a row*. Any
  design where the default is a row is a design where onboarding a tenant means backfilling one
  row per workflow, forever, and where a tenant that was never customized is indistinguishable
  from one that was and then reverted.

  ## `forked_from_version`

  A tenant's first fork is version 1 in its own scope even when the platform is on version 5,
  because `AssignVersion` numbers within the tenant. This says what it was forked *from*, which
  is what "you are two versions behind" is worked out from. Only a caller of `bind` that knows
  it can say so: a draft does not record it. `use_version`, and a `bind` that does not say, as a
  release's, keep what was there for the tenant's own copy and clear it for a platform version.

  ## Who writes one

    * **A person, on the versions page** (`AshEnterprise.Process.Version`): `use_version`, one
      definition and what the person saw in use. Everything else on the row is worked out here.
    * **A release**, when it is promoted or rolled back: `bind`, as the system.
    * **The step before the engine asked for the Binding** (`EventStarts`): `hold_running`.

  Publishing a version writes none. Once a key has a Binding, a version published later runs
  only when one of these names it.

  ## What rebinding does to running work

  A process instance pins `definition_id` when it is created and keeps it: rebinding changes
  what *new* instances run, and what a call activity they have not reached starts. That is
  `ash_bpmn` usage rule 4, and it is not negotiable here: migrating an in-flight instance onto a
  definition it was never verified against is the failure the versioning exists to prevent.

  A decision is different. A business rule task resolves it when the step runs, so rebinding one
  also changes the steps running cases have not reached, except in a case that started under a
  release, which evaluates the version that release pinned (`DecisionResolver`).

  Audited, because rebinding a workflow is exactly the kind of change an auditor should find
  in the log without being told to look.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Process,
    ownership: :organization_owned,
    lifecycle?: false,
    audit?: true,
    archival?: false

  postgres do
    table "process_bindings"
    repo AshEnterprise.Repo
  end

  attributes do
    uuid_primary_key :id

    attribute :kind, :atom do
      allow_nil? false
      constraints one_of: [:process, :decision]
      public? true
      description "One table for both: a decision is versioned and diverged from identically."
    end

    attribute :key, :string do
      allow_nil? false
      public? true
    end

    attribute :source, :atom do
      allow_nil? false
      constraints one_of: [:platform, :tenant]
      public? true

      description """
      `:tenant` — this tenant authored its own and runs that.
      `:platform` — deliberately pinned to a specific platform version rather than tracking
      the latest, which is what a tenant does when it wants to hold still.
      """
    end

    attribute :target_id, :uuid do
      allow_nil? false
      public? true

      description "The definition this tenant runs. Not a relationship: it may be a process or a decision."
    end

    attribute :bound_version, :integer do
      allow_nil? false
      public? true
      description "Denormalized so a list view is one read."
    end

    attribute :forked_from_version, :integer do
      public? true
      description "The platform version this diverged from. Nil when pinned rather than forked."
    end

    attribute :bound_at, :utc_datetime_usec do
      allow_nil? false
      default &DateTime.utc_now/0
      public? true
    end

    attribute :bound_by_id, :uuid do
      public? true
      description "Who rebound it. Provenance for a change with no other visible author."
    end
  end

  identities do
    identity :one_per_key, [:kind, :key]
  end

  actions do
    defaults [:read]

    create :bind do
      accept [
        :kind,
        :key,
        :source,
        :target_id,
        :bound_version,
        :forked_from_version,
        :bound_by_id
      ]

      upsert? true
      upsert_identity :one_per_key

      # Over a row somebody else wrote, who and when are this caller's: an upsert keeps a value
      # nobody set, and a release would go on carrying the name of the person it overrides.
      change set_attribute(:bound_at, &DateTime.utc_now/0)
      change AshEnterprise.Process.Changes.BindAfresh
    end

    # Holds a tenant at the process version its events start today, for
    # `AshEnterprise.Process.EventStarts`. Not an upsert, so it never replaces a choice
    # somebody made, and the row is read from the named definition rather than accepted. The
    # same grant as `bind` reaches it, and it can write nothing `bind` could not.
    create :hold_running do
      accept []

      argument :definition_id, :uuid do
        allow_nil? false
        description "The tenant's latest published version of the process."
      end

      change set_attribute(:kind, :process)
      change set_attribute(:source, :tenant)
      change AshEnterprise.Process.Changes.HoldRunningVersion
    end

    # A person puts one version in use. They name the definition and say what they saw running;
    # the rest is read from the definition, and the write is refused when something else runs
    # by then (`UseVersion`). The same grant as `bind` reaches it, and it writes nothing `bind`
    # could not.
    create :use_version do
      accept []

      argument :kind, :atom do
        allow_nil? false
        constraints one_of: [:process, :decision]
      end

      argument :definition_id, :uuid do
        allow_nil? false
        description "A published version of this tenant or of the platform."
      end

      argument :seen, :string do
        allow_nil? false

        description "What the person saw in use, as `AshEnterprise.Process.Version.mark/2` names it."
      end

      upsert? true
      upsert_identity :one_per_key

      upsert_fields [
        :source,
        :target_id,
        :bound_version,
        :forked_from_version,
        :bound_at,
        :bound_by_id
      ]

      change set_attribute(:kind, arg(:kind))
      change AshEnterprise.Process.Changes.UseVersion
    end

    # Reverting a customization. Deliberately a destroy rather than a flag: the absence of a
    # row is what "follow the baseline" means, so anything else would be a second way to say it.
    destroy :unbind do
    end

    read :for_kind do
      argument :kind, :atom, allow_nil?: false
      filter expr(kind == ^arg(:kind))
    end

    read :by_key do
      argument :kind, :atom, allow_nil?: false
      argument :key, :string, allow_nil?: false
      filter expr(kind == ^arg(:kind) and key == ^arg(:key))
    end
  end

  code_interface do
    define :bind
    define :hold_running, args: [:definition_id]
    define :use_version, args: [:kind, :definition_id, :seen]
    define :unbind
    define :for_kind, args: [:kind]
    define :by_key, args: [:kind, :key], get?: true
  end
end
