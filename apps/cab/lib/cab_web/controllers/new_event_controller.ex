defmodule CabWeb.NewEventController do
  @moduledoc """
  `/events/new` - a head opens an event: the club first (any they head;
  an admin any club), then its name, format, start and limit, and how
  it runs - rated (a platform admin approves it; then no guests) or not,
  and whether guests may register. The button under the fields.
  Registration opens at once and the head lands on the event's Run.
  """
  use CabWeb, :controller

  alias Cab.{Clubs, Events}

  import CabWeb.UserAuth, only: [require_account: 2]

  plug :require_account

  # GET /events/new?club= - the form, the club preselected when given
  def new(conn, params) do
    case clubs(conn.assigns.current_user) do
      [] -> not_a_head(conn)
      clubs -> render_new(conn, clubs, %{"club" => params["club"]}, %{})
    end
  end

  # POST /events - opens it in the chosen club
  def create(conn, params) do
    head = conn.assigns.current_user
    clubs = clubs(head)
    club = Enum.find(clubs, &(&1.uuid == params["club"]))

    with {:club, %{} = club} <- {:club, club},
         {:ok, scheduled_at} <- parse_schedule(conn, params),
         {:ok, name, limit} <- opening_fields(params),
         {:ok, format} <- opening_format(params["format"], head),
         {:ok, event} <-
           Events.open(head, club, name, scheduled_at, limit, format, settings(params)) do
      conn
      |> put_flash(:info, gettext("Event opened. Registration is open."))
      |> redirect(to: event_run_path(event.uuid))
    else
      {:club, nil} when clubs == [] ->
        not_a_head(conn)

      {:club, nil} ->
        refuse(conn, clubs, params, %{club: gettext("Choose the club.")})

      {:error, {:fields, errors}} ->
        refuse(conn, clubs, params, errors)

      {:error, message} ->
        conn
        |> put_flash(:error, error_message(message))
        |> redirect(to: ~p"/events/new?#{[club: params["club"]]}")
    end
  end

  # rated asks an admin; a rated event takes no guests (the box is
  # hidden then, and ignored here)
  defp settings(params) do
    rated = params["rated"] == "yes"
    %{rated: rated, guests: not rated and params["guests"] == "yes"}
  end

  # the clubs this person may open an event in
  defp clubs(%{is_admin: true}), do: Clubs.list_clubs()

  defp clubs(user) do
    for %{status: "approved", role: "head", club: club} <- Clubs.list_user_memberships(user),
        is_nil(club.archived_at),
        do: club
  end

  defp not_a_head(conn) do
    conn
    |> put_flash(:error, gettext("Only a club head opens events."))
    |> redirect(to: ~p"/events")
  end

  defp refuse(conn, clubs, params, errors) do
    conn
    |> put_status(422)
    |> put_flash(:error, errors |> Map.values() |> List.first())
    |> render_new(clubs, params, errors)
  end

  defp render_new(conn, clubs, values, errors) do
    formats = Cab.Format.available(conn.assigns.current_user.node_user_id)

    club =
      Enum.find(clubs, &(&1.uuid == values["club"])) ||
        case clubs do
          [only] -> only
          _several -> nil
        end

    render(conn, :new,
      clubs: clubs,
      # a head of one club opens events in it: no choice to make
      only_club:
        case clubs do
          [only] -> only
          _several -> nil
        end,
      formats: formats,
      values:
        values
        |> Map.put_new("format", club_format(club, formats))
        |> default_settings(),
      club: if(club, do: club.uuid),
      errors: errors,
      page_title: gettext("New event")
    )
  end

  # a new form: unrated, guests welcome; a refused one keeps what was sent
  defp default_settings(%{"rated" => _} = values), do: values
  defp default_settings(values), do: Map.merge(values, %{"rated" => "no", "guests" => "yes"})

  # the club's own format when it can be chosen now, else BP
  defp club_format(nil, _formats), do: "bp"

  defp club_format(club, formats) do
    keys = Enum.map(formats, & &1.key)
    Enum.find(club.formats || [], "bp", &(&1 in keys))
  end

  # the date/time block's wall clock, in the zone it was typed in
  defp parse_schedule(conn, params) do
    zone = Cab.TimeZones.for_form(params["zone"], conn.assigns.current_user)
    Events.parse_schedule(params["date"], params["time"], zone)
  end

  # the format a head chose (BP when the form offers no choice); only
  # one the engine and cab both run now
  defp opening_format(blank, _head) when blank in [nil, ""], do: {:ok, "bp"}

  defp opening_format(format, head) do
    if Cab.Format.available?(format, head.node_user_id),
      do: {:ok, format},
      else: {:error, gettext("That format can't be chosen now.")}
  end

  # the name and the limit, each refused on its own field
  defp opening_fields(params) do
    name = Events.check_name(params["name"])
    limit = Events.parse_participant_limit(params["max_participants"])

    errors =
      for {field, {:error, message}} <- [name: name, max_participants: limit],
          into: %{},
          do: {field, message}

    case {name, limit} do
      {{:ok, name}, {:ok, limit}} -> {:ok, name, limit}
      _refused -> {:error, {:fields, errors}}
    end
  end

  defp error_message(message) when is_binary(message), do: message
  defp error_message(other), do: inspect(other)
end
