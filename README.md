# Deploy and Host Errbit on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/errbit?referralCode=sLjDXb&utm_medium=integration&utm_source=button&utm_campaign=errbit)

[Errbit](https://github.com/errbit/errbit) is an open-source error tracker that speaks the Airbrake API: your apps send their exceptions to it with the Airbrake libraries you can install today, and it groups them, counts them, keeps the backtraces and tells you when something new breaks. This template runs the official image, pinned to a release, with MongoDB, and creates your admin account on the first boot.

## About Hosting Errbit

- **No default login.** Upstream's setup prints the admin password to the logs. Here the admin is created from `ERRBIT_ADMIN_EMAIL` and the generated `ERRBIT_ADMIN_PASSWORD`, the password never appears in a log, and there is no public sign-up: you add people yourself.
- **Two services.** Errbit has a public HTTPS domain. MongoDB is reachable only inside the project, with a generated password, and keeps its data on a volume.
- **A first boot that survives an interruption.** The database user, the indexes and the admin are created before Errbit opens its port, and a first boot that is cut short carries on at the next one.
- **A clear page instead of a crash loop.** If a variable is wrong, or MongoDB doesn't answer or refuses the password, the domain says what to fix, and Errbit starts by itself once MongoDB is back.

## Common Use Cases

- Collecting exceptions from your own Rails, Ruby, JavaScript, PHP or Python apps on your own server
- Replacing a hosted Airbrake plan without changing the code that reports errors
- One place for a team to see which errors are new, how often they happen, and which are resolved
- Error tracking for data that shouldn't leave your infrastructure

## Dependencies for Errbit Hosting

- MongoDB (included)
- An Airbrake-compatible library in the apps you want to watch

### Deployment Dependencies

- [Errbit on GitHub](https://github.com/errbit/errbit)
- [Errbit's settings](https://github.com/errbit/errbit/blob/main/docs/configuration.md)
- [Template source on GitHub](https://github.com/two-workspaces/errbit)

### Implementation Details

**Sign in.** Set `ERRBIT_ADMIN_EMAIL` to your address before deploying. When the deploy is done, open the Errbit service's domain and sign in with it and `ERRBIT_ADMIN_PASSWORD` from the service's **Variables** tab. A password you change in Errbit stays changed; giving the variable a new value resets it, which also helps if you are locked out.

**Send errors.** Add an app in Errbit: its page shows the API key and the settings to copy. For Ruby and Rails with the `airbrake` gem:

```ruby
Airbrake.configure do |c|
  c.host = "https://your-errbit-domain"
  c.project_id = 1            # any number: Errbit goes by the key
  c.project_key = "API_KEY"
  c.performance_stats = false # Errbit takes errors only
  c.remote_config = false
end
```

Other Airbrake libraries take the same three settings. Without a library, `POST` JSON to `/api/v3/projects/1/notices?key=API_KEY`. Reports over 10 MB are refused; `MAX_REQUEST_BODY` (bytes) changes that.

**People.** Add users under **Users**. After ten failed sign-ins within 15 minutes, an address has to wait.

**Email.** Errbit emails watchers of an app at the 1st, 10th and 100th report of an error (`ERRBIT_EMAIL_AT_NOTICES`). Set `SMTP_SERVER`, `SMTP_PORT`, `SMTP_USERNAME`, `SMTP_PASSWORD` and `ERRBIT_EMAIL_FROM`. [Railway allows outbound SMTP on the Pro plan and up](https://docs.railway.com/networking/outbound-networking). Without SMTP, use Slack or a webhook under each app's notification settings.

**Sign in with GitHub or Google.** Off until you set `GITHUB_CLIENT_ID` and `GITHUB_SECRET`, or `GOOGLE_CLIENT_ID` and `GOOGLE_SECRET`. With `GOOGLE_AUTO_PROVISION=true`, also set `GOOGLE_AUTHORIZED_DOMAINS`: otherwise anyone with a Google account can get in.

**Old errors.** Errbit keeps everything. Set `ERRBIT_PROBLEM_DESTROY_AFTER_DAYS` to delete errors not seen for that many days, once a day.

**Custom domain.** Add it to the Errbit service, then set `ERRBIT_HOST` to it, without `https://`.

**Memory.** Measured on Railway: at rest Errbit and MongoDB use about 0.25 GB each. Both also run with 0.5 GB per service: 4,272 error reports in 90 seconds, with people browsing at the same time, were all stored, half of them within 0.25 seconds. MongoDB's cache follows the memory limit of its service (96 to 256 MB): raise the limit to 1 GB as your history grows.

**Backups.** Everything is in MongoDB. Turn on [volume backups](https://docs.railway.com/volumes/backups) for its volume.

## Why Deploy Errbit on Railway?

Railway gives Errbit an HTTPS address your apps can report to, keeps MongoDB on a private network, and redeploys without losing the errors you collected. There is no per-event price: you pay for the memory and storage the two services use.

This is an independent community template, not affiliated with the Errbit project. The wrapper is MIT licensed; Errbit is MIT licensed too.
