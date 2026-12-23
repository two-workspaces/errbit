# frozen_string_literal: true

# Railway start script for Errbit: check the variables, wait for MongoDB, create the indexes and
# the administrator, then become the web server. Anything that would stop Errbit from starting
# shows a notice page (HTTP 200) on $PORT instead, so the deploy doesn't restart in a loop.
require "cgi/escape"
require "socket"
require "uri"
require "yaml"

$stdout.sync = $stderr.sync = true
Dir.chdir("/rails")
ENV["PORT"] = "8080" if ENV["PORT"].to_s.empty?
ENV["BUNDLE_GEMFILE"] ||= "/rails/Gemfile"
NOTICE_FILE = "/tmp/railway-notice"
UPSTREAM_SECRET = "f258ed69266dc8ad0ca79363c3d2f945"

def log(text) = warn("railway: #{text}")

# The notice page. It runs in a thread here, so it can be up while the script keeps retrying.
class Notice
  def initialize(port)
    @port = port
  end

  def show(title, body)
    log("#{title}\n#{body}".gsub("\n", "\nrailway:   ")) if @title != title
    @title = title
    @page = page(title, body)
    @thread ||= Thread.new { serve }
  end

  def hide
    return unless @thread

    @thread.kill
    @server&.close
    @thread = @server = @title = nil
  end

  def shown? = !@thread.nil?

  private

  def page(title, body)
    <<~HTML
      <!doctype html><html lang="en"><head><meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <meta http-equiv="refresh" content="30">
      <title>Errbit is not running</title>
      <style>body{font:16px/1.5 system-ui,sans-serif;max-width:42rem;margin:4rem auto;padding:0 1rem;color:#222}
      h1{font-size:1.4rem}p{white-space:pre-line}</style></head>
      <body><h1>Errbit is not running: #{CGI.escapeHTML(title)}</h1><p>#{CGI.escapeHTML(body)}</p>
      <p>Variables are in the service's Variables tab on Railway; changing one redeploys the service.
      The deploy logs have the details. This page reloads every 30 seconds.</p>
      </body></html>
    HTML
  end

  def serve
    @server = begin
      TCPServer.new("::", @port)
    rescue SystemCallError
      TCPServer.new("0.0.0.0", @port)
    end
    loop do
      client = @server.accept
      Thread.new(client) { |io| answer(io) }
    end
  end

  def answer(io)
    io.timeout = 10
    request = io.gets("\n", 8192).to_s
    while (line = io.gets("\n", 8192)) && line.strip != ""; end
    # An app that reports an error meanwhile must not take this page for an accepted report.
    status = request.match?(%r{\A(GET|HEAD) (?!/api/|/notifier_api/)}) ? "200 OK" : "503 Service Unavailable"
    page = @page
    io.write("HTTP/1.1 #{status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: #{page.bytesize}\r\n" \
             "Cache-Control: no-store\r\nRetry-After: 30\r\nConnection: close\r\n\r\n")
    io.write(page) unless request.start_with?("HEAD ")
    io.close_write
    io.read(65_536) # let a request body drain, so the answer isn't lost to a reset
  rescue SystemCallError, IOError
    nil
  ensure
    io.close unless io.closed?
  end
end

NOTICE = Notice.new(Integer(ENV["PORT"], exception: false) || 8080)
$child = nil
%w[TERM INT].each do |signal|
  trap(signal) do
    begin
      Process.kill("TERM", $child) if $child
    rescue SystemCallError
      nil
    end
    exit!(0)
  end
end

# Stay on the notice page until a variable changes, which redeploys the service.
def stop(title, body)
  NOTICE.show(title, body)
  sleep
end

# --- variables. Errbit reads its own as YAML: an empty one replaces the default with nothing, and
# a password such as 123456 or a#b becomes a number or loses its end. Drop empty ones and quote those.
MONGO_NAMES = %w[MONGODB_URI MONGOLAB_URI MONGOHQ_URL MONGODB_URL MONGO_URL].freeze
TEXTS = (MONGO_NAMES + %w[
  ERRBIT_HOST ERRBIT_EMAIL_FROM SECRET_KEY_BASE GITHUB_URL GITHUB_API_URL GITHUB_CLIENT_ID GITHUB_SECRET
  GITHUB_SITE_TITLE GOOGLE_CLIENT_ID GOOGLE_SECRET GOOGLE_REDIRECT_URI GOOGLE_AUTHORIZED_DOMAINS
  GOOGLE_SITE_TITLE SMTP_SERVER SMTP_USERNAME SMTP_PASSWORD SMTP_DOMAIN SENDGRID_USERNAME
  SENDGRID_PASSWORD SENDGRID_DOMAIN
]).freeze
VALUES = %w[
  ERRBIT_CONFIRM_ERR_ACTIONS ERRBIT_USER_HAS_USERNAME ERRBIT_USE_GRAVATAR ERRBIT_GRAVATAR_DEFAULT
  ERRBIT_EMAIL_AT_NOTICES ERRBIT_PER_APP_EMAIL_AT_NOTICES ERRBIT_NOTIFY_AT_NOTICES
  ERRBIT_PER_APP_NOTIFY_AT_NOTICES ERRBIT_LOG_LOCATION ERRBIT_PROBLEM_DESTROY_AFTER_DAYS
  GITHUB_AUTHENTICATION GITHUB_ORG_ID GITHUB_ACCESS_SCOPE GOOGLE_AUTHENTICATION GOOGLE_AUTO_PROVISION
  EMAIL_DELIVERY_METHOD SMTP_PORT SMTP_AUTHENTICATION SMTP_ENABLE_STARTTLS_AUTO SMTP_OPENSSL_VERIFY_MODE
  SENDMAIL_LOCATION SENDMAIL_ARGUMENTS DEVISE_MODULES
].freeze
(TEXTS + VALUES + %w[ERRBIT_DISABLE_FORCE_SSL RAILS_LOG_LEVEL RAILS_MAX_THREADS MAX_REQUEST_BODY]).each do |name|
  ENV.delete(name) if ENV[name].to_s.strip.empty?
end
ENV["RAILS_LOG_LEVEL"] = ENV.fetch("RAILS_LOG_LEVEL", "warn").downcase

host = ENV["ERRBIT_HOST"].to_s
if host.empty?
  stop "ERRBIT_HOST is empty",
       "Set ERRBIT_HOST to the address people open, without https://, or back to ${{RAILWAY_PUBLIC_DOMAIN}}.\n" \
       "If it already says that, give this service a public domain under Settings > Networking."
end
unless host.match?(/\A[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:\d+)?\z/i)
  stop "ERRBIT_HOST is not a host name", "ERRBIT_HOST must be only the host name, e.g. errors.example.com: no https:// and no path."
end

secret = ENV["SECRET_KEY_BASE"].to_s
if secret.length < 64 || secret.start_with?(UPSTREAM_SECRET)
  stop "SECRET_KEY_BASE is missing, too short or public",
       "SECRET_KEY_BASE signs everyone's sessions. It needs at least 64 random characters, and Errbit's own\n" \
       "default can be read on GitHub. Put the generated value back (a new one only signs everyone out)."
end

unless ENV["ERRBIT_ADMIN_EMAIL"].to_s.match?(/\A[\w.%+-]+@([\w-]+\.)+\w{2,}\z/)
  stop "ERRBIT_ADMIN_EMAIL is not an email address", "Set ERRBIT_ADMIN_EMAIL to the address you want to sign in with, e.g. you@example.com."
end
password = ENV["ERRBIT_ADMIN_PASSWORD"].to_s
unless password.length >= 12 && password.bytesize <= 72
  stop "ERRBIT_ADMIN_PASSWORD is too short or too long", "ERRBIT_ADMIN_PASSWORD needs 12 to 72 characters."
end

mongo_name = MONGO_NAMES.find { |name| ENV[name] } || "MONGO_URL"
mongo = begin
  URI.parse(ENV[mongo_name].to_s)
rescue URI::InvalidURIError
  nil
end
unless ENV[mongo_name].to_s.match?(%r{\Amongodb(\+srv)?://[^/\s]+/[^?\s]+})
  stop "#{mongo_name} is not a MongoDB address",
       "#{mongo_name} must look like mongodb://user:password@host:27017/errbit?authSource=admin.\n" \
       "In the template it points at the bundled MongoDB with ${{…}} references; put those back."
end

{ "ERRBIT_PROBLEM_DESTROY_AFTER_DAYS" => 1..36_500, "RAILS_MAX_THREADS" => 1..16, "SMTP_PORT" => 1..65_535,
  "MAX_REQUEST_BODY" => 1024..1_073_741_824 }.each do |name, range|
  value = ENV[name] or next
  next if value.match?(/\A\d{1,10}\z/) && range.cover?(value.to_i)

  stop "#{name} is not valid", "Set #{name} to a whole number from #{range.first} to #{range.last}, or remove it."
end
unless %w[debug info warn error fatal].include?(ENV["RAILS_LOG_LEVEL"])
  stop "RAILS_LOG_LEVEL is not valid", "Set RAILS_LOG_LEVEL to debug, info, warn, error or fatal, or remove it."
end

VALUES.each do |name|
  next unless ENV[name]

  value = begin
    YAML.parse(ENV[name]).to_ruby
  rescue StandardError
    stop "#{name} can't be read", "Errbit reads #{name} as YAML, and its value isn't valid. Correct it, or remove the variable to use the default."
  end
  if %w[ERRBIT_EMAIL_AT_NOTICES ERRBIT_NOTIFY_AT_NOTICES].include?(name) && !(value.is_a?(Array) && value.all?(Integer))
    stop "#{name} is not a list of numbers", "Set #{name} to a list such as [1,10,100], or remove it."
  end
end
TEXTS.each do |name|
  value = ENV[name] or next
  next if value.start_with?('"', "'") # already quoted for YAML

  read = begin
    YAML.parse(value).to_ruby
  rescue StandardError
    nil
  end
  ENV[name] = %("#{value.gsub(/["\\]/) { |c| "\\#{c}" }}") unless read == value
end

# Without a client ID the "Sign in with GitHub/Google" buttons only lead to an error page.
ENV["GITHUB_AUTHENTICATION"] ||= ENV["GITHUB_CLIENT_ID"] ? "true" : "false"
ENV["GOOGLE_AUTHENTICATION"] ||= ENV["GOOGLE_CLIENT_ID"] ? "true" : "false"
ENV["EMAIL_DELIVERY_METHOD"] ||= "smtp" if ENV["SMTP_SERVER"]

# Give up on a dead connection before Errbit's own 15-second request limit does.
url = ENV[mongo_name]
quoted = url.start_with?('"')
url = url[1..-2] if quoted
{ "serverSelectionTimeoutMS" => 8000, "connectTimeoutMS" => 5000, "socketTimeoutMS" => 60_000 }.each do |option, value|
  url += "#{url.include?("?") ? "&" : "?"}#{option}=#{value}" unless url.match?(/[?&]#{option}=/i)
end
ENV[mongo_name] = quoted ? %("#{url}") : url

# --- MongoDB, the indexes and the administrator: all in one step that can be repeated
started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
attempt = failed = 0
loop do
  File.delete(NOTICE_FILE) if File.exist?(NOTICE_FILE)
  attempt += 1
  $child = Process.spawn({ "RAILS_LOG_LEVEL" => "warn" }, "./bin/rails", "railway:setup")
  _, status = Process.wait2($child)
  $child = nil
  break if status.success?

  title, body = File.exist?(NOTICE_FILE) ? File.read(NOTICE_FILE).split("\n", 2) : nil
  case status.exitstatus
  when 3 # a variable needs a fix
    stop title, body.to_s
  when 4 # MongoDB isn't answering, or refuses the password: keep trying
    waited = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    log("#{title}; trying again") if attempt == 1 || (attempt % 10).zero?
    # some grace first: on a first deploy MongoDB is still starting
    NOTICE.show(title, body.to_s.gsub("%host%", mongo&.host.to_s)) if waited > 90
    sleep(NOTICE.shown? ? 15 : 3)
  else
    failed += 1
    if failed >= 3
      stop "the database could not be prepared", "Creating the indexes or the administrator failed three times. The deploy logs have the full message; redeploy to try again."
    end
    log("preparing the database failed (code #{status.exitstatus.inspect}); trying again in 10 seconds")
    sleep 10
  end
end
NOTICE.hide

log("starting Errbit on port #{ENV["PORT"]}")
# Thruster (upstream's own front: compression and caching of assets) listens on $PORT and starts Puma behind it.
ENV["HTTP_PORT"] = ENV["PORT"]
ENV["TARGET_PORT"] ||= ENV["PORT"] == "3000" ? "3001" : "3000"
exec("./bin/thrust", "./bin/rails", "server")
