defmodule Cab.Fixtures do
  @moduledoc """
  Row fixtures for club lifecycle tests. Everything is inserted
  directly (no engine calls); engine interactions are stubbed per
  test via `Req.Test`.
  """

  alias Cab.Accounts.User
  alias Cab.Clubs.{Club, Membership}
  alias Cab.Links.Link
  alias Cab.Repo
  alias Cab.Events.Event

  def user_fixture(attrs \\ %{}) do
    unique = System.unique_integer([:positive])
    {node_user_id, attrs} = Map.pop(attrs, :node_user_id, 1000 + unique)
    # someone who answered the name question; pass nil to be asked
    {confirmed, attrs} = Map.pop(attrs, :name_confirmed_at, ~U[2026-01-01 00:00:00Z])

    %User{node_user_id: node_user_id, name_confirmed_at: confirmed}
    |> User.changeset(Map.merge(%{username: "user-#{unique}"}, attrs))
    |> Repo.insert!()
  end

  @doc "Club + head membership, engine org id preset (no engine call)."
  def club_fixture(%User{} = head, attrs \\ %{}) do
    club =
      %Club{engine_organisation_id: Map.get(attrs, :engine_organisation_id, 3)}
      |> Club.changeset(Map.merge(%{name: "Club #{System.unique_integer([:positive])}"}, attrs))
      |> Repo.insert!()

    membership_fixture(head, club, role: "head", status: "approved")
    club
  end

  def membership_fixture(%User{} = user, %Club{} = club, opts \\ []) do
    %Membership{user_id: user.id, club_id: club.id}
    |> Membership.changeset(%{
      role: Keyword.get(opts, :role, "member"),
      status: Keyword.get(opts, :status, "approved")
    })
    |> Repo.insert!()
  end

  @doc """
  Adds fields to the club's registration form, each from editor
  params ("label", "type", "required" "yes"/"no", "scope", "options");
  returns the updated club.
  """
  def form_fields_fixture(%Club{} = club, fields) do
    Enum.reduce(fields, club, fn params, club ->
      {:ok, club} =
        Cab.Clubs.edit_registration_form(
          club,
          &Core.Forms.add_field(&1, params, Cab.Clubs.Club.form_attrs())
        )

      club
    end)
  end

  @doc "The id of the club form's field with that label."
  def field_id(%Club{} = club, label),
    do: Enum.find_value(Cab.Clubs.guest_form(club), &(&1["label"] == label && &1["id"]))

  def event_fixture(%Club{} = club, opts \\ []) do
    %Event{
      club_id: club.id,
      opened_by_user_id: Keyword.get(opts, :opened_by_user_id),
      engine_event_id: Keyword.get(opts, :engine_event_id, 11),
      engine_round_id: Keyword.get(opts, :engine_round_id),
      name: Keyword.get(opts, :name),
      started_at: Keyword.get(opts, :started_at),
      rooms_count: Keyword.get(opts, :rooms_count, 0),
      finished_at: Keyword.get(opts, :finished_at),
      winner_name: Keyword.get(opts, :winner_name),
      winner_user_ids: Keyword.get(opts, :winner_user_ids, []),
      scheduled_at: Keyword.get(opts, :scheduled_at),
      signups_closed_at: Keyword.get(opts, :signups_closed_at),
      max_participants: Keyword.get(opts, :max_participants),
      signups_count: Keyword.get(opts, :signups_count, 0),
      format: Keyword.get(opts, :format, "bp"),
      rated: Keyword.get(opts, :rated, "no"),
      guests: Keyword.get(opts, :guests, true)
    }
    |> Event.changeset()
    |> Repo.insert!()
  end

  @doc "A guest's personal link for the event (code generated server-side)."
  def link_fixture(%User{} = guest, %Event{} = event, opts \\ []) do
    participant_id = Keyword.get(opts, :participant_id)

    %Link{
      user_id: guest.id,
      club_id: event.club_id,
      event_id: event.id,
      engine_participant_id: participant_id,
      claim_token: participant_id && "token-#{participant_id}"
    }
    |> Link.changeset()
    |> Repo.insert!()
    |> Map.put(:user, guest)
  end

  @doc "An event whose sign-ups the head already closed (stage :closed while no rooms exist)."
  def closed_event_fixture(%Club{} = club, opts \\ []) do
    event_fixture(
      club,
      Keyword.put_new(opts, :signups_closed_at, DateTime.utc_now(:second))
    )
  end
end
