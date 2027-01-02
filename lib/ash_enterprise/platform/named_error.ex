defmodule AshEnterprise.Platform.NamedError do
  @moduledoc """
  An error named by its type.

  The person who acts gets their error in full. Work that runs for nobody in particular ends
  with this instead: what `AshEnterprise.Telemetry.Failure` may say about the error (the
  types, the fields they name, a database's code and constraint, the action) and the
  correlation id it happened under, which finds the rest in the Explorer.

    * `name/1` names an error, wherever it stands in a term.
    * `reported/1` runs the body of a job and names what it returns or raises.
    * `AshEnterprise.Platform.Changes.NameErrors` does that for an action a trigger runs.
    * `said/1` finds the name again in a text that quotes it.
  """

  use Splode.Error, fields: [:failure, :correlation_id], class: :unknown

  alias AshAgent.Sealed
  alias AshEnterprise.Platform.Correlation
  alias AshEnterprise.Telemetry.Failure

  # The engine cuts a long text, which may take the closing bracket.
  @said ~r/#NamedError<([^<>]+)(?:>|\z)/

  @impl true
  def message(%{failure: failure, correlation_id: nil}), do: Failure.describe(failure)

  def message(%{failure: failure, correlation_id: id}),
    do: "#{Failure.describe(failure)}, correlation #{id}"

  @doc """
  `term` with every error in it named. Atoms and the shape of tuples, lists and maps stay,
  since they say why. `:text` or `:number` stands for a text or a number, and its module for
  a struct.
  """
  @spec name(term()) :: term()
  def name(%__MODULE__{} = error), do: error
  def name(error) when is_exception(error), do: of(error)
  def name(%Ash.Changeset{errors: errors}), do: of(%{errors: errors})
  def name(%module{}), do: module
  def name(%{} = map), do: Map.new(map, fn {key, value} -> {name(key), name(value)} end)

  def name([head | tail] = list) do
    if :io_lib.printable_unicode_list(list), do: :text, else: [name(head) | name(tail)]
  end

  def name(tuple) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&name/1) |> List.to_tuple()

  def name(term) when is_atom(term) or term == [], do: term
  def name(number) when is_number(number), do: :number
  def name(text) when is_binary(text), do: :text
  def name(_term), do: :term

  @doc """
  What `fun`, the body of a job, returns or raises, with an error named. The errors
  `ash_oban` looks for are left as they are, and a rollback still reaches the transaction
  around the call.
  """
  @spec reported((-> term())) :: term()
  def reported(fun) do
    case fun.() do
      {:error, error} -> {:error, for_job(error)}
      result -> result
    end
  rescue
    error -> reraise for_job(error), arities(__STACKTRACE__)
  catch
    :throw, {DBConnection, ref, reason} ->
      :erlang.raise(:throw, {DBConnection, ref, for_job(reason)}, arities(__STACKTRACE__))

    kind, reason ->
      :erlang.raise(kind, name(reason), arities(__STACKTRACE__))
  end

  @doc "As `name/1`, but an error `ash_oban` looks for (a stale record, a snooze) is kept."
  @spec for_job(term()) :: term()
  def for_job(error) do
    # The package knows which those are, and gives one back as it is.
    if Sealed.name(error) == error, do: error, else: name(error)
  end

  @doc "Whether `subject`, a changeset or an action input, is what a trigger of its resource runs."
  @spec for_trigger?(Ash.Changeset.t() | Ash.ActionInput.t()) :: boolean()
  def for_trigger?(%{context: %{private: %{ash_oban?: true}}, action: %{name: name}} = subject) do
    subject.resource
    |> AshOban.Info.oban_triggers_and_scheduled_actions()
    |> Enum.any?(&(name in [&1.action, Map.get(&1, :on_error)]))
  end

  def for_trigger?(_subject), do: false

  @doc "The name of the error a stored `text` quotes, or nil when it quotes none."
  @spec said(term()) :: String.t() | nil
  def said(text) when is_binary(text) do
    case Regex.run(@said, text, capture: :all_but_first) do
      [said] -> said
      nil -> nil
    end
  end

  def said(_text), do: nil

  defp of(error),
    do: exception(failure: Failure.new(error), correlation_id: Correlation.current())

  # A call that matched no clause carries its arguments in the stack.
  defp arities(stacktrace) do
    Enum.map(stacktrace, fn
      {module, fun, args, location} when is_list(args) -> {module, fun, length(args), location}
      {fun, args, location} when is_list(args) -> {fun, length(args), location}
      entry -> entry
    end)
  end

  defimpl Inspect do
    def inspect(error, _opts), do: "#NamedError<" <> Exception.message(error) <> ">"
  end
end
