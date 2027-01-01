defmodule AshEnterprise.Promotion.Differ do
  @moduledoc """
  Two promotion candidates (`AshEnterprise.Promotion.Candidate`), by meaning — the
  artifact registry's differ for the `:promotion_candidate` type.

  The package ships no candidate differ, so this is the host's, in the plan's shape:

    * **Same kind** — the comparison proxied through the candidate's own naming: the
      artifact (`type`, `key`, `version`, `content_hash`, and every `locator` entry
      compared by name), the claim, the decoder and its options, and the acceptance
      gate. The candidate never hides a value change behind "the hash moved": what the
      artifact names is what the diff says moved.
    * **Cross-kind** — the one move the same-kind view cannot express: "moved from
      kind A to kind B", and whether the two sides were measured under the same
      contract ("contract equal? yes/no/unknown"). The contract digest each side was
      measured under is its newest complete shadow run's, read with authorization off
      (machinery reads of machinery rows, like every internal package read); a side
      never shadowed reads unknown.

  The candidate rows are append-only history — the diff the artifact pages show is the
  honest "what moved between these two proposals", not an edit to one.
  """

  @behaviour AshVersions.Differ

  require Ash.Query

  alias AshEnterprise.Promotion.ShadowRun
  alias AshVersions.Change

  @impl true
  def aspects do
    [
      kind: "Kind",
      artifact: "Artifact",
      claim: "Claim",
      decoder: "Decoder",
      acceptance: "Acceptance",
      contract: "Contract"
    ]
  end

  @impl true
  def diff(old, new, _opts) do
    {:ok,
     Enum.concat([
       kind_move(old, new),
       Change.value(:claim, old.claim, new.claim),
       Change.value(:decoder, decoder(old), decoder(new)),
       Change.keyed(:decoder, decoder_opts(old), decoder_opts(new)),
       Change.keyed(:artifact, artifact(old), artifact(new)),
       acceptance(old, new)
     ])}
  end

  # Cross-kind: the same slot's implementation moved kinds. Whether the contract was
  # the same on both sides is the one question a kind move leaves open.
  defp kind_move(old, new) do
    if old.kind == new.kind do
      []
    else
      [
        %Change{
          aspect: :kind,
          kind: :changed,
          subject: nil,
          option: "contract equal?",
          from: to_string(old.kind),
          to: "#{to_string(new.kind)} — contract equal? #{contract_answer(old, new)}"
        }
      ]
    end
  end

  defp contract_answer(old, new) do
    case {measured_under(old), measured_under(new)} do
      {{:ok, digest}, {:ok, digest}} -> "yes"
      {{:ok, _}, {:ok, _}} -> "no"
      _none -> "unknown"
    end
  end

  # The contract digest the candidate was measured under: its newest complete shadow
  # run's (runs are keyed to the candidate hash, so a changed artifact re-measures).
  defp measured_under(candidate) do
    hash = artifact(candidate)["content_hash"]

    ShadowRun
    |> Ash.Query.filter(candidate_hash == ^hash and complete == true)
    |> Ash.Query.sort(inserted_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.Query.select(:contract_digest)
    |> Ash.read_one(authorize?: false)
    |> case do
      {:ok, %{contract_digest: digest}} when is_binary(digest) -> {:ok, digest}
      _none -> :none
    end
  end

  defp artifact(candidate), do: candidate.artifact || %{}

  defp decoder(candidate), do: candidate.decoder && to_string(candidate.decoder)

  defp decoder_opts(candidate), do: candidate.decoder_opts || %{}

  # The acceptance gate is written at propose and never edited after verify; a
  # difference between two candidates' gates is part of what moved.
  defp acceptance(old, new) do
    Change.keyed(:acceptance, acceptance_map(old), acceptance_map(new))
  end

  defp acceptance_map(candidate) do
    candidate.acceptance
    |> case do
      nil -> %{}
      %{} = map -> %{"gate" => map}
    end
  end
end
