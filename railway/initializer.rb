# frozen_string_literal: true

# Added by the Railway template (two-workspaces/errbit); not part of Errbit.

# In front of everything else:
# - takes the visitor's address from X-Real-IP, which Railway's edge sets itself (it replaces one
#   sent by the visitor); X-Forwarded-For ends in the edge's own addresses
# - after 10 failed sign-ins or password requests within 15 minutes, an address gets 429 until
#   they have passed (Errbit itself has no limit)
class RailwayFront
  LIMIT = 10
  PERIOD = 900
  STORE = ActiveSupport::Cache::MemoryStore.new(size: 2.megabytes)

  def initialize(app)
    @app = app
  end

  def call(env)
    visitor = begin
      IPAddr.new(env["HTTP_X_REAL_IP"].to_s.strip).to_s
    rescue IPAddr::Error
      nil
    end
    if visitor
      env["HTTP_X_FORWARDED_FOR"] = visitor
    else
      env.delete("HTTP_X_FORWARDED_FOR")
    end
    env.delete("HTTP_CLIENT_IP")
    env.delete("HTTP_FORWARDED")
    env.delete("HTTP_X_FORWARDED_HOST")
    path = env["PATH_INFO"].to_s
    return @app.call(env) unless guarded?(env, path)

    key = "#{visitor || "unknown"}/#{Time.now.to_i / PERIOD}"
    if STORE.increment(key, 1, expires_in: PERIOD).to_i > LIMIT
      return [429, {"content-type" => "text/plain; charset=utf-8", "retry-after" => (PERIOD - (Time.now.to_i % PERIOD)).to_s},
        ["Too many attempts from your address. Try again in 15 minutes.\n"]]
    end
    status, headers, body = @app.call(env)
    # A redirect is a successful sign-in: it doesn't count.
    STORE.decrement(key, 1, expires_in: PERIOD) if path.include?("sign_in") && [302, 303].include?(status.to_i)
    [status, headers, body]
  end

  private

  # Methods other than GET, so that a _method override can't slip through.
  def guarded?(env, path)
    !%w[GET HEAD OPTIONS].include?(env["REQUEST_METHOD"]) &&
      path.squeeze("/").sub(%r{/+\z}, "").sub(/\.\w+\z/, "").match?(%r{\A/users/(sign_in|password)\z})
  end
end
Rails.application.config.middleware.insert_before 0, RailwayFront

# Browsers remember "https only" for this host alone, not for every subdomain of a custom domain.
Rails.application.config.ssl_options = {hsts: {subdomains: false}}

# Links Errbit builds outside a request (the API's answer, notifications) are https too.
Rails.application.routes.default_url_options[:protocol] = "https"

# Errbit records its own exceptions as errors of an app "Self.Errbit". A broken report sent to the
# API raises one before any API key is checked, so a stranger could fill the database with them.
# Those stay out of it; the sender still gets the error.
module RailwayBrokenReports
  def notify_airbrake(exception)
    path = Airbrake::Rack::RequestStore[:request]&.path.to_s
    super unless path.match?(%r{\A/+(api/+v3|notifier_api)/}i)
  end
end
Errbit::SelfErrorReporter::Middleware.prepend(RailwayBrokenReports)

# Without SMTP_SERVER mail is dropped, with a line in the logs; upstream would answer a password
# request with an error page, because nothing listens on localhost:25.
class RailwayNoDelivery
  def initialize(settings)
    @settings = settings
  end

  def deliver!(_mail)
    Rails.logger.warn("railway: an email wasn't sent, because SMTP_SERVER isn't set")
  end
end
if Errbit::Config.email_delivery_method.blank?
  Rails.application.config.action_mailer.delivery_method = :railway_none
  ActiveSupport.on_load(:action_mailer) do
    add_delivery_method :railway_none, RailwayNoDelivery
    self.delivery_method = :railway_none
  end
end

# ERRBIT_PROBLEM_DESTROY_AFTER_DAYS only takes effect when upstream's cleanup task runs. Run it in
# the web process ten minutes after a start and then daily, when that variable is set.
Rails.application.config.after_initialize do
  days = Errbit::Config.notice_deprecation_days
  if days.present? && defined?(Rails::Server)
    Thread.new do
      sleep 600
      loop do
        Rails.application.executor.wrap do
          count = OutdatedProblemClearer.new.execute
          puts "railway: deleted #{count} errors not seen for #{days} days" if count > 0
        rescue => e
          Rails.logger.error("railway: deleting old errors failed: #{e.class} - #{e.message}")
        end
        sleep 86_400
      end
    end
  end
end
