defmodule CabWeb.HomeHTML do
  @moduledoc """
  The home page: Now, invitations, the events in two columns (spars,
  tournaments) with the person's part in each; a welcome for visitors;
  a personal-link guest's home.
  """
  use CabWeb, :html

  import Ui.FormComponents,
    only: [
      answer_name: 1,
      block_type: 1,
      field_label: 1,
      input_type: 1,
      placeholder: 1,
      prompt: 1
    ]

  embed_templates "home_html/*"

  @doc "The home page's dot: owed as Now says (a head's work too), news from the seats."
  def tab_dot(seats, inbox),
    do: %{CabWeb.SeatHTML.tab_dot(seats) | due: Enum.any?(inbox, & &1.due)}

  # Now's lines: what to do, and where (the event's You, or the head's Run)
  defp inbox_text(%{kind: :publish_motion, room: room}),
    do: gettext("Publish the motion - %{room}", room: room_label(room))

  defp inbox_text(%{kind: :submit_ballot, room: room}),
    do: gettext("Submit the ballot - %{room}", room: room_label(room))

  defp inbox_text(%{kind: :give_feedback, room: room}),
    do: gettext("Give feedback on your adjudicator - %{room}", room: room_label(room))

  defp inbox_text(%{kind: :debating, room: room}) do
    if room["Motion"],
      do: gettext("The motion is out - %{room}", room: room_label(room)),
      else: gettext("You debate in %{room}", room: room_label(room))
  end

  defp inbox_text(%{kind: :make_draw}), do: gettext("Check people in and make the draw")

  defp inbox_text(%{kind: :finish}),
    do: gettext("Every ballot and feedback is in - finish the spar")

  defp inbox_text(%{kind: :owed, counts: %{ballots: ballots, feedback: feedback}}) do
    [
      ballots > 0 && ngettext("%{count} ballot owed", "%{count} ballots owed", ballots),
      feedback > 0 && ngettext("%{count} feedback owed", "%{count} feedback owed", feedback)
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> gettext("The spar is running")
      owed -> gettext("The spar is running: %{owed}", owed: Enum.join(owed, ", "))
    end
  end

  defp inbox_href(%{kind: kind, event: event}) when kind in [:make_draw],
    do: spar_run_path(event, :registration)

  defp inbox_href(%{kind: kind, event: event}) when kind in [:owed, :finish],
    do: spar_run_path(event, :debates)

  defp inbox_href(%{event: event}), do: spar_you_path(event)

  defp inbox_id(%{kind: kind, event: event, room: room}),
    do: "now-#{kind}-#{event.uuid}" <> if(room, do: "-#{room["id"]}", else: "")

  # an event's status, as the columns write it
  defp status_words(:open), do: gettext("registration open")
  defp status_words(:full), do: gettext("registration full")
  defp status_words(:closed), do: gettext("registration closed")
  defp status_words(:running), do: gettext("running")
  defp status_words(:finished), do: gettext("finished")

  # the person's part in it, if any
  defp part_words(%{head: true}), do: gettext("you run it")
  defp part_words(%{registered: true, checked_in: true}), do: gettext("you are checked in")
  defp part_words(%{registered: true}), do: gettext("you are registered")
  defp part_words(_row), do: nil

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :rows, :list, required: true
  attr :empty, :string, required: true

  # one column of events: name and club, when, status and the person's
  # part, one action - Register, Cancel, Run - or the event page
  defp events_column(assigns) do
    ~H"""
    <.section id={@id} title={@title}>
      <.table id={@id <> "-list"} rows={@rows} empty={@empty}>
        <:col :let={row} label={gettext("Event")}>
          <.link navigate={spar_path(row.event)}>{row.event.name || row.club.name}</.link>
          <.sub>
            {row.club.name}
            <span :if={row.event.scheduled_at}>
              · <.local_time at={row.event.scheduled_at} as={:short} />
            </span>
          </.sub>
        </:col>
        <:col :let={row} label={gettext("Status")}>
          {status_words(row.status)}
          <.sub :if={part_words(row)}>{part_words(row)}</.sub>
        </:col>
        <:col :let={row}>
          <.link
            :if={row.head}
            navigate={spar_run_path(row.event)}
            class="btn-quiet btn-sm"
          >
            {gettext("Run")}
          </.link>
          <button
            :if={row.registerable}
            type="button"
            class="btn-go btn-sm"
            phx-click="open_register"
            phx-value-event={row.event.uuid}
            id={"register-" <> row.event.uuid}
          >
            {gettext("Register")}
          </button>
          <button
            :if={row.cancellable}
            type="button"
            class="btn-quiet btn-sm quiet"
            phx-click="cancel_registration"
            phx-value-event={row.event.uuid}
            data-confirm={gettext("Cancel your registration?")}
          >
            {gettext("Cancel")}
          </button>
        </:col>
      </.table>
    </.section>
    """
  end
end
