defmodule AshEnterprise.Platform.NamedErrorTest do
  @moduledoc """
  On a host that encrypts these fields, an error is named by its type
  (`AshEnterprise.Platform.NamedError`).
  """

  use ExUnit.Case, async: true

  alias AshEnterprise.Platform.Changes.NameErrors
  alias AshEnterprise.Platform.{Correlation, NamedError}
  alias AshEnterprise.Quality.SuiteRun

  @content "SYNTHETIC-CONTENT"

  defp refused do
    Ash.Error.to_error_class([
      Ash.Error.Changes.InvalidAttribute.exception(
        field: :label,
        value: @content,
        message: @content,
        private_vars: [constraint: "labels_label_index", constraint_type: :unique]
      )
    ])
  end

  test "says the type, the field, the constraint and the correlation id" do
    Correlation.with_correlation("c-1", fn ->
      assert inspect(NamedError.name(refused())) ==
               "#NamedError<invalid error, Ash.Error.Changes.InvalidAttribute " <>
                 "constraint labels_label_index on label, correlation c-1>"
    end)
  end

  test "names every error in a term, and keeps its atoms and its shape" do
    term =
      {:starter_has_no_authority,
       [refused(), @content, ~c"#{@content}", 41, %{@content => URI.parse(@content)}]}

    named = NamedError.name(term)

    assert {:starter_has_no_authority, [%NamedError{}, :text, :text, :number, %{:text => URI}]} =
             named

    refute inspect(named, structs: false) =~ @content
  end

  test "is itself once named, and found again in a text that quotes it" do
    named = NamedError.name(refused())
    assert NamedError.name(named) == named

    assert NamedError.said("service task 'x' failed: #{inspect(named)}") ==
             Exception.message(named)

    # The engine keeps the first part of a long text.
    assert NamedError.said("failed: " <> String.slice(inspect(named), 0, 40)) ==
             "invalid error, Ash.Error.Cha"

    assert NamedError.said("service task 'x' failed: #{@content}") == nil
    assert NamedError.said(nil) == nil
  end

  describe "reported/1" do
    test "names what is returned and what is raised, with a stack of arities" do
      assert {:error, %NamedError{}} = NamedError.reported(fn -> {:error, refused()} end)
      assert {:ok, @content} = NamedError.reported(fn -> {:ok, @content} end)

      # A call that matches no clause carries its arguments in the stack.
      raising = fn -> Keyword.get(Process.get(:unset, @content), @content) end

      {error, stack} =
        try do
          NamedError.reported(raising)
        rescue
          error -> {error, __STACKTRACE__}
        end

      assert Exception.message(error) =~ "FunctionClauseError"
      refute inspect({error, stack}, structs: false) =~ @content
    end

    test "names what is thrown, and lets a rollback through to its transaction" do
      ref = make_ref()

      assert {DBConnection, ^ref, %NamedError{}} =
               catch_throw(NamedError.reported(fn -> throw({DBConnection, ref, refused()}) end))

      assert {:halt, :text} =
               catch_throw(NamedError.reported(fn -> throw({:halt, @content}) end))

      assert {:timeout, {GenServer, :call, [:term, :text]}} =
               catch_exit(
                 NamedError.reported(fn ->
                   exit({:timeout, {GenServer, :call, [self(), @content]}})
                 end)
               )
    end

    test "keeps the errors ash_oban looks for" do
      stale =
        Ash.Error.to_error_class(
          Ash.Error.Changes.StaleRecord.exception(resource: SuiteRun, filter: [id: 1])
        )

      assert {:error, ^stale} = NamedError.reported(fn -> {:error, stale} end)
      assert %NamedError{} = NamedError.name(stale)
    end
  end

  describe "the change" do
    defp finish(context) do
      %SuiteRun{status: :running}
      |> Ash.Changeset.new()
      |> Map.put(:action, Ash.Resource.Info.action(SuiteRun, :finish))
      |> Ash.Changeset.set_context(context)
    end

    @job %{private: %{ash_oban?: true}}

    test "acts for a trigger's action when a job runs it, and for nobody else" do
      refute NamedError.for_trigger?(finish(%{}))
      assert NamedError.for_trigger?(finish(@job))

      refute NamedError.for_trigger?(%{
               finish(@job)
               | action: Ash.Resource.Info.action(SuiteRun, :record_judged)
             })

      assert NameErrors.change(finish(%{}), [], %{}) == finish(%{})
    end

    test "names an error found before it, and one a handler of the action returns" do
      found = Ash.Changeset.add_error(finish(@job), refused())
      assert %{errors: [%NamedError{}]} = NameErrors.change(found, [], %{})

      kept = finish(%{})

      for {answer, handled?} <- [
            {:ignore, &(&1 == :ignore)},
            {kept, &(&1 == kept)},
            {{kept, refused()}, &match?({^kept, %NamedError{}}, &1)},
            {refused(), &match?(%NamedError{}, &1)}
          ] do
        changeset = Ash.Changeset.handle_errors(finish(@job), fn _, _ -> answer end)
        changeset = NameErrors.change(changeset, [], %{})
        assert handled?.(changeset.handle_errors.(changeset, refused()))
      end
    end

    test "runs as hooks where the action allows it, and only for a job" do
      must = put_in(finish(@job).action.require_atomic?, true)
      assert {:not_atomic, _why} = NameErrors.atomic(finish(@job), [], %{})
      assert NameErrors.atomic(finish(%{}), [], %{}) == :ok
      assert NameErrors.atomic(must, [], %{}) == :ok
    end
  end
end
