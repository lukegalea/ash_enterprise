defmodule AshEnterprise.Promotion.Proposals do
  @moduledoc """
  The seam between the package and this host's proposal records
  (`AshPromotion.Proposal`; `config :ash_promotion, proposal:`).

  ## What it binds to, and why

  The plan named `AshStudio.Proposal`, which this host does not instantiate (there is
  no `ash_studio` dependency here), and its fallback `AshEnterprise.Attention.Proposal`
  — which is a **computed projection**: the one list of what waits for a decision, read
  fresh from the records behind it, with no status or check axis of its own and nothing
  to write to. So this module binds the package to the records the attention places
  (`AshEnterprise.Attention.Proposals.Places`) read — the host's own ADR-0079-shaped
  proposals:

    * `AshEnterprise.SystemOne.GateProposal`, `.LawProposal`, `.DmnTableProposal`,
      `.FilterProposal`, `.QuestionProposal` — machinery proposes, a person confirms
      or rejects; the `status` axis is the whole record.
    * `AshEnterprise.Mdm.MatchRuleProposal` — the same shape.
    * `AshEnterprise.Planning.Candidate` — the full axes: `check_status`,
      `freshness` and `disposition`, with a `record_check` writer.

  ## The mapping

  `disposition/2` reads the record's status: `:proposed` stays `:proposed`;
  `:confirmed`, `:approved`, `:activated` and `:applied` are the person's recorded act
  and read `:approved`; `:rejected` and `:refused` read `:rejected`; anything else
  (`:superseded`) passes through unchanged, which refuses a promote the same way.

  `check/2` reads a check axis where the record has one (`Planning.Candidate`'s
  `check_status`: `:correct` → `:passed`, `:incorrect` → `:failed`,
  `:checker_failed`/`:validator_failed` → `:errored` — an instrument that failed is
  never a failed candidate) and otherwise derives from the status, because on these
  records the person's check **is** the confirm (`GateProposal`: "Confirm is a
  person's act (the person check ...)"): a confirmed proposal checks `:passed`, a
  proposed one `:unchecked`, a refused one `:failed`.

  `record_check/5` writes where a writer exists — `Planning.Candidate.record_check`,
  a machinery action, run as the `oban` system actor — and refuses
  `{:error, :no_check_writer}` where the record has none. The package's `verify` logs
  and carries on either way: the check evidence for a status-only proposal is the
  status itself, read again on every `build_shadow` and `promote`.

  ## The ref

  A candidate's `proposal` map names the record: `%{"resource" => module, "id" => id,
  "digest" => ..., "tenant" => ...}`. `tenant` is this host's addition and load-bearing:
  every one of these records is tenant-scoped, while the package calls the behaviour
  from slot machinery that runs in no tenant, so the proposer records the tenant the
  proposal lives in and every read below carries it. Reads are `authorize?: false` —
  the seam runs as machinery, like the package's own internal reads; what a person may
  decide is the proposal record's own policy, at its own page.
  """

  @behaviour AshPromotion.Proposal

  alias AshEnterprise.Platform.SystemActor

  @status_proposals [
    AshEnterprise.SystemOne.GateProposal,
    AshEnterprise.SystemOne.LawProposal,
    AshEnterprise.SystemOne.DmnTableProposal,
    AshEnterprise.SystemOne.FilterProposal,
    AshEnterprise.SystemOne.QuestionProposal,
    AshEnterprise.Mdm.MatchRuleProposal
  ]

  @dispositions %{
    proposed: :proposed,
    confirmed: :approved,
    approved: :approved,
    activated: :approved,
    applied: :approved,
    rejected: :rejected,
    refused: :rejected
  }

  # On a status-only proposal the person's check is the confirm itself.
  @status_checks %{
    proposed: {:ok, :unchecked, nil},
    confirmed: {:ok, :passed, "status:confirmed"},
    approved: {:ok, :passed, "status:approved"},
    activated: {:ok, :passed, "status:activated"},
    applied: {:ok, :passed, "status:applied"},
    rejected: {:ok, :failed, "status:rejected"},
    refused: {:ok, :failed, "status:refused"},
    superseded: {:ok, :incomplete, "status:superseded"}
  }

  # `AshPlanning.Fragment.Candidate`'s own check vocabulary, mapped to the package's.
  @check_statuses %{
    unchecked: {:ok, :unchecked, nil},
    correct: {:ok, :passed, nil},
    incorrect: {:ok, :failed, nil},
    checker_failed: {:ok, :errored, nil},
    validator_failed: {:ok, :errored, nil},
    incomplete: {:ok, :incomplete, nil}
  }

  # The writer's direction: a package check back into the record's own vocabulary.
  @record_checks %{
    unchecked: :unchecked,
    passed: :correct,
    failed: :incorrect,
    errored: :checker_failed,
    incomplete: :incomplete
  }

  @impl true
  def check(ref, _ctx) do
    with {:ok, record} <- record(ref) do
      if status_only?(record) do
        mapped(@status_checks, record.status)
      else
        mapped(@check_statuses, Map.get(record, :check_status))
      end
    end
  end

  @impl true
  def disposition(ref, _ctx) do
    with {:ok, record} <- record(ref) do
      raw = if status_only?(record), do: record.status, else: Map.get(record, :disposition)
      {:ok, Map.get(@dispositions, raw, raw)}
    end
  end

  @impl true
  def record_check(ref, check, _code, _evidence_ref, _ctx) do
    with {:ok, record} <- record(ref),
         {:ok, value} <- writer_check(record, check),
         {:ok, _} <-
           Ash.update(record, %{check_status: value},
             action: :record_check,
             actor: SystemActor.oban()
           ) do
      :ok
    else
      :status_only -> {:error, :no_check_writer}
      :error -> {:error, :unknown_check}
      {:error, reason} -> {:error, reason}
    end
  end

  # The tables' values are the behaviour's answers already; a status the record
  # allows but no table names is an error, never a pass.
  defp mapped(table, value) do
    case Map.fetch(table, value) do
      {:ok, answer} -> answer
      :error -> {:error, {:unknown_status, value}}
    end
  end

  defp status_only?(record), do: record.__struct__ in @status_proposals

  defp writer_check(record, check) do
    if status_only?(record) do
      :status_only
    else
      Map.fetch(@record_checks, check)
    end
  end

  # The records the ref may name. Defined before its uses: a module attribute
  # read in a body compiled above its definition expands to nil.
  @resources %{
    "AshEnterprise.Planning.Candidate" => AshEnterprise.Planning.Candidate,
    "AshEnterprise.Mdm.MatchRuleProposal" => AshEnterprise.Mdm.MatchRuleProposal,
    "AshEnterprise.SystemOne.GateProposal" => AshEnterprise.SystemOne.GateProposal,
    "AshEnterprise.SystemOne.LawProposal" => AshEnterprise.SystemOne.LawProposal,
    "AshEnterprise.SystemOne.DmnTableProposal" => AshEnterprise.SystemOne.DmnTableProposal,
    "AshEnterprise.SystemOne.FilterProposal" => AshEnterprise.SystemOne.FilterProposal,
    "AshEnterprise.SystemOne.QuestionProposal" => AshEnterprise.SystemOne.QuestionProposal
  }

  # The ref names a record this host owns. An unknown resource or a record that is
  # gone is an error, never a pass: nothing may be shadowed or promoted on a proposal
  # that cannot be read.
  defp record(%{"resource" => resource, "id" => id, "tenant" => tenant} = ref)
       when is_binary(resource) and not is_nil(tenant) do
    case Map.fetch(@resources, resource) do
      {:ok, mod} -> get(mod, id, ref)
      :error -> {:error, {:unknown_proposal_resource, resource}}
    end
  end

  # A ref with no tenant to read in: the resource may be known, but nothing is
  # read of it without the scope the ref must carry.
  defp record(%{"resource" => resource} = ref) when is_binary(resource) do
    case Map.fetch(@resources, resource) do
      :error -> {:error, {:unknown_proposal_resource, resource}}
      {:ok, _mod} -> {:error, {:proposal_ref, ref}}
    end
  end

  defp record(other), do: {:error, {:proposal_ref, other}}

  defp get(resource, id, ref) do
    case Ash.get(resource, id, [authorize?: false] ++ tenant_opts(ref)) do
      {:ok, nil} ->
        {:error, {:proposal_not_found, id}}

      {:ok, record} ->
        {:ok, record}

      # A gone record reads as an Invalid carrying NotFound, not {:ok, nil};
      # the ref names nothing, which is the same answer either way.
      {:error, %{errors: errors}} = reason ->
        if Enum.any?(errors, &match?(%Ash.Error.Query.NotFound{}, &1)) do
          {:error, {:proposal_not_found, id}}
        else
          {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp tenant_opts(%{"tenant" => tenant}) when not is_nil(tenant), do: [tenant: tenant]
  defp tenant_opts(_ref), do: []
end
