defmodule AshEnterprise.Journeys.World.MorningBrief do
  @moduledoc """
  A morning brief waiting for its owner's approval, as a journey's steps find it: the
  administrator's brief for the world's day, made the way the application makes one.

  The day's meetings are projected as a calendar sync projects them, the `morning.brief`
  process is published as the platform baseline (as `mix ash_enterprise.bpmn.publish`
  does), and `MorningBrief.compose_today` starts it as the administrator. The engine runs
  inline in the test environment, so the draft is composed and the approval task is open
  when `seed!/2` returns.

  Binds the brief itself (`{:morning_brief, name}`); `AshEnterprise.Journeys.World.BriefApproval`
  binds the task that decides it. Either may be seeded first: the brief is made once.
  """

  @behaviour AshEnterprise.Journeys.World.Record

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # the attribute from reading as unused. The path is a fixed file in this app's
  # own priv directory: no input reaches it.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  alias AshEnterprise.Agents.Actions.ComposeToday
  alias AshEnterprise.Agents.MorningBrief
  alias AshEnterprise.Bpmn.Definition
  alias AshEnterprise.Canonical.CalendarEvent
  alias AshEnterprise.Erasure
  alias AshEnterprise.Platform.Seeder
  alias AshEnterprise.Platform.SystemActor
  alias AshEnterprise.Process.Resolver
  alias AshEnterprise.Security.ActorContext

  # The day the world's brief covers, and its meetings (UTC, the test display zone).
  @day ~D[2026-03-02]
  @meetings [
    {"standup", "Team stand-up", ~T[09:00:00], 15, "Room 2"},
    {"budget", "Budget review with Finance", ~T[11:00:00], 60, "Room 4"},
    {"interview", "Interview: engineering candidate", ~T[14:30:00], 45, "Video call"}
  ]

  @impl true
  def prepare!(_context), do: :ok

  @impl true
  def seed!(_name, context), do: ensure!(context)

  @doc "The administrator's brief for the world's day, composed if it is not there yet."
  @spec ensure!(AshEnterprise.Journeys.World.Record.context()) :: Ash.Resource.record()
  def ensure!(%{tenant: tenant, admin: admin}) do
    opts = [
      actor: ActorContext.attach(admin, ActorContext.build(admin, tenant: tenant)),
      tenant: tenant
    ]

    case brief(opts) do
      nil ->
        project_meetings!(admin, tenant)
        publish_process!()
        MorningBrief.compose_today!(%{brief_date: @day}, opts)
        brief(opts) || raise "composing made no brief for #{@day}"

      brief ->
        brief
    end
  end

  defp brief(opts) do
    case ComposeToday.existing(@day, opts[:actor], opts) do
      {:ok, brief} -> brief
      {:error, error} -> raise error
    end
  end

  defp project_meetings!(admin, tenant) do
    scope =
      Erasure.ensure_scope!(:connection, "journey:calendar", %{}, actor: SystemActor.oban())

    for {id, title, at, minutes, location} <- @meetings do
      starts_at = DateTime.new!(@day, at)

      CalendarEvent
      |> Ash.Changeset.for_create(
        :upsert_from_source,
        %{
          title: title,
          starts_at: starts_at,
          ends_at: DateTime.add(starts_at, minutes, :minute),
          location: location,
          status: :confirmed,
          external_system: "calendar",
          external_id: id,
          erasure_scope_id: scope.id,
          owner_id: admin.id,
          owner_type: :user,
          owning_user_id: admin.id,
          owning_business_unit_id: admin.owning_business_unit_id
        },
        tenant: tenant,
        authorize?: false
      )
      |> Ash.create!()
    end
  end

  @sobelow_skip ["Traversal.FileModule"]
  defp publish_process! do
    Resolver.forget_platform_tenant()
    platform = Seeder.seed_platform_organization()
    opts = [actor: SystemActor.process(), tenant: platform.id]

    %{
      key: "morning.brief",
      name: "Morning brief",
      xml: File.read!(Application.app_dir(:ash_enterprise, "priv/bpmn/morning_brief.bpmn"))
    }
    |> Definition.create!(opts)
    |> Definition.publish!(opts)
  end
end
