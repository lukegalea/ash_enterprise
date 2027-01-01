defmodule AshEnterprise.Mdm.LearnMatchRulesWorker do
  @moduledoc """
  Looks once a night for match rules that would have agreed with the stewards
  more often, and files what it finds as a proposal
  (`AshEnterprise.Mdm.propose_match_rules/2`, ADR 0047). **It changes no
  matching**: a person activates a proposal, or nothing happens.

    * **No `tenant` arg** (the cron tick): one job per tenant with active rules.
    * **`%{"tenant" => id}`**: each of that tenant's active rule sets.

  On a schedule a proposal is filed only for a change the verdicts clearly
  support, one at a time, and never one a person declined
  (`AshMdm.Changes.ProposeMatchRules`). Most nights there is none, and that is a
  success.

  For every rule set in force it then records the evidence to certify a band
  table for those rules, when none is certified yet and enough new pairs were
  decided (`AshEnterprise.Mdm.LearnedRules.record_evidence/2`). Seed rules get
  this too: their admit threshold was set before anyone decided a pair, and a
  run is the only way a person can replace it with one the decisions support.
  Below the family's minimum the run proposes no table.

  Where a table is certified for the rules in force, or the rules are learned
  ones, it also enqueues `AshEnterprise.Mdm.RescoreWorker`, so that a table
  certified since yesterday reaches the pairs still waiting. Their scores stand
  under rules nobody learned, but the band a score falls in is the new table's.
  """

  use Oban.Worker,
    queue: :induction,
    max_attempts: 3,
    unique: [period: 3_600, keys: [:tenant], states: :incomplete]

  require Ash.Query

  alias AshEnterprise.Mdm
  alias AshEnterprise.Mdm.{LearnedRules, MatchRuleSet, RescoreWorker}
  alias AshEnterprise.Platform.SystemActor
  alias AshMdm.Errors.NothingToPropose

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant" => tenant}}) when is_binary(tenant) do
    MatchRuleSet
    |> Ash.Query.filter(status == :active)
    |> Ash.read!(tenant: tenant, authorize?: false)
    |> Enum.reduce_while(:ok, fn rule_set, :ok ->
      with :ok <- propose(rule_set, tenant), :ok <- follow_up(rule_set, tenant) do
        {:cont, :ok}
      else
        error -> {:halt, error}
      end
    end)
  end

  def perform(%Oban.Job{}) do
    MatchRuleSet
    |> Ash.Query.filter(status == :active)
    |> Ash.Query.select([:organization_id])
    |> Ash.read!(tenant: nil, authorize?: false)
    |> Enum.map(& &1.organization_id)
    |> Enum.uniq()
    |> Enum.map(&new(%{"tenant" => &1}))
    |> Oban.insert_all()

    :ok
  end

  defp propose(rule_set, tenant) do
    case Mdm.propose_match_rules(rule_set.golden_resource, %{automatic: true},
           tenant: tenant,
           actor: SystemActor.oban()
         ) do
      {:ok, _proposal} -> :ok
      {:error, error} -> if quiet?(error), do: :ok, else: {:error, error}
    end
  end

  # A tenant that publishes no band table has nothing to measure rules by.
  defp quiet?(error) do
    NothingToPropose.nothing_to_propose?(error) or no_band_table?(error)
  end

  defp no_band_table?(%{errors: [_ | _] = errors}) do
    Enum.all?(errors, fn
      %NothingToPropose{reason: {:no_published_baseline, _kind, _key}} -> true
      %NothingToPropose{reason: :no_platform_organization} -> true
      _other -> false
    end)
  end

  defp no_band_table?(_error), do: false

  defp follow_up(rule_set, tenant) do
    with {:ok, _run} <- LearnedRules.record_evidence(rule_set, tenant) do
      rescore(rule_set, tenant)
    end
  end

  defp rescore(%{content_hash: hash} = rule_set, tenant) do
    if LearnedRules.certified?(hash, tenant) or LearnedRules.learned?(hash, tenant) do
      with {:ok, _job} <- Oban.insert(RescoreWorker.new_for(rule_set.id, tenant)), do: :ok
    else
      :ok
    end
  end
end
