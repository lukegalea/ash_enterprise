# AshA2ui document pane rules

Rules for `document_pane` entities: the document a record was read from,
drawn beside the surface's sections with each value boxed on its page
(admin catalog 3.4). See the Document Panes topic and ADR 0002.

## Declaring

- Bind the pane to a context a `:detail` card renders. Its regions are the
  `boxes` of those cards' fields' `review` citations:

  ```elixir
  document_pane :document do
    context :contract
    source :page_document          # %{url, name} | nil
    regions :page_document_regions # optional: regions no field cites
    label "Show document"
    description "Read-only, for reviewing values"
  end
  ```

- `source` names a public attribute or calculation of the context's
  resource returning `%{url: ..., name: ...}` or `nil`. `nil` means no
  document and no switch. Compute it as the reader: only return the address
  of a file the reader may open, and serve that address through a route that
  checks again.
- A review's boxes are fractions of the page from its top-left corner:
  `%{page: 2, x: 0.29, y: 0.85, width: 0.11, height: 0.015}`. Convert the
  extraction's page coordinates on the server; never send the cited words.
- Use `regions` for boxes no field cites (a table value, a signature
  field): `%{id, page, x, y, width, height, state, label}`, states
  `pending | reviewed | selected | reviewed_selected | linked | empty`.
- One pane per surface. The pane holds every section of the surface.

## The address and the actions

- `AshA2ui.LiveRenderer` keeps the pane open in the address
  (`?<url_param>=shown`, the name by default) and reads it on mount and on
  back/forward. Off is the default and leaves no parameter. A LiveView
  without `deep_link: true` calls `AshA2ui.LiveRenderer.handle_params/4`
  from its own `handle_params/3`, or the switch cannot patch the address.
- The page around the surface can follow the pane with
  `AshA2ui.DocumentPane.url_state/2` on its params (to hide a side nav, say),
  or the `:ash_a2ui_document_state` assign. Both follow the address alone, so
  an old link holds the pane open on a record with no document. A layout that
  follows the drawn pane (a wider page) reads `:ash_a2ui_document_shown`
  instead: only the panes open with a document to draw (it follows the
  address until the surface has built).
- `document_pane` (shown or hidden) and `document_region` (a region a person
  went to) are quiet actions that read nothing. Answer them in
  `handle_event("a2ui:message", ...)` if the host needs to.

## Loading pdf.js

- The host owns `pdfjs-dist`, pinned exactly, 6.2.108 or later
  (CVE-2026-16633). Bundle `priv/js/ash_a2ui_pdf.js` and
  `priv/js/ash_a2ui_pdf_worker.js` as their own ES module entries into one
  directory, never into app.js, and pass
  `loadPdf: () => import("/assets/js/ash_a2ui_pdf.js")` to
  `createAshAdminCatalog`. pdf.js loads the first time a document opens.
- Serve `pdfjs-dist/wasm/` and call `configure({wasmUrl})` on the loaded
  module, or scanned (JBIG2) and JPEG 2000 images draw blank. A strict CSP
  without `'wasm-unsafe-eval'` is fine: pdf.js falls back to its JavaScript
  decoders.

## Drawing it in a design system

- Swap `documentPane` and `documentViewer` (ADR 0001, section 6) and
  override the seams: `renderToggle` on the pane; `renderFrame`,
  `renderControls`, `renderRegion` and `scrollArea` on the viewer. Keep the
  engine, the geometry and the events.
- 3.8 links a value and its region both ways while the document is
  beside the sections. A swap that draws its own field or table row puts
  `data-a2ui-region` (`REGION_ATTRIBUTE`) on it, from
  `regionAddresses(review)` or `regionAddresses(rowReviews(row,
  columns))`; a region key handler calls `activate()` (no event reads as
  the keyboard). Override `linkedState(region)` on the viewer for the
  state a linked region shows (`linked` by default), and `flashSource`
  on the pane for the value's 3-second flash.
- `--ash-admin-document-pane-top` sets where the shown document sticks
  under a sticky header; `--ash-admin-document-pane-height` and
  `--ash-admin-document-pane-stacked-height` its heights.

