defmodule CabWeb.ClubPublicController do
  use CabWeb, :controller

  alias Cab.{Clubs, Events}
  alias Cab.Events.Event

  plug CabWeb.ClubScope,
       [source: :club, require: :public] when action in [:show, :standings, :register]

  plug CabWeb.ClubScope,
       [source: :club, require: :authenticated] when action in [:join_form, :join]

  # GET /c/:club_uuid - the club page, a PROFILE VIEW: about card
  # (meeting info, description, contacts), recent finished events,
  # join CTA; while the club's current event takes sign-ups, the
  # registration section (#register) is the page's gold action. The
  # owner edits the same page in place at /owner.
  def show(conn, params) do
    render_show(conn, registration(conn, Map.take(params, ["event"]), %{}))
  end

  # POST /c/:club_uuid/register {"event", "name", "answers"} - the
  # section's form: a guest gets a personal link (shown in the section),
  # a signed-in person signs up as themselves with their answers
  def register(conn, params) do
    club = conn.assigns.club

    with %Event{} = event <- Events.get_for_club(club, params["event"] || ""),
         {:ok, state} <- Events.state(%{event | club: club}) do
      case {account(conn.assigns.current_user), state.stage} do
        {_viewer, stage} when stage != :signup ->
          conn
          |> put_flash(:error, gettext("Registration is closed for this event."))
          |> redirect(to: ~p"/c/#{club.uuid}")

        {nil, :signup} ->
          register_guest(conn, %{event | club: club}, state, params)

        {user, :signup} ->
          register_account(conn, %{event | club: club}, user, params)
      end
    else
      nil ->
        conn |> CabWeb.ErrorHTML.respond(404)

      {:error, message} ->
        conn
        |> put_flash(:error, registration_error(message))
        |> redirect(to: ~p"/c/#{club.uuid}")
    end
  end

  defp register_account(conn, event, user, params) do
    case Cab.Registrations.register(user, event, answer_params(params)) do
      {:ok, _participant_id} ->
        conn
        |> put_flash(:info, gettext("You are registered."))
        |> redirect(to: register_path(event))

      {:error, {:answers, codes}} ->
        {_kind, fields, _values} = Cab.Registrations.form_for(event.club, user)
        errors = Ui.FormComponents.answer_errors(fields, codes)

        conn
        |> put_status(422)
        |> render_show(registration(conn, params, errors))

      {:error, :conflict, message} ->
        conn |> put_flash(:error, message) |> redirect(to: ~p"/c/#{event.club.uuid}")

      {:error, message} ->
        conn
        |> put_flash(:error, registration_error(message))
        |> redirect(to: ~p"/c/#{event.club.uuid}")
    end
  end

  defp register_guest(conn, event, state, params) do
    case CabWeb.BotGuard.check(conn, params, {:guest, event}) do
      :ok ->
        create_guest(conn, event, state, params)

      {:limited, seconds} ->
        conn
        |> CabWeb.BotGuard.limited(seconds)
        |> render_show(registration(conn, params, %{}))

      {:error, message} ->
        conn
        |> put_status(422)
        |> render_show(registration(conn, params, %{turnstile: message}))
    end
  end

  defp create_guest(conn, event, state, params) do
    case Cab.Registrations.register_guest(event, params["name"], answer_params(params)) do
      {:ok, link} ->
        done = %{
          link: link,
          personal_url: url(~p"/l/#{link.code}"),
          mail: mail_link(link, event, state)
        }

        conn
        |> CabWeb.Caching.no_store()
        |> render_show(%{registration(conn, %{"event" => event.uuid}, %{}) | done: done})

      {:error, :conflict, message} ->
        conn |> put_flash(:error, message) |> redirect(to: ~p"/c/#{event.club.uuid}")

      {:error, %{} = errors} ->
        errors = guest_errors(Cab.Clubs.guest_fields(event.club), errors)
        conn |> put_status(422) |> render_show(registration(conn, params, errors))

      {:error, message} ->
        conn
        |> put_status(422)
        |> render_show(registration(conn, params, %{name: registration_error(message)}))
    end
  end

  # {:sent, address} | {:failed, address} | nil (no e-mail given)
  defp mail_link(link, event, state) do
    case Core.Forms.first_value(link.answers, "email") do
      nil ->
        nil

      address ->
        case CabWeb.Emails.guest_registered(address, link, event, state.engine_event["name"]) do
          :ok -> {:sent, address}
          {:error, _reason} -> {:failed, address}
        end
    end
  end

  # the name's message as is; the answers' codes worded per field
  defp guest_errors(fields, errors) do
    {answers, rest} = Map.split_with(errors, &match?({{:answer, _id}, _code}, &1))
    codes = Map.new(answers, fn {{:answer, id}, code} -> {id, code} end)
    Map.merge(rest, Ui.FormComponents.answer_errors(fields, codes))
  end

  defp render_show(conn, registration) do
    club = conn.assigns.club

    # the viewer's registrations in the events taking sign-ups, for
    # the Club Events table's actions (event uuid => participant id)
    mine =
      for %{event: event, participant: id} <- (registration && registration.choices) || [],
          id,
          into: %{},
          do: {event.uuid, id}

    render(conn, :show,
      recent: Events.club_events(club),
      mine: mine,
      members: Clubs.list_members(club),
      registration: registration,
      page_title: club.name
    )
  end

  @doc "The club page's registration section, with this event chosen."
  def register_path(%Event{} = event),
    do: ~p"/c/#{event.club.uuid}?#{[event: event.uuid]}" <> "#register"

  # the registration section, or nil: a form for an event taking
  # sign-ups the viewer is not registered for (params["event"], else
  # the nearest with a place) - :guest, :member or :account, :full once
  # its limit is reached - with a one-line
  # `notice` when the link named one they already have; :all_registered
  # when they have every open one; with none open, the current
  # event's :closed or :running. `params`/`errors` refill a form
  defp registration(conn, params, errors) do
    club = conn.assigns.club

    case Enum.map(Events.open_for_club(club), &%{&1 | club: club}) do
      [] ->
        case Events.current_for_club(club) do
          nil -> nil
          event -> section(conn, %{event | club: club}, params, errors)
        end

      open ->
        choices =
          for event <- open do
            id = my_participant(conn, event)
            %{event: event, participant: id, registered: id != nil}
          end

        # a link to an event the viewer already has: said in one line,
        # the form moves on to the nearest one they do not have
        requested = Enum.find(choices, &(&1.event.uuid == (params["event"] || params["session"])))
        free = for choice <- choices, !choice.registered, do: choice.event
        notice = requested && requested.registered && requested.event

        # by default the nearest one with a place left
        chosen =
          if requested && !requested.registered,
            do: requested.event,
            else: Enum.find(free, List.first(free), &(!Events.full?(&1)))

        case chosen do
          nil ->
            %{blank_section(hd(open), params, errors) | kind: :all_registered, choices: choices}

          event ->
            %{section(conn, event, params, errors) | choices: choices, notice: notice}
        end
    end
  end

  # the viewer's engine participant id in the event, or nil: a
  # guest's personal link, else the account's own signup
  defp my_participant(conn, event) do
    viewer = conn.assigns.current_user

    cond do
      is_nil(viewer) -> nil
      id = Cab.Links.participant_in(viewer.id, event) -> id
      user = account(viewer) -> with %{"id" => id} <- own_signup(event, user), do: id
      true -> nil
    end
  end

  defp blank_section(event, params, errors) do
    %{
      event: event,
      kind: nil,
      fields: [],
      values: %{},
      name: params["name"],
      errors: errors,
      signup: nil,
      done: nil,
      choices: [],
      notice: nil
    }
  end

  defp section(conn, event, params, errors) do
    base = blank_section(event, params, errors)
    viewer = conn.assigns.current_user

    case Events.stage_of(event) do
      :signup -> signup_section(base, event, viewer, params)
      stage -> %{base | kind: stage}
    end
  end

  defp signup_section(base, event, viewer, params) do
    user = account(viewer)

    cond do
      viewer && Cab.Links.holds_event?(viewer.id, event) ->
        %{base | kind: :registered}

      signup = user && own_signup(event, user) ->
        %{base | kind: :registered, signup: signup}

      Events.full?(event) ->
        %{base | kind: :full}

      # no guests here (always so when rated): signing in is the only way in
      is_nil(user) and not event.guests ->
        %{base | kind: :signin}

      is_nil(user) ->
        %{
          base
          | kind: :guest,
            fields: Clubs.guest_fields(event.club),
            values: answer_params(params)
        }

      true ->
        {kind, fields, saved} = Cab.Registrations.form_for(event.club, user)
        values = if Map.has_key?(params, "answers"), do: answer_params(params), else: saved
        %{base | kind: kind, fields: fields, values: values}
    end
  end

  # the viewer's own engine signup in the event, or nil (engine
  # trouble reads as not registered; the POST checks again)
  defp own_signup(event, user) do
    case Events.state(event) do
      {:ok, %{signups: signups}} -> Enum.find(signups, &Events.own_participant?(&1, user))
      _error -> nil
    end
  end

  # a real account; a guest's link identity registers as a guest
  defp account(%Cab.Accounts.User{guest: false} = user), do: user
  defp account(_viewer), do: nil

  defp answer_params(%{"answers" => %{} = answers}), do: answers
  defp answer_params(_params), do: %{}

  defp registration_error(message) when is_binary(message), do: message
  defp registration_error(_other), do: gettext("registration is unavailable right now")

  # GET /c/:club_uuid/standings[/:tab] - the club's standings moved to
  # the Standings page with the club chosen; old links land there
  def standings(conn, params) do
    tab = if params["tab"] in ~w(speakers adjudicators), do: params["tab"], else: "teams"
    event = params["event"] || params["session"]

    query =
      [club: conn.assigns.club.uuid, event: event, format: params["format"]]
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)

    conn
    |> put_status(301)
    |> redirect(to: ~p"/standings/#{tab}?#{query}")
  end

  # GET /c/:club_uuid/join - the join-request FORM: the club form's
  # member fields (none asked: the request alone)
  def join_form(conn, _params) do
    render_join(conn, %{}, %{})
  end

  # POST /c/:club_uuid/join - creates the pending membership with
  # the answers; the head reads them in Requests
  def join(conn, params) do
    club = conn.assigns.club
    user = conn.assigns.current_user

    case CabWeb.BotGuard.check(conn, params, {:join, club, user}) do
      :ok ->
        request_join(conn, club, user, params)

      {:limited, seconds} ->
        conn |> CabWeb.BotGuard.limited(seconds) |> render_join(params, %{})

      {:error, message} ->
        conn |> put_status(422) |> render_join(params, %{turnstile: message})
    end
  end

  defp request_join(conn, club, user, params) do
    case Clubs.request_join(user, club, params) do
      {:ok, _membership} ->
        conn
        |> put_flash(:info, gettext("Request sent. The club head will review it."))
        |> redirect(to: ~p"/c/#{club.uuid}")

      {:error, {:answers, codes}} ->
        errors = Ui.FormComponents.answer_errors(Clubs.member_fields(club), codes)
        conn |> put_status(422) |> render_join(params, errors)

      # the row itself refused: already a member or a pending request
      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_flash(:error, join_error(changeset))
        |> redirect(to: ~p"/c/#{club.uuid}")
    end
  end

  defp render_join(conn, params, errors) do
    render(conn, :join,
      fields: Clubs.member_fields(conn.assigns.club),
      answers: answer_params(params),
      errors: errors,
      page_title: gettext("%{club} — Join", club: conn.assigns.club.name)
    )
  end

  defp join_error(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Gettext.dgettext(CabWeb.Gettext, "errors", message, opts)
    end)
    |> Enum.find_value(fn {_field, [message | _rest]} -> message end)
  end
end
