defmodule AshEnterpriseWeb.E2E.SearchTest do
  @moduledoc """
  A journey's `search` on a table the application renders: the runner types into
  the box and clicks the control the catalog marks as applying the query, and the
  step fails unless the table read again for it.
  """

  use AshBrowserTests.Journeys,
    host: AshEnterpriseWeb.E2E.JourneyHost,
    journeys: [AshEnterpriseWeb.E2E.SearchJourney],
    async: true
end
