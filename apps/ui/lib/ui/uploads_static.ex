defmodule Ui.UploadsStatic do
  @moduledoc """
  Serves an app's `Core.Uploads` folder at /uploads:

      plug Ui.UploadsStatic, uploads: Cab.Uploads

  The folder is known only at boot, so Plug.Static is set up per
  request instead of when the endpoint compiles. The names are random
  and a file never changes, so browsers may keep it for a year.
  """
  @behaviour Plug

  def init(opts), do: Keyword.fetch!(opts, :uploads)

  def call(%Plug.Conn{path_info: ["uploads" | _]} = conn, uploads) do
    opts =
      Plug.Static.init(
        at: "/uploads",
        from: uploads.dir(),
        gzip: false,
        cache_control_for_etags: "public, max-age=31536000, immutable",
        headers: %{"x-content-type-options" => "nosniff"}
      )

    Plug.Static.call(conn, opts)
  end

  def call(conn, _uploads), do: conn
end
