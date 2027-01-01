defmodule AshEnterprise.Assistant.LookupControlsTest do
  @moduledoc """
  The assistant's read tools offer only their action's own arguments
  (`action_parameters []`, `AshEnterprise.Assistant.Lookup`). A model can still send Ash's
  filter, sort, limit or count beside them; the call is refused, through the toolset a run's
  step builds, and the control is never applied. A tool refuses nothing else: the same call
  without the control reads.
  """

  # async: false: `AssistantFixtures.in_zone!/1` writes the application environment.
  use AshEnterprise.DataCase, async: false

  alias AshAgent.Run.Toolset
  alias AshEnterprise.Test.AssistantFixtures, as: F
  alias AshEnterprise.Test.DailyFixtures, as: D

  @target "AshEnterprise.Assistant.Lookup.CalendarEvent.calendar_events"

  setup do
    F.in_zone!()
    alice = F.tenant!()
    D.event!(alice, "SYNTHETIC-CONTROLS-STANDUP", 60, 30, starts_at: D.today_at(~T[12:00:00]))

    context = %{
      actor: alice.actor,
      tenant: alice.tenant,
      context: %{ash_agent: %{run_id: Ash.UUID.generate()}}
    }

    toolset = Toolset.build(%{toolset: [%{"target" => @target}]}, alice.actor, alice.tenant)

    %{tool: Toolset.lookup(toolset, "calendar_events"), context: context}
  end

  defp read(%{tool: tool, context: context}, controls) do
    call = %{arguments: Map.put(controls, "input", %{"window" => "today"})}
    Toolset.run_read(tool, call, context)
  end

  test "reads with the action's own arguments", ctx do
    assert read(ctx, %{}) =~ "SYNTHETIC-CONTROLS-STANDUP"
  end

  for {control, value} <- [
        filter: %{"title" => %{"eq" => "nothing-like-it"}},
        sort: [%{"field" => "title", "direction" => "desc"}],
        limit: 1,
        offset: 1
      ] do
    test "refuses a #{control} the tool does not offer", ctx do
      answer = read(ctx, %{unquote(to_string(control)) => unquote(Macro.escape(value))})

      assert answer =~ "`#{unquote(control)}` is not allowed"
      refute answer =~ "SYNTHETIC-CONTROLS-STANDUP"
    end
  end

  test "refuses a count in place of the rows", ctx do
    assert read(ctx, %{"result_type" => "count"}) =~ "Cannot use result_type `count`"
  end
end
