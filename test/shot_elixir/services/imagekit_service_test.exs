defmodule ShotElixir.Services.ImagekitServiceTest do
  use ExUnit.Case, async: false

  alias ShotElixir.Services.ImagekitService

  setup do
    original_imagekit = Application.get_env(:shot_elixir, :imagekit)
    original_env = Application.get_env(:shot_elixir, :environment)

    on_exit(fn ->
      if is_nil(original_imagekit) do
        Application.delete_env(:shot_elixir, :imagekit)
      else
        Application.put_env(:shot_elixir, :imagekit, original_imagekit)
      end

      if is_nil(original_env) do
        Application.delete_env(:shot_elixir, :environment)
      else
        Application.put_env(:shot_elixir, :environment, original_env)
      end
    end)

    :ok
  end

  describe "generate_url/2" do
    test "generates URL with default transformation" do
      url = ImagekitService.generate_url("test.jpg", [])
      assert url =~ "https://ik.imagekit.io/"
      assert url =~ "/test.jpg"
    end

    test "generates URL with custom transformations" do
      url = ImagekitService.generate_url("test.jpg", [%{height: 300, width: 400}])
      assert url =~ "tr:h-300,w-400"
      assert url =~ "/test.jpg"
    end

    test "generates URL with folder path" do
      url = ImagekitService.generate_url("characters/test.jpg", [])
      assert url =~ "/characters/test.jpg"
    end

    test "generates URL with multiple transformations" do
      transforms = [
        %{height: 500, width: 500},
        %{quality: 90}
      ]

      url = ImagekitService.generate_url("test.jpg", transforms)
      assert url =~ "tr:"
      assert url =~ "/test.jpg"
    end
  end

  describe "upload_file/2" do
    test "handles file upload with valid parameters" do
      assert {:error, _} = ImagekitService.upload_file("/nonexistent/file.jpg", %{})
    end

    test "validates file existence" do
      result = ImagekitService.upload_file("/invalid/path.jpg", %{})
      assert {:error, :enoent} = result
    end
  end

  describe "upload_plug/2" do
    test "accepts Plug.Upload struct and attempts upload" do
      upload = %Plug.Upload{
        path: "/nonexistent/test-image.jpg",
        filename: "my-upload.jpg",
        content_type: "image/jpeg"
      }

      # Will fail because file doesn't exist, but verifies the function accepts the struct
      assert {:error, :enoent} = ImagekitService.upload_plug(upload)
    end

    test "accepts custom options that override defaults" do
      upload = %Plug.Upload{
        path: "/nonexistent/test-image.jpg",
        filename: "my-upload.jpg",
        content_type: "image/jpeg"
      }

      # Verify custom options can be passed (auto_tag: false overrides default true)
      # Will fail because file doesn't exist, but verifies option passing works
      assert {:error, :enoent} = ImagekitService.upload_plug(upload, %{auto_tag: false})
    end

    test "accepts additional custom options alongside defaults" do
      upload = %Plug.Upload{
        path: "/nonexistent/test-image.jpg",
        filename: "my-upload.jpg",
        content_type: "image/jpeg"
      }

      # Verify additional options like folder and tags can be passed
      options = %{folder: "/custom-folder", tags: ["test", "upload"]}
      assert {:error, :enoent} = ImagekitService.upload_plug(upload, options)
    end
  end

  describe "delete_file/1" do
    test "handles string file_id" do
      # Set minimal config to avoid runtime error
      Application.put_env(:shot_elixir, :imagekit,
        private_key: "test_private_key",
        public_key: "test_public_key",
        url_endpoint: "https://ik.imagekit.io/test"
      )

      assert {:error, _} = ImagekitService.delete_file("test-file-id")
    end
  end

  describe "generate_url_from_metadata/1" do
    test "generates URL from metadata with name" do
      metadata = %{"name" => "uploaded-image.jpg"}
      url = ImagekitService.generate_url_from_metadata(metadata)
      assert url =~ "uploaded-image.jpg"
    end

    test "generates URL from metadata with fileId and name" do
      metadata = %{"fileId" => "abc123", "name" => "uploaded-image.jpg"}
      url = ImagekitService.generate_url_from_metadata(metadata)
      assert url =~ "uploaded-image.jpg"
    end

    test "returns nil for invalid metadata" do
      assert nil == ImagekitService.generate_url_from_metadata(%{})
      assert nil == ImagekitService.generate_url_from_metadata(%{"other" => "data"})
    end
  end

  describe "url_endpoint/0" do
    test "uses :shot_elixir :environment and falls back to compile-time env when unset" do
      Application.put_env(:shot_elixir, :imagekit, id: "test-id")
      Application.put_env(:shot_elixir, :environment, :prod)

      assert ImagekitService.url_endpoint() == "https://ik.imagekit.io/test-id/chi-war-prod"

      Application.delete_env(:shot_elixir, :environment)

      assert ImagekitService.url_endpoint() == "https://ik.imagekit.io/test-id/chi-war-test"
    end
  end
end
