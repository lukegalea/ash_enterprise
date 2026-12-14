defmodule AshEnterpriseWeb.A2ui.NoRecordTextTest do
  @moduledoc """
  A card beside a list says in one line that nothing is chosen, instead of drawing every
  field with no value.
  """
  use ExUnit.Case, async: true

  alias AshEnterpriseWeb.A2ui

  # These surfaces are declared in the packages (`ash_operations`, `ash_judgments`), which do
  # not set the line. They leave this list when the packages do.
  @declared_upstream [A2ui.DeliveriesUI, A2ui.Judgments.VerdictsUI]

  test "every card of a chosen record has a line for when there is none" do
    without = for {ui, %{alert: nil, no_record_text: nil}} <- details(), do: ui

    assert Enum.sort(without) == Enum.sort(@declared_upstream)
  end

  test "each line has a French" do
    for {_ui, %{no_record_text: text}} when is_binary(text) <- details() do
      french =
        Gettext.with_locale(AshEnterpriseWeb.Gettext, "fr", fn ->
          Gettext.dgettext(AshEnterpriseWeb.Gettext, "a2ui_metadata", text)
        end)

      assert french != text
      assert french =~ ~r/^Choisissez .*\.$/u
    end
  end

  defp details do
    {:ok, modules} = :application.get_key(:ash_enterprise, :modules)

    for module <- modules,
        Code.ensure_loaded?(module),
        function_exported?(module, :spark_dsl_config, 0),
        AshA2ui in Spark.extensions(module),
        %AshA2ui.Component{name: :detail} = card <-
          Spark.Dsl.Extension.get_entities(module, [:a2ui]),
        do: {module, card}
  end
end
