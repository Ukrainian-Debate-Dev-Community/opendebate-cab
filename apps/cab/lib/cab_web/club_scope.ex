defmodule CabWeb.ClubScope do
  @moduledoc """
  The role-scoped URL tree plug chain: resolve the club behind the
  request, derive the current user's ACTUAL role in it, and assert
  the role covers the requested tree - else 403.

  Used by both the JSON controllers and the HTML role trees; the
  engine enforces again on its side, but the gateway never skips its
  own check.

      plug CabWeb.ClubScope, source: :club, require: :owner

  Sources (how the club is found):
    * `:club` - `club_uuid`/`uuid` path param is a club uuid
    * `:event` - `event_uuid`/`uuid` path param is an event uuid
      (assigns `:event` too)
    * `:join_request` - `id` path param is a membership id
      (assigns `:join_request` too)
    * `:room_event` - `event_uuid` body param names the event
      the room belongs to (assigns `:event` too)

  Requirements (what the tree demands), one strict ladder - every
  role covers all trees below it (`Cab.Clubs.covers?/2`):
    * `:public` - anyone, resolution only
    * `:authenticated` - any signed-in account (a guest identity is not one)
    * `:roster` - anyone for a public club, `:member` for a private one
    * `:member` - approved membership (owner and admin included)
    * `:owner` - head membership (admin included)
  """

  use Gettext, backend: CabWeb.Gettext

  import Plug.Conn
  import Phoenix.Controller, only: [json: 2, get_format: 1, put_flash: 3, redirect: 2]

  alias Cab.{Clubs, Events}

  def init(opts) do
    %{
      source: Keyword.fetch!(opts, :source),
      require: Keyword.get(opts, :require, :public)
    }
  end

  def call(conn, %{source: source, require: required}) do
    case resolve(conn, source) do
      {:ok, assigns} ->
        club = Keyword.fetch!(assigns, :club)

        if archived_hidden?(club, conn.assigns[:current_user]) do
          halt_with(conn, 404, "not found")
        else
          role = Clubs.role_for(club, conn.assigns[:current_user])

          Enum.reduce(assigns, conn, fn {key, value}, conn -> assign(conn, key, value) end)
          |> assign(:club_role, role)
          |> assign_nav_event(club)
          |> enforce(role, required)
        end

      :error ->
        halt_with(conn, 404, "not found")
    end
  end

  # archived clubs are hidden everywhere - only a platform admin
  # still resolves them (the /admin table is their home)
  defp archived_hidden?(club, user) do
    club.archived_at != nil and not (user != nil and user.is_admin)
  end

  # the sidenav's Rooms item needs the club's current event; HTML
  # pages only (the JSON API carries no shell)
  defp assign_nav_event(conn, club) do
    case get_format(conn) do
      "json" -> conn
      _ -> assign(conn, :nav_event, Events.focus_for_club(club))
    end
  end

  # ---------------------------------------------------------------
  # Resolution
  # ---------------------------------------------------------------

  defp resolve(conn, :club) do
    case Clubs.get_by_uuid(conn.path_params["club_uuid"] || conn.path_params["uuid"] || "") do
      nil -> :error
      club -> {:ok, [club: club]}
    end
  end

  defp resolve(conn, :event) do
    resolve_event(conn.path_params["event_uuid"] || conn.path_params["uuid"] || "")
  end

  # the API's room calls name their event in the body: "session_uuid" as
  # documented until the /events API (E4), "event_uuid" already accepted
  defp resolve(conn, :room_event) do
    case conn.params["event_uuid"] || conn.params["session_uuid"] do
      uuid when is_binary(uuid) -> resolve_event(uuid)
      _ -> :error
    end
  end

  defp resolve(conn, :join_request) do
    with id when is_binary(id) <- conn.path_params["id"],
         {id, ""} <- Integer.parse(id),
         membership when not is_nil(membership) <- Clubs.get_membership(id) do
      {:ok, [club: membership.club, join_request: membership]}
    else
      _ -> :error
    end
  end

  defp resolve_event(uuid) do
    case Events.get_by_uuid(uuid) do
      nil -> :error
      event -> {:ok, [club: event.club, event: event]}
    end
  end

  # ---------------------------------------------------------------
  # Enforcement
  # ---------------------------------------------------------------

  defp enforce(conn, _role, :public), do: conn

  # a personal-link guest is not an account: it cannot ask to join
  defp enforce(conn, _role, :authenticated) do
    case conn.assigns[:current_user] do
      %{guest: false} -> conn
      _ -> unauthenticated(conn)
    end
  end

  defp enforce(conn, role, :roster) do
    if conn.assigns.club.is_private, do: enforce(conn, role, :member), else: conn
  end

  defp enforce(conn, role, required) when required in [:member, :owner] do
    cond do
      Clubs.covers?(role, required) -> conn
      conn.assigns[:current_user] == nil -> unauthenticated(conn)
      true -> halt_with(conn, 403, "forbidden")
    end
  end

  # HTML auth walls land on P1 /signin (the only auth entry); the
  # API keeps its plain 401.
  defp unauthenticated(conn) do
    case get_format(conn) do
      "json" ->
        halt_with(conn, 401, "unauthenticated")

      _ ->
        conn
        |> put_flash(:error, gettext("Please sign in."))
        |> redirect(to: "/signin")
        |> halt()
    end
  end

  defp halt_with(conn, status, message) do
    case get_format(conn) do
      "json" -> conn |> put_status(status) |> json(%{error: message}) |> halt()
      _ -> CabWeb.ErrorHTML.respond(conn, status)
    end
  end
end
