defmodule AshEnterprise.Compliance.RepositorySettingsWorker do
  @moduledoc """
  Records CC8.1's repository-settings evidence once a day (`config/config.exs` crontab):
  whether the default branch of each declared repository requires a reviewed pull request,
  requires status checks, and refuses force pushes and deletion, read through the declared
  operations (`AshEnterprise.Compliance.RepositorySettings` over
  `AshEnterprise.Compliance.GithubApi`) and recorded like
  `AshEnterprise.Audit.ChainVerifyWorker` records its verification.

  For each declared organization the sweep records one artifact per scope with
  `AshCompliance.Ownership.Evidence.record/4` (`method: :examine`,
  `environment_class: :production`). A check that fails — a protection that does not
  require review, a branch with none — files a finding naming this producer, status
  `:noncompliant`, at the grain `{organization, "CC8.1", "repository_settings",
  "owner/name"}`; a scope the forge would not answer (a typed provider error, recorded
  unknown) files one status `:error`. Only a scope whose checks all pass resolves that
  scope's open finding, and a repository the forge refuses never fails the sweep: the
  other repositories still record.

  The job does nothing until a deployment enables it
  (`config :ash_enterprise, __MODULE__, enabled: true`) and names its repositories, the
  organization the evidence belongs to, and a token the forge will answer
  (`EVIDENCE_GITHUB_TOKEN`, `config/runtime.exs`).
  """

  use Oban.Worker, queue: :default, max_attempts: 3, unique: [period: 3600]

  require Logger

  alias AshCompliance.Ownership.Evidence
  alias AshEnterprise.Compliance.RepositorySettings
  alias AshEnterprise.Platform.SystemActor

  @producer "module:#{inspect(__MODULE__)}"
  @subject_type "repository_settings"
  @gap "repository_settings_not_enforced"
  @unreadable_gap "repository_settings_unreadable"

  @doc """
  The criteria this module records evidence for. Read by
  `AshCompliance.Ownership.Resolver.proves_producer/2`; `docs/controls.json` rows that
  name this module as their evidence producer must appear here.
  """
  def evidence_controls, do: RepositorySettings.evidence_controls()

  @doc "The producer name every artifact carries, as `docs/controls.json` spells it."
  def producer, do: @producer

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    config = Application.get_env(:ash_enterprise, __MODULE__) || []

    if config[:enabled] == true and config[:repositories] not in [nil, []] do
      run(config)
    else
      {:ok, :disabled}
    end
  end

  @doc """
  Collects the repository settings and records them for every organization, the way the
  freshness sweep enumerates them (one `:organization` names just that one, in tests).

  Returns `{:ok, [{scope, outcome}]}` per organization — `:ok`, `:unknown` or the number
  of findings — or `{:error, reason}` when nothing could be collected (the configuration
  is invalid) or a write failed. Options: `:now`, and `:collect`, the collector (default
  `RepositorySettings.collect/1`, replaced in tests).
  """
  @spec run(keyword()) :: {:ok, [{String.t(), term()}]} | {:error, term()}
  def run(config) do
    now = Keyword.get_lazy(config, :now, &DateTime.utc_now/0)

    organizations =
      case config[:organization] do
        nil -> Enum.map(AshEnterprise.Accounts.list_organizations!(authorize?: false), & &1.id)
        id -> [id]
      end

    collect = Keyword.get(config, :collect, &RepositorySettings.collect/1)

    case collect.(config) do
      {:ok, results} ->
        recorded =
          for org <- organizations, result <- results do
            {result.scope, record(org, result, now)}
          end

        {:ok, recorded}

      {:error, error} ->
        {:error, error}
    end
  end

  defp record(org, result, now) do
    failed = Enum.filter(result.checks, &(&1.status == :fail))
    unknown? = result.checks == [] or Enum.any?(result.checks, &(&1.status not in [:pass, :fail]))

    cond do
      unknown? ->
        file_finding(org, result.scope, unreadable(now))
        record_evidence(org, result, now)

      failed != [] ->
        file_finding(org, result.scope, not_enforced(failed, now))
        record_evidence(org, result, now)

      true ->
        with :ok <- resolve(org, result.scope, now) do
          record_evidence(org, result, now)
        end
    end
  end

  defp record_evidence(org, result, now) do
    content =
      Jason.encode!(%{
        "scope" => result.scope,
        "collected_at" => DateTime.to_iso8601(result.collected_at),
        "source" => result[:source] || %{},
        "checks" =>
          Enum.map(result.checks, fn check ->
            %{
              "id" => check.id,
              "status" => Atom.to_string(check.status),
              "resource" => check[:resource],
              "detail" => check[:detail]
            }
          end)
      })

    Enum.reduce_while(evidence_controls(), :ok, fn control, :ok ->
      case Evidence.record(org, control, content,
             producer: @producer,
             media_type: "application/json",
             method: :examine,
             subject_type: @subject_type,
             subject_id: result.scope,
             environment_class: :production,
             collected_at: result.collected_at,
             now: now,
             actor: SystemActor.oban(),
             authorize?: false
           ) do
        {:ok, _artifact} -> {:cont, :ok}
        {:error, error} -> {:halt, {:error, error}}
      end
    end)
  end

  defp not_enforced(failed, now) do
    %{
      status: :noncompliant,
      severity: :high,
      gap: @gap,
      explanation:
        "#{Enum.map_join(failed, ", ", & &1.id)} not enforced on the default branch " <>
          "(#{Enum.map_join(failed, "; ", &"#{&1[:resource]}: #{&1[:detail]}")}).",
      seen_at: now
    }
  end

  defp unreadable(now),
    do: %{
      status: :error,
      severity: :high,
      gap: @unreadable_gap,
      explanation: "The repository's settings could not be read from the forge.",
      seen_at: now
    }

  # A scope whose checks all pass closes the finding an earlier failure or unreadable
  # scope opened. The finding keeps its status; resolved_at says when it passed again.
  defp resolve(org, scope, now) do
    with {:ok, findings} <-
           AshCompliance.Domain.findings_for_organization(org, authorize?: false) do
      findings
      |> Enum.filter(
        &(&1.subject_type == @subject_type and &1.subject_id == scope and
            is_nil(&1.resolved_at))
      )
      |> Enum.reduce_while(:ok, &resolve_finding(&1, &2, now))
    end
  end

  defp resolve_finding(finding, :ok, now) do
    ops = [
      {:set, :resolved_at, now},
      {:set, :last_seen_at, now},
      {:set, :explanation, "The repository's settings passed every check."}
    ]

    case AshCompliance.Domain.apply_finding_ops(finding, ops, authorize?: false) do
      {:ok, _finding} -> {:cont, :ok}
      {:error, error} -> {:halt, {:error, error}}
    end
  end

  defp file_finding(org, scope, finding) do
    Logger.error("Repository settings for #{scope} record a finding: #{finding.explanation}")

    grain = %{
      organization_id: org,
      control_id: "CC8.1",
      subject_type: @subject_type,
      subject_id: scope
    }

    with {:ok, row} <- AshCompliance.Domain.upsert_finding_grain(grain, authorize?: false) do
      first_seen = if row.first_seen_at, do: [], else: [{:set, :first_seen_at, finding.seen_at}]

      ops =
        first_seen ++
          [
            {:set, :status, finding.status},
            {:set, :severity, finding.severity},
            {:set, :gap, finding.gap},
            {:set, :last_seen_at, finding.seen_at},
            {:set, :resolved_at, nil},
            {:set, :explanation, String.slice(finding.explanation, 0, 1_000)}
          ]

      case AshCompliance.Domain.apply_finding_ops(row, ops, authorize?: false) do
        {:ok, _finding} -> :ok
        error -> error
      end
    end
  end
end
