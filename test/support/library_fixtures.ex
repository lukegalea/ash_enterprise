defmodule AshEnterprise.Test.LibraryFixtures do
  @moduledoc """
  SYNTHETIC decisions for the Library's tests (ADR 0100): a one-rule DMN table, drafted or
  published in a tenant by the process that runs it.
  """

  alias AshEnterprise.Decisions.Definition
  alias AshEnterprise.Platform.SystemActor

  defp dmn(output) do
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <definitions xmlns="https://www.omg.org/spec/DMN/20230324/MODEL/" id="triage_definitions"
                 name="Triage" namespace="https://example.test/dmn/triage"
                 expressionLanguage="https://www.omg.org/spec/DMN/20230324/FEEL/"
                 typeLanguage="https://www.omg.org/spec/DMN/20230324/FEEL/">
      <inputData id="input_age" name="age"><variable id="var_age" name="age" typeRef="string"/></inputData>
      <decision id="decision_band" name="Band">
        <variable id="var_band" name="Band" typeRef="string"/>
        <informationRequirement id="req_age"><requiredInput href="#input_age"/></informationRequirement>
        <decisionTable id="table_band" hitPolicy="UNIQUE">
          <input id="clause_age"><inputExpression id="expr_age" typeRef="string"><text>age</text></inputExpression></input>
          <output id="out_band" name="band" typeRef="string"/>
          <rule id="rule_any"><inputEntry id="ie_any"><text>-</text></inputEntry><outputEntry id="oe_any"><text>"#{output}"</text></outputEntry></rule>
        </decisionTable>
      </decision>
    </definitions>
    """
  end

  @doc "A draft of decision `key` that answers `output`."
  def draft!(tenant, key \\ "library.triage", output \\ "review") do
    Definition.create!(%{key: key, name: key, xml: dmn(output)},
      actor: SystemActor.process(),
      tenant: tenant
    )
  end

  @doc "A published version of decision `key` that answers `output`."
  def published!(tenant, key \\ "library.triage", output \\ "review") do
    tenant
    |> draft!(key, output)
    |> Definition.publish!(actor: SystemActor.process(), tenant: tenant)
  end

  @doc "The options that act as `person` in their tenant."
  def as(person), do: [actor: person.actor, tenant: person.tenant]
end
