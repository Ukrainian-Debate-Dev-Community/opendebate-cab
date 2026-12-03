defmodule CabWeb.OwnerController do
  use CabWeb, :controller

  alias Cab.{Clubs, Events}
  alias Cab.Clubs.{Club, Membership}
  alias Core.Forms

  plug CabWeb.ClubScope, source: :club, require: :owner

  # ---------------------------------------------------------------
  # The club page, owner path: the SAME profile page as /c/:club but
  # as an edit-in-place form (Save lives in the chrome)
  # ---------------------------------------------------------------

  # GET /c/:club_uuid/owner - the club page as an edit-in-place form,
  # with the event archive and the open-event form below (v3.1:
  # there is no separate owner Events page)
  def club(conn, _params), do: render_club(conn)

  # a refused form comes back as typed, its errors on the fields:
  # `profile` the club as the profile form shows it, `opening` the
  # open-event form's values and errors
  defp render_club(conn, assigns \\ []) do
    club = conn.assigns.club

    render(
      conn,
      :club,
      [
        profile: club,
        profile_errors: %{},
        opening: %{values: %{}, errors: %{}},
        archive: Events.club_events(club),
        live: Events.current_for_club(club),
        formats: Cab.Format.available(conn.assigns.current_user.node_user_id),
        page_title: gettext("%{club} — Edit", club: club.name)
      ]
      |> Keyword.merge(assigns)
    )
  end

  @profile_fields ~w(name city meeting_info description contacts is_private formats languages audiences format_other language_other)

  # POST /c/:club_uuid/owner/club - the in-place save; twin of
  # PATCH /api/cab/v1/clubs/:uuid
  def update_club(conn, params) do
    # an unticked group sends nothing, so the form means "none of them"
    attrs =
      %{"formats" => [], "languages" => [], "audiences" => []}
      |> Map.merge(Map.take(params, @profile_fields))
      |> one_choice(~w(formats languages audiences))

    case Clubs.update_club(conn.assigns.club, attrs, logo_change(params)) do
      {:ok, _club} ->
        conn
        |> put_flash(:info, gettext("Club profile saved."))
        |> redirect(to: ~p"/c/#{conn.assigns.club.uuid}/owner")

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(422)
        |> put_flash(:error, update_error(changeset))
        |> render_club(
          profile: Ecto.Changeset.apply_changes(changeset),
          profile_errors: CabWeb.ClubProfile.field_errors(changeset)
        )

      {:error, reason} ->
        conn
        |> put_flash(:error, update_error(reason))
        |> redirect(to: ~p"/c/#{conn.assigns.club.uuid}/owner")
    end
  end

  # a new file wins over the remove box; no file and no tick keeps it
  defp logo_change(%{"logo" => %Plug.Upload{path: path}}), do: {:file, path}
  defp logo_change(%{"remove_logo" => "yes"}), do: :remove
  defp logo_change(_params), do: :keep

  defp update_error(:type), do: gettext("The logo must be a PNG, JPEG or WebP image.")
  defp update_error(:size), do: gettext("The logo must be at most 1 MB.")

  defp update_error(%Ecto.Changeset{} = changeset), do: CabWeb.ClubProfile.save_error(changeset)

  defp update_error(_engine_error), do: gettext("Something went wrong, try again.")

  # ---------------------------------------------------------------
  # The guest registration form: the club's own fields after the
  # built-in name on /r/:sess. Core.Forms edits the definition and
  # its editor component renders the page; the club keeps it.
  # ---------------------------------------------------------------

  # GET /c/:club_uuid/owner/form[?edit=<field id>] - the fields in
  # order, then the add form (or the one field being edited)
  def guest_form(conn, params) do
    editing = params["edit"] && Forms.field(Clubs.guest_form(conn.assigns.club), params["edit"])
    render_guest_form(conn, editing, %{}, %{})
  end

  # GET /c/:club_uuid/owner/form/preview - what a guest sees on /r for
  # this club, with nothing to send
  def preview_form(conn, _params) do
    render(conn, :guest_form_preview,
      fields: Clubs.guest_fields(conn.assigns.club),
      page_title: gettext("%{club} - Registration form", club: conn.assigns.club.name)
    )
  end

  # POST /c/:club_uuid/owner/form/fields
  def add_field(conn, params) do
    conn
    |> edit_form(&Forms.add_field(&1, params, Club.form_attrs()), gettext("Field added."))
    |> on_field_error(nil, params)
  end

  # POST /c/:club_uuid/owner/form/fields/:field_id
  def update_field(conn, %{"field_id" => id} = params) do
    conn
    |> edit_form(&Forms.update_field(&1, id, params, Club.form_attrs()), gettext("Field saved."))
    |> on_field_error(Forms.field(Clubs.guest_form(conn.assigns.club), id), params)
  end

  # POST /c/:club_uuid/owner/form/fields/:field_id/remove
  def remove_field(conn, %{"field_id" => id}) do
    conn
    |> edit_form(&Forms.remove_field(&1, id), gettext("Field removed."))
    |> on_field_error(nil, %{})
  end

  # POST /c/:club_uuid/owner/form/fields/:field_id/move/(up|down)
  def move_field(conn, %{"field_id" => id, "direction" => direction})
      when direction in ["up", "down"] do
    conn
    |> edit_form(&Forms.move_field(&1, id, String.to_existing_atom(direction)), nil)
    |> on_field_error(nil, %{})
  end

  def move_field(conn, _params), do: CabWeb.ErrorHTML.respond(conn, 404)

  # a saved edit goes back to the editor; an error comes back as-is
  defp edit_form(conn, edit, info) do
    case Clubs.edit_registration_form(conn.assigns.club, edit) do
      {:ok, _club} ->
        conn = if info, do: put_flash(conn, :info, info), else: conn
        redirect(conn, to: ~p"/c/#{conn.assigns.club.uuid}/owner/form")

      error ->
        {conn, error}
    end
  end

  defp on_field_error(%Plug.Conn{} = conn, _editing, _params), do: conn

  defp on_field_error({conn, {:error, :not_found}}, _editing, _params),
    do: CabWeb.ErrorHTML.respond(conn, 404)

  # the always-asked fields keep their place
  defp on_field_error({conn, {:error, :locked}}, _editing, _params) do
    conn
    |> put_flash(:error, Ui.FormComponents.editor_error(:locked))
    |> redirect(to: ~p"/c/#{conn.assigns.club.uuid}/owner/form")
  end

  defp on_field_error({conn, {:error, %{} = errors}}, editing, params),
    do: conn |> put_status(422) |> render_guest_form(editing, params, errors)

  defp render_guest_form(conn, editing, values, errors) do
    render(conn, :guest_form,
      definition: Clubs.guest_form(conn.assigns.club),
      editing: editing,
      values: Map.take(values, ~w(label hint type required options scope)),
      errors: errors,
      page_title: gettext("%{club} - Registration form", club: conn.assigns.club.name)
    )
  end

  # ---------------------------------------------------------------
  # Opening an event (the form lives on /owner)
  # ---------------------------------------------------------------

  # POST /c/:club_uuid/owner/sessions - name + optional date/time and
  # participant limit; lands on the new event's owner surface
  def open_event(conn, params) do
    head = conn.assigns.current_user

    with {:ok, scheduled_at} <- parse_schedule(conn, params),
         {:ok, name, limit} <- opening_fields(params),
         {:ok, format} <- opening_format(params["format"], head),
         {:ok, event} <-
           Events.open(head, conn.assigns.club, name, scheduled_at, limit, format) do
      conn
      |> put_flash(:info, gettext("Spar opened. Registration is open."))
      |> redirect(to: spar_run_path(event.uuid))
    else
      {:error, {:fields, errors}} ->
        conn
        |> put_status(422)
        |> put_flash(:error, errors[:name] || errors[:max_participants])
        |> render_club(
          opening: %{values: Map.take(params, ~w(name max_participants format)), errors: errors}
        )

      {:error, message} ->
        conn
        |> put_flash(:error, error_message(message))
        |> redirect(to: ~p"/c/#{conn.assigns.club.uuid}/owner")
    end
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

  # the date/time block's wall clock, in the zone it was typed in
  defp parse_schedule(conn, params) do
    zone = Cab.TimeZones.for_form(params["zone"], conn.assigns.current_user)
    Events.parse_schedule(params["date"], params["time"], zone)
  end

  # ---------------------------------------------------------------
  # Members page, owner path: roster + join requests (the form's
  # answers shown) + remove
  # ---------------------------------------------------------------

  # GET /c/:club_uuid/owner/members
  def members(conn, _params) do
    club = conn.assigns.club

    render(conn, :members,
      members: Clubs.list_members(club),
      join_requests: Clubs.list_join_requests(club),
      page_title: gettext("%{club} — Members", club: club.name)
    )
  end

  # POST /c/:club_uuid/owner/join-requests/:id/approve
  def approve(conn, %{"id" => id}) do
    with_join_request(conn, id, fn membership ->
      case Clubs.approve_join(membership) do
        {:ok, _} -> {:ok, gettext("Join request approved.")}
        error -> error
      end
    end)
  end

  # POST /c/:club_uuid/owner/join-requests/:id/decline
  def decline(conn, %{"id" => id}) do
    with_join_request(conn, id, fn membership ->
      case Clubs.decline_join(membership) do
        {:ok, _} -> {:ok, gettext("Join request declined.")}
        error -> error
      end
    end)
  end

  # POST /c/:club_uuid/owner/members/:user_id/remove
  def remove_member(conn, %{"user_id" => user_id}) do
    with {user_id, ""} <- Integer.parse(user_id),
         {:ok, _membership} <- Clubs.remove_member(conn.assigns.club, user_id) do
      back_members(conn, info: gettext("Member removed."))
    else
      {:error, message} -> back_members(conn, error: error_message(message))
      _ -> conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  # ---------------------------------------------------------------

  defp with_join_request(conn, id, fun) do
    with {id, ""} <- Integer.parse(id),
         %Membership{} = membership <- Clubs.get_membership(id),
         true <- membership.club_id == conn.assigns.club.id do
      case fun.(membership) do
        {:ok, info} -> back_members(conn, info: info)
        {:error, message} -> back_members(conn, error: message)
      end
    else
      _ -> conn |> CabWeb.ErrorHTML.respond(404)
    end
  end

  defp back_members(conn, info: info) do
    conn
    |> put_flash(:info, info)
    |> redirect(to: ~p"/c/#{conn.assigns.club.uuid}/owner/members")
  end

  defp back_members(conn, error: message) do
    conn
    |> put_flash(:error, error_message(message))
    |> redirect(to: ~p"/c/#{conn.assigns.club.uuid}/owner/members")
  end

  defp error_message(message) when is_binary(message), do: message
  defp error_message(%{rooms: message}), do: message
  defp error_message(%{name: message}), do: message
  defp error_message(other), do: inspect(other)

  # the form picks one of each; the club keeps them as lists
  defp one_choice(attrs, keys) do
    Enum.reduce(keys, attrs, fn key, acc ->
      case acc[key] do
        value when is_binary(value) and value != "" -> Map.put(acc, key, [value])
        value when is_list(value) -> acc
        _ -> Map.put(acc, key, [])
      end
    end)
  end
end
