defmodule ShotElixirWeb.AuthErrorHandlerTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO
  import ExUnit.CaptureLog
  import Plug.Test

  alias ShotElixirWeb.AuthErrorHandler

  describe "auth_error/3" do
    test "returns 401 JSON and logs atom reason via Logger.warning without writing to stdout" do
      conn = conn(:get, "/api/v2/characters")

      stdout =
        capture_io(fn ->
          log =
            capture_log(fn ->
              result = AuthErrorHandler.auth_error(conn, {:invalid_token, :token_expired}, [])
              assert result.status == 401
              assert Jason.decode!(result.resp_body) == %{"error" => "Invalid token"}
            end)

          assert log =~ "Authentication failed: type=:invalid_token reason=:token_expired"
        end)

      assert stdout == ""
    end

    test "does not log non-atom reasons that may contain raw tokens or secrets" do
      conn = conn(:get, "/api/v2/characters")
      secret_token = "eyJhbGciOiJIUzI1NiJ9.super-secret-payload.signature"

      log =
        capture_log(fn ->
          result = AuthErrorHandler.auth_error(conn, {:invalid_token, secret_token}, [])
          assert result.status == 401
          assert Jason.decode!(result.resp_body) == %{"error" => "Invalid token"}
        end)

      assert log =~ "Authentication failed: type=:invalid_token"
      refute log =~ secret_token
    end

    test "returns Not authenticated for unauthenticated, no_resource_found, and unknown errors" do
      for error <- [
            {:unauthenticated, :unauthenticated},
            {:no_resource_found, :not_found},
            {:unauthorized, :forbidden}
          ] do
        conn = conn(:get, "/api/v2/characters")

        capture_log(fn ->
          result = AuthErrorHandler.auth_error(conn, error, [])
          assert result.status == 401
          assert Jason.decode!(result.resp_body) == %{"error" => "Not authenticated"}
        end)
      end
    end
  end
end
