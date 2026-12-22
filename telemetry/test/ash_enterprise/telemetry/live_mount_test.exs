defmodule AshEnterprise.Telemetry.LiveMountTest do
  # Serial: one test swaps the correlation module in the global Settings.
  use ExUnit.Case, async: false

  alias AshEnterprise.Telemetry.RaisingCorrelation
  alias AshEnterprise.Telemetry.Settings
  alias AshEnterprise.Telemetry.TaskContext
  alias AshEnterprise.Telemetry.TraceSink

  import AshEnterprise.Telemetry.TraceHelpers
  import Phoenix.ConnTest, only: [build_conn: 0, get: 2]
  import Phoenix.LiveViewTest

  @endpoint AshEnterprise.Telemetry.TestEndpoint

  test "a task started from handle_async is a child of the mount span" do
    tp = traceparent()

    {:ok, view, _html} =
      build_conn()
      |> put_connect_params(%{"_traceparent" => tp.header})
      |> live("/async")

    eventually(fn -> render(view) =~ "done" end)

    trace =
      eventually(fn ->
        with %{spans: spans} = trace <- TraceSink.trace(tp.trace_id),
             true <- Enum.any?(spans, &(&1.name == "async.second")),
             do: trace
      end)

    task = Enum.find(trace.spans, &(&1.name == "async.second"))
    mount = Enum.find(trace.spans, &String.ends_with?(&1.name, "mount"))

    assert mount, "no mount span in #{inspect(Enum.map(trace.spans, & &1.name))}"
    assert mount.parent_span_id == tp.span_id
    assert task.parent_span_id == mount.span_id
  end

  test "the dead render records no mount context" do
    conn = get(build_conn(), "/async")

    assert conn.status == 200
    assert TaskContext.mount_context() == nil
  end

  test "a raising correlation module does not fail the mount" do
    # Settings.put/1 merges over the defaults, not the current settings.
    original = %{
      correlation: Settings.correlation(),
      event_attributes: Settings.event_attributes(),
      browser_context?: Settings.browser_context?(),
      dropped_paths: Settings.dropped_paths()
    }

    Settings.put(%{original | correlation: RaisingCorrelation})

    try do
      assert {:ok, view, _html} = live(build_conn(), "/traced")
      assert render(view) =~ "none"
    after
      Settings.put(original)
    end
  end
end
