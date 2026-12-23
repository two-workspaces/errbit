# frozen_string_literal: true

require "bcrypt"

# One boot step for Railway: the indexes, then the administrator, before anything listens. Every
# part can be repeated, so a first boot that is killed half-way goes on at the next one.
# Exit codes for railway/start.rb: 0 done, 3 a variable needs a fix, 4 MongoDB isn't there yet.
namespace :railway do
  # A fixed ID, so that two copies starting at the same time can't create two administrators.
  FIRST_ADMIN = BSON::ObjectId.from_string("000000000000000000000001")

  task setup: :environment do
    begin
      Mongoid.default_client.database.command(ping: 1)
    rescue Mongo::Auth::Unauthorized
      leave 4, "MongoDB refused the password",
            "MongoDB at %host% refused the user or password in MONGO_URL. Put the template's references back.\n" \
            "MongoDB keeps the password of its first start: changing the variable there later doesn't change it."
    rescue Mongo::Error => e
      warn "railway: #{e.class}" if ENV["RAILWAY_SETUP_DEBUG"]
      leave 4, "MongoDB is not answering",
            "Errbit can't reach MongoDB at %host% (MONGO_URL). Check that the MongoDB service is running.\n" \
            "Errbit starts by itself once it answers."
    end

    begin
      Mongoid::Tasks::Database.create_indexes
    rescue Mongo::Error::OperationFailure => e
      # An index of the same name with other options, say in a restored database: Errbit still works.
      warn "railway: an index could not be created: #{e.message}"
    end

    admin
  end

  def leave(code, title, body)
    File.write("/tmp/railway-notice", "#{title}\n#{body}")
    exit code
  end

  def admin
    password = ENV["ERRBIT_ADMIN_PASSWORD"].to_s
    email = ENV["ERRBIT_ADMIN_EMAIL"].to_s.strip.downcase
    state = Mongoid.default_client[:railway_state]
    applied = state.find(_id: "admin_password").first&.fetch("digest", nil)

    if !User.exists?
      user = User.new(name: "Admin", email: email, password: password, password_confirmation: password)
      user.id = FIRST_ADMIN
      user.username = ENV["ERRBIT_ADMIN_USER"].presence || "admin" if Errbit::Config.user_has_username
      user.admin = true
      begin
        if user.save
          puts "railway: created the administrator #{email} (password: ERRBIT_ADMIN_PASSWORD)"
        elsif !User.exists? # it does when another copy was faster
          refuse(user)
        end
      rescue Mongo::Error::OperationFailure => e
        raise unless e.code == 11_000 # another copy was faster
      end
    elsif applied && BCrypt::Password.new(applied) != password
      # A new value in the variable is a password reset, for owners without email set up.
      user = User.where(email: email).first || User.where(admin: true).asc(:_id).first
      if user
        user.password = user.password_confirmation = password
        refuse(user) unless user.save
        puts "railway: ERRBIT_ADMIN_PASSWORD changed: it is the password of #{user.email} now"
      end
    end
    return if applied && BCrypt::Password.new(applied) == password

    state.find(_id: "admin_password").replace_one({digest: BCrypt::Password.create(password, cost: 10).to_s}, upsert: true)
  end

  def refuse(user)
    names = {email: "ERRBIT_ADMIN_EMAIL", password: "ERRBIT_ADMIN_PASSWORD", username: "ERRBIT_ADMIN_USER"}
    leave 3, user.errors.map { |e| "#{names.fetch(e.attribute, e.attribute)} #{e.message}" }.uniq.join("; "),
          "The first administrator is created from ERRBIT_ADMIN_EMAIL and ERRBIT_ADMIN_PASSWORD. Correct the variable; no account has been created yet."
  end
end
