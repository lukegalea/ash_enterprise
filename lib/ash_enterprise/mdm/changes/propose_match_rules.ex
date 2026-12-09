defmodule AshEnterprise.Mdm.Changes.ProposeMatchRules do
  @moduledoc """
  Builds a match-rule proposal (`MatchRuleProposal.propose`) from the tenant's
  steward verdicts, inside the create's transaction:

  1. reads the active rule set for the golden resource;
  2. reads every pair a steward confirmed or rejected and keeps those its
     explanation shows were scored by that rule set's rules;
  3. asks `AshMdm.Tuning.propose/2` for new weights over them;
  4. writes the new weights as a draft successor (`MatchRuleSet.create_version`),
     as the proposing actor, so their grants on rule sets decide;
  5. replays the verdicts under both versions through the tenant's band table
     (`AshEnterprise.Mdm.MatchReplay`, banding by `Banding.preview/3`, recorded
     nowhere) and stores the result on the proposal.

  Nothing here changes matching: the draft scores nothing until a person
  activates the proposal. No model is asked. A proposal whose weights equal the
  active ones is refused, since there is nothing to review.
  """

  use Ash.Resource.Change

  require Ash.Query

  alias AshEnterprise.Mdm.{Banding, MatchCandidate, MatchReplay, MatchRuleSet}

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.before_action(changeset, &propose(&1, context))
  end

  defp propose(changeset, context) do
    tenant = changeset.tenant
    golden_resource = Ash.Changeset.get_attribute(changeset, :golden_resource)
    write = [tenant: tenant, actor: context.actor, authorize?: context.authorize?]

    split_mode = Ash.Changeset.get_argument(changeset, :split_mode) || :in_sample
    held_out_ids = Ash.Changeset.get_argument(changeset, :held_out_ids)
    disjoint? = split_mode == :deterministic_holdout or is_list(held_out_ids)

    with {:ok, base} <- active_rule_set(golden_resource, tenant),
         verdicts = verdicts(tenant),
         comparable = Enum.filter(verdicts, &MatchReplay.comparable?(base.rules, &1.explanation)),
         {train, held_out} = comparable_split(comparable, disjoint?, held_out_ids, tenant),
         :ok <- verify_split_sizes(disjoint?, train, held_out),
         %{rules: rules, report: report} = AshMdm.Tuning.propose(base.rules, train),
         :ok <- moved(base.rules, rules),
         {:ok, table} <- Banding.definition(tenant),
         {:ok, replay} <-
           replay_for(disjoint?, base, rules, verdicts, train, held_out, tenant, table),
         {:ok, draft} <- draft(base, rules, write) do
      Ash.Changeset.force_change_attributes(changeset, %{
        base_rule_set_id: base.id,
        rule_set_id: draft.id,
        band_table_id: table.id,
        proposer: "AshMdm.Tuning #{Application.spec(:ash_mdm, :vsn)}",
        verdicts_digest: digest(train),
        tuning: Enum.map(report, &json_safe/1),
        replay: replay.summary,
        changed_pairs: replay.changed,
        flips: replay.summary["flips"]
      })
    else
      {:error, field, message} ->
        Ash.Changeset.add_error(changeset, field: field, message: message)

      {:error, error} ->
        Ash.Changeset.add_error(changeset, error)
    end
  end

  # ADR 0047 §7: the default replay stays the in-sample diagnostic (weights
  # learned and replayed over the same verdicts). A disjoint replay trains on
  # the optimise split only and is scored on the held-out verdicts — explicit
  # ids win, otherwise a salted deterministic draw carves the split.
  defp comparable_split(comparable, disjoint?, held_out_ids, tenant)

  defp comparable_split(comparable, false, nil, _tenant), do: {comparable, []}

  defp comparable_split(comparable, _disjoint?, held_out_ids, _tenant)
       when is_list(held_out_ids) do
    held_out = MapSet.new(held_out_ids, &to_string/1)

    {held_out_verdicts, optimise} =
      Enum.split_with(comparable, &MapSet.member?(held_out, to_string(&1.id)))

    {optimise, held_out_verdicts}
  end

  defp comparable_split(comparable, true, nil, tenant) do
    salt = "mdm_match_rules:" <> to_string(tenant)
    weights = [optimise: 60, calibration: 40, test: 0]

    {optimise, held_out} =
      Enum.split_with(comparable, fn verdict ->
        AshEnterprise.SystemOne.Splits.assign_split(verdict.id, salt: salt, weights: weights) ==
          :optimise
      end)

    {optimise, held_out}
  end

  defp verify_split_sizes(false, _train, _held_out), do: :ok

  defp verify_split_sizes(true, train, held_out)
       when train != [] and held_out != [],
       do: :ok

  defp verify_split_sizes(true, _train, _held_out),
    do:
      {:error, :golden_resource,
       "insufficient comparable verdicts for disjoint optimise/held-out split"}

  # The in-sample diagnostic replays every verdict the tenant has (the
  # replay skips the incomparable ones itself), exactly as before Gate 0.
  defp replay_for(false, base, rules, verdicts, _train, _held_out, tenant, table) do
    MatchReplay.replay(base.rules, rules, verdicts, band(tenant, table))
  end

  defp replay_for(true, base, rules, _verdicts, train, held_out, tenant, table) do
    MatchReplay.replay_split(base.rules, rules, train, held_out, band(tenant, table))
  end

  defp active_rule_set(golden_resource, tenant) do
    MatchRuleSet
    |> Ash.Query.filter(golden_resource == ^golden_resource and status == :active)
    |> Ash.read_one(tenant: tenant, authorize?: false)
    |> case do
      {:ok, %MatchRuleSet{} = rule_set} -> {:ok, rule_set}
      {:ok, nil} -> {:error, :golden_resource, "has no active match rule set"}
      {:error, error} -> {:error, error}
    end
  end

  # Every pair a person decided: a confirm is a match, a reject is not. Read
  # as the machine, like the matcher that generated them; the proposal keeps
  # their ids and bands, never their values.
  defp verdicts(tenant) do
    MatchCandidate
    |> Ash.Query.filter(status in [:confirmed, :rejected])
    |> Ash.Query.select([:id, :explanation, :status])
    |> Ash.Query.sort(id: :asc)
    |> Ash.read!(tenant: tenant, authorize?: false)
    |> Enum.map(fn candidate ->
      %{
        id: candidate.id,
        explanation: candidate.explanation,
        verdict: if(candidate.status == :confirmed, do: :match, else: :non_match)
      }
    end)
  end

  defp moved(rules, rules),
    do: {:error, :golden_resource, "no rule earned a new weight from the steward verdicts"}

  defp moved(_before, _after), do: :ok

  defp digest(verdicts) do
    ids = verdicts |> Enum.map(& &1.id) |> Enum.sort() |> Enum.join("\n")
    :sha256 |> :crypto.hash(ids) |> Base.encode16(case: :lower)
  end

  defp band(tenant, table), do: &Banding.preview(&1, tenant, pinned: table.id)

  defp draft(base, rules, write) do
    MatchRuleSet
    |> Ash.Changeset.for_create(
      :create_version,
      %{from_rule_set_id: base.id, rules: rules, survivorship: base.survivorship},
      write
    )
    |> Ash.create()
  end

  defp json_safe(entry),
    do: Map.new(entry, fn {key, value} -> {to_string(key), json_value(value)} end)

  defp json_value(value) when is_atom(value) and value not in [nil, true, false],
    do: to_string(value)

  defp json_value(value), do: value
end
