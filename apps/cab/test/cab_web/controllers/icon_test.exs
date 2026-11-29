defmodule CabWeb.IconTest do
  @moduledoc "cab's tab icon: the script c at /icon.svg, its fallbacks, linked from every page."
  use CabWeb.ConnCase, async: true

  test "GET /icon.svg is the script c, cached, without a cookie", %{conn: conn} do
    conn = get(conn, "/icon.svg")
    assert response(conn, 200) == Ui.Monogram.svg("c")
    assert response_content_type(conn, :svg) =~ "image/svg+xml"
    assert get_resp_header(conn, "cache-control") == ["public, max-age=86400"]
    assert get_resp_header(conn, "set-cookie") == []
  end

  test "GET /icon-live.svg is the c with the live dot", %{conn: conn} do
    conn = get(conn, "/icon-live.svg")
    assert response(conn, 200) == Ui.Monogram.svg("c", dot: true)
    assert response_content_type(conn, :svg) =~ "image/svg+xml"
  end

  test "the ico and the home-screen png are served", %{conn: conn} do
    assert <<0, 0, 1, 0, _::binary>> = conn |> get("/favicon.ico") |> response(200)
    assert <<137, "PNG", _::binary>> = conn |> get("/apple-touch-icon.png") |> response(200)
  end

  test "pages link the icons", %{conn: conn} do
    html = conn |> get("/") |> html_response(200)
    assert html =~ ~s(<link rel="icon" type="image/svg+xml" href="/icon.svg">)
    assert html =~ ~s(<link rel="icon" href="/favicon.ico" sizes="32x32">)
    assert html =~ ~s(<link rel="apple-touch-icon" href="/apple-touch-icon.png">)
  end
end
