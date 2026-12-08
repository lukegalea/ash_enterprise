defmodule AshEnterprise.Test.OntologyEdges do
  @moduledoc """
  Fixtures for the ontology overlay's action edges
  (`AshEnterprise.Governance.OntologyTest`): a declared signal, a resource
  whose action emits it, and a resource that listens for it. Defined under
  `test/` on purpose — no inventoried resource emits a signal yet, and the
  generator's signal and listener edges must be provable before the first
  host action declares one.
  """

  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshEnterprise.Test.OntologyEdges.Widget
  end
end

defmodule AshEnterprise.Test.OntologyEdges.Signals do
  @moduledoc "The signal the fixture resource emits and listens for."
  use Ash.Signals

  signals do
    signal :widget_created do
      argument :widget_id, :uuid, allow_nil?: false
    end
  end
end

defmodule AshEnterprise.Test.OntologyEdges.Widget do
  @moduledoc """
  A minimal resource that emits `widget_created` from its create and listens
  for the same signal with a generic action.
  """
  use Ash.Resource,
    domain: AshEnterprise.Test.OntologyEdges,
    data_layer: Ash.DataLayer.Ets

  ets do
    private? true
  end

  actions do
    default_accept []

    create :create_with_signal do
      emit AshEnterprise.Test.OntologyEdges.Signals, :widget_created, fields: [widget_id: :id]
    end

    action :handle_widget_created do
      argument :signal, AshEnterprise.Test.OntologyEdges.Signals.WidgetCreated, allow_nil?: false

      run fn input, _context -> {:ok, input.arguments.signal} end
    end
  end

  attributes do
    uuid_primary_key :id
  end

  signals_in do
    from AshEnterprise.Test.OntologyEdges.Signals do
      on :widget_created, :handle_widget_created
    end
  end
end
