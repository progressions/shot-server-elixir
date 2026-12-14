defmodule ShotElixirWeb.SecurityHardeningTest do
  use ShotElixirWeb.ConnCase, async: false
  import Phoenix.ChannelTest, only: [subscribe_and_join: 3, assert_reply: 3]
  @endpoint ShotElixirWeb.Endpoint

  alias ShotElixir.{Accounts, Campaigns, Characters, Fights, Guardian}
  alias ShotElixir.Services.ImageUploader
  alias ShotElixirWeb.{FightChannel, UserSocket}

  defp auth_conn(conn, user) do
    {:ok, token, _} = Guardian.encode_and_sign(user)
    put_req_header(conn, "authorization", "Bearer #{token}")
  end

  describe "JWT JTI revocation" do
    test "revokes Elixir-issued JWT upon sign_out and password change", %{conn: conn} do
      {:ok, user} =
        Accounts.create_user(%{
          email: "revocation@example.com",
          password: "password123",
          first_name: "Revoke",
          last_name: "Tester"
        })

      # Sign in via SessionsController (AuthHelpers.generate_auth_response)
      sign_in_conn =
        post(conn, ~p"/users/sign_in", %{
          "user" => %{"email" => user.email, "password" => "password123"}
        })

      token = json_response(sign_in_conn, 200)["token"]
      assert {:ok, _} = Accounts.validate_token(token)

      # Sign out rotates user.jti
      conn
      |> put_req_header("authorization", "Bearer #{token}")
      |> delete(~p"/users/sign_out")
      |> json_response(200)

      # Old token is now rejected on both API endpoints and validate_token/1
      revoked_conn =
        conn
        |> put_req_header("authorization", "Bearer #{token}")
        |> get(~p"/api/v2/users/current")

      assert revoked_conn.status == 401
      assert {:error, :token_revoked} = Accounts.validate_token(token)

      # Changing password also revokes outstanding tokens
      refreshed_user = Accounts.get_user!(user.id)
      {:ok, token2, _} = Guardian.encode_and_sign(refreshed_user)

      assert {:ok, updated_user} =
               Accounts.change_password(refreshed_user, "password123", "newpassword456")

      assert updated_user.jti != refreshed_user.jti
      assert {:error, :token_revoked} = Accounts.validate_token(token2)
    end
  end

  describe "mass-assignment & cross-campaign protections" do
    test "public registration endpoints ignore admin and current_campaign_id and persist confirmation_token",
         %{conn: conn} do
      {:ok, owner} =
        Accounts.create_user(%{
          email: "owner-reg@example.com",
          password: "password123",
          first_name: "Camp",
          last_name: "Owner"
        })

      {:ok, foreign_campaign} =
        Campaigns.create_campaign(%{name: "Foreign", user_id: owner.id})

      for {path, email} <- [
            {~p"/api/v2/users", "attacker1@example.com"},
            {~p"/api/v2/users/register", "attacker2@example.com"},
            {~p"/users/sign_up", "attacker3@example.com"}
          ] do
        resp_conn =
          post(conn, path, %{
            "user" => %{
              "email" => email,
              "password" => "password123",
              "first_name" => "Evil",
              "last_name" => "User",
              "admin" => true,
              "current_campaign_id" => foreign_campaign.id
            }
          })

        assert resp_conn.status == 201
        created = Accounts.get_user_by_email(email)
        assert created.admin == false
        assert is_nil(created.current_campaign_id)
        assert is_binary(created.confirmation_token)
      end
    end

    test "self-update blocks admin escalation, foreign current_campaign_id, and character theft",
         %{conn: conn} do
      {:ok, victim} =
        Accounts.create_user(%{
          email: "victim@example.com",
          password: "password123",
          first_name: "Victim",
          last_name: "GM"
        })

      {:ok, victim_campaign} =
        Campaigns.create_campaign(%{name: "Victim Campaign", user_id: victim.id})

      {:ok, victim_char} =
        Characters.create_character(%{
          name: "Victim Hero",
          campaign_id: victim_campaign.id,
          user_id: victim.id
        })

      {:ok, attacker} =
        Accounts.create_user(%{
          email: "attacker-self@example.com",
          password: "password123",
          first_name: "Attacker",
          last_name: "Player"
        })

      # Attempt admin escalation and character theft
      patch_conn =
        conn
        |> auth_conn(attacker)
        |> patch(~p"/api/v2/users/#{attacker.id}", %{
          "user" => %{
            "first_name" => "StillNotAdmin",
            "admin" => true,
            "character_ids" => [victim_char.id]
          }
        })

      assert json_response(patch_conn, 200)["admin"] == false
      assert Accounts.get_user!(attacker.id).admin == false
      assert Characters.get_character(victim_char.id).user_id == victim.id

      # Attempt setting current_campaign_id to victim's campaign
      bad_camp_conn =
        conn
        |> auth_conn(attacker)
        |> patch(~p"/api/v2/users/profile", %{
          "user" => %{"current_campaign_id" => victim_campaign.id}
        })

      assert bad_camp_conn.status == 422
      assert Accounts.get_user!(attacker.id).current_campaign_id == nil
    end
  end

  describe "account lockout" do
    test "locks account after 5 failed attempts", %{} do
      {:ok, user} =
        Accounts.create_user(%{
          email: "lockout@example.com",
          password: "password123",
          first_name: "Lock",
          last_name: "Out"
        })

      for _ <- 1..5 do
        assert {:error, :invalid_credentials} =
                 Accounts.authenticate_user(user.email, "wrongpass")
      end

      locked = Accounts.get_user!(user.id)
      assert not is_nil(locked.locked_at)

      # Even correct password fails while locked
      assert {:error, :invalid_credentials} =
               Accounts.authenticate_user(user.email, "password123")

      # Unlocking restores login
      {:ok, _} = Accounts.unlock_user(locked)
      assert {:ok, _} = Accounts.authenticate_user(user.email, "password123")
    end
  end

  describe "IDOR & channel scoping" do
    test "FightController.show/create and FightChannel shot_update block cross-campaign access",
         %{conn: conn} do
      {:ok, gm_a} =
        Accounts.create_user(%{
          email: "gma@example.com",
          password: "password123",
          first_name: "GM",
          last_name: "Alpha",
          gamemaster: true
        })

      {:ok, camp_a} = Campaigns.create_campaign(%{name: "Campaign A", user_id: gm_a.id})

      {:ok, fight_a} =
        Fights.create_fight(%{"name" => "Secret Fight", "campaign_id" => camp_a.id})

      {:ok, char_a} =
        Characters.create_character(%{name: "Char A", campaign_id: camp_a.id, user_id: gm_a.id})

      {:ok, shot_a} =
        Fights.create_shot(%{"fight_id" => fight_a.id, "character_id" => char_a.id, "shot" => 12})

      {:ok, gm_b} =
        Accounts.create_user(%{
          email: "gmb@example.com",
          password: "password123",
          first_name: "GM",
          last_name: "Beta",
          gamemaster: true
        })

      {:ok, camp_b} = Campaigns.create_campaign(%{name: "Campaign B", user_id: gm_b.id})
      {:ok, fight_b} = Fights.create_fight(%{"name" => "Fight B", "campaign_id" => camp_b.id})

      # GM B cannot view Fight A
      show_conn =
        conn
        |> auth_conn(gm_b)
        |> get(~p"/api/v2/fights/#{fight_a.id}")

      assert show_conn.status == 404

      # GM B cannot create fights in Campaign A
      create_conn =
        conn
        |> auth_conn(gm_b)
        |> post(~p"/api/v2/fights", %{
          "fight" => %{"name" => "Intruder Fight", "campaign_id" => camp_a.id}
        })

      assert create_conn.status == 403

      # GM B joined to Fight B cannot update Shot A from Fight A
      {:ok, token_b, _} = Guardian.encode_and_sign(gm_b)
      {:ok, socket_b} = Phoenix.ChannelTest.connect(UserSocket, %{"token" => token_b})

      {:ok, _reply, fight_b_socket} =
        subscribe_and_join(socket_b, FightChannel, "fight:#{fight_b.id}")

      ref =
        Phoenix.ChannelTest.push(fight_b_socket, "shot_update", %{
          "shot_id" => shot_a.id,
          "updates" => %{"shot" => 1}
        })

      assert_reply ref, :error, %{reason: "Shot not found"}
      assert Fights.get_shot(shot_a.id).shot == 12
    end
  end

  describe "OAuth, webhooks, pagination, and SSRF" do
    test "NotionOAuth callback rejects unsigned Base64 state and GoogleOAuth requires auth", %{
      conn: conn
    } do
      forged_state =
        Jason.encode!(%{"campaign_id" => Ecto.UUID.generate(), "user_id" => Ecto.UUID.generate()})
        |> Base.encode64()

      cb_conn = get(conn, ~p"/auth/notion/callback?#{[code: "abc", state: forged_state]}")
      assert cb_conn.status == 400

      unauth_google = get(conn, ~p"/auth/google?#{[user_id: Ecto.UUID.generate()]}")
      assert unauth_google.status == 401
    end

    test "NotionWebhookController enforces X-Notion-Signature when verification token is configured",
         %{conn: conn} do
      previous = Application.get_env(:shot_elixir, :notion, [])

      on_exit(fn ->
        Application.put_env(:shot_elixir, :notion, previous)
      end)

      secret = "whsec_test_secret_123"

      Application.put_env(
        :shot_elixir,
        :notion,
        Keyword.put(previous, :webhook_verification_token, secret)
      )

      body = Jason.encode!(%{"id" => "evt_1", "type" => "page.properties_updated"})

      # Missing signature -> 401
      unsigned_conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post(~p"/api/v2/webhooks/notion", body)

      assert unsigned_conn.status == 401

      # Valid HMAC-SHA256 signature -> 200
      sig =
        "sha256=" <>
          (:crypto.mac(:hmac, :sha256, secret, body) |> Base.encode16(case: :lower))

      signed_conn =
        build_conn()
        |> put_req_header("content-type", "application/json")
        |> put_req_header("x-notion-signature", sig)
        |> post(~p"/api/v2/webhooks/notion", body)

      assert signed_conn.status == 200
    end

    test "Campaigns.list_user_campaigns supports visibility=hidden and safe pagination clamping" do
      {:ok, user} =
        Accounts.create_user(%{
          email: "hidden-camp@example.com",
          password: "password123",
          first_name: "Vis",
          last_name: "User"
        })

      {:ok, hidden} =
        Campaigns.create_campaign(%{name: "Hidden Campaign", user_id: user.id, active: false})

      result =
        Campaigns.list_user_campaigns(user.id, %{
          "visibility" => "hidden",
          "per_page" => "not_an_int",
          "page" => "0"
        })

      assert Enum.any?(result.campaigns, &(&1.id == hidden.id))
      assert result.meta.per_page == 15
      assert result.meta.current_page == 1
    end

    test "ImageUploader rejects IPv6 loopback and private addresses" do
      assert {:error, :internal_address} =
               ImageUploader.download_image("http://[::1]/secret.png")

      assert {:error, :internal_address} =
               ImageUploader.download_image("http://[fc00::1]/secret.png")
    end
  end
end
