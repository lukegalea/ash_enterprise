defmodule AshEnterprise.Execution.AgentDriftCheck do
  @moduledoc """
  At every boot, asks for a new version of each code-declared agent whose published
  version this build's tools no longer match, in every tenant that has one.

  A tenant's published version pins the definitions of the tools it was approved with
  (`AshAgent.AgentVersion.Definition.check_pinned/1`). A deploy that changes one of them
  leaves the version in force unable to start a run (`AshAgent.AgentVersion.DefinitionDrift`):
  correct, since nobody approved the new definitions, but until now nothing asked for a
  version that would be. This check finds those tenants and asks, through
  `AshEnterprise.Execution.enable_agent_from_code/2`, which forks the current baseline
  into a draft and requests its publish, and on a second boot reports the request
  already waiting instead of asking again.

  ## Who asks

  A publish request is a person's: it runs as the person who asked, and an agent never
  publishes an agent (ADR 0043, ADR 0055). So the request is made as the person who asked
  for the version now in force, the requester of its succeeded `apply_publish`
  invocation, provided they are still an active member of the tenant. The publish itself
  still waits for an approver under the tenant's posture, exactly as when that person
  asked the first time. When there is no such person (the version was published some
  other way, or they have left), nothing is asked and the log says so; an administrator
  runs `mix ash_enterprise.assistant.enable`.

  The waiting approval is a human task in the approvers' queue (`/app/approvals`), and
  the assistant's page links it on every refused answer (`AshEnterprise.Assistant.Ask`).

  Off in `:test` (`config :ash_enterprise, agent_drift_check?: false`), where each test
  seeds inside its own sandbox; tests call `check/2` directly.

  ## What it logs

  Reasons, never content. A check that fails says the step it failed at
  (`:version_in_force`, `:requester`, `:request`), the error's class and type, the fields it
  names and the actions it came through, never its message
  (`AshEnterprise.Execution.AgentDriftCheck.Failure`).
  """

  require Ash.Query
  require Logger

  alias AshAgent.AgentVersion.{Definition, DefinitionDrift}
  alias AshAgent.Invocation.Target
  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Execution
  alias AshEnterprise.Execution.AgentDriftCheck.Failure
  alias AshEnterprise.Execution.{AgentVersion, Invocation}
  alias AshEnterprise.Platform.PrivilegeSync
  alias AshEnterprise.Security.ActorContext

  # The agents declared in code that tenants publish.
  @agents [AshEnterprise.Assistant.Agent]

  @typedoc "What the check found for one agent in one tenant."
  @type outcome ::
          :none
          | :current
          | {:requested, String.t()}
          | {:skipped, :no_requester | :requester_inactive | :requester_not_member}
          | {:error, Failure.t()}

  @doc "A one-off boot task: checks every tenant, then exits."
  @spec child_spec(term()) :: Supervisor.child_spec()
  def child_spec(_arg),
    do: %{id: __MODULE__, start: {Task, :start_link, [&run/0]}, restart: :temporary}

  @doc "Checks every agent in every tenant; returns `{tenant, key, outcome}` for each."
  @spec run() :: [{Ash.UUID.t(), String.t(), outcome()}]
  def run do
    results =
      for tenant <- PrivilegeSync.tenants(), agent <- @agents do
        {tenant, key!(agent), check(agent, tenant)}
      end

    for {tenant, key, outcome} <- results, reported?(outcome) do
      Logger.warning("agent #{key} in tenant #{tenant} #{describe(outcome)}")
    end

    results
  end

  @doc """
  Checks `agent` in `tenant`: `:none` when the tenant has no published version,
  `:current` when it matches this build, `{:requested, outcome}` when a new version's
  publish was asked for (`"requested"` or `"already_requested"`), `{:skipped, reason}`
  when there is no person to ask as, or `{:error, failure}` when a step failed or raised.
  """
  @spec check(module(), Ash.UUID.t()) :: outcome()
  def check(agent, tenant) do
    with {:ok, version} <- step(:version_in_force, fn -> version_in_force(agent, tenant) end),
         {:ok, actor} <- step(:requester, fn -> requester(version, tenant) end),
         {:ok, %{"outcome" => outcome}} <-
           step(:request, fn ->
             Execution.enable_agent_from_code(agent, actor: actor, tenant: tenant)
           end) do
      {:requested, outcome}
    end
  end

  # A step's own answer, or its failure: an error returned and one raised are told alike.
  defp step(name, fun) do
    case fun.() do
      {:error, error} -> {:error, Failure.new(name, error)}
      answer -> answer
    end
  rescue
    error -> {:error, Failure.new(name, error)}
  end

  # The tenant's published version when this build no longer matches it.
  defp version_in_force(agent, tenant) do
    case Execution.latest_published_agent_version(key!(agent),
           authorize?: false,
           tenant: tenant,
           not_found_error?: false
         ) do
      {:ok, nil} -> :none
      {:ok, version} -> drifted(version)
      {:error, error} -> {:error, error}
    end
  end

  defp drifted(version) do
    case Definition.check_pinned(version) do
      {:ok, _version} -> :current
      {:error, %DefinitionDrift{}} -> {:ok, version}
      {:error, error} -> {:error, error}
    end
  end

  # The person who asked for `version`, as an actor in `tenant`, built now: their roles
  # as they are today decide what the request may do.
  defp requester(version, tenant) do
    with {:ok, user_id} <- requester_id(version, tenant),
         {:ok, user} <- user(user_id) do
      context = ActorContext.build(user)

      if context.organization_id == tenant,
        do: {:ok, ActorContext.attach(user, context)},
        else: {:skipped, :requester_not_member}
    end
  end

  # Only the columns it needs: these are every publish the tenant ever approved, and one
  # old row with a value this build no longer loads (an `approval_basis` since retired)
  # would otherwise fail the read, and the check with it.
  defp requester_id(version, tenant) do
    target = Target.name(AgentVersion, :apply_publish)
    id = to_string(version.id)

    Invocation
    |> Ash.Query.filter(target == ^target and status == :succeeded)
    |> Ash.Query.select([:executing_principal, :authorization_details])
    |> Ash.Query.sort(created_on: :desc)
    |> Ash.read!(authorize?: false, tenant: tenant)
    |> Enum.find(fn row ->
      Enum.any?(row.authorization_details || [], &(&1["identifier"] == id))
    end)
    |> case do
      %{executing_principal: %{type: :person, id: user_id}} -> {:ok, user_id}
      %{executing_principal: %{"type" => "person", "id" => user_id}} -> {:ok, user_id}
      _none -> {:skipped, :no_requester}
    end
  end

  defp user(user_id) do
    case Ash.get(User, user_id, authorize?: false, not_found_error?: false) do
      {:ok, %User{lifecycle_status: :active} = user} -> {:ok, user}
      {:ok, %User{}} -> {:skipped, :requester_inactive}
      {:ok, nil} -> {:skipped, :no_requester}
      {:error, error} -> {:error, error}
    end
  end

  defp key!(agent) do
    {:ok, declaration} = AshAgent.Agent.declaration(agent)
    declaration.key
  end

  defp reported?(outcome), do: outcome not in [:none, :current]

  defp describe({:error, failure}),
    do: "could not be checked against this build: failed at #{Failure.describe(failure)}"

  defp describe(outcome), do: "no longer matches this build: #{answer(outcome)}"

  defp answer({:requested, outcome}), do: "publish of a new version #{outcome}"
  defp answer({:skipped, reason}), do: "no request made (#{reason})"
end
