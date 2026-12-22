defmodule AshEnterprise.Telemetry.LiveMountTest do
  use ExUnit.Case, async: true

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
end
