defmodule AshEnterprise.Guides.Schema do
  @moduledoc """
  Checks a list of A2UI 1.0 agent-to-renderer messages against the vendored
  specification (`agent_to_renderer_list.json`) with the catalog they name (the
  admin catalog for a guide, the basic catalog for the page that says a guide cannot
  be shown), before a guide is served (`AshEnterprise.Guides`). A message the browser cannot apply
  renders as nothing, so it is refused here, where it can be named.

  The schema is built when this module compiles, from the files
  `AshEnterprise.Guides.Schema.Resolver` serves.
  """

  alias AshEnterprise.Guides.Schema.Resolver

  # Law 16: the schemas are read at compile time, so a new ash_a2ui copy recompiles this.
  for file <- Resolver.files(), do: @external_resource(file)

  @basic JSV.build!(%{"$ref" => Resolver.base() <> "agent_to_renderer_list.json"},
           resolver: [{Resolver, catalog: :basic}, JSV.Resolver.Embedded],
           formats: true
         )
  @admin JSV.build!(%{"$ref" => Resolver.base() <> "agent_to_renderer_list.json"},
           resolver: [{Resolver, catalog: :admin}, JSV.Resolver.Embedded],
           formats: true
         )

  @doc "`:ok`, or `{:error, reason}` naming where `messages` break the schema."
  @spec validate([map()]) :: :ok | {:error, String.t()}
  def validate(messages) when is_list(messages) do
    case JSV.validate(messages, root(messages), cast: false) do
      {:ok, _messages} -> :ok
      {:error, error} -> {:error, Exception.message(error)}
    end
  end

  # The catalog a surface names is the one its components are checked against.
  defp root(messages) do
    admin = AshA2ui.Experience.admin_catalog_id()

    if Enum.any?(messages, &match?(%{"createSurface" => %{"catalogId" => ^admin}}, &1)),
      do: @admin,
      else: @basic
  end
end
