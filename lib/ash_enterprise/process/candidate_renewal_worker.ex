defmodule AshEnterprise.Process.CandidateRenewalWorker do
  @moduledoc """
  Looks once an hour, in every organization, for waiting tasks that have nobody left, and names
  the people who hold their roles now (`AshEnterprise.Process.CandidateRenewal.sweep/1`; the
  crontab in `config/config.exs`).

  The job fails, and Oban retries it, only when some task could not be looked at; every
  organization is swept either way.
  """

  use Oban.Worker, queue: :default, max_attempts: 3, unique: [period: 300]

  alias AshEnterprise.Process.CandidateRenewal

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    # Trusted machinery reading the tenant list, not a person's request.
    tallies =
      for %{id: id} <- AshEnterprise.Accounts.list_organizations!(authorize?: false),
          do: {id, CandidateRenewal.sweep(id)}

    case for({id, %{failed: failed}} when failed > 0 <- tallies, do: {id, failed}) do
      [] -> {:ok, Map.new(tallies)}
      failures -> {:error, {:tasks_not_looked_at, failures}}
    end
  end
end
