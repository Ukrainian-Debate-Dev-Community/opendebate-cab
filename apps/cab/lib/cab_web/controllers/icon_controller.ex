defmodule CabWeb.IconController do
  @moduledoc """
  GET /icon.svg - cab's tab icon: the script "c" of the wordmark
  (`Ui.Monogram`). A tenant cannot change it. favicon.ico and
  apple-touch-icon.png in priv/static are the same icon drawn once.
<<<<<<< HEAD
  GET /icon-live.svg is it with the gold dot, My page's tab while
  something waits for the user (the TabDot hook).
=======
>>>>>>> origin/nightly
  """
  use CabWeb, :controller

  @svg Ui.Monogram.svg("c")
<<<<<<< HEAD
  @live Ui.Monogram.svg("c", dot: true)

  def svg(conn, _params), do: send_svg(conn, @svg)

  def live(conn, _params), do: send_svg(conn, @live)

  defp send_svg(conn, svg) do
    conn
    |> put_resp_content_type("image/svg+xml")
    |> put_resp_header("cache-control", "public, max-age=86400")
    |> send_resp(200, svg)
=======

  def svg(conn, _params) do
    conn
    |> put_resp_content_type("image/svg+xml")
    |> put_resp_header("cache-control", "public, max-age=86400")
    |> send_resp(200, @svg)
>>>>>>> origin/nightly
  end
end
