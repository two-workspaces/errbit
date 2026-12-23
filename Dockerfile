# Errbit from its official image, pinned, with a thin start script for Railway.
# Bump the tag to upgrade; Errbit has no migrations, and missing indexes are added on boot.
FROM errbit/errbit:0.11.7

COPY --chown=1000:1000 railway/ /rails/railway/
COPY --chown=1000:1000 railway/initializer.rb /rails/config/initializers/railway.rb
COPY --chown=1000:1000 railway/railway.rake /rails/lib/tasks/railway.rake

# Settings that are the same for every deploy; the template's variables hold the rest.
#   MAX_REQUEST_BODY  Thruster refuses bodies over 10 MB: the error API reads them into memory
#                     before it looks at the API key, so anyone could fill a small container
#   LOG_REQUESTS      Thruster would write every request with its query, and API keys travel there
#   CACHE_SIZE        16 MB for Thruster's cache of scripts and styles, instead of 64
#   RAILS_LOG_LEVEL   at "info" Rails writes every reported error, user data included, to the logs
ENV MAX_REQUEST_BODY=10485760 \
    LOG_REQUESTS=false \
    CACHE_SIZE=16777216 \
    RAILS_LOG_LEVEL=warn

# Upstream's entrypoint stays: it turns on jemalloc.
CMD ["ruby", "/rails/railway/start.rb"]
