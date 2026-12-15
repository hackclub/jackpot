# syntax=docker/dockerfile:1
# check=error=true;skip=SecretsUsedInArgOrEnv

# This Dockerfile is designed for production, not development. Use with Kamal or build'n'run by hand:
# docker build -t backend .
# docker run -d -p 80:80 -e RAILS_MASTER_KEY=<value from config/master.key> --name backend backend

# Make sure RUBY_VERSION matches the Ruby version in .ruby-version
ARG RUBY_VERSION=4.0.10

# Stage 1: build gems, assets and collect native runtime libraries
FROM dhi.io/ruby:$RUBY_VERSION-dev AS build

WORKDIR /rails

ENV RAILS_ENV="production" \
    BUNDLE_DEPLOYMENT="1" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT="development"

RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y \
      build-essential \
      git \
      libyaml-dev \
      pkg-config \
      libpq-dev \
      libpq5 \
      libvips \
      tzdata && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

COPY Gemfile Gemfile.lock ./
RUN bundle install && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git && \
    bundle exec bootsnap precompile --gemfile

COPY . .

RUN bundle exec bootsnap precompile app/ lib/

RUN SECRET_KEY_BASE_DUMMY=1 ./bin/rails assets:precompile

# The runtime image has no apt or shell, so copy the shared libraries libpq and libvips need
RUN mkdir /deps && \
    for lib in $(ls /usr/lib/*-linux-gnu/libvips.so.42 /usr/lib/*-linux-gnu/libpq.so.5) \
               $(ldd /usr/lib/*-linux-gnu/libvips.so.42 /usr/lib/*-linux-gnu/libpq.so.5 | awk '/=>/ {print $3}' | sort -u); do \
      dir=$(dirname "$(realpath "$lib")"); \
      mkdir -p "/deps$dir" && cp -L "$lib" "/deps$dir/"; \
    done && \
    mkdir -p /deps/usr/share && cp -a /usr/share/zoneinfo /deps/usr/share/ && \
    mkdir -p log tmp storage && chown -R 65532:65532 db log tmp storage

# Stage 2: hardened runtime image (no shell, no package manager, non-root)
FROM dhi.io/ruby:$RUBY_VERSION

WORKDIR /rails

ENV RAILS_ENV="production" \
    BUNDLE_DEPLOYMENT="1" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT="development" \
    BUNDLE_VERSION="system" \
    SOLID_QUEUE_IN_PUMA="1"

COPY --from=build /deps/ /
COPY --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --from=build --chown=65532:65532 /rails /rails

USER 65532:65532

# Entrypoint prepares the database. There is no bash or /usr/bin/env, so scripts run through ruby explicitly.
ENTRYPOINT ["ruby", "/rails/bin/docker-entrypoint"]

EXPOSE 80

HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD ["ruby", "-rnet/http", "-e", "exit(Net::HTTP.get_response(URI('http://127.0.0.1:80/up')).is_a?(Net::HTTPSuccess) ? 0 : 1)"]

CMD ["ruby", "./bin/thrust", "ruby", "./bin/rails", "server"]
