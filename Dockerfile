# syntax=docker/dockerfile:1
# check=error=true

# This Dockerfile is designed for production, not development. Use with Kamal or build'n'run by hand:
# docker build -t cluster_plots .
# docker run -d -p 80:80 -e RAILS_MASTER_KEY=<value from config/master.key> --name cluster_plots cluster_plots

# For a containerized dev environment, see Dev Containers: https://guides.rubyonrails.org/getting_started_with_devcontainer.html

# Make sure RUBY_VERSION matches the Ruby version in .ruby-version
ARG RUBY_VERSION=4.0.10
FROM docker.io/library/ruby:$RUBY_VERSION-slim AS base

# Rails app lives here
WORKDIR /rails

# Install base packages
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y curl wget libjemalloc2 libvips sqlite3 libyaml-dev && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# Install Python 3.13
RUN apt-get update -qq && apt-get install -y python3.13 python3.13-dev python3-pip

RUN echo "alias python=python3.13" >> ~/.bash_aliases
RUN echo "alias pip=pip3" >> ~/.bash_aliases
RUN . ~/.bash_aliases
RUN ln -s /usr/bin/python3 /usr/bin/python

# Set production environment
ENV RAILS_ENV="production" \
    BUNDLE_DEPLOYMENT="1" \
    BUNDLE_PATH="/usr/local/bundle" \
    BUNDLE_WITHOUT="development"

# Throw-away build stage to reduce size of final image
FROM base AS build

# Install packages needed to build gems
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y build-essential git pkg-config && \
    rm -rf /var/lib/apt/lists /var/cache/apt/archives

# Install application gems
COPY Gemfile Gemfile.lock ./
RUN bundle install && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache "${BUNDLE_PATH}"/ruby/*/bundler/gems/*/.git && \
    bundle exec bootsnap precompile --gemfile

# Copy application code
COPY . .

# Precompile bootsnap code for faster boot times
RUN bundle exec bootsnap precompile app/ lib/

# Precompiling assets for production without requiring secret RAILS_MASTER_KEY
RUN SECRET_KEY_BASE_DUMMY=1 ./bin/rails assets:precompile

## Compile CEFLIB
# Build core C library
WORKDIR /rails/libext/CEFLIB/LIB
RUN ../build clean raz all
WORKDIR /rails/libext/CEFLIB/C
RUN ../build clean raz all
# Build Python library
WORKDIR /rails/libext/CEFLIB/PYTHON
RUN pip install --break-system-packages --root-user-action ignore -r requirements-ceflib.txt
RUN ../build clean raz all


# Final stage for app image
FROM base

# Copy the compiled CEFLIB library
COPY --from=build /rails/libext/CEFLIB/PYTHON/*.so /rails/libext/
RUN rm -rf /rails/libext/CEFLIB

# Copy built artifacts: gems, application
COPY --from=build "${BUNDLE_PATH}" "${BUNDLE_PATH}"
COPY --from=build /rails /rails

# Install Python dependencies
RUN pip install --break-system-packages --root-user-action ignore -r ./libext/requirements.txt

# Run and own only the runtime files as a non-root user for security
RUN groupadd --system --gid 1000 rails && \
    useradd rails --uid 1000 --gid 1000 --create-home --shell /bin/bash && \
    chown -R rails:rails db log storage tmp libext
USER 1000:1000

# Entrypoint prepares the database.
ENTRYPOINT ["/rails/bin/docker-entrypoint"]

# Start server via Thruster by default, this can be overwritten at runtime
EXPOSE 80
CMD ["./bin/thrust", "./bin/rails", "server"]
