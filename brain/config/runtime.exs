import Config

# Runtime configuration: the release cannot read the build environment, so anything machine-specific
# is resolved here.
if config_env() != :test do
  config :handmedown,
    port: String.to_integer(System.get_env("HAND_PORT") || "4100"),
    data_dir: System.get_env("HAND_DATA") || ".hand"

  # The join token is what makes "enrol this device" a decision rather than an accident. Generated on
  # first boot and written to the data directory, so restarting the brain does not invalidate every
  # device on the network.
  config :handmedown, token: System.get_env("HAND_TOKEN")

  # Transport security is opt-in and always verified: either both files are supplied and the brain
  # serves HTTPS/WSS, or neither is and it stays on plain HTTP for a trusted LAN. A half-configured
  # TLS setup fails at boot rather than silently falling back to plaintext.
  cert = String.trim(System.get_env("HAND_TLS_CERT") || "")
  key = String.trim(System.get_env("HAND_TLS_KEY") || "")

  case {cert, key} do
    {"", ""} ->
      config :handmedown, scheme: "http", tls: nil

    {certfile, keyfile} when certfile != "" and keyfile != "" ->
      unless File.regular?(certfile) do
        raise "HAND_TLS_CERT is set but #{certfile} is not a readable file"
      end

      unless File.regular?(keyfile) do
        raise "HAND_TLS_KEY is set but #{keyfile} is not a readable file"
      end

      config :handmedown,
        scheme: "https",
        tls: [certfile: certfile, keyfile: keyfile]

    _ ->
      raise "HAND_TLS_CERT and HAND_TLS_KEY must be set together (only one of them is set)"
  end
end
