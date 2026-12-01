defmodule AshEnterprise.Guides do
  @moduledoc """
  A journey's approved run as an in-app guide: A2UI 1.0 messages over the basic
  catalog (a `Column` of `Text` and `Image`), built from the journey's IR and the
  lock in `priv/journeys/`, never from a run in progress.

  `AshJourneys`' rule holds here as on the site pages (`mix ash_journeys.export`):
  a guide shows only what a passing run of the same journey version recorded. A
  journey whose approved run in the locale does not prove it now
  (`AshJourneys.Lock.verify/6`: none approved, a newer declaration or browser
  pin, approved files or a lock entry that are not what approval wrote, or text
  and labels that resolve differently than the run recorded) is not shown: the
  page says so, and the reason is logged. The verdict, the figures and who may read
  them are the guide's `AshEnterprise.Journeys.JourneyGuide` record, read as the
  reader.

  The page is the steps, numbered, each with its narration (every `ui/1` label in
  bold, in the reader's locale), its figures and its notes, then the outcome. The
  title and goal are the page header, from the guide's registry entry
  (`AshEnterprise.Surfaces.guides/0`).

  A figure is drawn at its own size, never wider than the column (the basic
  catalog's default Image: no variant), so a cropped dialog stays its size and a
  full-page capture fills the column, scaled down at phone width.

  Figures are served at `/app/guide/figures/<file_sha256>.png`, the digest the lock
  records for the approved file (`figure/1`), with masked regions painted the
  neutral colour the site pages use.

  Every message is checked against the vendored A2UI 1.0 schema before it is
  served (`AshEnterprise.Guides.Schema`).
  """

  use Gettext, backend: AshEnterpriseWeb.Gettext

  require Logger

  # Sobelow reads `@sobelow_skip` from the source AST; persisting it keeps
  # `--warnings-as-errors` from calling it unused (see Audit.Export).
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  alias AshEnterprise.Guides.Schema
  alias AshJourneys.{Export, Info, L10n, Lock, Raster}

  @catalog "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json"
  @figures "/app/guide/figures/"

  @typedoc "A guide's journey: the module that declares it and its id."
  @type journey :: {module(), atom()}

  @doc """
  The guide's messages for the renderer (`AshA2ui.LiveRenderer`'s `:surface_fn`,
  whose `ui` is the journey), in `opts[:locale]`, read as `opts[:actor]`. A guide
  that cannot be shown is one message saying so.
  """
  @spec surface(journey(), keyword()) :: [map()]
  def surface({_module, id} = journey, opts) do
    locale = opts[:locale] || AshEnterpriseWeb.Locale.default()

    case messages(journey, locale, actor: opts[:actor]) do
      {:ok, messages} ->
        messages

      {:error, problems} ->
        Logger.warning("guide #{id} cannot be shown: #{Enum.join(problems, "; ")}")
        unavailable(id)
    end
  end

  @doc """
  The guide's messages in `locale` (the journey's first locale when it declares
  none for it), or every reason it cannot be shown. The guide is its
  `AshEnterprise.Journeys.JourneyGuide`, read with `opts` (`:actor`, or
  `authorize?: false`): one the reader may not read, or that no approved run proves
  now, is not shown.
  """
  @spec messages(journey(), String.t(), keyword()) :: {:ok, [map()]} | {:error, [String.t()]}
  def messages({module, id}, locale, opts) do
    with {:ok, %{ir: ir}} <- declared(module, id),
         locale = if(locale in ir["locales"], do: locale, else: hd(ir["locales"])),
         {:ok, guide} <- proven(ir["id"], locale, opts),
         {:ok, components} <- components(module, ir, guide, locale) do
      messages = [create(id, components)]

      case Schema.validate(messages) do
        :ok -> {:ok, messages}
        {:error, reason} -> {:error, ["the guide breaks the A2UI 1.0 schema: #{reason}"]}
      end
    end
  end

  @doc """
  The PNG for the approved figure whose `file_sha256` is `digest`, with masked
  regions painted the neutral colour, or `:error` when the lock names no such
  figure or the file is not the one it approved.
  """
  # The path is the lock's (`figure_path/2`), never the caller's: a digest only
  # selects one of the files the lock approved.
  @sobelow_skip ["Traversal.FileModule"]
  @spec figure(String.t()) :: {:ok, binary()} | :error
  def figure(digest) do
    with {:ok, lock} <- Lock.read(root()),
         {:ok, path} <- figure_path(lock, digest),
         {:ok, bytes} <- File.read(path),
         ^digest <- sha256(bytes),
         {:ok, raster} <- Raster.decode(bytes) do
      painted = Raster.recolor(raster, Export.capture_mask_color(), Export.neutral_color())
      {:ok, if(painted == raster, do: bytes, else: Raster.encode(painted))}
    else
      _missing_or_altered -> :error
    end
  end

  @typedoc """
  A guide offered where the work is: its registry entry (path, key), and its title
  and goal in the reader's locale.
  """
  @type offer :: %{
          surface: AshEnterprise.Surfaces.Surface.t(),
          title: String.t(),
          goal: String.t()
        }

  @doc """
  The guides offered on `surface` (a registry key) to `actor`, in `locale`: the
  journeys that open, land on or act on it (`JourneyGuide`'s `:for_surface`, read as
  `actor`, so only guides they may read) that an approved run proves now, in
  journey id order. The command palette's "How do I…" group
  (`AshEnterpriseWeb.Shell`).
  """
  @spec for_surface(atom() | String.t(), String.t(), term()) :: [offer()]
  def for_surface(surface, locale, actor) do
    surface
    |> to_string()
    |> AshEnterprise.Assistant.journeys_for_surface(locale, actor: actor)
    |> offers()
  end

  @doc """
  `for_surface/3` for every surface at once, keyed by registry key (a string): one
  `JourneyGuide` `:read` as `actor`, grouped by the surfaces each journey walks
  (the record's `surfaces`, the set `:for_surface` selects on). The launcher's
  "How do I…" lines (`AshEnterpriseWeb.LauncherLive`), which would otherwise read
  once per card.
  """
  @spec by_surface(String.t(), term()) :: %{String.t() => [offer()]}
  def by_surface(locale, actor) do
    case AshEnterprise.Assistant.list_journeys(locale, actor: actor) do
      {:ok, guides} ->
        for guide <- guides,
            offer <- offers({:ok, [guide]}),
            surface <- guide.surfaces,
            reduce: %{} do
          by_surface -> Map.update(by_surface, surface, [offer], &(&1 ++ [offer]))
        end

      error ->
        offers(error)
        %{}
    end
  end

  # Proven guides only, each with the registry entry that opens its page. A guide
  # that is not proven now (stale, altered, unapproved) is not offered anywhere.
  defp offers({:ok, guides}) do
    entries = Map.new(AshEnterprise.Surfaces.guides(), &{Atom.to_string(elem(&1.journey, 1)), &1})

    for %{status: :proven, id: id} = guide <- guides,
        {:ok, entry} <- [Map.fetch(entries, id)],
        do: %{surface: entry, title: guide.title, goal: guide.goal}
  end

  defp offers({:error, error}) do
    Logger.warning("the guides could not be read: #{Exception.message(error)}")
    []
  end

  # -- what the lock approved ------------------------------------------------------

  defp root, do: Application.app_dir(:ash_enterprise)

  defp declared(module, id) do
    with {:ok, declared} <- Lock.declared([module]) do
      case Map.fetch(declared, Atom.to_string(id)) do
        {:ok, journey} -> {:ok, journey}
        :error -> {:error, ["#{inspect(module)} declares no journey #{id}"]}
      end
    end
  end

  # The guide as the reader may read it (`JourneyGuide`'s `:get`), proven now.
  defp proven(id, locale, opts) do
    case AshEnterprise.Assistant.get_journey(id, locale, opts) do
      {:ok, %{status: :proven} = guide} ->
        {:ok, guide}

      {:ok, %{reasons: reasons}} ->
        {:error, Enum.map(reasons, &"#{id} (#{locale}): #{&1}")}

      {:error, error} ->
        {:error,
         ["#{id} (#{locale}) is not a guide this reader may read: #{Exception.message(error)}"]}
    end
  end

  # The lock's own record of where the approved file is: `digest` only selects it.
  defp figure_path(lock, digest) do
    found =
      for {id, locales} <- lock.journeys,
          {locale, entry} <- locales,
          {_key, %{file_sha256: ^digest} = figure} <- entry.figures,
          do: Path.join(Lock.approved_dir(root(), locale, id), figure.file)

    case found do
      [path | _same_bytes] -> {:ok, path}
      [] -> :error
    end
  end

  defp sha256(bytes), do: :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)

  # -- the page --------------------------------------------------------------------

  defp components(module, ir, guide, locale) do
    digests =
      for step <- guide.steps,
          figure <- step.figures,
          into: %{},
          do: {{step.name, figure.name}, figure.digest}

    backend = Info.gettext(module)
    registry = Info.surface_registry(module)
    text = &L10n.text(backend, &1, &2, locale)
    label = &L10n.label(&1, registry, backend, locale)

    steps =
      ir["steps"]
      |> Enum.with_index(1)
      |> Enum.map(fn {step, number} -> step(step, number, digests, text, label) end)

    with {:ok, steps} <- collect(steps),
         {:ok, outcome} <- text.(ir["outcome"], %{}) do
      body = List.flatten(steps) ++ [text_component("outcome", outcome)]
      # An Image sits inside its figure's Card, so it is not a child of the page.
      children = for %{"id" => id, "component" => kind} <- body, kind != "Image", do: id
      root = %{"id" => "root", "component" => "Column", "children" => children}
      {:ok, [root | body]}
    end
  end

  defp step(step, number, digests, text, label) do
    name = step["name"]

    with {:ok, says} <-
           collect(for %{"type" => "say"} = say <- step["narration"], do: say(say, text, label)),
         {:ok, notes} <-
           collect(
             for %{"type" => "note"} = note <- step["narration"], do: text.(note["text"], %{})
           ) do
      alt = says |> hd() |> String.replace("**", "")

      figures =
        for %{"type" => "figure"} = figure <- step["body"] do
          file = Map.fetch!(digests, {name, figure["name"]})

          id = "figure_#{name}_#{figure["name"]}"

          # A figure is a light capture: its Card frames it with the theme's
          # border and surface, so it reads as a screenshot on the dark shell.
          [
            %{"id" => "frame_" <> id, "component" => "Card", "child" => id},
            %{
              "id" => id,
              "component" => "Image",
              "url" => @figures <> file <> ".png",
              "description" => alt,
              "fit" => "contain"
            }
          ]
        end

      notes =
        notes
        |> Enum.with_index(1)
        |> Enum.map(fn {note, n} -> text_component("note_#{name}_#{n}", "> " <> note) end)

      {:ok, [text_component("step_#{name}", numbered(number, says)) | figures ++ notes]}
    end
  end

  defp say(%{"text" => msgid, "bindings" => bindings}, text, label) do
    labels =
      Enum.map(bindings, fn {name, binding} ->
        with {:ok, label} <- label.(binding),
             do: {:ok, {String.to_existing_atom(name), "**#{label}**"}}
      end)

    with {:ok, labels} <- collect(labels), do: text.(msgid, Map.new(labels))
  end

  # Component ids are UAX #31 identifiers, which the browser checks and the
  # schema does not: `step_<name>`, never `step-<name>`.

  # One Markdown list item numbered `number`, so a step keeps its number when
  # figures sit between steps.
  defp numbered(number, paragraphs) do
    marker = "#{number}. "
    indent = String.duplicate(" ", String.length(marker))
    marker <> Enum.join(paragraphs, "\n\n" <> indent)
  end

  defp text_component(id, text), do: %{"id" => id, "component" => "Text", "text" => text}

  defp create(id, components) do
    %{
      "version" => "1.0",
      "createSurface" => %{
        "surfaceId" => "guide-#{id}",
        "catalogId" => @catalog,
        "components" => components,
        "dataModel" => %{}
      }
    }
  end

  defp unavailable(id) do
    create(id, [
      %{"id" => "root", "component" => "Column", "children" => ["unavailable"]},
      text_component(
        "unavailable",
        dgettext("default", "This guide cannot be shown until a run of it is approved.")
      )
    ])
    |> List.wrap()
  end

  defp collect(results) do
    case Enum.flat_map(results, fn
           {:error, problems} -> problems
           {:ok, _value} -> []
         end) do
      [] -> {:ok, Enum.map(results, fn {:ok, value} -> value end)}
      problems -> {:error, problems}
    end
  end
end
