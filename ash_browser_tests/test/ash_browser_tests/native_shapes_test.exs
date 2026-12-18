defmodule AshBrowserTests.NativeShapesTest do
  @moduledoc false
  # `AshBrowserTests.Browser.native/0` against the shapes a host draws, over
  # the fixture's `/shapes` page: a slot's fallback button with something
  # slotted over it, a hidden first control ahead of a drawn one, a link
  # inside the button that is the control, a closed shadow root, and a
  # wrapper around a disabled button (`Anchors`' button-disabled variant).
  use AshBrowserTests.Case, async: true

  alias AshBrowserTests.Anchors
  alias AshBrowserTests.Browser

  @moduletag screenshot: false

  defp eval(conn, expression) do
    parent = self()
    ref = make_ref()
    PhoenixTest.Playwright.evaluate(conn, expression, &send(parent, {ref, &1}))

    receive do
      {^ref, result} -> result
    after
      5_000 -> flunk("the page did not answer evaluate")
    end
  end

  defp probe_js do
    """
    (() => {
      #{Browser.walker()}
      #{Browser.native()}
      const id = (selector) => {
        const control = native(deep(document, selector)[0])
        return control ? control.id : null
      }
      return {
        filledFallback: id("#filled-fallback"),
        emptyFallback: id("#empty-fallback"),
        hiddenFirst: id("#hidden-first"),
        buttonLink: id("#button-link"),
        closedRoot: id("#closed-root"),
        disabledWrapper: id("#disabled-wrapper")
      }
    })()
    """
  end

  test "native() resolves each probe shape to the control a person presses", %{conn: conn} do
    conn = visit(conn, "/shapes")

    assert %{
             "filledFallback" => "slotted",
             "emptyFallback" => "fallback-button",
             "hiddenFirst" => "drawn-second",
             "buttonLink" => "the-button",
             "closedRoot" => "light-button",
             "disabledWrapper" => "disabled-button"
           } = eval(conn, probe_js())
  end

  test "control() reads the disabled button through its wrapper, and drawn own controls as ready",
       %{
         conn: conn
       } do
    conn = visit(conn, "/shapes")

    assert :disabled = Anchors.control(conn, nil, "#disabled-wrapper")
    assert :ready = Anchors.control(conn, nil, "#empty-fallback")
    assert :ready = Anchors.control(conn, nil, "#hidden-first")
  end
end
