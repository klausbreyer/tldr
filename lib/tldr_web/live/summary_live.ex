defmodule TldrWeb.SummaryLive do
  @moduledoc """
  The one page: an input for addresses and their summaries.

  One summary gets the calm single layout. From the second one on the page
  becomes a list, newest first. Every address runs in its own async task,
  so several run at once. The list lives in this process only, but its
  addresses go into the address bar (`/<address><address>`). Opening that
  address, or reloading it, summarizes them again (`docs/decisions/011`).

  The summaries run as `Tldr.Job`s, so they go on when the page is gone.
  A summary from the last day comes from `Tldr.Cache`, with the time it was
  saved (`docs/decisions/013`). After a switch of the language, a summary
  in the other language offers to summarize itself again. The connect
  param `offset`, the browser's time zone in minutes east of UTC, sets the
  clock of that time.

  The first answer to a link to one address carries its summary of the
  last day in the preview for chats and social posts. It only reads the
  cache, so a link preview never starts a summary.
  """

  use TldrWeb, :live_view

  alias Tldr.{Cache, Job, Language, Source}
  alias TldrWeb.Words

  # Switches the words and the language of the next summaries. The ones
  # already there stay as they are; summarizing them again would cost money.
  on_mount TldrWeb.LanguageHook

  @impl true
  def mount(_params, session, socket) do
    params = get_connect_params(socket) || %{}

    {:ok,
     assign(socket,
       page_title: "tldr.tf",
       items: [],
       preview: nil,
       submits: 0,
       embedded: session["embedded"] == true,
       offset: if(params["offset"] in -900..900, do: params["offset"], else: 0)
     )}
  end

  defmodule NotFound do
    defexception message: "not an address", plug_status: 404
  end

  # A shared address bar fills an empty page. Later patches come from
  # `summarize` itself and change nothing here.
  @impl true
  def handle_params(_params, uri, %{assigns: %{items: []}} = socket) do
    case paste(uri) do
      nil -> {:noreply, socket}
      paste -> {:noreply, socket |> summarize(paste) |> preview()}
    end
  end

  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_event("summarize", %{"addresses" => paste}, socket) do
    socket = summarize(socket, paste)

    # A new input id renders a fresh, empty, focused input after every submit.
    {:noreply,
     socket
     |> assign(submits: socket.assigns.submits + 1)
     |> push_patch(to: share_path(socket.assigns.items), replace: true)}
  end

  # Summarizes an item again in the language the reader switched to. The
  # cache answers when someone did that already.
  def handle_event("translate", %{"id" => id}, socket) do
    language = socket.assigns.language

    case Enum.find(socket.assigns.items, &(to_string(&1.id) == id)) do
      %{status: :done, language: other} = item when other != language ->
        item = %{item | status: :running, saved: nil, language: language}
        socket = run(socket, item)
        {:noreply, assign(socket, items: replace(socket.assigns.items, item))}

      _gone ->
        {:noreply, socket}
    end
  end

  @impl true
  def handle_async({:summary, id}, result, socket) do
    outcome =
      case result do
        {:ok, {:ok, summary, saved}} -> %{status: :done, summary: summary, saved: saved}
        {:ok, {:error, reason}} -> %{status: :error, error: reason}
        {:exit, _reason} -> %{status: :error, error: :crashed}
      end

    item = socket.assigns.items |> Enum.find(&(&1.id == id)) |> Map.merge(outcome)

    {:noreply, assign(socket, items: replace(socket.assigns.items, item))}
  end

  defp replace(items, %{id: id} = item),
    do: Enum.map(items, &if(&1.id == id, do: item, else: &1))

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        single: length(assigns.items) <= 1,
        empty: assigns.items == [] and not assigns.embedded
      )

    ~H"""
    <Layouts.app flash={@flash}>
      <Layouts.page
        data-layout={if @single, do: "single", else: "list"}
        class="pt-6 sm:pt-8"
      >
        <Layouts.header language={@language} home={if @embedded, do: :site, else: :none} />

        <h1
          :if={@empty}
          class="mt-14 mb-8 text-[40px] leading-[1.1] font-bold tracking-tight text-balance sm:mt-[10vh] sm:text-[48px]"
        >
          <span
            :for={sentence <- Words.sentences(Words.t(@language, :headline))}
            class="block sm:inline"
          >
            {sentence}
          </span>
        </h1>

        <.form :if={!@embedded} for={%{}} id="summarize" phx-submit="summarize">
          <div class="relative flex">
            <input
              type="text"
              id={"addresses-#{@submits}"}
              name="addresses"
              aria-label={Words.t(@language, :placeholder)}
              placeholder={
                Words.t(@language, if(@items == [], do: :placeholder, else: :placeholder_more))
              }
              autocomplete="off"
              spellcheck="false"
              data-1p-ignore
              data-lpignore="true"
              phx-mounted={JS.focus()}
              class="h-12 w-full min-w-0 flex-1 border border-line bg-bg pr-14 pl-4 text-base leading-none text-text placeholder:text-text/50 outline-none focus:border-brand"
            />
            <%!-- The button is an arrow inside the field; its label is for screen readers. --%>
            <button
              type="submit"
              class="absolute top-1.5 right-1.5 grid size-9 cursor-pointer place-items-center bg-brand text-white before:absolute before:-inset-1.5 hover:bg-rose-700"
            >
              <.icon name="hero-arrow-right-mini" class="size-5" />
              <span class="sr-only">{Words.t(@language, :submit)}</span>
            </button>
          </div>
          <p :if={@items == []} class="mt-3 text-sm">
            <span
              :for={sentence <- Words.sentences(Words.t(@language, :hint))}
              class="block sm:inline"
            >
              {sentence}
            </span>
          </p>
        </.form>

        <div id="summaries" class={if(@embedded, do: "", else: "mt-6 sm:mt-10")}>
          <.item
            :for={item <- @items}
            item={item}
            single={@single}
            language={@language}
            offset={@offset}
          />
        </div>

        <:footer>
          <Layouts.footer language={@language} embedded={@embedded} />
        </:footer>
      </Layouts.page>
    </Layouts.app>
    """
  end

  attr :item, :map, required: true
  attr :single, :boolean, required: true
  attr :language, :string, required: true
  attr :offset, :integer, required: true

  defp item(assigns) do
    ~H"""
    <article
      id={"item-#{@item.id}"}
      class={
        if(@single, do: "", else: "border-t border-line py-6 first:border-t-0 first:pt-0 sm:py-8")
      }
    >
      <div class="flex items-start gap-4 sm:gap-5">
        <div class="min-w-0 flex-1">
          <div
            title={@item.address}
            class={[
              "truncate text-sm leading-5",
              (@item.status == :done and !@item.saved) && "mb-2"
            ]}
          >
            {meta(@item)}
          </div>
          <div :if={@item.status == :done and @item.saved} class="mt-1 mb-3 text-[13px] leading-5">
            {saved(@item, @language, @offset)}
          </div>
          <h2
            :if={@item.status == :done}
            class="text-lg leading-6 font-semibold break-words sm:text-xl sm:leading-[26px]"
          >
            {title(@item)}
          </h2>
        </div>
        <img
          :if={@item.video}
          src={~p"/thumbnail/#{@item.video}"}
          alt=""
          class="aspect-video w-[85px] shrink-0 bg-line object-cover sm:w-[89px]"
        />
      </div>

      <%!-- Waiting and failure lines run under the whole head, preview included. --%>
      <div :if={@item.status == :running} role="status" class="mt-3">
        <p class="flex items-start gap-1.5 text-base leading-normal">
          <span
            class="flex h-6 w-3.5 shrink-0 items-center justify-center"
            aria-hidden="true"
          >
            <span class="tldr-pulse size-2 translate-y-[0.5px] rounded-full bg-brand"></span>
          </span>
          {Words.t(@language, waiting_word(@item.kind))}
        </p>
        <p :if={@item.kind == :youtube} class="mt-1 pl-5 text-[13px]">
          {Words.t(@language, :waiting_video_hint)}
        </p>
      </div>
      <p
        :if={@item.status == :error}
        class="mt-3 flex items-start gap-1.5 text-base leading-normal"
      >
        <span
          class="flex h-6 w-3.5 shrink-0 items-center justify-center"
          aria-hidden="true"
        >
          <.icon
            name="hero-exclamation-circle-mini"
            class="size-3.5! translate-y-[0.5px] text-brand"
          />
        </span>
        {message(@item.error, @language)}
      </p>
      <div :if={@item.status == :error && @item.url} class="mt-3">
        <.open_link
          href={@item.url}
          class="text-[15px] font-medium"
          label={Words.t(@language, :open)}
        />
      </div>

      <div :if={@item.status == :done} class="mt-4">
        <div :if={@item.language != @language} class="mb-4">
          <button
            type="button"
            class="group -my-3 inline-flex cursor-pointer items-center gap-1.5 py-3 text-[15px] font-medium"
            phx-click="translate"
            phx-value-id={@item.id}
          >
            <span class="underline decoration-line-strong underline-offset-4 group-hover:decoration-text">
              {Words.t(@language, :summarize_in)}
            </span>
            <.icon name="hero-language" class="size-4" />
          </button>
        </div>
        <p class={[
          "mb-5 max-w-[34rem] text-pretty sm:mb-6",
          if(@single,
            do: "text-xl leading-[1.35] sm:text-2xl",
            else: "text-xl leading-[1.35] sm:text-[22px]"
          )
        ]}>
          {keep_compounds(@item.summary.tldr)}
        </p>
        <ul
          :if={@item.summary.points != []}
          class="max-w-[34rem] space-y-2.5 text-base leading-normal text-pretty sm:space-y-3"
        >
          <li
            :for={point <- @item.summary.points}
            class="relative pl-5 before:absolute before:left-0 before:w-3.5 before:text-center before:content-['–']"
          >
            {keep_compounds(point)}
          </li>
        </ul>
        <div class="mt-5 text-[15px] font-medium whitespace-nowrap sm:mt-6">
          <button
            type="button"
            class="group -my-3 inline-flex cursor-pointer items-center gap-1.5 py-3"
            data-copy={copy_text(@item)}
            data-copied={Words.t(@language, :copied)}
            phx-click={JS.dispatch("tldr:copy")}
          >
            <span
              data-copy-label
              class="underline decoration-line-strong underline-offset-4 group-hover:decoration-text"
            >
              {Words.t(@language, :copy)}
            </span>
            <.icon name="hero-square-2-stack" class="size-4" />
          </button>
        </div>
        <%!-- Where the summary can be shared, and where it comes from. --%>
        <div class="mt-3 flex flex-wrap gap-x-6 gap-y-2 text-[15px] font-medium whitespace-nowrap sm:gap-x-5">
          <.open_link href={share_url(@item.url)} label={Words.t(@language, :tldr_link)} />
          <.open_link
            href={@item.summary.url}
            label={Words.t(@language, :source_link, name: source_name(@item))}
          />
        </div>
      </div>
    </article>
    """
  end

  attr :href, :string, required: true
  attr :label, :string, required: true
  attr :class, :string, default: nil

  # A link that opens in a new tab, its arrow outside the underline like the
  # glyph of Copy.
  defp open_link(assigns) do
    ~H"""
    <a
      href={@href}
      target="_blank"
      rel="noopener"
      class={["group -my-3 inline-flex items-center gap-1.5 py-3", @class]}
    >
      <span class="underline decoration-line-strong underline-offset-4 group-hover:decoration-text">
        {@label}
      </span>
      <.icon name="hero-arrow-up-right" class="size-3.5" />
    </a>
    """
  end

  # Puts one item per address in the paste on top, each with its job.
  defp summarize(socket, paste) do
    language = socket.assigns.language
    new_items = paste |> Source.addresses() |> Enum.map(&new_item(&1, language))
    socket = Enum.reduce(new_items, socket, &run(&2, &1))
    assign(socket, items: new_items ++ socket.assigns.items)
  end

  # Waits for the item's summary, from the cache or from its job. The
  # address without its fragment, so every form of a page shares one.
  defp run(socket, item) do
    opts = [language: item.language]
    address = item.url || item.address
    start_async(socket, {:summary, item.id}, fn -> Job.summarize(address, opts) end)
  end

  # The cached summary of the one address on the page, for the link preview
  # (`TldrWeb.Layouts.share_preview/1`). Only the first, static answer has
  # a head. A crawler names no language, so a summary in another language
  # counts too.
  defp preview(socket) do
    with false <- connected?(socket),
         [%{url: url} = item] when is_binary(url) <- socket.assigns.items,
         {:ok, summary, _saved} <-
           [socket.assigns.language | Language.all()]
           |> Enum.uniq()
           |> Enum.find_value(:miss, &found(Cache.fetch(url, &1))) do
      assign(socket,
        preview: %{title: title(%{summary: summary}), tldr: summary.tldr, video: item.video}
      )
    else
      _ -> socket
    end
  end

  defp found(:miss), do: nil
  defp found(hit), do: hit

  # Everything after the host is the paste, its query string included, so
  # the query of an address stays its own. Some proxies merge `//` into `/`.
  # The bare page has no paste; any other path is not found.
  defp paste(uri) do
    case URI.parse(uri) do
      %URI{path: path} when path in [nil, "/"] ->
        nil

      %URI{path: "/" <> path, query: query} ->
        paste = if query, do: path <> "?" <> query, else: path
        paste = String.replace(paste, ~r{(https?:)/(?!/)}, "\\1//")
        if paste =~ ~r{\Ahttps?://}, do: paste, else: raise(NotFound)
    end
  end

  # The page's addresses in the order shown, back to back after the host.
  # `Tldr.Source.addresses/1` splits them again at each `https://`, so each
  # one goes in its full form. An address that is not valid is left out.
  defp share_path(items), do: "/" <> Enum.map_join(items, &(&1.url || ""))

  # `url` is the full form of the address without its fragment, which would
  # hide the rest of the address bar from the server. It is nil when the
  # address is not valid. The cache keeps summaries under it, and a failed
  # item's "Open link" leads there. `language` is the language of its summary.
  defp new_item(address, language) do
    {kind, url} =
      case Source.parse(address) do
        {:ok, {kind, url}} -> {kind, url |> String.split("#") |> hd()}
        {:error, _} -> {:web, nil}
      end

    %{
      id: System.unique_integer([:positive]),
      address: address,
      url: url,
      kind: kind,
      video: Source.video_id(address),
      language: language,
      status: :running,
      saved: nil
    }
  end

  defp title(%{summary: %{title: title}}) when is_binary(title), do: title
  defp title(%{summary: summary}), do: host(summary.url)

  # The line above the title: where it comes from, place first. A page names
  # its host, a video YouTube and its channel. Before the summary arrives, and
  # when it fails, the line holds the bare address and there is no title.
  defp meta(%{status: :done} = item), do: source(item)
  defp meta(%{video: id}) when is_binary(id), do: "youtu.be/" <> id
  defp meta(item), do: bare(item.address)

  defp source(%{kind: :youtube, summary: %{channel: channel}}) when is_binary(channel),
    do: "YouTube · " <> channel

  defp source(%{kind: :youtube}), do: "YouTube"
  defp source(%{summary: summary}), do: host(summary.url)

  # A cached summary says when it was saved, on its own line under the
  # source, so a long source never cuts it off. `offset` is the reader's
  # time zone.
  defp saved(%{saved: saved}, language, offset) do
    shift = &(&1 |> DateTime.add(offset, :minute) |> DateTime.to_naive())
    date = shift.(saved)
    today = DateTime.utc_now() |> shift.() |> NaiveDateTime.to_date()
    Words.t(language, :saved, date: stamp(date, today, language))
  end

  @doc false
  # The saved date as short as it can be: today, this year, or in full.
  def stamp(date, today, language) do
    day = NaiveDateTime.to_date(date)

    format =
      cond do
        day == today -> Words.t(language, :today) <> ", %H:%M"
        day.year == today.year and language == "de" -> "%-d.%-m., %H:%M"
        day.year == today.year -> "%b %-d, %H:%M"
        language == "de" -> "%-d.%-m.%Y, %H:%M"
        true -> "%b %-d, %Y, %H:%M"
      end

    Calendar.strftime(date, format)
  end

  # An address as a person reads it: no scheme, no "www.".
  defp bare(address), do: String.replace(address, ~r{\A\s*(https?://)?(www\.)?}i, "")

  # A hyphen inside a word ("co-founder") does not break the lead line.
  defp keep_compounds(text), do: String.replace(text, ~r/(?<=\w)-(?=\w)/u, "\u2011")

  defp host(address) do
    case URI.parse(address) do
      %URI{host: host} when is_binary(host) and host != "" ->
        String.replace_prefix(host, "www.", "")

      _ ->
        nil
    end
  end

  defp waiting_word(:youtube), do: :waiting_video
  defp waiting_word(:web), do: :waiting_page

  # The address of a summary on tldr.tf (`docs/decisions/011`).
  defp share_url(address), do: url(~p"/") <> address

  defp source_name(%{kind: :youtube}), do: "YouTube"
  defp source_name(%{summary: summary}), do: host(summary.url)

  # What "Copy summary" copies: the summary and its tldr.tf address.
  defp copy_text(%{summary: summary, url: url}) do
    points = Enum.map_join(summary.points, "\n", &"- #{&1}")

    Enum.join(
      Enum.reject([summary.title, summary.tldr, points, share_url(url)], &(&1 in [nil, ""])),
      "\n\n"
    )
  end

  @doc false
  # Every reason `Tldr.Summarizer.summarize/2` can return, as a sentence.
  def message(reason, language), do: Words.t(language, word(reason), bindings(reason))

  defp word(:invalid_url), do: :invalid_url
  defp word({:http_status, status}) when status in [401, 403], do: :blocked
  defp word({:http_status, 404}), do: :not_found
  defp word({:http_status, 429}), do: :too_many
  defp word({:http_status, _status}), do: :http_status
  defp word(:not_html), do: :not_html
  defp word(:empty_page), do: :empty_page
  defp word({:unreachable, _}), do: :unreachable
  defp word({:openrouter, _}), do: :openrouter
  defp word(:invalid_answer), do: :invalid_answer
  defp word(_), do: :failed

  defp bindings({:http_status, status}), do: [status: status]
  defp bindings({:openrouter, detail}), do: [detail: detail]
  defp bindings(_), do: []
end
