# frozen_string_literal: true

require "test_helper"

module R3x
  module Client
    class HttpTest < ActiveSupport::TestCase
      teardown { WebMock.reset! }

      test "get sends request to url" do
        stub_request(:get, "https://example.com/data")
          .to_return(status: 200, body: "ok")

        response = Http.new.get("https://example.com/data")

        assert_equal 200, response.status
        assert_equal "ok", response.body
      end

      test "get passes query params" do
        stub_request(:get, "https://example.com/query")
          .with(query: { "foo" => "bar", "baz" => "1" })
          .to_return(status: 200, body: "ok")

        response = Http.new.get("https://example.com/query", params: { foo: "bar", baz: "1" })

        assert_equal 200, response.status
      end

      test "get follows relative redirects" do
        stub_request(:get, "https://example.com/old")
          .to_return(status: 301, headers: { "Location" => "/current" })
        stub_request(:get, "https://example.com/current")
          .to_return(status: 200, body: "current content")

        response = Http.new.get("https://example.com/old")

        assert_equal 200, response.status
        assert_equal "current content", response.body.to_s
      end

      test "get does not forward authorization to another origin after a redirect" do
        stub_request(:get, "https://example.com/old")
          .with(headers: { "Authorization" => "Bearer token123" })
          .to_return(status: 302, headers: { "Location" => "https://other.example.com/current" })
        stub_request(:get, "https://other.example.com/current")
          .with { |request| !request.headers.key?("Authorization") }
          .to_return(status: 200, body: "public content")

        response = Http.new.get("https://example.com/old", headers: { "Authorization" => "Bearer token123" })

        assert_equal 200, response.status
        assert_equal "public content", response.body.to_s
      end

      test "get raises when the redirect destination returns an error" do
        stub_request(:get, "https://example.com/old")
          .to_return(status: 301, headers: { "Location" => "/missing" })
        stub_request(:get, "https://example.com/missing")
          .to_return(status: 404, body: "not found")

        assert_raises(HTTPX::HTTPError) do
          Http.new.get("https://example.com/old")
        end
      end

      test "get passes headers" do
        stub_request(:get, "https://example.com/auth")
          .with(headers: { "Authorization" => "Bearer token123" })
          .to_return(status: 200, body: "ok")

        response = Http.new.get("https://example.com/auth", headers: { "Authorization" => "Bearer token123" })

        assert_equal 200, response.status
      end

      test "get returns raw body for binary responses" do
        binary_data = "\x89PNG\r\n\x1a\n".b
        stub_request(:get, "https://example.com/image.png")
          .to_return(status: 200, body: binary_data, headers: { "Content-Type" => "image/png" })

        response = Http.new.get("https://example.com/image.png")

        assert_equal binary_data, response.body
      end

      test "post passes headers" do
        stub_request(:post, "https://example.com/upload")
          .with(headers: { "Authorization" => "Bearer token123" })
          .to_return(status: 200, body: "ok")

        response = Http.new.post(
          "https://example.com/upload",
          { foo: "bar" },
          headers: { "Authorization" => "Bearer token123" },
        )

        assert_equal 200, response.status
        assert_requested :post, "https://example.com/upload"
      end

      test "head sends head request" do
        stub_request(:head, "https://example.com/ping")
          .to_return(status: 200, body: "")

        response = Http.new.head("https://example.com/ping")

        assert_equal 200, response.status
        assert_requested(:head, "https://example.com/ping")
      end

      test "head passes query params" do
        stub_request(:head, "https://example.com/ping")
          .with(query: { "token" => "abc" })
          .to_return(status: 200, body: "")

        response = Http.new.head("https://example.com/ping", params: { token: "abc" })

        assert_equal 200, response.status
      end

      test "get raises on non-success status" do
        stub_request(:get, "https://example.com/notfound")
          .to_return(status: 404, body: "not found")

        assert_raises(HTTPX::HTTPError) do
          Http.new.get("https://example.com/notfound")
        end
      end

      test "verify_ssl false creates connection without verification" do
        stub_request(:get, "https://selfsigned.lan/snapshot")
          .to_return(status: 200, body: "image-data")

        client = Http.new(verify_ssl: false)
        response = client.get("https://selfsigned.lan/snapshot")

        assert_equal 200, response.status
        assert_equal "image-data", response.body
      end

      test "with_persistence yields http client and returns block value" do
        stub_request(:get, "https://example.com/one")
          .to_return(status: 200, body: "first")
        stub_request(:get, "https://example.com/two")
          .to_return(status: 200, body: "second")

        bodies = Http.with_persistence(timeout: 30) do |http|
          [
            http.get("https://example.com/one").body.to_s,
            http.get("https://example.com/two").body.to_s,
          ]
        end

        assert_equal %w[first second], bodies
        assert_requested :get, "https://example.com/one"
        assert_requested :get, "https://example.com/two"
      end

      test "with_persistence follows relative redirects" do
        stub_request(:get, "https://example.com/old")
          .to_return(status: 301, headers: { "Location" => "/current" })
        stub_request(:get, "https://example.com/current")
          .to_return(status: 200, body: "current content")

        body = Http.with_persistence do |http|
          http.get("https://example.com/old").body.to_s
        end

        assert_equal "current content", body
      end

      test "download_file returns DownloadedFile with body and metadata" do
        binary_data = "\x89PNG\r\n\x1a\n".b
        stub_request(:get, "https://example.com/image.png")
          .to_return(
            status: 200,
            body: binary_data,
            headers: {
              "Content-Type"        => "image/png",
              "Content-Disposition" => "attachment; filename=\"photo.png\"",
            },
          )

        file = Http.new.download_file("https://example.com/image.png")

        assert_instance_of Http::DownloadedFile, file
        assert_equal binary_data, file.body
        assert_equal "image/png", file.content_type
        assert_equal "photo.png", file.filename
        assert_equal "https://example.com/image.png", file.url
      end

      test "download_file extracts filename* header values" do
        stub_request(:get, "https://example.com/report")
          .to_return(
            status: 200,
            body: "report",
            headers: {
              "Content-Disposition" => "attachment; filename*=UTF-8''report%20final.txt",
            },
          )

        file = Http.new.download_file("https://example.com/report")

        assert_equal "report final.txt", file.filename
      end

      test "download_file preserves literal plus signs in filename* header values" do
        stub_request(:get, "https://example.com/plus-report")
          .to_return(
            status: 200,
            body: "report",
            headers: {
              "Content-Disposition" => "attachment; filename*=UTF-8''report+final.txt",
            },
          )

        file = Http.new.download_file("https://example.com/plus-report")

        assert_equal "report+final.txt", file.filename
      end

      test "download_file extracts content-type without charset" do
        stub_request(:get, "https://example.com/data")
          .to_return(
            status: 200,
            body: "data",
            headers: { "Content-Type" => "text/html; charset=utf-8" },
          )

        file = Http.new.download_file("https://example.com/data")

        assert_equal "text/html", file.content_type
      end

      test "download_file falls back to the url basename without content-disposition" do
        stub_request(:get, "https://example.com/file")
          .to_return(status: 200, body: "content")

        file = Http.new.download_file("https://example.com/file")

        assert_equal "file", file.filename
        assert_nil file.content_type
      end

      test "download_file appends extension from content-type when url basename has none" do
        stub_request(:get, "https://example.com/jpeg")
          .to_return(status: 200, body: "content", headers: { "Content-Type" => "image/jpeg" })

        file = Http.new.download_file("https://example.com/jpeg")

        assert_equal "jpeg.jpg", file.filename
      end

      test "download_file uses generic filename when url has no basename" do
        stub_request(:get, "https://example.com/")
          .to_return(status: 200, body: "content")

        file = Http.new.download_file("https://example.com/")

        assert_equal "downloaded_file", file.filename
      end

      test "download_file appends extension to generic filename from content-type" do
        stub_request(:get, "https://example.com/")
          .to_return(status: 200, body: "content", headers: { "Content-Type" => "image/png" })

        file = Http.new.download_file("https://example.com/")

        assert_equal "downloaded_file.png", file.filename
      end

      test "DownloadedFile#to_io returns StringIO" do
        binary_data = "test data"
        stub_request(:get, "https://example.com/file")
          .to_return(status: 200, body: binary_data)

        file = Http.new.download_file("https://example.com/file")
        io = file.to_io

        assert_instance_of StringIO, io
        assert_equal binary_data, io.read
      end

      test "upload_file sends binary data and metadata without a temporary file" do
        stub_request(:post, "https://api.example.com/upload")
          .to_return(status: 200, body: '{"success": true}')
        Tempfile.expects(:new).never

        file_data = "\xff\x00\x80\r\n".b
        response = Http.new.upload_file(
          "https://api.example.com/upload",
          file_data,
          file_field: "image",
          filename: "scan.png",
          content_type: "image/png",
          params: { "foo" => "bar" },
        )

        assert_equal 200, response.status
        assert_requested :post, "https://api.example.com/upload" do |request|
          form = multipart_form(request)
          image = form.fetch("image")

          assert_equal "bar", form.fetch("foo")
          assert_equal "scan.png", image.fetch(:filename)
          assert_equal "image/png", image.fetch(:type)
          assert_equal file_data, image.fetch(:tempfile).read
        end
      end

      test "upload_file detects the type and sends the entire StringIO without moving the caller's cursor" do
        stub_request(:post, "https://api.example.com/upload")
          .to_return(status: 200, body: "ok")

        data = "\x89PNG\r\n\x1a\n\x00\xff".b
        file = StringIO.new(data)
        file.pos = 2

        Http.new.upload_file("https://api.example.com/upload", file)

        assert_requested :post, "https://api.example.com/upload" do |request|
          upload = multipart_form(request).fetch("file")

          assert_equal "file", upload.fetch(:filename)
          assert_equal "image/png", upload.fetch(:type)
          assert_equal data, upload.fetch(:tempfile).read
        end
        assert_not_predicate file, :closed?
        assert_equal 2, file.pos
      end

      test "a failed upload leaves the caller's stream open at its original position" do
        stub_request(:post, "https://api.example.com/upload").to_return(status: 503)
        file = StringIO.new("report")
        file.pos = 3

        assert_raises(HTTPX::HTTPError) { Http.new.upload_file("https://api.example.com/upload", file, filename: "report.txt") }

        assert_not_predicate file, :closed?
        assert_equal 3, file.pos
      end

      test "upload_file passes headers" do
        stub_request(:post, "https://api.example.com/upload")
          .with(headers: { "Authorization" => "Bearer token123" })
          .to_return(status: 200, body: "ok")

        Http.new.upload_file(
          "https://api.example.com/upload",
          "data",
          file_field: "file",
          headers: { "Authorization" => "Bearer token123" },
        )

        assert_requested :post, "https://api.example.com/upload",
          headers: { "Authorization" => "Bearer token123" }
      end

      private

      def multipart_form(request)
        Rack::Multipart.parse_multipart(
          "CONTENT_TYPE"                    => request.headers.fetch("Content-Type"),
          "rack.input"                      => StringIO.new(request.body),
          "rack.multipart.tempfile_factory" => ->(*) { StringIO.new },
        )
      end
    end
  end
end
