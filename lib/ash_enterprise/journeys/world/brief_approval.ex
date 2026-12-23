defmodule AshEnterprise.Journeys.World.BriefApproval do
  @moduledoc """
  The open approval task of the administrator's morning brief
  (`AshEnterprise.Journeys.World.MorningBrief`), which the `morning.brief` process opened
  on its owner.
  """

  @behaviour AshEnterprise.Journeys.World.Record

  alias AshEnterprise.Agents.BriefDecision
  alias AshEnterprise.Journeys.World.MorningBrief
  alias AshEnterprise.Security.ActorContext

  @impl true
  def prepare!(_context), do: :ok

  @impl true
  def seed!(_name, %{tenant: tenant, admin: admin} = context) do
    brief = MorningBrief.ensure!(context)
    actor = ActorContext.attach(admin, ActorContext.build(admin, tenant: tenant))

    case BriefDecision.open_task(brief, actor: actor, tenant: tenant) do
      {:ok, task} -> task
      {:error, error} -> raise error
    end
  end
end
