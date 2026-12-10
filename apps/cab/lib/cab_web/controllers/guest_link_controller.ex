defmodule CabWeb.GuestLinkController do
  @moduledoc """
  The guest's permanent personal link: `/l/:code` is AUTH ONLY - the
  code resolves on every request (revoked or unknown is a plain 404),
  the browser session adopts the guest identity ("anyone with the
  link acts as you") and the guest lands on the spar's You tab
  (`/events/:uuid/you`), where cancelling, the judge ballot and feedback
  work through that identity; the old hub address lands there too. The identity holds no membership, so the member/owner
  trees and every other club stay closed to it. Opened while signed in
  with a real account, the link offers to claim the guest's history.
  """

  use CabWeb, :controller

  alias Cab.Links

  # GET /l/:code (and the old /l/:code/hub) - adopt the guest identity,
  # land on the spar's You. A signed-in
  # ACCOUNT is never replaced: opening someone's link (an owner
  # checking it, a shared device) must not log anyone out.
  def show(conn, %{"code" => code}) do
    case Links.get_active_by_code(code) do
      nil ->
        conn |> CabWeb.ErrorHTML.respond(404)

      link ->
        you = event_you_path(link.event.uuid)
        current = get_session(conn, :user_id)

        cond do
          current == link.user_id ->
            redirect(conn, to: you)

          is_nil(current) or Links.guest?(current) ->
            conn
            |> configure_session(renew: true)
            |> put_session(:user_id, link.user_id)
            |> put_flash(
              :info,
              gettext(
                "You are here through your personal link, %{name}. Keep it — anyone with it acts as you.",
                name: link.user.name
              )
            )
            |> redirect(to: you)

          true ->
            render(conn, :claim,
              link: link,
              club: link.event.club,
              event: link.event,
              page_title: gettext("Your guest history")
            )
        end
    end
  end

  # POST /l/:code/claim - a signed-in account takes over the guest's
  # history; the guest account and this link are gone afterwards
  def claim(conn, %{"code" => code}) do
    with %Cab.Accounts.User{} = account <- conn.assigns[:current_user],
         link when not is_nil(link) <- Links.get_active_by_code(code) do
      case Links.claim(link, account) do
        {:ok, _moved} ->
          conn
          |> put_flash(
            :info,
            gettext("%{name}'s guest history is now on your account.", name: link.user.name)
          )
          |> redirect(to: ~p"/me")

        {:error, message} ->
          conn
          |> put_flash(:error, message)
          |> redirect(to: event_path(link.event.uuid))
      end
    else
      nil ->
        if conn.assigns[:current_user],
          do: CabWeb.ErrorHTML.respond(conn, 404),
          else: conn |> put_flash(:error, gettext("Please sign in.")) |> redirect(to: ~p"/signin")
    end
  end
end
