defmodule TldrWeb.SummaryLiveTest do
  use TldrWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  setup do
    Req.Test.stub(Tldr.Page, fn conn ->
      case conn.request_path do
        "/blocked" ->
          Plug.Conn.send_resp(conn, 403, "no")

        path ->
          conn
          |> Plug.Conn.put_resp_content_type("text/html")
          |> Plug.Conn.send_resp(200, "<title>Page #{path}</title><p>Text of #{path}</p>")
      end
    end)

    # The model answers with the page title it was given, so each summary
    # can be told apart.
    Req.Test.stub(Tldr.OpenRouter, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      [_system, %{"content" => [_instruction, %{"text" => data} | _]}] =
        Jason.decode!(body)["messages"]

      title = Jason.decode!(data)["title"]
      answer = %{"tldr" => "Summary of #{title}.", "points" => ["A point.", "Another point."]}

      Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => Jason.encode!(answer)}}]})
    end)

    :ok
  end

  test "one address gets one summary in the single layout", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/")
    assert html =~ ~s(data-layout="single")
    assert html =~ ~s(href="https://v01.io")

    view |> form("#summarize", %{addresses: "https://example.com/one"}) |> render_submit()
    html = render_async(view)

    assert html =~ ~s(data-layout="single")
    assert html =~ "Page /one"
    assert html =~ "Summary of Page /one."
    assert html =~ "Another point."
  end

  test "the side panel hides the form and opens navigation outside the panel", %{conn: conn} do
    conn = put_req_header(conn, "sec-fetch-dest", "iframe")
    {:ok, view, html} = live(conn, "/https://example.com/one")

    refute html =~ ~s(id="summarize")
    refute has_element?(view, "#summarize")

    assert has_element?(
             view,
             ~s(a#panel-home[href="https://tldr.tf"][target="_blank"]),
             "tldr.tf"
           )

    assert has_element?(view, ~s(footer a[href="https://tldr.tf/shortcut"][target="_blank"]))
    assert has_element?(view, ~s(footer a[href="https://tldr.tf/privacy"][target="_blank"]))
    refute has_element?(view, "footer a:not([target='_blank'])")
    assert render_async(view) =~ "Summary of Page /one."
    assert view |> element("button", "DE") |> render_click() =~ "Zusammenfassung kopieren"
    refute has_element?(view, "#summarize")
  end

  test "the empty side panel has no paste hint", %{conn: conn} do
    {:ok, view, html} = conn |> put_req_header("sec-fetch-dest", "iframe") |> live("/")
    refute has_element?(view, "#summarize")
    refute html =~ TldrWeb.Words.t("en", :hint)
    assert has_element?(view, "#panel-home")
  end

  test "a second summary turns the page into a list, newest first", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    view |> form("#summarize", %{addresses: "https://example.com/one"}) |> render_submit()
    render_async(view)
    view |> form("#summarize", %{addresses: "https://example.com/two"}) |> render_submit()
    html = render_async(view)

    assert html =~ ~s(data-layout="list")
    {two, _} = :binary.match(html, "Summary of Page /two.")
    {one, _} = :binary.match(html, "Summary of Page /one.")
    assert two < one
  end

  test "several pasted addresses run at once", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> form("#summarize", %{addresses: "https://example.com/one https://example.com/two"})
    |> render_submit()

    html = render_async(view)
    assert html =~ ~s(data-layout="list")
    assert html =~ "Summary of Page /one."
    assert html =~ "Summary of Page /two."
  end

  test "the addresses go into the address bar, so the page can be shared", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> form("#summarize", %{addresses: "https://example.com/one?x=1&y=2#part"})
    |> render_submit()

    assert_patch(view, "/https://example.com/one?x=1&y=2")

    view |> form("#summarize", %{addresses: "example.com/two"}) |> render_submit()
    assert_patch(view, "/https://example.com/twohttps://example.com/one?x=1&y=2")
    # Jobs are shared by address, so none may outlive its test.
    render_async(view)
  end

  test "a shared address summarizes its addresses again, in the same order", %{conn: conn} do
    {:ok, view, html} = live(conn, "/https://example.com/twohttps://example.com/one?x=1&y=2")
    assert html =~ "https://example.com/two"
    assert html =~ "https://example.com/one?x=1&amp;y=2"

    html = render_async(view)
    {two, _} = :binary.match(html, "Summary of Page /two.")
    {one, _} = :binary.match(html, "Summary of Page /one.")
    assert two < one
  end

  test "a shared address survives a proxy that merges its double slashes", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/https:/example.com/one")
    assert render_async(view) =~ "Summary of Page /one."
  end

  test "a path that is not an address is not found", %{conn: conn} do
    assert_error_sent 404, fn -> get(conn, "/nothing-here") end
  end

  test "a video shows its preview image through tldr, a page none", %{conn: conn} do
    Req.Test.stub(Tldr.YouTube, &Req.Test.json(&1, %{"title" => "A talk"}))
    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> form("#summarize", %{addresses: "youtu.be/jNQXAC9IVRw?si=x https://example.com/one"})
    |> render_submit()

    assert_patch(view, "/https://www.youtube.com/watch?v=jNQXAC9IVRwhttps://example.com/one")

    # The image is there while the video is still being watched.
    assert has_element?(view, ~s(img[src="/thumbnail/jNQXAC9IVRw"]))
    render_async(view)
    assert has_element?(view, ~s(img[src="/thumbnail/jNQXAC9IVRw"]))
    assert [_one] = view |> render() |> Floki.parse_document!() |> Floki.find("img")
  end

  test "a failure is a plain sentence", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> form("#summarize", %{addresses: "https://example.com/blocked kein-link"})
    |> render_submit()

    html = render_async(view)
    assert html =~ "The page blocks automated requests."
    assert html =~ "That is not a valid address."

    # A blocked page can still be opened; an address that is not valid cannot.
    assert has_element?(view, ~s(#summaries a[href="https://example.com/blocked"]), "Open link")
    assert view |> element("#summaries") |> render() |> String.split("Open link") |> length() == 2
  end

  test "the browser's language is the default, and the reader can switch", %{conn: conn} do
    conn = put_req_header(conn, "accept-language", "de-DE,de;q=0.9,en;q=0.8")
    {:ok, view, html} = live(conn, ~p"/")
    assert html =~ "Link einfügen"

    html = view |> element("button", "EN") |> render_click()
    assert html =~ "Paste a link"

    view |> form("#summarize", %{addresses: "kein-link"}) |> render_submit()
    assert render_async(view) =~ "That is not a valid address."
  end

  test "the input asks for another link as soon as one summary is there", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/")
    assert html =~ ~s(placeholder="Paste a link")

    view |> form("#summarize", %{addresses: "https://example.com/one"}) |> render_submit()
    assert render_async(view) =~ ~s(placeholder="Another link")
  end

  test "the language cookie beats the browser", %{conn: conn} do
    conn =
      conn
      |> put_req_header("accept-language", "en-US")
      |> put_req_cookie("tldr_language", "de")

    {:ok, _view, html} = live(conn, ~p"/")
    assert html =~ "Link einfügen"
  end

  test "an invalid model answer shows an error in both languages", %{conn: conn} do
    Req.Test.stub(Tldr.OpenRouter, fn conn ->
      answer = %{"tldr" => "Text", "points" => [%{"unexpected" => "object"}]}
      Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => Jason.encode!(answer)}}]})
    end)

    for language <- ["de", "en"] do
      {:ok, view, _html} = conn |> put_req_header("accept-language", language) |> live(~p"/")
      view |> form("#summarize", %{addresses: "https://example.com"}) |> render_submit()
      render_async(view)

      assert has_element?(view, "#summaries", TldrWeb.Words.t(language, :invalid_answer))
      refute has_element?(view, "#summaries ul")
    end
  end

  test "a slow video stays in the waiting state until its summary arrives", %{conn: conn} do
    test = self()

    Req.Test.stub(
      Tldr.YouTube,
      &Req.Test.json(&1, %{"title" => "A video", "author_name" => "A channel"})
    )

    Req.Test.stub(Tldr.OpenRouter, fn conn ->
      send(test, {:video_waiting, self()})

      receive do
        :finish_video ->
          answer = %{"tldr" => "The video summary.", "points" => []}

          Req.Test.json(conn, %{
            "choices" => [%{"message" => %{"content" => Jason.encode!(answer)}}]
          })
      end
    end)

    {:ok, view, _html} = live(conn, ~p"/")
    view |> form("#summarize", %{addresses: "https://youtu.be/jNQXAC9IVRw"}) |> render_submit()
    assert_receive {:video_waiting, task}, 1_000
    assert has_element?(view, "#summaries", "Watching the video")
    assert has_element?(view, "#summaries .tldr-pulse")

    send(task, :finish_video)
    render_async(view)
    assert has_element?(view, "#summaries", "The video summary.")
    refute has_element?(view, "#summaries .tldr-pulse")
  end

  test "a summary from the last day comes from the cache, with its time", %{conn: conn} do
    Tldr.Cache.put(
      %Tldr.Summary{
        url: "https://example.com/one",
        kind: :web,
        title: "Cached page",
        tldr: "The cached summary.",
        points: ["A cached point."]
      },
      "en"
    )

    conn = put_connect_params(conn, %{"offset" => 60})
    {:ok, view, _html} = live(conn, "/https://example.com/onehttps://example.com/two")

    html = render_async(view)
    assert html =~ "The cached summary."
    assert html =~ "Summary of Page /two."
    assert has_element?(view, "#summaries", "saved today")
  end

  test "the next reader of an address gets the cached summary without a new request",
       %{conn: conn} do
    {:ok, first, _html} = live(conn, "/https://example.com/one")
    assert render_async(first) =~ "Summary of Page /one."
    refute has_element?(first, "#summaries", "saved today")

    Req.Test.stub(Tldr.OpenRouter, fn _conn -> flunk("the model was asked again") end)

    {:ok, next, _html} = live(build_conn(), "/https://example.com/one")
    assert render_async(next) =~ "Summary of Page /one."
    assert has_element?(next, "#summaries", "saved today")
  end

  test "a summary copies with its tldr.tf link and links to tldr.tf and its source",
       %{conn: conn} do
    {:ok, view, _html} = live(conn, "/https://example.com/one")
    render_async(view)

    share = TldrWeb.Endpoint.url() <> "/https://example.com/one"
    assert has_element?(view, ~s(#summaries a[href="#{share}"][target="_blank"]), "tldr.tf link")

    assert has_element?(
             view,
             ~s(#summaries a[href="https://example.com/one"][target="_blank"]),
             "example.com link"
           )

    [copy] =
      view
      |> element("#summaries button", "Copy summary")
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.attribute("data-copy")

    assert copy ==
             "Page /one\n\nSummary of Page /one.\n\n- A point.\n- Another point.\n\n#{share}"
  end

  test "after a language switch a summary offers itself in the new language", %{conn: conn} do
    test = self()

    Req.Test.stub(Tldr.OpenRouter, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      language = if body =~ "German", do: "de", else: "en"
      send(test, {:model, language})
      answer = Jason.encode!(%{"tldr" => "Summary in #{language}.", "points" => []})
      Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => answer}}]})
    end)

    {:ok, view, _html} = live(conn, "/https://example.com/one")
    assert render_async(view) =~ "Summary in en."
    refute has_element?(view, "#summaries button", "Summarize in")

    render_click(view, "language", %{"language" => "de"})
    view |> element("#summaries button", "Auf Deutsch zusammenfassen") |> render_click()
    html = render_async(view)

    assert html =~ "Summary in de."
    refute html =~ "Summary in en."
    assert_received {:model, "de"}
    refute has_element?(view, "#summaries button", "Auf Deutsch zusammenfassen")
  end

  test "the saved date says today, drops the current year and keeps older years" do
    today = ~D[2026-11-08]
    stamp = &TldrWeb.SummaryLive.stamp(&1, today, &2)

    assert stamp.(~N[2026-11-08 09:05:00], "en") == "today, 09:05"
    assert stamp.(~N[2026-11-08 09:05:00], "de") == "heute, 09:05"
    assert stamp.(~N[2026-11-07 14:32:00], "en") == "Nov 7, 14:32"
    assert stamp.(~N[2026-11-07 14:32:00], "de") == "7.11., 14:32"
    assert stamp.(~N[2025-12-31 23:59:00], "en") == "Dec 31, 2025, 23:59"
    assert stamp.(~N[2025-12-31 23:59:00], "de") == "31.12.2025, 23:59"
  end

  test "a page that comes back gets the summary that kept running", %{conn: conn} do
    test = self()

    Req.Test.stub(Tldr.OpenRouter, fn conn ->
      send(test, {:model, self()})

      receive do
        :finish ->
          answer = Jason.encode!(%{"tldr" => "Done while away.", "points" => []})
          Req.Test.json(conn, %{"choices" => [%{"message" => %{"content" => answer}}]})
      end
    end)

    {:ok, gone, _html} = live(conn, "/https://example.com/one")
    assert_receive {:model, model}, 1000

    # The test is linked to the view's client proxy, which dies with the
    # view. Trapping exits keeps the test alive when the page goes away.
    Process.flag(:trap_exit, true)
    Process.exit(gone.pid, :kill)

    {:ok, back, _html} = live(conn, "/https://example.com/one")
    send(model, :finish)
    assert render_async(back) =~ "Done while away."
    refute_received {:model, _}
  end

  test "a shared link shows the wordmark and the words in the reader's language", %{conn: conn} do
    html = conn |> put_req_header("accept-language", "de") |> get(~p"/") |> html_response(200)
    assert meta(html, "og:image") =~ ~r{\Ahttp://[^/]+/images/og.png\z}
    assert meta(html, "twitter:card") == "summary_large_image"
    assert meta(html, "og:title") == "tldr.tf, eine Zusammenfassung für jeden Link"
    assert meta(html, "og:description") =~ "Webseite oder YouTube"
  end

  test "a shared link to a cached video shows its summary and preview image", %{conn: conn} do
    Tldr.Cache.put(
      %Tldr.Summary{
        url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        kind: :youtube,
        title: "The video",
        tldr: "The video says one thing.",
        points: []
      },
      "de"
    )

    # A crawler names no language; a summary in another one still counts.
    html = conn |> get("/https://youtu.be/dQw4w9WgXcQ") |> html_response(200)
    assert meta(html, "og:title") == "The video"
    assert meta(html, "og:description") == "The video says one thing."
    assert meta(html, "og:image") =~ ~r{\Ahttp://[^/]+/thumbnail/dQw4w9WgXcQ\z}
    assert meta(html, "og:image:width") == "480"
  end

  test "a shared link to a cached page shows its summary and the wordmark", %{conn: conn} do
    Tldr.Cache.put(
      %Tldr.Summary{url: "https://example.com/one", kind: :web, tldr: "The page.", points: []},
      "en"
    )

    html = conn |> get("/https://example.com/one") |> html_response(200)
    assert meta(html, "og:title") == "example.com"
    assert meta(html, "og:description") == "The page."
    assert meta(html, "og:image") =~ ~r{/images/og.png\z}

    # Several addresses keep the preview of tldr.
    html =
      build_conn()
      |> get("/https://example.com/onehttps://example.com/two")
      |> html_response(200)

    assert meta(html, "og:title") == "tldr.tf, a summary for any link"
  end

  defp meta(html, property) do
    html
    |> Floki.parse_document!()
    |> Floki.attribute(~s(meta[property="#{property}"], meta[name="#{property}"]), "content")
    |> Enum.join()
  end
end
