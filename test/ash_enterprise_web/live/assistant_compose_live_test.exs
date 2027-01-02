defmodule AshEnterpriseWeb.AssistantComposeLiveTest do
  @moduledoc """
  `/app/agent` composing and proposing through the real
  LiveView: a composed board renders inline as the person and pins into "My
  apps" on the launcher, where it opens (re-verified) and unpins; a change the
  assistant asks for waits for the person's Confirm and then runs once, as them. Each answer is a run of the
  assistant agent, stepped here as its jobs would step it; a scripted model
  stands in for the in-zone runtime; every row is synthetic.
  """

  use AshEnterpriseWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias AshEnterprise.Assistant.{History, PinnedApp, Thread, Turn}
  alias AshEnterprise.Bpmn.{HumanTask, TaskCandidate}
  alias AshEnterprise.Canonical.Task
  alias AshEnterprise.Execution
  alias AshEnterprise.Platform.LocalTime
  alias AshEnterprise.Test.AssistantFixtures, as: F
  alias AshEnterprise.Test.AssistantFixtures.ScriptedModel
  alias AshEnterprise.Test.DailyFixtures, as: D
  alias AshEnterprise.Test.Execution.Runs
  alias AshEnterpriseWeb.AssistantHandoff

  defp sign_in(conn, user) do
    {:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)

    conn
    |> Plug.Test.init_test_session(%{})
    |> Plug.Conn.put_session("user_token", token)
  end

  defp await_answer(view, selector \\ "#turns article") do
    Enum.reduce_while(1..100, nil, fn _, _ ->
      if not has_element?(view, "#live-turn") and has_element?(view, selector) do
        {:halt, render(view)}
      else
        _ = :sys.get_state(view.pid)

        receive do
        after
          50 -> {:cont, nil}
        end
      end
    end) || flunk("no answer rendered: " <> render(view))
  end

  # The page's runs, run out here as their jobs would run them.
  defp run_out!(ctx) do
    for run <- Execution.list_agent_runs!(authorize?: false, tenant: ctx.tenant),
        do: F.run_out!(run)
  end

  defp ask(view, ctx, question) do
    view |> form("#ask-form", ask: %{question: question}) |> render_submit()
    run_out!(ctx)
    await_answer(view)
  end

  setup %{conn: conn} do
    F.in_zone!()
    ctx = F.tenant!()
    F.published!(ctx)
    %{conn: sign_in(conn, ctx.user), ctx: ctx}
  end

  test "a composed board renders inline, pins into My apps, opens and unpins",
       %{conn: conn, ctx: ctx} do
    {:ok, _} =
      Task.capture("SYNTHETIC water the plants", %{}, actor: ctx.actor, tenant: ctx.tenant)

    ScriptedModel.script!([
      {:tools,
       [
         {"compose_surface",
          %{"input" => %{"show" => "tasks", "display" => "board", "title" => "Your tasks"}}}
       ]},
      {:text, "SYNTHETIC: your tasks are on a board, by status."}
    ])

    {:ok, view, _html} = live(conn, "/app/agent")
    html = ask(view, ctx, "SYNTHETIC: show my tasks as a board")

    [_, id] = Regex.run(~r/data-surface-id="(s[0-9a-f]+)"/, html)
    assert has_element?(view, ~s(#surface-#{id}[phx-hook="InlineA2ui"]))
    assert has_element?(view, "#composed-#{id} h3", "Your tasks")

    # The container asks for its surface; the page composes it as the person
    # and pushes it to that container alone.
    render_hook(view, "assistant:surface", %{"id" => id})
    event = "a2ui:messages:" <> id
    assert_push_event(view, ^event, %{messages: [_ | _] = messages})
    assert Jason.encode!(messages) =~ "SYNTHETIC water the plants"

    # An id the page never showed gets nothing.
    render_hook(view, "assistant:surface", %{"id" => "sSYNTHETIC"})
    refute_push_event(view, "a2ui:messages:sSYNTHETIC", _)

    view |> element("#pin-#{id}") |> render_click()
    assert [app] = PinnedApp.mine!(actor: ctx.actor, tenant: ctx.tenant)
    assert app.title == "Tasks · board"
    assert app.display == :board

    # Pinning the same view again does not duplicate it.
    view |> element("#pin-#{id}") |> render_click()
    assert [_one] = PinnedApp.mine!(actor: ctx.actor, tenant: ctx.tenant)

    {:ok, launcher, _html} = live(conn, "/app")
    _ = render_async(launcher, 10_000)
    assert has_element?(launcher, "#launch-mine-#{app.id}", "Tasks · board")

    {:ok, mine, _html} = live(conn, "/app/mine/#{app.id}")
    _ = render_async(mine, 10_000)
    assert has_element?(mine, "#pinned-title", "Tasks · board")
    assert_push_event(mine, "a2ui:messages", %{messages: [_ | _]})

    assert {:error, {:live_redirect, %{to: "/app"}}} =
             mine |> element("#unpin") |> render_click()

    assert PinnedApp.mine!(actor: ctx.actor, tenant: ctx.tenant) == []
  end

  # Minutes from now to `hour`:00 on `date`, on the display zone's clock.
  defp minutes_to(date, hour) do
    {midnight, _} = LocalTime.days(date, 1)
    midnight |> DateTime.add(hour, :hour) |> DateTime.diff(DateTime.utc_now(), :minute)
  end

  test "a question the Helper hands over is asked, and Monday's calendar shows Monday",
       %{conn: conn, ctx: ctx} do
    today = LocalTime.today()
    monday = Date.add(today, rem(8 - Date.day_of_week(today), 7))
    D.event!(ctx, "SYNTHETIC monday review", minutes_to(monday, 15), 30)
    D.event!(ctx, "SYNTHETIC tuesday after", minutes_to(Date.add(monday, 1), 15), 30)

    question = "show me all the calendar events I have for Monday"

    ScriptedModel.script!([
      {:tools,
       [
         {"compose_surface",
          %{"input" => %{"show" => "events", "display" => "calendar", "window" => "monday"}}}
       ]},
      {:text, "SYNTHETIC: Monday's events are on the calendar."}
    ])

    token = AssistantHandoff.token(ctx.user, question)
    {:ok, view, _html} = live(conn, "/app/agent?ask=" <> token)
    _ = render_async(view, 5_000)
    run_out!(ctx)
    html = await_answer(view)

    # Asked once, as the person's own question in their own thread.
    assert_received {:model_request, _messages, _tools, _opts}
    assert html =~ question

    [_, id] = Regex.run(~r/data-surface-id="(s[0-9a-f]+)"/, html)
    render_hook(view, "assistant:surface", %{"id" => id})
    event = "a2ui:messages:" <> id
    assert_push_event(view, ^event, %{messages: [_ | _] = messages})
    json = Jason.encode!(messages)
    assert json =~ "SYNTHETIC monday review"
    refute json =~ "SYNTHETIC tuesday after"
  end

  test "a hand-off token is its person's alone", %{conn: conn, ctx: ctx} do
    bob = F.colleague!(ctx, admin?: true)
    token = AssistantHandoff.token(bob.user, "SYNTHETIC: what is on my calendar?")

    {:ok, view, _html} = live(conn, "/app/agent?ask=" <> token)

    assert render(view) =~ "That question has expired"
    refute_received {:model_request, _, _, _}
    assert AssistantHandoff.question(ctx.user, "SYNTHETIC-not-a-token") == :error
  end

  test "somebody else's pinned app is not found", %{conn: conn, ctx: ctx} do
    bob = F.colleague!(ctx, admin?: true)

    {:ok, composed} = AshEnterprise.Assistant.Composer.compose(%{show: "tasks"})

    {:ok, app} =
      PinnedApp.pin(
        %{
          title: "Tasks",
          display: :table,
          source: "tasks",
          spec: AshA2ui.Dynamic.serialize(composed.surface)
        },
        actor: bob.actor,
        tenant: ctx.tenant
      )

    # The page navigates away once its read comes back empty.
    {:ok, view, _html} = live(conn, "/app/mine/#{app.id}")
    assert_redirect(view, "/app", 10_000)
  end

  test "a request waits for Confirm, then runs once, as the person", %{conn: conn, ctx: ctx} do
    ScriptedModel.script!([
      {:tools,
       [
         {"add_action_item",
          %{
            "input" => %{"title" => "SYNTHETIC book the room", "due_at" => "2030-01-02T09:00:00Z"}
          }}
       ], "SYNTHETIC: I asked to add it. Confirm to add it."}
    ])

    {:ok, view, _html} = live(conn, "/app/agent")
    html = ask(view, ctx, "SYNTHETIC: remind me to book the room")

    [_, id] = Regex.run(~r/id="confirm-(r[0-9a-f]+)"/, html)

    assert has_element?(
             view,
             "#request-#{id}[data-status=awaiting_approval]",
             "SYNTHETIC book the room"
           )

    assert has_element?(view, "#request-#{id}", "nothing has happened yet")
    assert Task.mine!(actor: ctx.actor, tenant: ctx.tenant) == []

    view |> element("#confirm-#{id}") |> render_click()
    render_async(view, 10_000)

    assert [%Task{title: "SYNTHETIC book the room", source: "assistant"}] =
             Task.mine!(actor: ctx.actor, tenant: ctx.tenant)

    assert has_element?(view, "#request-#{id}", "added to your action items")
    refute has_element?(view, "#confirm-#{id}")

    # Decided once: there is nothing left to confirm again.
    render_click(view, "confirm", %{"id" => id})
    render_async(view, 10_000)
    assert [_one] = Task.mine!(actor: ctx.actor, tenant: ctx.tenant)
  end

  # The pre-check (`AshAgent.Invocation.Target.precheck/3`): a request the action
  # itself refuses is rejected before it is stored, so the conversation says which
  # field is at fault and no confirm card ever opens.
  test "a request the pre-check refuses shows each field's message, and never a Confirm",
       %{conn: conn, ctx: ctx} do
    {avery, _staged, _golden} =
      AshEnterprise.Mdm.TestSupport.staged_candidate!(
        ctx.tenant,
        ctx.user,
        "Drew Synthetic",
        "drew@example.test"
      )

    # Decided once out-of-band (the verdict is recorded as the person's), so the
    # candidate is no longer pending: the verdict asked again is one the action itself
    # refuses.
    avery
    |> Ash.Changeset.for_update(:confirm, %{},
      actor: ctx.actor,
      tenant: ctx.tenant,
      authorize?: false
    )
    |> Ash.update!()

    tasks = Ash.read!(HumanTask, tenant: ctx.tenant, authorize?: false)

    ScriptedModel.script!([
      {:tools, [{"merge_duplicate", %{"input" => %{"id" => avery.id}}}]},
      {:text, "SYNTHETIC: that pair cannot be merged."}
    ])

    {:ok, view, _html} = live(conn, "/app/agent")
    view |> form("#ask-form", ask: %{question: "SYNTHETIC: merge Drew"}) |> render_submit()
    [run] = run_out!(ctx)

    # Refused as it was made, so no later update wakes the run: the request's own
    # create does, and the run's next step hands the model the refusal.
    assert %{status: :waiting} = Runs.run(run)
    assert [_job] = Runs.step_jobs(run)
    Runs.step!(run)
    run_out!(ctx)

    html = await_answer(view)
    [_, id] = Regex.run(~r/id="request-(r[0-9a-f]+)"/, html)

    assert has_element?(view, "#request-#{id}[data-status=rejected]")
    assert html =~ "could not be asked"
    assert html =~ "must equal :pending"

    # Nobody is asked to approve a refusal.
    refute has_element?(view, "#confirm-#{id}")
    assert Ash.read!(HumanTask, tenant: ctx.tenant, authorize?: false) == tasks
  end

  test "an open request survives a reload, runs once, and every page shows it decided",
       %{conn: conn, ctx: ctx} do
    task =
      HumanTask.create!(%{node_id: "Review", name: "SYNTHETIC vendor contract sign-off"},
        tenant: ctx.tenant,
        authorize?: false
      )

    TaskCandidate.create!(
      %{
        task_id: task.id,
        principal_type: :user,
        principal_id: ctx.user.id,
        basis: [%{"kind" => "user"}]
      },
      tenant: ctx.tenant,
      authorize?: false
    )

    ScriptedModel.script!([
      {:tools, [{"approve_task", %{"input" => %{"record_id" => task.id}}}],
       "SYNTHETIC: I asked to approve it. Confirm to approve."}
    ])

    {:ok, view, _html} = live(conn, "/app/agent")
    html = ask(view, ctx, "SYNTHETIC: approve the vendor contract")
    [_, id] = Regex.run(~r/id="confirm-(r[0-9a-f]+)"/, html)
    assert has_element?(view, "#request-#{id}", "Approve “SYNTHETIC vendor contract sign-off”")

    [thread] = History.threads(actor: ctx.actor, tenant: ctx.tenant)

    # A reload offers it again, read as the person.
    {:ok, reloaded, _html} = live(conn, "/app/agent/#{thread.id}")
    await_answer(reloaded, "#confirm-#{id}")

    reloaded |> element("#confirm-#{id}") |> render_click()
    render_async(reloaded, 10_000)
    assert has_element?(reloaded, "#request-#{id}", "approved.")

    assert Ash.get!(HumanTask, task.id, tenant: ctx.tenant, authorize?: false).status ==
             :completed

    # The first page hears the decision on the request's topic and offers nothing more.
    _ = :sys.get_state(view.pid)
    render_async(view, 10_000)
    refute has_element?(view, "#confirm-#{id}")
    assert has_element?(view, "#request-#{id}", "approved.")

    # And it stays decided.
    {:ok, again, _html} = live(conn, "/app/agent/#{thread.id}")
    await_answer(again, "#request-#{id}")
    refute has_element?(again, "#confirm-#{id}")
    assert has_element?(again, "#request-#{id}[data-status=succeeded]")
  end

  test "a proposal recorded before requests is shown as earlier, never offered",
       %{conn: conn, ctx: ctx} do
    opts = [actor: ctx.actor, tenant: ctx.tenant]
    {:ok, thread} = Thread.start("SYNTHETIC older", opts)

    {:ok, _question} =
      Turn.append(%{thread_id: thread.id, role: :user, content: "SYNTHETIC"}, opts)

    wire = %{"kind" => "create_task", "title" => "SYNTHETIC older", "due_at" => nil}

    {:ok, _answer} =
      Turn.append(
        %{
          thread_id: thread.id,
          role: :assistant,
          content: "SYNTHETIC: proposed.",
          tool_calls: %{
            "calls" => [
              %{
                "name" => "propose_task",
                "arguments" => %{},
                "ok" => true,
                "proposal" => %{
                  "id" => "pold0001",
                  "wire" => wire,
                  "summary" => "SYNTHETIC older"
                }
              }
            ]
          }
        },
        opts
      )

    {:ok, view, _html} = live(conn, "/app/agent/#{thread.id}")
    await_answer(view, "#earlier-pold0001")
    refute has_element?(view, "#confirm-pold0001")

    assert has_element?(
             view,
             "#earlier-pold0001[data-role=earlier]",
             "SYNTHETIC older: proposed (before 4 November 2026)."
           )
  end

  test "a cancelled request stays cancelled after a reload", %{conn: conn, ctx: ctx} do
    ScriptedModel.script!([
      {:tools, [{"add_action_item", %{"input" => %{"title" => "SYNTHETIC water"}}}],
       "SYNTHETIC: I asked to add it."}
    ])

    {:ok, view, _html} = live(conn, "/app/agent")
    html = ask(view, ctx, "SYNTHETIC: remind me to water")
    [_, id] = Regex.run(~r/id="confirm-(r[0-9a-f]+)"/, html)
    view |> element("#cancel-#{id}") |> render_click()
    render_async(view, 10_000)
    assert has_element?(view, "#request-#{id}", "cancelled. Nothing was changed.")

    [thread] = History.threads(actor: ctx.actor, tenant: ctx.tenant)
    {:ok, reloaded, _html} = live(conn, "/app/agent/#{thread.id}")
    await_answer(reloaded, "#request-#{id}")
    refute has_element?(reloaded, "#confirm-#{id}")
    assert has_element?(reloaded, "#request-#{id}", "cancelled")
    assert Task.mine!(actor: ctx.actor, tenant: ctx.tenant) == []
  end
end
