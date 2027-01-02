defmodule AshEnterprise.Telemetry.FailureTest do
  use ExUnit.Case, async: true

  alias AshEnterprise.Telemetry.Failure

  defp said(error), do: error |> Failure.new() |> Failure.describe()

  defp refused(code \\ "23505", constraint \\ "notes_title_index") do
    %Postgrex.Error{
      message: "secret",
      postgres: %{pg_code: code, constraint: constraint, message: "secret", detail: "secret"}
    }
  end

  test "names a database's refusal by its code and constraint" do
    assert said(refused()) == "Postgrex.Error code 23505 constraint notes_title_index"
  end

  test "leaves out a code or a constraint that does not look like one" do
    assert said(refused("secret", "a secret name")) == "Postgrex.Error"
  end

  test "reads the same from the text Ash keeps of it" do
    error =
      Ash.Error.Unknown.UnknownError.exception(
        error: "** (Postgrex.Error) ERROR P0001 (raise_exception) secret"
      )

    assert said(error) ==
             "unknown error, Ash.Error.Unknown.UnknownError (Postgrex.Error) code P0001"
  end

  test "reads the type of an error that was named before it became text" do
    for {text, type} <- [
          {"** (RuntimeError) Postgrex.Error (its message is left out)", "Postgrex.Error"},
          {"** (RuntimeError) Secret (a name)", "RuntimeError"}
        ] do
      error = Ash.Error.Unknown.UnknownError.exception(error: text)
      assert said(error) == "unknown error, Ash.Error.Unknown.UnknownError (#{type})"
    end
  end

  test "names a text that is no error by the exception that holds it" do
    error = Ash.Error.Unknown.UnknownError.exception(error: "secret")
    assert said(error) == "unknown error, Ash.Error.Unknown.UnknownError"
    assert said("secret") == "an error that is no exception"
  end

  test "names fields that are atoms, and at most five errors" do
    errors =
      for field <- [:a, :b, :c, :d, :e, :f],
          do: Ash.Error.Changes.Required.exception(field: field)

    said = said(Ash.Error.Invalid.exception(errors: errors))
    assert said =~ "invalid error, Ash.Error.Changes.Required on a; "
    assert said =~ "on e"
    refute said =~ "on f"

    assert said(Ash.Error.Changes.Required.exception(field: "secret")) ==
             "invalid error, Ash.Error.Changes.Required"
  end
end
