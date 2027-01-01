defmodule AshEnterprise.Promotion.ShadowRun do
  @moduledoc """
  One recorded comparison of a candidate against the seam journal — the
  `AshPromotion.ShadowRun` fragment instantiated on the platform base, in table
  `promotion_shadow_runs`.

  The run is machinery end to end (`machinery_only`): the slot's `build_shadow` opens
  it, and the fragment's `run_shadow` trigger replays it. The trigger's worker
  enqueues on the run's create and carries no actor (`actor_persister :none`), so the
  system-actor bypass cannot reach it — `ash_oban`'s own interaction check is the
  machinery path, narrowed to the replay action alone.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Promotion,
    ownership: :none,
    tenant?: false,
    lifecycle?: false,
    archival?: false,
    machinery_only: [:start, :run_shadow, :complete, :fail],
    fragments: [AshPromotion.ShadowRun]

  # The package's own host wiring: its validations and the host differ read
  # inserted_at (newest shadow run first), beside the platform's created_on.
  attributes do
    create_timestamp :inserted_at, public?: true
    update_timestamp :updated_at, public?: true
  end

  postgres do
    table "promotion_shadow_runs"
    repo AshEnterprise.Repo

    references do
      reference :slot, on_delete: :restrict
      reference :candidate, on_delete: :restrict
    end
  end

  # The fragment's `run_shadow` trigger carries no actor; `ash_oban`'s interaction
  # check is the machinery path for exactly that action.
  policies do
    bypass AshOban.Checks.AshObanInteraction do
      authorize_if action(:run_shadow)
      authorize_if AshOban.Checks.AshObanInteraction
    end
  end

  relationships do
    belongs_to :slot, AshEnterprise.Promotion.Slot do
      public? true
      define_attribute? false
      description "The slot whose seam the run replayed."
    end

    belongs_to :candidate, AshEnterprise.Promotion.Candidate do
      public? true
      define_attribute? false
      description "The candidate the run measured."
    end
  end
end
