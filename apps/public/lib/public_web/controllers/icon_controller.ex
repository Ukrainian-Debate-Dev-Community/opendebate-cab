defmodule PublicWeb.IconController do
  @moduledoc """
  GET /icon.svg - the site's default tab icon: the tenant name's first
  two letters in the script of cab's "c" (`Ui.Monogram`). A tenant with
  its own `static/icon.svg` gets that instead (the layout links it).
  """
  use PublicWeb, :controller

  def svg(conn, _params) do
    conn
    |> put_resp_content_type("image/svg+xml")
    |> put_resp_header("cache-control", "public, max-age=86400")
    |> send_resp(200, Ui.Monogram.svg(Ui.Monogram.initials(Public.Tenant.get(:name))))
  end
end
