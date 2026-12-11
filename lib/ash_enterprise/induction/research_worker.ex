defmodule AshEnterprise.Induction.ResearchWorker do
  @moduledoc """
  The durable research job (the synthesis plan's S4 harness): one job per
  walk, one queue, retry on top of the checkpoint. A kill costs at most the
  generation that was mid-flight — the retry finds the walk's checkpoint
  row (`AshEnterprise.SystemOne.InductionCheckpoint`) and resumes it
  bit-for-bit, which is the harness's pass bar, not an aspiration.

  The args name the space and its problem; the corpus comes from the
  recorded outcomes (`AshEnterprise.Induction.LawOutcomes`), never the
  live tree — the phase's kill criterion. A job whose space is unknown
  fails honestly (`{:error, :unknown_space}`), and Oban's retry sees the
  same refusal, not a crash loop.

  Completion announces `run_completed` (the checkpoint's `:save` emits it);
  the proposal a completed walk feeds is filed through the ordinary ADR 0079
  machinery by the caller that reads the result, never by this job.
  """

  # `unique` on the walk's identity: the same run_ref must not race itself.
  # Retries are replay-safe by construction — a retry finds the checkpoint
  # and resumes it bit-for-bit, costing at most the generation mid-flight.
  use Oban.Worker,
    queue: :induction,
    max_attempts: 3,
    unique: [
      period: 3_600,
      states: [:available, :scheduled, :executing, :retryable],
      keys: [:space, :run_ref]
    ]

  require Logger

  alias AshEnterprise.Induction.{LawOutcomes, LawProposers, LawScorer, LawSpace, Research}

  @impl true
  def perform(%Oban.Job{args: args}) do
    with {:ok, {space_mod, proposers, scorer, cases}} <- space(args["space"], args),
         {:ok, result} <-
           Research.run!(space_mod, proposers, scorer, cases,
             space: args["space"],
             run_ref: args["run_ref"],
             seed: args["seed"],
             max_generations: args["max_generations"],
             cases_digest: LawOutcomes.corpus_digest(cases),
             tenant: args["tenant"],
             context: %{
               law_id: args["law_id"],
               tier: :likely,
               paths: [],
               proposals_per_generation: args["proposals_per_generation"] || 16
             }
           ) do
      Logger.info("research walk #{args["run_ref"]} finished: #{result.stop_reason}")
      :ok
    end
  end

  # The registry of spaces a job may name. A new space is one entry here:
  # its module trio and its cases builder over recorded corpora.
  defp space("laws", args) do
    law_id = args["law_id"]

    cases =
      law_id
      |> LawOutcomes.corpus()
      |> Enum.map(fn row ->
        %{line_text: row.line_text, outcome: row.outcome, file: row.file, law_id: row.law_id}
      end)

    {:ok, {LawSpace, [LawProposers], LawScorer, cases}}
  end

  defp space(_other, _args), do: {:error, :unknown_space}
end
