defmodule AshEnterprise.Test.RefusedWrite do
  @moduledoc """
  A write the database refuses, to see what is said about its error: on a host that encrypts
  these fields, an error is named by its type.
  """

  import ExUnit.Assertions

  alias AshEnterprise.Repo
  alias AshEnterprise.Telemetry.TraceSink

  @content "SYNTHETIC-CONTENT"

  @doc "What the database's refusal quotes."
  def content, do: @content

  @doc "Has the database refuse `event` (an insert or an update) on `table`."
  def refuse!(table, event) do
    Repo.query!("""
    CREATE OR REPLACE FUNCTION refused_write() RETURNS trigger AS $$
    BEGIN RAISE EXCEPTION 'refused: #{@content}'; END $$ LANGUAGE plpgsql
    """)

    Repo.query!("""
    CREATE TRIGGER refused_write BEFORE #{event} ON #{table}
    FOR EACH ROW EXECUTE FUNCTION refused_write()
    """)
  end

  @doc "Runs `fun` and returns `{its result or what it raised, the log, the spans}`."
  def watch(fun) do
    TraceSink.clear()
    me = self()

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        result =
          try do
            fun.()
          rescue
            error -> {:raised, error}
          end

        send(me, {:watched, result})
      end)

    receive do
      {:watched, result} -> {result, log, Enum.flat_map(TraceSink.last(200), & &1.spans)}
    end
  end

  @doc "What `worker`'s only job ended with."
  def job_errors!(worker) do
    %{rows: [[errors]]} =
      Repo.query!("SELECT errors::text FROM oban_jobs WHERE worker = $1", [inspect(worker)])

    assert errors =~ "P0001"
    errors
  end

  @doc "That `terms` say what the database called the refusal and nothing of its words."
  def assert_named(terms) do
    refute_quoted(terms)
    for term <- terms, do: assert(everything(term) =~ "P0001")
  end

  @doc "That `terms` quote no content; a failure shows the part that does."
  def refute_quoted(terms) do
    assert [] = for(part <- List.flatten(terms), everything(part) =~ @content, do: part)
  end

  @doc "`term`, all of it, as text."
  def everything(term),
    do: inspect(term, structs: false, limit: :infinity, printable_limit: :infinity)
end
