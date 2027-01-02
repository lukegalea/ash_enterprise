defmodule Mix.Tasks.AshEnterprise.Legacy.Project do
  @shortdoc "Project every legacy user row into this application's own table"

  @moduledoc """
  Backfills `projected_users` from the legacy estate.

  The change ledger's drain (`AshEnterprise.Ledger.UserDrainWorker`) keeps the table current from
  that point on: it ingests every legacy write the ledger trigger recorded. This task is the
  one-off that establishes the starting state, and the repair for anything the drain has no event
  for.

      mix ash_enterprise.legacy.project

  Idempotent, because the projection is an upsert keyed on `legacy_id`. Running it twice
  produces the same table and no duplicate rows, which is what makes it safe to put at the end
  of `mix ash_enterprise.legacy.setup` and safe to re-run by hand after an incident.

  ## Why a backfill exists at all, when the drain is live

  The drain reacts to *changes*. A row that has not changed since the ledger trigger was installed
  has no ledger event, so it has never been projected — and the rows in a legacy
  database that has been running for fifteen years are overwhelmingly of that kind. A live
  drain with no backfill shows you an empty table that fills up one edit at a time, which
  looks like the feature is broken.

  `AshStrangler.Backfill` is the batched, resumable, keyset-paginated machinery for doing this
  at real scale, and it is deliberately **not** what this uses: it backfills columns *within* a
  legacy table, which is step 4 of the plan. This copies rows *out* of one, and the legacy
  estate here is nine users, so a plain read-and-project is the honest implementation. At a
  million rows it would need to stream and to commit per batch, and the moduledoc should not
  pretend otherwise.
  """

  use Mix.Task

  alias AshEnterprise.Legacy
  alias AshEnterprise.Legacy.Estate
  alias AshEnterprise.Legacy.UserBackfill
  alias AshEnterprise.Mix.Helpers
  alias AshEnterprise.Platform.SystemActor

  # app.start stays, reviewed (S1-44 follow-up): every row it projects is a
  # single-record Ash write, and Ash always dispatches the resulting
  # notification -- there is no per-call opt-out for non-bulk actions.
  # `ProjectedUser`'s pub_sub block broadcasts deliberately *through the
  # endpoint* ("so the message arrives as a %Phoenix.Socket.Broadcast{} on the
  # pubsub server the endpoint is configured with"), which needs the endpoint
  # process. Starting that inside a mix task is worse than what it saves:
  # runtime.exs sets `server: true`, so the task would bind port 4000. The
  # full tree is the honest requirement here, unlike its siblings, which boot
  # minimally via AshEnterprise.Mix.Helpers.boot_repo/0.

  #
  # Started in `run/1`, after the options are read, and not by `@requirements`, which Mix
  # runs first: a task that refuses its options starts nothing.

  @requirements ["app.config"]

  @impl Mix.Task
  def run(argv) do
    Helpers.parse_opts!(__MODULE__, argv, [])

    Mix.Task.run("app.start")

    ensure_table!()

    opts = [actor: SystemActor.projection(), tenant: Estate.organization_id(), authorize?: false]

    rows =
      Legacy.User
      |> Ash.Query.for_read(:read, %{}, opts)
      |> Ash.read!(opts)

    # Through `UserBackfill.project_row/1`, not a second spelling of it. Rebuilding the attribute
    # map here is what once made the backfill and the live projector disagree about
    # `lifecycle_status` -- the upsert was duplicated and the state-machine transition was not.
    {projected, refused} =
      Enum.reduce(rows, {0, []}, fn row, {ok, bad} ->
        case UserBackfill.project_row(row) do
          :ok -> {ok + 1, bad}
          {:error, reason} -> {ok, [{row.legacy_id, inspect(reason)} | bad]}
        end
      end)

    Mix.shell().info([
      :green,
      "projected #{projected} of #{length(rows)} legacy users",
      :reset
    ])

    # Reported rather than raised. A row the new model refuses is a data-quality finding about
    # the legacy estate, which is the sort of thing this demo exists to surface -- and failing
    # the whole task would make one bad row hide the other eight good ones.
    for {legacy_id, message} <- Enum.reverse(refused) do
      Mix.shell().info([:yellow, "  refused legacy_id #{legacy_id}: ", :reset, message])
    end
  end

  # Ordering, checked once and reported as itself.
  #
  # `projected_users` is Ash-owned, so this task has to run after the migrations that create it
  # -- while `ash_enterprise.legacy.setup` has to run *before* them, because the strangler view
  # needs `legacy.users` to exist. Those two constraints point in opposite directions, which is
  # exactly why this was first wired into `legacy.setup` and produced nine
  # `relation "projected_users" does not exist` errors on a fresh database, each reported as a
  # refused row. One row refused is a data-quality finding worth printing; nine refused for the
  # same structural reason is a mistake wearing a finding's clothes.
  defp ensure_table! do
    # Unqualified on purpose. Hardcoding `public.` asserts a schema the repo does
    # not necessarily use: with ASH_SCHEMA set (see config/dev.exs) this
    # application's tables live in a schema of their own, and the check then fails
    # on a database that has been migrated perfectly well -- reporting "run the
    # migrations first", which is the one thing that would not fix it.
    # `to_regclass` resolves an unqualified name through the connection's
    # search_path, which is the repo's own answer to where its tables live.
    %{rows: [[exists?]]} =
      AshEnterprise.Repo.query!("SELECT to_regclass('projected_users') IS NOT NULL")

    unless exists? do
      Mix.raise("""
      `projected_users` does not exist, so there is nothing to project into.

      Run the migrations first:

          mix ash.migrate

      This task is sequenced after `ash.setup` in the `setup` and `ecto.setup` aliases for the
      same reason. `mix ash_enterprise.legacy.setup` is sequenced *before* them, because the
      strangler view it creates needs `legacy.users` to exist -- the two orderings are opposite
      and both are load-bearing.
      """)
    end
  end
end
