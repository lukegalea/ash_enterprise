defmodule AshEnterprise.Lineage.Links do
  @moduledoc """
  Where a run's trace and its issues are, outside the application: the
  templates in `config :ash_enterprise, :observability_links` (ADR 0065), set
  from the environment in `config/runtime.exs`.

      config :ash_enterprise, :observability_links,
        signoz_trace_url: "https://traces.example/trace/%{trace_id}",
        glitchtip_issue_url: "https://errors.example/issues?query=correlation_id:%{correlation_id}"

  A template takes the run's `%{trace_id}` and `%{correlation_id}`. A link is
  made only when its template is configured and every placeholder it uses has a
  value: a run with no trace has no trace link, never one to a blank trace.
  """

  @placeholders [trace_id: "%{trace_id}", correlation_id: "%{correlation_id}"]

  @doc "The URL of `template_key` for `run`, or nil."
  @spec url(atom(), %{optional(:trace_id) => term(), optional(:correlation_id) => term()}) ::
          String.t() | nil
  def url(template_key, run) do
    :ash_enterprise
    |> ScopedEnv.get_env(:observability_links, [])
    |> Keyword.get(template_key)
    |> fill(run)
  end

  defp fill(template, run) when is_binary(template) and template != "" do
    Enum.reduce_while(@placeholders, template, fn {key, placeholder}, url ->
      cond do
        not String.contains?(url, placeholder) ->
          {:cont, url}

        value = present(Map.get(run, key)) ->
          {:cont, String.replace(url, placeholder, URI.encode_www_form(value))}

        true ->
          {:halt, nil}
      end
    end)
  end

  defp fill(_no_template, _run), do: nil

  defp present(value) when is_binary(value) and value != "", do: value
  defp present(_none), do: nil
end
