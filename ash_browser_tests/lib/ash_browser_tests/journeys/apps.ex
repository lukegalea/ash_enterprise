if Code.ensure_loaded?(AshJourneys.Info) do
  defmodule AshBrowserTests.Journeys.Apps do
    @moduledoc """
    The apps a journey walks, as a run sees them (`AshJourneys.App`): where each
    one is served, which of its origins are its API, how its spans are read, and
    how its DOM anchors are found on a page.

    A journey module that declares one app has nothing here to configure: its
    app is the host's (`c:AshBrowserTests.Journeys.Host.path/2`). For a journey
    module with more than one app, the host describes each app other than the
    default one with `c:AshBrowserTests.Journeys.Host.app/1`, and opens its
    surfaces with `c:AshBrowserTests.Journeys.Host.url/3`:

        @impl true
        def app(:second),
          do: %{
            origin: "https://second.test:4443",
            api_origins: ["https://api.second.test:4443"],
            graphql_paths: ["/graphql"],
            ignore_https_errors: true,
            backend: [backend: MyApp.SecondSpans]
          }

    An app's keys:

      * `:origin`, the scheme, host and port it is served from;
      * `:api_origins`, the origins of the requests it makes that a run captures
        and traces (default: `[origin]`). A request to any other origin is
        neither captured nor given trace headers;
      * `:graphql_paths`, the paths of its API that answer GraphQL (default
        `["/graphql"]`): a request to one is named by its operation;
      * `:ignore_https_errors`, `true` for an app served over HTTPS with a
        certificate the browser does not trust, such as a local one. Every
        persona's browser context then ignores certificate errors;
      * `:backend`, the `AshBrowserTests.Backend` options its spans are read
        with (`AshBrowserTests.Backend.spans_for/3`), or `nil` (the default)
        when its spans are not read;
      * `:trace`, whether its API requests are sent a `traceparent` and a
        `baggage` header (default `true`).

    The default app may be described too, to capture and trace its API requests;
    it still opens its surfaces with `c:AshBrowserTests.Journeys.Host.path/2`.
    """

    alias AshJourneys.Info
    alias PlaywrightEx.ElementHandle
    alias PlaywrightEx.Frame

    @keys ~w(origin api_origins graphql_paths ignore_https_errors backend trace)a
    @wait_ms 5_000

    @typedoc "An app as a run sees it."
    @type t :: %{
            name: atom(),
            default?: boolean(),
            app: AshJourneys.App.t(),
            origin: String.t() | nil,
            api_origins: [String.t()],
            graphql_paths: [String.t()],
            ignore_https_errors: boolean(),
            backend: keyword() | nil,
            trace?: boolean()
          }

    @doc """
    Every app journey `journey` of `module` walks, by name, as `host` describes it.
    The default app is always one of them.
    """
    @spec resolve!(module(), module(), struct()) :: %{atom() => t()}
    def resolve!(host, module, journey) do
      default = Info.default_app(module)

      names =
        Enum.uniq([default | for(step <- journey.steps, do: step.app || default)])

      Map.new(names, fn name -> {name, describe!(host, module, name, name == default)} end)
    end

    defp describe!(host, module, name, default?) do
      declared =
        cond do
          function_exported?(host, :app, 1) -> host.app(name)
          default? -> nil
          true -> missing!(host, name, "app/1")
        end

      declared =
        case declared do
          nil when default? -> %{}
          map when is_map(map) -> map
          other -> invalid!(host, name, "answers a map, got #{inspect(other)}")
        end

      unknown = Map.keys(declared) -- @keys
      if unknown != [], do: invalid!(host, name, "has unknown keys #{inspect(unknown)}")

      if not default? and not function_exported?(host, :url, 3), do: missing!(host, name, "url/3")

      origin = declared |> Map.get(:origin) |> origin!(host, name, default?)
      api_origins = Map.get(declared, :api_origins, List.wrap(origin))

      unless is_list(api_origins),
        do: invalid!(host, name, ":api_origins is a list, got #{inspect(api_origins)}")

      %{
        name: name,
        default?: default?,
        app: Info.app!(module, name),
        origin: origin,
        api_origins: Enum.map(api_origins, &origin!(&1, host, name, false)),
        graphql_paths: Map.get(declared, :graphql_paths, ["/graphql"]),
        ignore_https_errors: Map.get(declared, :ignore_https_errors, false) == true,
        backend: Map.get(declared, :backend),
        trace?: Map.get(declared, :trace, true) != false
      }
    end

    defp origin!(nil, _host, _name, true), do: nil

    defp origin!(origin, host, name, _default?) when is_binary(origin) do
      case URI.parse(origin) do
        %URI{scheme: scheme, host: h, path: path, query: nil}
        when scheme in ["http", "https"] and is_binary(h) and path in [nil, "", "/"] ->
          origin |> String.trim_trailing("/")

        _other ->
          invalid!(host, name, "origin #{inspect(origin)} is not a scheme, host and port")
      end
    end

    defp origin!(other, host, name, _default?),
      do: invalid!(host, name, "needs an origin, got #{inspect(other)}")

    defp missing!(host, name, callback) do
      raise ArgumentError,
            "#{inspect(host)} implements no #{callback}, so app #{inspect(name)} cannot be walked"
    end

    defp invalid!(host, name, message) do
      raise ArgumentError, "#{inspect(host)}.app(#{inspect(name)}) #{message}"
    end

    @doc "Whether any of `apps` needs its browser contexts to ignore certificate errors."
    @spec ignore_https_errors?(%{atom() => t()}) :: boolean()
    def ignore_https_errors?(apps),
      do: Enum.any?(apps, fn {_name, app} -> app.ignore_https_errors end)

    @doc """
    Where `open` takes the persona on `app`: the default app's path
    (`c:AshBrowserTests.Journeys.Host.path/2`), or another app's URL
    (`c:AshBrowserTests.Journeys.Host.url/3`).
    """
    @spec url(module(), t(), atom(), map()) :: String.t()
    def url(host, %{default?: true}, surface, bindings), do: host.path(surface, bindings)
    def url(host, %{name: name}, surface, bindings), do: host.url(name, surface, bindings)

    @doc "Whether `app` addresses its pages through A2UI."
    @spec a2ui?(t()) :: boolean()
    def a2ui?(%{app: app}), do: AshJourneys.App.a2ui?(app)

    # --- DOM anchors -------------------------------------------------------------

    @doc """
    The Playwright selector of anchor `id` on `surface` of `app` in `locale`, from
    its provider's locator (`c:AshJourneys.AnchorProvider.locator/4`): by test id,
    or by ARIA role and the accessible name it has in the locale.
    """
    @spec selector!(t(), atom(), String.t(), String.t()) :: String.t()
    def selector!(app, surface, id, locale),
      do: app |> locator!(surface, id, locale) |> selector()

    @doc "The locator of anchor `id`, raising with the provider's reason when it has none."
    @spec locator!(t(), atom(), String.t(), String.t()) :: map()
    def locator!(%{app: %{provider: provider, state: state}, name: name}, surface, id, locale) do
      unless Code.ensure_loaded?(provider) and function_exported?(provider, :locator, 4) do
        raise ArgumentError,
              "app #{inspect(name)}: #{inspect(provider)} cannot locate anchors on a page"
      end

      case provider.locator(state, surface, id, locale) do
        {:ok, locator} ->
          locator

        {:error, message} ->
          raise ExUnit.AssertionError, message: "app #{inspect(name)}: #{message}"
      end
    end

    @doc "The selector a locator names."
    @spec selector(map()) :: String.t()
    def selector(%{testid: testid}), do: "internal:testid=[data-testid=#{JSON.encode!(testid)}s]"

    def selector(%{role: role, name: name}),
      do: "internal:role=#{role}[name=#{JSON.encode!(name)}s]"

    @doc """
    The selector of the row anchor `locator` names for the record whose key is
    `key`: the anchor's element whose `key_attribute` holds the key.
    """
    @spec row_selector(map(), String.t()) :: String.t()
    def row_selector(%{key_attribute: attribute} = locator, key) do
      css = "[#{attribute}=#{JSON.encode!(key)}]"
      "#{selector(locator)} >> internal:and=#{JSON.encode!(css)}"
    end

    def row_selector(locator, _key) do
      raise ArgumentError, "the row anchor #{inspect(locator)} declares no key_attribute"
    end

    @doc """
    The anchors in `ids` that are not on the page within the wait: what an anchor
    preflight reports.
    """
    @spec missing(struct(), t(), atom(), [String.t()], String.t()) :: [String.t()]
    def missing(conn, app, surface, ids, locale) do
      frame_id = frame_id(conn)

      Enum.reject(ids, fn id ->
        selector = selector!(app, surface, id, locale)

        match?(
          {:ok, _},
          Frame.wait_for_selector(frame_id,
            selector: selector,
            state: "attached",
            strict: false,
            timeout: @wait_ms
          )
        )
      end)
    end

    @doc "Clicks the element `selector` names."
    @spec click!(struct(), String.t(), String.t()) :: :ok
    def click!(conn, selector, what) do
      conn |> frame_id() |> Frame.click(selector: selector, timeout: @wait_ms) |> ok!(what)
    end

    @doc "Types `value` into the field `selector` names."
    @spec fill!(struct(), String.t(), String.t(), String.t()) :: :ok
    def fill!(conn, selector, value, what) do
      conn
      |> frame_id()
      |> Frame.fill(selector: selector, value: value, timeout: @wait_ms)
      |> ok!(what)
    end

    @doc "Chooses `option` in the select `selector` names: by its value, else by its label."
    @spec select!(struct(), String.t(), String.t(), String.t()) :: :ok
    def select!(conn, selector, option, what) do
      frame_id = frame_id(conn)

      case Frame.select_option(frame_id,
             selector: selector,
             options: [%{value: option}],
             timeout: @wait_ms
           ) do
        {:ok, [_ | _]} ->
          :ok

        _not_by_value ->
          frame_id
          |> Frame.select_option(
            selector: selector,
            options: [%{label: option}],
            timeout: @wait_ms
          )
          |> ok!(what)
      end
    end

    @doc """
    Waits until the element `selector` names shows text containing every one of
    `texts` (a field's value, or an element's text, with white space collapsed).
    Returns the text it read; raises with the last one on timeout.
    """
    @spec await_text!(struct(), String.t(), [String.t()], String.t()) :: String.t()
    def await_text!(conn, selector, texts, what) do
      deadline = System.monotonic_time(:millisecond) + @wait_ms
      await_text(frame_id(conn), selector, texts, what, deadline)
    end

    defp await_text(frame_id, selector, texts, what, deadline) do
      read = read_text(frame_id, selector)

      cond do
        is_binary(read) and Enum.all?(texts, &String.contains?(read, collapse(&1))) ->
          read

        System.monotonic_time(:millisecond) < deadline ->
          Process.sleep(50)
          await_text(frame_id, selector, texts, what, deadline)

        is_binary(read) ->
          raise ExUnit.AssertionError,
            message: "#{what}: expected #{inspect(texts)}, the page shows #{inspect(read)}"

        true ->
          raise ExUnit.AssertionError, message: "#{what}: #{selector} is not on the page"
      end
    end

    defp read_text(frame_id, selector) do
      with {:ok, %{guid: element}} <-
             Frame.wait_for_selector(frame_id,
               selector: selector,
               state: "attached",
               strict: false,
               timeout: 250
             ),
           {:ok, text} when is_binary(text) <-
             ElementHandle.evaluate(element,
               expression:
                 "(el) => (el.matches('input, textarea, select') ? el.value : el.textContent) || ''",
               is_function: true,
               timeout: @wait_ms
             ) do
        collapse(text)
      else
        _absent -> nil
      end
    end

    defp collapse(text), do: text |> String.split() |> Enum.join(" ")

    defp ok!({:ok, _result}, _what), do: :ok

    defp ok!(error, what) do
      raise ExUnit.AssertionError, message: "#{what}: #{describe(error)}"
    end

    defp describe({:error, %{message: message}}) when is_binary(message),
      do: message |> String.split("\n") |> hd()

    defp describe(other), do: inspect(other, limit: 5)

    defp frame_id(conn), do: AshBrowserTests.Settle.ids(conn).frame_id
  end
end
