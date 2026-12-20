defmodule Handmedown.Web.Router do
  @moduledoc """
  HTTP surface: the dashboard, its event stream, the agent socket, and a tiny job API.

  Plug.Router rather than a full framework because there are six routes and none of them need a
  session, a cookie, a template engine or an asset pipeline.
  """

  use Plug.Router

  alias Handmedown.{Broadcast, Schedule}
  alias Handmedown.Web.Dashboard

  # Query-string parsing must come before :match. Plug.Router builds the plug chain from this list in
  # order, and :match is what later dispatches to the route; a plug placed after it runs only for routes
  # that :match could not resolve, so `conn.query_params` stayed unfetched for every real request.
  #
  # Deliberately not Plug.Parsers: a body parser would read and consume the POST body, and would reject
  # an unexpected content type with 415. The one POST here reads its own body so a malformed payload
  # cannot take the router down.
  plug(:query_string)
  plug(:match)
  plug(:dispatch)

  get "/" do
    # `?live=0` serves the same dashboard without the event stream. A headless browser never reaches
    # network-idle while an SSE connection is open, so the README screenshot needs a static snapshot;
    # keeping it here rather than in the capture script means there is one renderer, not two.
    live? = conn.query_params["live"] != "0"
    send_resp(conn, 200, Dashboard.page(Schedule.snapshot_now(), join_url(), live?))
  end

  # Server-sent events: one long response, one JSON-encoded HTML fragment per state change. The
  # browser never computes anything, which is why the dashboard has no tests of its own logic - there
  # is none on that side of the wire.
  get "/events" do
    conn =
      conn
      |> put_resp_header("content-type", "text/event-stream")
      |> put_resp_header("cache-control", "no-cache")
      |> put_resp_header("x-accel-buffering", "no")
      |> send_chunked(200)

    :ok = Broadcast.subscribe()
    stream(conn)
  end

  get "/ws" do
    conn =
      WebSockAdapter.upgrade(conn, Handmedown.Web.Link, [token: join_token()], timeout: 120_000)

    halt(conn)
  end

  post "/api/jobs" do
    if not authorized?(conn) do
      send_resp(conn, 401, ~s({"error":"missing or invalid join token"}))
    else
      {:ok, body, conn} = read_body(conn)

      case Jason.decode(body) do
        {:ok, payload} -> create_job(payload, conn)
        {:error, _} -> send_resp(conn, 400, ~s({"error":"body must be JSON"}))
      end
    end
  end

  get "/api/state" do
    send_resp(conn, 200, Jason.encode!(Schedule.snapshot_now()))
  end

  get "/health" do
    send_resp(conn, 200, "ok")
  end

  match _ do
    send_resp(conn, 404, "not found")
  end

  # --- helpers --------------------------------------------------------------

  # Populates conn.query_params from the query string without touching the body.
  #
  # `?live` is optional, so a request with no query string must not be an error: fetch_query_params
  # handles the empty string fine, but calling it unconditionally is what the tests expect to be safe
  # for every route, so the guard is on the plug being a conn at all rather than on the string.
  defp query_string(conn, _opts), do: Plug.Conn.fetch_query_params(conn)

  # The join token protects both ways into the fleet: an agent saying hello over the socket, and a
  # client submitting a job here. `hand submit` already sent this header; the router used to ignore
  # it, which meant anyone on the LAN could run commands on every enrolled device.
  defp authorized?(conn) do
    case Plug.Conn.get_req_header(conn, "authorization") do
      [header | _] ->
        case String.split(header, " ", parts: 2) do
          [scheme, presented] ->
            String.downcase(scheme) == "bearer" and secure_compare(presented, join_token())

          _ ->
            false
        end

      [] ->
        false
    end
  end

  defp secure_compare(left, right) do
    if byte_size(left) == byte_size(right) do
      Plug.Crypto.secure_compare(left, right)
    else
      false
    end
  end

  defp stream(conn) do
    receive do
      {:state, snapshot} ->
        case chunk(conn, sse(Dashboard.fragment(snapshot))) do
          {:ok, conn} -> stream(conn)
          {:error, _reason} -> conn
        end
    after
      # A comment frame keeps proxies and browsers from deciding the stream is dead.
      15_000 ->
        case chunk(conn, ": keepalive\n\n") do
          {:ok, conn} -> stream(conn)
          {:error, _reason} -> conn
        end
    end
  end

  defp sse(html) do
    # JSON-encoding the fragment escapes newlines, so the whole payload stays on one `data:` line.
    "data: " <> Jason.encode!(html) <> "\n\n"
  end

  defp create_job(payload, conn) do
    cmd = payload["cmd"]
    inputs = payload["inputs"]
    shards = payload["shards"] || 1

    cond do
      not (is_list(cmd) and cmd != [] and Enum.all?(cmd, &is_binary/1)) ->
        send_resp(conn, 400, ~s({"error":"cmd must be a non-empty list of strings"}))

      not (is_list(inputs) and inputs != [] and Enum.all?(inputs, &is_binary/1)) ->
        send_resp(conn, 400, ~s({"error":"inputs must be a non-empty list of strings"}))

      not (is_integer(shards) and shards >= 1 and shards <= 64) ->
        send_resp(conn, 400, ~s({"error":"shards must be an integer from 1 to 64"}))

      true ->
        job =
          Schedule.create_job(%{
            "cmd" => cmd,
            "inputs" => inputs,
            "shards" => shards,
            "outdir" => payload["outdir"] || "out"
          })

        send_resp(conn, 201, Jason.encode!(%{"id" => job["id"], "shards" => shards}))
    end
  end

  defp join_token, do: Application.get_env(:handmedown, :join_token, "dev")

  defp scheme, do: Application.get_env(:handmedown, :scheme, "http")

  defp join_url do
    port = Application.get_env(:handmedown, :port, 4100)
    "hand join --brain #{scheme()}://<this-host>:#{port} --token #{join_token()}"
  end
end
