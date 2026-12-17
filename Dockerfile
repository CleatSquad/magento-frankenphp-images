#syntax=docker/dockerfile:1.4
# Dockerfile for Magento FrankenPHP
# Supports base and dev build targets
#
# Build examples:
#   docker build --target base -t magento-frankenphp:base .
#   docker build --target dev -t magento-frankenphp:dev .

ARG PHP_VERSION=8.4
ARG FRANKENPHP_VERSION=1.14.2

# PHP 8.6: no stable PECL release builds yet (checked Dec 2026: redis 6.3.0
# and apcu 5.1.28 fail to compile, xdebug 3.5 refuses PHP >= 8.6), so 8.6
# pins the first versions that do. Move them to stable releases when out.
# apcu: the "Release 5.1.29" commit (pecl rejects master's 5.1.29-dev).
ARG PHP86_REDIS=redis-6.4.0RC3
ARG PHP86_APCU=krakjoe/apcu@66300e28647c16fef7672a5add532f4262b23a75
ARG PHP86_XDEBUG=xdebug-3.6.0alpha1

FROM dunglas/frankenphp:${FRANKENPHP_VERSION}-php${PHP_VERSION} AS base
LABEL maintainer="Mohamed El Mrabet <contact@cleatsquad.dev>"

# Combine package installation and cleanup in a single layer.
# apt-get upgrade pulls in Debian security patches for packages already in
# the base frankenphp image (e.g. perl) that a plain install wouldn't touch.
RUN apt-get update && \
    apt-get upgrade -y && \
    apt-get install -y --no-install-recommends \
      cron \
      libfreetype6-dev \
      libicu-dev \
      libjpeg62-turbo-dev \
      libpng-dev \
      libwebp-dev \
      libxslt1-dev \
      zip \
      acl \
      libnss3-tools \
      curl \
      unzip \
      default-mysql-client \
      gosu \
      gettext-base \
    && rm -rf /var/lib/apt/lists/*

# Note: gettext-base provides envsubst used in entrypoint scripts for Xdebug config

# PHP 8.6 images no longer bundle PEAR/pecl, and install-php-extensions'
# own PEAR bootstrap (from pear.php.net) installs nothing there, so the PECL
# modules (redis, apcu, xdebug) fail with "pecl: not found". Install PEAR
# from the official pear/pearweb_phars repo, pinned, when it is missing.
ARG PEAR_PHAR_COMMIT=72aa5f771f56aaf826641b21159453f993e44450
ARG PEAR_PHAR_SHA256=a71349da29f1a6e3f0792695b167e582375a93c70c0e9d35e7c4675697c5f039

ARG PHP86_REDIS
ARG PHP86_APCU
# Install PHP extensions in one step
RUN set -eux; \
    case "$(php -r 'echo PHP_MAJOR_VERSION, ".", PHP_MINOR_VERSION;')" in \
      8.6) pecl_modules="${PHP86_REDIS} ${PHP86_APCU}" ;; \
      *) pecl_modules="redis apcu" ;; \
    esac; \
    if ! command -v pecl >/dev/null; then \
      curl -fsSL -o /tmp/install-pear-nozlib.phar \
        "https://raw.githubusercontent.com/pear/pearweb_phars/${PEAR_PHAR_COMMIT}/install-pear-nozlib.phar"; \
      echo "${PEAR_PHAR_SHA256}  /tmp/install-pear-nozlib.phar" > /tmp/pear.sha256; \
      sha256sum -c /tmp/pear.sha256; \
      php -n -dshort_open_tag=0 -dopen_basedir= -derror_reporting=1803 -dmemory_limit=-1 \
        /tmp/install-pear-nozlib.phar -d "$(php-config --prefix)/lib/php" -b "$(php-config --prefix)/bin"; \
      rm -f /tmp/install-pear-nozlib.phar /tmp/pear.sha256; \
      command -v pecl; \
    fi; \
    install-php-extensions \
      bcmath \
      gd \
      intl \
      mbstring \
      opcache \
      pdo_mysql \
      soap \
      xsl \
      zip \
      sockets \
      ftp \
      sodium \
      ${pecl_modules} \
    && true

# Copy composer from official image
COPY --from=composer:2 /usr/bin/composer /usr/bin/composer

# Set up app dir and ownership
RUN usermod -u 1000 www-data && groupmod -g 1000 www-data
RUN mkdir -p /etc/caddy /data/caddy /var/www/html /var/www/.composer /etc/php \
    && chown -R www-data:www-data /var/www /data /etc/caddy /config/caddy \
    && chown root:root /etc/php

COPY --chown=www-data:www-data common/Caddyfile.template /etc/caddy/Caddyfile.template
COPY --chown=www-data:www-data common/health.php /var/www/html/pub/health.php
COPY common/entrypoint-base.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

# Copy PHP configuration from common
COPY common/conf/app.ini /usr/local/etc/php/conf.d/zz-app.ini
COPY common/conf/opcache.ini /usr/local/etc/php/conf.d/zz-opcache.ini

ENV CADDY_LOG_OUTPUT=stdout \
    COMPOSER_ALLOW_SUPERUSER=0 \
    COMPOSER_HOME=/var/www/.composer

WORKDIR /var/www/html

USER www-data

EXPOSE 80
EXPOSE 443
EXPOSE 443/udp
EXPOSE 2019

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

# Comprehensive healthcheck using custom endpoint
HEALTHCHECK --interval=30s --timeout=10s --start-period=60s --retries=3 \
    CMD curl -f http://localhost/health.php || exit 1

FROM base AS dev

# The dev entrypoint needs root at startup to remap www-data to the host's
# UID/GID and install mkcert's CA, then drops to www-data via gosu before
# starting FrankenPHP (see common/entrypoint-dev.sh) -- the same pattern used
# by official images like postgres/mysql. The dev image is never used as a
# production runtime target, only the base target is.
# trivy:ignore:AVD-DS-0002
USER root

RUN apt-get update && apt-get upgrade -y && apt-get install -y --no-install-recommends \
    git \
    mkcert \
 && apt-get clean && rm -rf /var/lib/apt/lists/*

# Copy PHP dev configuration from common
COPY common/conf/disable-opcache.ini /usr/local/etc/php/conf.d/zz-opcache.ini

ARG PHP86_XDEBUG
RUN set -eux; \
    case "$(php -r 'echo PHP_MAJOR_VERSION, ".", PHP_MINOR_VERSION;')" in \
      8.6) install-php-extensions "${PHP86_XDEBUG}" ;; \
      *) install-php-extensions xdebug ;; \
    esac

RUN curl -L -o /usr/local/bin/mhsendmail \
    https://github.com/mailhog/mhsendmail/releases/download/v0.2.0/mhsendmail_linux_amd64 \
 && chmod +x /usr/local/bin/mhsendmail

# Copy remaining PHP dev configuration
COPY common/conf/mail.ini /usr/local/etc/php/conf.d/zz-mail.ini
COPY common/conf/xdebug.ini /usr/local/etc/php/conf.d/zz-xdebug.ini

COPY common/entrypoint-dev.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

ENV SENDMAIL_PATH=/usr/local/bin/mhsendmail \
    MAGENTO_RUN_MODE=developer \
    ENABLE_SSL_DEV=true \
    XDEBUG_MODE=debug \
    XDEBUG_CLIENT_HOST=host.docker.internal \
    XDEBUG_CLIENT_PORT=9003 \
    XDEBUG_START_WITH_REQUEST=trigger \
    XDEBUG_IDEKEY=PHPSTORM
