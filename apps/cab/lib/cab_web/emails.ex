defmodule CabWeb.Emails do
  @moduledoc """
  cab's e-mails, plain text, delivered through Core.Mailer. An address
  typed by a club head is used once to send and never stored; one a
  guest gives on the club's registration form stays with their answers.
  """
  use CabWeb, :verified_routes
  use Gettext, backend: CabWeb.Gettext

  import Swoosh.Email

  alias Cab.Accounts.User
  alias Cab.Clubs.{Club, HeadInvitation}
  alias Cab.Links.Link
  alias Cab.Events.Event

  @doc "A guest's personal link, sent to the address the club head typed."
  def guest_link(address, %Link{} = link, %Event{} = event, %Club{} = club) do
    deliver(
      address,
      gettext("Your link to %{event}", event: event_name(event, club)),
      gettext(
        """
        Hello %{name},

        %{club} added you to %{event}. This personal link is your way in: it shows the event, your seat and your room.

        %{url}

        Anyone with this link acts as you, so keep it to yourself. If you sign in to cab later, you can move your results into your account from this link.
        """,
        name: link.user.name,
        club: club.name,
        event: event_name(event, club),
        url: url(~p"/l/#{link.code}")
      )
    )
  end

  @doc """
  A guest who registered on the shared URL gets their personal link at
  the address they gave on the club's form (kept on their link, seen
  by the club head only). In the request's language.
  """
  def guest_registered(
        address,
        %Link{} = link,
        %Event{club: %Club{} = club} = event,
        event_name
      ) do
    name = presence(event_name) || event_name(event, club)

    deliver(
      address,
      gettext("Your link to %{event}", event: name),
      gettext(
        """
        Hello %{name},

        You are registered for %{event} at %{club}.%{date} This personal link is your way in: it shows the event, your seat and your room.

        %{url}

        Anyone with this link acts as you, so keep it to yourself. If you sign in to cab later, you can move your results into your account from this link.
        """,
        name: link.user.name,
        club: club.name,
        event: name,
        date: on_date(event.scheduled_at),
        url: url(~p"/l/#{link.code}")
      )
    )
  end

  # the date sentence, when the event has one
  defp on_date(%DateTime{} = at),
    do: " " <> gettext("The event is on %{date}.", date: Calendar.strftime(at, "%Y-%m-%d"))

  defp on_date(_at), do: ""

  defp presence(text) when is_binary(text) and text != "", do: text
  defp presence(_text), do: nil

  @doc "Tells a registered user that a club head added them to an event."
  def invitation(%User{email: address} = user, %Event{} = event, %Club{} = club)
      when is_binary(address) and address != "" do
    deliver(
      address,
      gettext("%{club} added you to %{event}",
        club: club.name,
        event: event_name(event, club)
      ),
      gettext(
        """
        Hello %{name},

        The head of %{club} added you to %{event}. Accept or decline on your page in cab:

        %{url}
        """,
        name: CabWeb.Ui.person_name(user),
        club: club.name,
        event: event_name(event, club),
        url: url(~p"/")
      )
    )
  end

  def invitation(_user, _session, _club), do: {:error, :no_address}

  @doc "An invitation to head a club, sent to the address an admin typed."
  def head_invitation(%HeadInvitation{} = invitation, token, %User{} = inviter) do
    deliver(
      invitation.email,
      gettext("%{club}: you are invited to be its head", club: invitation.club.name),
      gettext(
        """
        Hello %{name},

        %{inviter} invites you to be the head of %{club} in cab, where debate clubs run their events.

        Open this link and sign in with GitHub or Google; you become the head as soon as you are signed in:

        %{url}

        The link works once and expires on %{date}.
        """,
        name: invitation.name,
        inviter: CabWeb.Ui.person_name(inviter),
        club: invitation.club.name,
        url: head_invitation_url(token),
        date: Calendar.strftime(invitation.expires_at, "%Y-%m-%d")
      )
    )
  end

  @doc "The link inside a head invitation."
  def head_invitation_url(token), do: url(~p"/head-invitations/#{token}")

  defp deliver(address, subject, body) do
    new()
    |> to(address)
    |> from(Application.fetch_env!(:cab, :mail_from))
    |> subject(subject)
    |> text_body(body)
    |> Core.Mailer.deliver()
    |> case do
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp event_name(%Event{name: name}, _club) when is_binary(name) and name != "", do: name
  defp event_name(_session, _club), do: gettext("an event")
end
