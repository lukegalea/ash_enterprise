defmodule AshEnterprise.Telemetry.Failure do
  @moduledoc """
  An error named by its type, for a place other people read. The error's class, each error's type and the fields it names, the code and the
  constraint a database gave, and the actions it came through. Never a message or a value.

  An exception Ash keeps only as text (one a hook raised, a column whose stored value cannot
  be loaded) is named from that text, and only by an exception and an attribute this build
  has.
  """

  defstruct [:step, :class, errors: [], actions: []]

  @type t :: %__MODULE__{
          step: atom() | nil,
          class: atom(),
          errors: [{String.t(), [atom()]}],
          actions: [String.t()]
        }

  @classes [:forbidden, :invalid, :framework, :unknown]

  # Ash's own words around `inspect(resource).action`.
  @action ~r/\A(?:Error returned from|Exception raised in): ([A-Z][\w.]*\.[a-z_]\w*[?!]?)\z/
  @banner ~r/\A\*\* \(([A-Z][\w.]*)\)/
  # One named before Ash made it text: the exception that stands for it, then its type.
  @stand_in ~r/\A\*\* \([A-Z][\w.]*\) ([A-Z][\w.]*) \(/
  @sqlstate ~r/\A\*\* \(Postgrex\.Error\) [A-Z]+ ([0-9A-Z]{5}) /
  @code ~r/\A[0-9A-Z]{5}\z/
  @constraint ~r/\A[A-Za-z_][A-Za-z0-9_]{0,62}\z/

  # Enough to find the fault; what reads it may cut a longer text.
  @most 5
  @unloadable ~r/ for field :(\w+) in %([A-Z][\w.]*)\{/

  @doc "What may be said about `error`, met at `step` when it has one."
  @spec new(atom() | nil, term()) :: t()
  def new(step \\ nil, error) do
    %__MODULE__{
      step: step,
      class: class(error),
      errors:
        error
        |> leaves()
        |> Enum.flat_map(&entries/1)
        |> Enum.uniq()
        |> Enum.take(@most),
      actions: actions(error)
    }
  end

  @doc "`failure` in words."
  @spec describe(t()) :: String.t()
  def describe(%__MODULE__{} = failure) do
    errors = Enum.map_join(failure.errors, "; ", &describe_error/1)

    if(failure.step, do: "#{failure.step}: ", else: "") <>
      if(failure.class, do: "#{failure.class} error, ", else: "") <>
      errors <>
      if(failure.actions == [], do: "", else: ", in " <> Enum.join(failure.actions, " > "))
  end

  defp describe_error({type, []}), do: type
  defp describe_error({type, fields}), do: "#{type} on #{Enum.join(fields, ", ")}"

  defp class(%{class: class}) when class in @classes, do: class
  defp class(_error), do: nil

  # An error class holds the errors that say what went wrong.
  defp leaves(%{errors: [_ | _] = errors}), do: Enum.flat_map(errors, &leaves/1)
  defp leaves(error), do: [error]

  # One named already says what it stands for.
  defp entries(%{failure: %__MODULE__{errors: errors}}), do: errors
  defp entries(error), do: [{type(error) <> database(error), fields(error)}]

  defp type(%{__struct__: module, error: text} = error)
       when is_exception(error) and is_binary(text) do
    [@stand_in, @banner]
    |> Enum.flat_map(&(named(&1, text) || []))
    |> Enum.find(&exception?/1)
    |> case do
      nil -> inspect(module)
      name -> standing_for(module, name)
    end
  end

  # One that stands for another and keeps its type (`AshAgent.Sealed.Error`).
  defp type(%{__struct__: module, type: name} = error)
       when is_exception(error) and is_binary(name),
       do: standing_for(module, name)

  defp type(%{__struct__: module} = error) when is_exception(error), do: inspect(module)
  defp type(_term), do: "an error that is no exception"

  defp standing_for(module, name),
    do: if(exception?(name), do: "#{inspect(module)} (#{name})", else: inspect(module))

  # What the database calls it: its five-character code and the constraint it checked.
  defp database(error) do
    for {word, pattern, value} <- [
          {"code", @code, code(error)},
          {"constraint", @constraint, constraint(error)}
        ],
        is_binary(value) and Regex.match?(pattern, value),
        into: "",
        do: " #{word} #{value}"
  end

  defp code(%{postgres: %{pg_code: code}}), do: code

  defp code(%{error: text}) when is_binary(text) do
    case named(@sqlstate, text) do
      [code] -> code
      _none -> nil
    end
  end

  defp code(_error), do: nil

  defp constraint(%{postgres: %{constraint: constraint}}), do: constraint
  defp constraint(%Ecto.ConstraintError{constraint: constraint}), do: constraint

  defp constraint(%{private_vars: [_ | _] = vars}) do
    with true <- Keyword.keyword?(vars),
         name when is_binary(name) or is_atom(name) <- vars[:constraint],
         do: to_string(name)
  end

  defp constraint(_error), do: nil

  # Atoms only: a name that is still a string is one a caller wrote.
  defp fields(error) when is_exception(error) do
    [Map.get(error, :field) | List.wrap(Map.get(error, :fields))]
    |> Enum.concat(unloadable(error))
    |> Enum.filter(&(is_atom(&1) and not is_nil(&1)))
    |> Enum.uniq()
  end

  defp fields(_term), do: []

  defp unloadable(%{error: text}) when is_binary(text) do
    with [field, name] <- named(@unloadable, text),
         module when not is_nil(module) <- module(name),
         true <- Ash.Resource.Info.resource?(module),
         %{name: field} <- Ash.Resource.Info.attribute(module, field) do
      [field]
    else
      _not_an_attribute -> []
    end
  end

  defp unloadable(_error), do: []

  # Outermost first, as Ash keeps them. An error met before Ash notes the action has the
  # changeset, query or input of it.
  defp actions(%{bread_crumbs: crumbs} = error) when is_list(crumbs) do
    crumbs = Enum.filter(crumbs, &is_binary/1)

    case crumbs |> Enum.flat_map(&(named(@action, &1) || [])) |> Enum.uniq() do
      [] -> subject_action(error)
      actions -> Enum.take(actions, @most)
    end
  end

  defp actions(_error), do: []

  defp subject_action(error) do
    case Enum.find_value([:changeset, :query, :action_input], &Map.get(error, &1)) do
      %{resource: resource, action: %{name: name}} -> ["#{inspect(resource)}.#{name}"]
      _none -> []
    end
  end

  defp named(pattern, text), do: Regex.run(pattern, text, capture: :all_but_first)

  defp exception?(name) do
    module = module(name)
    module != nil and function_exported?(module, :exception, 1)
  end

  defp module(name) do
    module = String.to_existing_atom("Elixir." <> name)
    if Code.ensure_loaded?(module), do: module
  rescue
    ArgumentError -> nil
  end
end
