defmodule AshEnterprise.Journeys.World.ReviewJudgment do
  @moduledoc """
  A judgment waiting for a person's verdict, for a journey to open by name: an
  assistant's reply judged against one house-style standard, with an answer the
  band table sends to review.

  No model is called. The answer is recorded on the ledger as the recorder writes
  one (the state sealed by the ledger's own change), then banded by the production
  step (`AshEnterprise.SystemOne.Banding.Step`) through a published band table. The
  journey's name for the record is the reply's case in its subject id.
  """

  @behaviour AshEnterprise.Journeys.World.Record

  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Quality
  alias AshEnterprise.Quality.Projections.ReplyText
  alias AshEnterprise.Quality.Questions
  alias AshEnterprise.SystemOne.Banding.Resolver
  alias AshEnterprise.SystemOne.Banding.Step
  alias AshEnterprise.SystemOne.JudgedState
  alias AshEnterprise.SystemOne.Judgment

  @question :hs5_promise_only_agreed_to
  @reply "The launch will ship next week with every feature."
  # Between the table's two thresholds, so the answer is neither admitted nor dropped.
  @probability 0.7
  @thresholds %{"threshold" => "0.95", "threshold_low" => "0.05"}

  @impl true
  def prepare!(_context), do: :ok

  @impl true
  def seed!(name, %{tenant: tenant}) do
    publish_band_table!()

    question = Questions.declared(@question)
    state = ReplyText.state(%{text: @reply})
    subject_id = "agent_reply:example-run/#{name}/1"

    judgment =
      Judgment
      |> Ash.Changeset.for_create(
        :record,
        %{
          id: Ash.UUID.generate(),
          question_id: question.question_id,
          question_hash: question.question_hash,
          question_version: question.version,
          family: to_string(Questions.family()),
          subject_type: Quality.subject_type(),
          subject_id: subject_id,
          state_digest: JudgedState.digest(state),
          answer_kind: :noul,
          probabilities: %{"true" => "0.7", "false" => "0.3"},
          model_spec_requested: "winnow:12b",
          model_version: "winnow:12b",
          model_digest: "sha256:" <> String.duplicate("a", 64),
          runtime_version: "synthetic-runtime-1",
          profile: "winnow_gpu_12b",
          latency_us: 1_234,
          mode: :live
        },
        actor: SystemActor.process(),
        tenant: tenant,
        context: %{judgments: %{judged_state: state}}
      )
      |> Ash.create!()

    {:ok, %{banding: banding, band: :review}} =
      Step.band(
        [
          %{
            question: question,
            answer: %AshAi.Evaluate.Noul{probability: @probability},
            observation_id: judgment.id
          }
        ],
        family: to_string(Questions.family()),
        tenant: tenant,
        subject: %{"type" => judgment.subject_type, "id" => subject_id},
        predicate: question.question_id,
        subject_state_digest: judgment.state_digest
      )

    banding
  end

  # The family's table as a certification publishes one: in the platform
  # organization, where the default resolver finds it.
  defp publish_band_table! do
    platform = Seeder.seed_platform_organization()
    family = to_string(Questions.family())
    key = Resolver.band_table_key(family)

    {:ok, xml} =
      AshJudgments.Calibration.ProposalDmn.render(
        %{
          "definition_key" => key,
          "family_tag" => "judgments:family:#{family}",
          "thresholds" => @thresholds
        },
        score_input: Questions.score_inputs(),
        low_band: :admit_no
      )

    Definition.create!(%{key: key, name: key, xml: xml}, authorize?: false, tenant: platform.id)
    |> Definition.publish!(authorize?: false, tenant: platform.id)
  end
end