## Avoid

- ❌ Hand-writing a split view or a PDF viewer beside a surface.
- ❌ Sending a document's text, or a client-supplied file address.
- ❌ Importing `pdfjs-dist` into app.js or the catalog bundle.
- ❌ Stamping or editing a PDF in the browser.
- ❌ Wiring hover or focus between values and regions in the host, or
  sending an action for it: the pane does it, in the browser only.

# Editable documents

Rules for `editable_document` entities: a template's text with the values
of an action's inputs edited where they sit, submitted through that action
(admin catalog 3.22). See `AshA2ui.EditableDocument` and ADR 0012.

## Declaring

- Reach for it when a person checks values in the text of a template
  before a record is created from them. A record that exists already is
  `editable` on a `:detail` card; a stored file to read is a
  `document_pane`.

  ```elixir
  editable_document :agreement do
    label "Service agreement"
    hint "Click any highlighted or underlined value to edit it."
    source {MyApp.AgreementDocument, :document, []}
    action :generate                # a create or generic action
    fields [:starts_on, :ends_on, :renewal, :client, :sites]
    kinds fee: :money               # only where the type does not say
    submit_label "Generate"
    pending_status "%{count} pending review"
    pending_status_one "1 pending review"
    pending_argument :pending       # optional: the values still waiting
    submit_while_pending false      # optional: needs pending_argument

    rows :lines do                  # an {:array, _} input of the action
      columns [:site, :service, :price]
      total :price
      total_label "Total value"
      add_label "Add line"          # omit: rows can only be removed
    end
  end
  ```

- `fields` and `rows` are the allowlist: only those inputs are read from
  the client. Every other input the action needs (the record the document
  was started from) comes from the source's `inputs`, read again on submit
  as the actor. Never put it in a field.
- A value's kind comes from the input's Ash type: `:date`, a number type,
  AshMoney's money, a `one_of` atom or `Ash.Type.Enum` (a choice), an
  `{:array, _}` (a comma-separated list), else text. Rows columns read the
  item type: a map's `fields` constraint, or an embedded resource. Declare
  `kinds` only where the type does not say (an amount kept as a map).
- Labels (and the empty placeholder, `[Label]`) come from `field` entities
  of the same name, else the humanized name.

## A value that is a record (`record_choice`)

- When a value is one record the person picks (a property, a service),
  declare a `record_choice` of the same name: inside `editable_document`
  for a field, inside `rows` for a column (admin catalog 3.24).

  ```elixir
  editable_document :agreement do
    fields [:site_id, :starts_on]

    record_choice :site_id do
      resource MyApp.Site
      read_action :active          # default: the primary read
      option_label :name           # default: name, title, label, username, email
      option_search [:name, :city] # public string attributes; omit: no search
    end

    rows :lines do
      columns [:service_id, :price]

      record_choice :service_id do
        resource MyApp.Service
      end
    end
  end
  ```

- The options are a read of `resource` through `read_action`, run as the
  actor with the surface's tenant: a record the actor cannot read is never
  offered. Put who may pick what in the resource's policies or the read
  action, never in the source or the template.
- The input stays a plain value (a `:uuid` argument or attribute). The
  chosen record's `option_value` (its primary key by default) is cast by
  the input's own type. A record choice on a list input is refused at
  compile time: it chooses one record.
- The source's `values` give a starting value as the record's id (or the
  record). One the actor cannot read starts as no value (`missing` when it
  was filled), and its label never reaches the client.
