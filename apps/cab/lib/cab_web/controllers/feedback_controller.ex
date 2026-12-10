defmodule CabWeb.FeedbackController do
  @moduledoc """
  The old feedback page's address (`/c/:club/s/:event/rooms/:id/feedback`):
  a team gives feedback on its hub now (My page, a guest's link page),
  so the address leads there; the head goes to the event's page,
  where every team's feedback is.
  """

  use CabWeb, :controller

  plug CabWeb.ClubScope, source: :club, require: :public

  # GET .../rooms/:id/feedback
  def new(conn, %{"event_uuid" => event_uuid}) do
    CabWeb.Hub.head_page(conn, fn conn ->
      redirect(conn, to: event_run_path(event_uuid))
    end)
  end
end
