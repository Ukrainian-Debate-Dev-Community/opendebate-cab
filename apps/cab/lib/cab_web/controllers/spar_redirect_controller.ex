defmodule CabWeb.SparRedirectController do
  @moduledoc """
  The old club-scoped spar addresses - `/c/:club/s/:uuid` and the head's
  `/c/:club/owner/s/:uuid` - lead to the spar's own pages, `/spars/:uuid`
  and `/spars/:uuid/run`, keeping the query (a stage to open, say).
  Links and QR codes already out keep working.
  """
  use CabWeb, :controller

  import CabWeb.SparPaths

  def spar(conn, %{"session_uuid" => uuid}), do: moved(conn, spar_path(uuid))

  def run(conn, %{"session_uuid" => uuid}), do: moved(conn, spar_run_path(uuid))

  defp moved(conn, path) do
    to = if conn.query_string == "", do: path, else: path <> "?" <> conn.query_string

    conn
    |> put_status(:moved_permanently)
    |> redirect(to: to)
  end
end
