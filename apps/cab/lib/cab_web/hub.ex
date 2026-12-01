defmodule CabWeb.Hub do
  @moduledoc """
  A spar's room, ballot and feedback pages are the club head's. Anyone
  else - a speaker or a chair who scanned the room's code, an old link -
  works on that spar's You (`/spars/:uuid/you`); `away/3` says where to
  send them.
  """
  use Gettext, backend: CabWeb.Gettext

  import CabWeb.SparPaths

  @doc "nil: the viewer stays (the head); else the spar's You to send them to."
  def away(club_role, session_uuid) do
    if Cab.Clubs.covers?(club_role, :owner), do: nil, else: spar_you_path(session_uuid)
  end

  @doc "The word that goes with the redirect."
  def notice, do: gettext("Your room, the motion, the ballot and feedback are under You.")

  @doc """
  A controller page that is the head's: `fun.(conn)` for those who
  stay, else the redirect with the notice.
  """
  def head_page(conn, fun) do
    case away(conn.assigns.club_role, conn.path_params["session_uuid"]) do
      nil ->
        fun.(conn)

      path ->
        conn
        |> Phoenix.Controller.put_flash(:info, notice())
        |> Phoenix.Controller.redirect(to: path)
    end
  end
end
