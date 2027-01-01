# syntax=docker/dockerfile:1.7
FROM rust:1.100-bookworm AS build
WORKDIR /app
COPY Cargo.toml Cargo.lock build.rs ./
COPY .cargo ./.cargo
COPY src ./src
COPY database ./database
COPY docs ./docs
# No build cache: Railway only takes a cache mount whose id starts with s/<service id>, which this
# service doesn't have yet. "Deploying" in the README has the lines to add once it does.
RUN cargo build --release --locked && cp target/release/and-encore /usr/local/bin/and-encore

FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --home-dir /app and-encore
WORKDIR /app
COPY --from=build /usr/local/bin/and-encore /app/and-encore
COPY --chown=and-encore:and-encore storage ./storage
ENV APP_ENV=production APP_DEBUG=false SERVER_HOST=0.0.0.0 LOG_CHANNEL=stderr LOG_FORMAT=json \
    SERVER_SHUTDOWN_TIMEOUT=25
USER and-encore
EXPOSE 8000
CMD ["sh", "-c", "SERVER_PORT=${PORT:-8000} exec /app/and-encore"]
