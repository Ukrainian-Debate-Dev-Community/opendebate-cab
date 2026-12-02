defmodule CabWeb.Api.SessionsDeprecated do
  @moduledoc """
  The API's old `/sessions` paths answer as their `/events` twins, with
  a `Deprecation` header and a `Link` to the successor (RFC 9745,
  RFC 8288), so a client sees the move before the paths go.
  """
  @behaviour Plug

  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    successor =
      conn.request_path
      |> String.replace(~r{/clubs/([^/]+)/sessions$}, "/clubs/\\1/events")
      |> String.replace(~r{/sessions(/|$)}, "/events\\1")

    conn
    |> put_resp_header("deprecation", "true")
    |> put_resp_header("link", ~s(<#{successor}>; rel="successor-version"))
  end
end
