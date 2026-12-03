defmodule Cab.Uploads do
  @moduledoc """
  Club logos: `Core.Uploads` in cab's folder (CAB_UPLOADS_DIR), served
  at /uploads; up to 1 MB.
  """
  use Core.Uploads, otp_app: :cab, max_bytes: 1024 * 1024
end
