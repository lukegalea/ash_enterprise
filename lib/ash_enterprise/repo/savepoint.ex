defmodule AshEnterprise.Repo.Savepoint do
  @moduledoc """
  Runs work whose failure must not undo the transaction it is part of.

  Two things make a `rescue` inside an action's hook too little for that. A statement Postgres
  refuses aborts the whole transaction, so everything after it is refused too. And a nested Ash
  action that fails, in the database or before it, throws Ecto's rollback, which no `rescue`
  sees and which ends at the outermost `Repo.transaction/1`. `run/1` puts a savepoint before
  the work, catches whatever leaves it, and rolls back to the savepoint: what the work wrote is
  undone, and what the transaction wrote before it stands.

  Two limits. The work must not open a `Repo.transaction/1` that rolls back, because Ecto then
  fails the outer one whatever is done here (an Ash action inside a transaction opens none). And
  a lost connection loses the transaction, the savepoint with it.

  Raw SQL by design: a savepoint is a SQL-only feature on no Ash table (ash-discipline,
  exception 3). One name serves every call: Postgres lets a later savepoint hide an earlier one
  of the same name and gives the earlier back when the later is released.
  """

  alias AshEnterprise.Repo

  @doc """
  `{:ok, value}` for what `fun` gave back, or `{:error, reason}` when it returned
  `{:error, reason}`, raised, threw or exited, with its writes undone.

  Outside a transaction it opens one, which commits what `fun` wrote.
  """
  @spec run((-> value)) :: {:ok, value} | {:error, term()} when value: term()
  def run(fun) when is_function(fun, 0) do
    if Repo.in_transaction?() do
      guarded(fun)
    else
      {:ok, result} = Repo.transaction(fn -> guarded(fun) end)
      result
    end
  end

  defp guarded(fun) do
    Repo.query!("SAVEPOINT ash_enterprise_guarded")

    try do
      case fun.() do
        {:error, reason} ->
          {:error, reason}

        value ->
          # Refused when `fun` swallowed a failed statement, and then that is the failure.
          Repo.query!("RELEASE SAVEPOINT ash_enterprise_guarded")
          {:ok, value}
      end
    catch
      # Ecto's rollback, thrown by the Ash action that failed.
      :throw, {DBConnection, _ref, reason} -> {:error, reason}
      :error, reason -> {:error, Exception.normalize(:error, reason, __STACKTRACE__)}
      kind, reason -> {:error, {kind, reason}}
    end
    |> case do
      {:ok, value} ->
        {:ok, value}

      {:error, reason} ->
        Repo.query!("ROLLBACK TO SAVEPOINT ash_enterprise_guarded")
        Repo.query!("RELEASE SAVEPOINT ash_enterprise_guarded")
        {:error, reason}
    end
  end
end
