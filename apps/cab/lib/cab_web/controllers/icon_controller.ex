defmodule CabWeb.IconController do
  @moduledoc """
  GET /icon.svg - cab's tab icon: the script "c" of the wordmark
  (`Ui.Monogram`). A tenant cannot change it. favicon.ico and
  apple-touch-icon.png in priv/static are the same icon drawn once.
  """
  use CabWeb, :controller

  @svg Ui.Monogram.svg("c")

  def svg(conn, _params) do
    conn
    |> put_resp_content_type("image/svg+xml")
    |> put_resp_header("cache-control", "public, max-age=86400")
    |> send_resp(200, @svg)
  end
end
