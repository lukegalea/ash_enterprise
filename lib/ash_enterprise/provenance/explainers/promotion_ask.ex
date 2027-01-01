defmodule AshEnterprise.Provenance.Explainers.PromotionAsk do
  @moduledoc """
  Why did this value count? — the package explainer for a seam row's `result`
  (`AshEnterprise.Promotion.SeamRow`): the chain is the package's
  (`AshPromotion.Explain.from_row/2`) — slot key, epoch, candidate, artifact content
  hash, and the residual route an unknown took, with the `:not_recorded` gap for an
  answer whose explaining candidate was released before the row was recorded.

  The package answers in plain maps (it is pure and reads nothing), so this module
  translates: the ask is the activity (`promotion_seam_row:<id>`), the slot and the
  epoch are what it used, and the candidate is what the value was derived from —
  named by the candidate's registry token and carrying the content hash that served.
  The row's own status and value are the subject the walk already renders.

  This module does the reading the package never does: the row's slot and candidate,
  as the reader, with their actor and authorization on. A slot or candidate the
  reader may not read is an `:unreadable` gap that carries no identifier — never a
  bypass; any other read failure is the `:failed` gap.
  """

  @behaviour AshEnterprise.Provenance.Explainer

  alias AshEnterprise.Promotion.{Candidate, SeamRow, Slot}
  alias AshProvenance.{EntityRef, Gap, Step}

  @impl true
  def explain(%{value: %Ash.ForbiddenField{}}, _ctx), do: :pass

  def explain(%{resource: SeamRow, field: :result, record: row} = subject, ctx) do
    {slot, slot_gaps} = read(row.slot_id, Slot, subject, ctx)
    {candidate, candidate_gaps} = read(row.candidate_id, Candidate, subject, ctx)

    %{steps: plain_steps, gaps: plain_gaps} =
      AshPromotion.Explain.from_row(row, %{slot: slot, candidate: candidate})

    {:ok,
     %{
       steps: translate(plain_steps, subject, row, candidate),
       gaps: Enum.map(plain_gaps, &release_gap(&1, subject)) ++ slot_gaps ++ candidate_gaps,
       antecedents: [],
       correlation_ids: %{}
     }}
  end

  def explain(_subject, _ctx), do: :pass

  # The package's plain chain, as PROV-DM statements about the row's result: the
  # ask used the slot and its epoch, and the value derives from the candidate that
  # served it (named by the artifact content hash it carried).
  defp translate(plain_steps, subject, row, candidate) do
    by_ask =
      for name <- [:slot, :epoch],
          value = shown(plain_step(plain_steps, name).value) do
        Step.new!(
          relation: :used,
          entity: subject.address,
          activity: activity(row),
          granularity: :record,
          value: value,
          summary: "the ask's #{to_string(name)}"
        )
      end

    derived =
      if is_struct(candidate, Candidate) do
        [
          Step.new!(
            relation: :was_derived_from,
            entity: subject.address,
            antecedent:
              EntityRef.new!(resource: "promotion_candidate", id: to_string(candidate.id)),
            granularity: :value,
            value: content_hash(candidate.artifact),
            summary: note(plain_steps) || "the candidate that served the ask"
          )
        ]
      else
        []
      end

    residual =
      case plain_step(plain_steps, :residual).value do
        ref when is_map(ref) and ref != %{} ->
          [
            Step.new!(
              relation: :used,
              entity: subject.address,
              activity: activity(row),
              granularity: :record,
              summary: "the unknown took the #{ref["kind"]} route"
            )
          ]

        _answered_or_gone ->
          []
      end

    by_ask ++ derived ++ residual
  end

  defp plain_step(plain_steps, name) do
    Enum.find(plain_steps, %{step: name, value: nil, note: nil}, &(&1.step == name))
  end

  defp note(plain_steps) do
    case plain_step(plain_steps, :artifact).note do
      note when is_binary(note) -> note
      _warm -> nil
    end
  end

  # The release gap: the package's `:not_recorded` map, against the value it explains.
  defp release_gap(%{summary: summary}, subject),
    do: Gap.new!(kind: :not_recorded, of: subject.address, summary: summary)

  defp activity(row), do: "promotion_seam_row:" <> to_string(row.id)

  defp shown(value) when is_binary(value) or is_number(value) or is_boolean(value),
    do: {:value, value}

  defp shown(_), do: nil

  defp content_hash(artifact) when is_map(artifact) do
    case artifact["content_hash"] do
      hash when is_binary(hash) -> {:value, hash}
      _none -> nil
    end
  end

  defp content_hash(_none), do: nil

  # Every read is the reader's own, through the resource's primary read. These rows
  # are append-only and the row names them by id, so a read that returns nothing is
  # a row the reader's policy withholds: it is reported `:unreadable`, not
  # `:not_recorded`. Anything else that goes wrong is the `:failed` gap.
  defp read(nil, _resource, _subject, _ctx), do: {nil, []}

  defp read(id, resource, subject, ctx) do
    case Ash.get(resource, id, actor: ctx.actor, tenant: ctx.tenant) do
      {:ok, record} when not is_nil(record) ->
        {record, []}

      {:ok, nil} ->
        {nil, [Gap.new!(kind: :unreadable, of: subject.address)]}

      {:error, %Ash.Error.Forbidden{}} ->
        {nil, [Gap.new!(kind: :unreadable, of: subject.address)]}

      {:error, _refused} ->
        {nil, [Gap.new!(kind: :failed, of: subject.address)]}
    end
  end
end
