defmodule AshBrowserTests.FigureFreshBrowserTest do
  @moduledoc false
  # A figure is the same in a browser that has never drawn the page as in one that
  # has (issue #250). The module launches a browser of its own instead of taking one
  # from the pool, so its first journey run is the first thing that browser draws.
  # Without the repaint `Figure.capture/3` asks for, Chromium kept one pixel of the
  # confirm dialog's text in the cold run's "removed" figure.
  use AshBrowserTests.Case, async: true

  alias AshBrowserTests.Fixture.JourneyHost
  alias AshBrowserTests.Fixture.Journeys, as: Passing
  alias AshBrowserTests.Journeys

  @pool :phoenix_test
        |> Application.compile_env!(:playwright)
        |> Keyword.fetch!(:browser_pools)
        |> hd()

  @moduletag browser_pool: false
  @moduletag executable_path: Keyword.fetch!(@pool, :executable_path)
  @moduletag screenshot: false
  @moduletag timeout: 300_000

  @tag browser_context_opts: Journeys.framing("en")
  test "the first figures a fresh browser takes are the ones it takes once warm", context do
    rasters = fn manifest ->
      for step <- manifest.steps, figure <- step.figures, do: {figure.name, figure.raster_sha256}
    end

    cold = Journeys.run!(JourneyHost, {Passing, :remove_a_widget, "en"}, context)
    warm = Journeys.run!(JourneyHost, {Passing, :remove_a_widget, "en"}, context)

    assert cold.status == :passed
    assert warm.status == :passed
    assert length(rasters.(cold)) == 2
    assert rasters.(cold) == rasters.(warm)
  end
end
