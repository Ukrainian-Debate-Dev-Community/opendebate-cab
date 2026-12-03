defmodule Public.Uploads do
  @moduledoc """
  News cover and body images: `Core.Uploads` in the site's folder
  (PUBLIC_UPLOADS_DIR), served at /uploads; up to 3 MB.
  """
  use Core.Uploads, otp_app: :public, max_bytes: 3 * 1024 * 1024
end
