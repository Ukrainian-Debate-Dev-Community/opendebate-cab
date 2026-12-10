defmodule CabWeb.SparRedirectController do
  @moduledoc """
  Old addresses lead to an event's pages, keeping the query (a stage to
  open, say), so links and QR codes already out keep working:

  - `/spars` and `/tournaments` - the lists - to `/events`
  - `/spars/...` - an event, its You and Run, opening one - to
    `/events/...`; a form posted to the old address is sent on as a post
  - the old club-scoped `/c/:club/s/:uuid` and the head's
    `/c/:club/owner/s/:uuid` to `/events/:uuid` and `/events/:uuid/run`
  """
  use CabWeb, :controller

  import CabWeb.EventPaths

  def events(conn, _params), do: moved(conn, ~p"/events")

  def spars(conn, %{"path" => path}),
    do: moved(conn, "/events/" <> Enum.map_join(path, "/", &URI.encode_www_form/1))

  def spar(conn, %{"event_uuid" => uuid}), do: moved(conn, event_path(uuid))

  def run(conn, %{"event_uuid" => uuid}), do: moved(conn, event_run_path(uuid))

  # 301 for a page; 308 keeps a post a post
  defp moved(conn, path) do
    to = if conn.query_string == "", do: path, else: path <> "?" <> conn.query_string
    status = if conn.method in ["GET", "HEAD"], do: :moved_permanently, else: :permanent_redirect

    conn
    |> put_status(status)
    |> redirect(to: to)
  end
end