- Without `option_search`, the first `option_limit` options are offered and
  the element narrows them by label. With it, typing sends `option_search`
  (context `document`, `field`: the choice's key, `search`) and the server
  writes the options to `/document/<name>/choices/<key>`. Declare
  `option_search` rather than raising `option_limit`.
- A picked value is drafted as `{text: label, value, state: "typed"}`.
  `document_check` and `document_submit` read every chosen value again as
  the actor: one the actor cannot read, or text with no picked value, is
  refused at the value. Never trust a value because it was offered.

## The source

- Return `{:ok, %{blocks: blocks, values: values, filled: filled, inputs:
  inputs}}`, as the actor; `{:error, reason}` draws "This document is
  unavailable." and refuses a submit.
- Blocks are `%{kind: :title | :heading | :paragraph, text: "... {field} ..."}`
  (or `runs: ["text", %{field: :name}]`), `%{kind: :rows, field: :lines}`
  and `%{kind: :page_break}`. A `{placeholder}` naming no declared field
  stays text; a run naming one raises: it is a bug in the source.
- `filled` lists the values the system was to fill in, for a person to
  review: a list, or a map of field to where it came from ("From the quote
  request"), shown beside the value. One with a value starts `filled`; one
  you could not find (left out of `values`) starts `missing`, waiting to be
  typed or confirmed blank. A value with no entry starts typed, or empty.
  Never guess a value to avoid `missing`.
- `currency` is what an amount typed without one takes; `addable: false`
  turns adding rows off for this render.

## On the client

- The drafts are `/ui/document/<name>` (`values` and `rows`, each value
  `{text, state}`, and a record choice's also `value`); states are
  `filled`, `missing`, `reviewed`, `typed` and `empty`; the first two wait
  for a person.
  A refresh of the whole data model keeps them; a surface created again
  starts from the source.
- The browser never parses or totals: a kept value sends
  `document_check` (quiet), and the server writes each value's message and
  the rows' totals to `/ui/document_check/<name>`. `document_submit` parses
  every text again and runs the action; the action's errors land on their
  values (a row's at its row).
- A success writes `/ui/feedback` with the `success_message` and, as its
  `result`, the created record's `id` (or a generic action's map result).
  Navigating to it is the host's.

## Values still waiting for review

- To refuse a submit while values wait, add a list argument to the action
  (`argument :pending, {:array, :string}`) and name it in
  `pending_argument`. Every submit fills it with the values the drafts
  still hold as `filled` or `missing`: a field by name (`"starts_on"`), a
  rows cell as `"<rows>.<position>.<column>"` (`"lines.1.price"`, the row
  by its position among the rows submitted). `[]` when nothing waits.
- Refuse in the action, each key at its value, so the message lands there:
  `field: :starts_on`, or `field: :price, path: [:lines, 1]`. Match the
  keys against the action's inputs; never `String.to_atom/1` them.
- `submit_while_pending false` disables the submit while any value waits
  (admin catalog 3.25). It needs `pending_argument`: the button is not the
  rule, the action is. Leave it out on a page whose submit may go ahead
  with values waiting (a Next).
- The list is the client's word on the person's progress. Use it to stop
  a submit, not as proof that anyone reviewed anything.

## Drawing it in a design system

- Swap `editableDocument` (ADR 0001, section 6): subclass the stock
  element, draw from `documentView(props, this.editing())` and call its
  `startEdit`, `keepEdit`, `cancelEdit`, `confirm`, `removeRow`, `addRow`
  and `submit`, and for a record choice `search` and `pick`. Or override
  only its seams: `renderHole`, `renderChoice` (a record choice being
  edited), `renderRows`, `renderBlock` and `renderBar`. `choiceOptions`,
  `keepChoice` and `searchSpec` are the record choice's pure helpers. A
  swapped bar disables its submit on the view's `submitDisabled` (3.25).
- Put `data-a2ui-hole` (the value's `key`) on each drawn value and
  `data-a2ui-hole-value` on its focusable control: confirming moves focus
  through them.

## Avoid

- ❌ Parsing, formatting or totalling a value in the browser.
- ❌ Sending a value the document does not show as a field, or reading the
  review states on the server other than through `pending_argument`:
  they are the person's progress.
- ❌ `submit_while_pending false` without the action refusing a non-empty
  `pending_argument`.
- ❌ Saving drafts anywhere but the surface's data model.
- ❌ A free-text field for a value that is a record, or the record's id
  typed by hand: declare a `record_choice`.
- ❌ Filtering a record choice's options in the source or the browser for
  who may see them: that is the read action's and the policies' job.
