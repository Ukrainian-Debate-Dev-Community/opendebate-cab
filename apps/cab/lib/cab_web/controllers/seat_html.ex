defmodule CabWeb.SeatHTML do
  @moduledoc """
  A spar's You tab: the viewer's registration and their seat in it - the
  room, the draw, the motion and prep, the chair's motion and ballot, the
  team's feedback (`now/1`, one seat).
  """
  use CabWeb, :html

  embed_templates "seat_html/*"

  @doc """
  The tab's live dot (the TabDot hook): `due` while the user owes their
  room something - a chair the motion, then the ballot; a team its
  feedback - and `news`, the names of what appeared (a seat, a speaker's
  published motion), which dot a hidden tab until it is looked at.
  """
  def tab_dot(seats) do
    %{
      due: Enum.any?(seats, &due?/1),
      news: seats |> Enum.flat_map(&news/1) |> Enum.join(" ")
    }
  end

  defp due?(%{role: :chair, room: room}), do: not ballot_in?(room)
  defp due?(%{role: :speaker, feedback: :open}), do: true
  defp due?(_seat), do: false

  defp news(%{event: event, room: room} = seat) do
    seat_name = "seat-#{event.uuid}-#{room["id"]}"

    case {seat.role, room["Motion"]} do
      {:speaker, %{"motion_text" => text}} ->
        [seat_name, "motion-#{room["id"]}-#{:erlang.phash2(text)}"]

      _ ->
        [seat_name]
    end
  end

  # the user's part in a seat: the chair, or their side and roles in
  # speaking order (an iron's several)
  defp seat_words(%{role: :chair}, _user), do: gettext("You adjudicate this room.")

  defp seat_words(%{role: :speaker, room_team: room_team, event: event} = seat, _user) do
    side = Cab.Format.side(Cab.Format.of(event), room_team["position"])

    roles =
      room_team
      |> room_speakers()
      |> Enum.with_index()
      |> Enum.filter(fn {speaker, _i} ->
        get_in(speaker, ["EventParticipant", "id"]) in seat.participant_ids
      end)
      |> Enum.map_join(", ", fn {_speaker, i} ->
        CabWeb.BallotForm.role_label(Enum.at(CabWeb.BallotForm.roles(side), i) || "")
      end)

    gettext("You speak for %{side}: %{roles}.", side: side_short(side), roles: roles)
  end
end
