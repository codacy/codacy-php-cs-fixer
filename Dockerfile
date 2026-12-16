FROM php:8.5-cli AS fixer-metadata

WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    unzip \
    zlib1g \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

RUN curl -sS https://getcomposer.org/installer | php

COPY composer.json composer.lock ./
COPY dev-tools dev-tools

RUN php composer.phar install --no-interaction --no-dev --optimize-autoloader

RUN php dev-tools/dump-fixers.php > fixers-dump.json

FROM sbtscala/scala-sbt:eclipse-temurin-alpine-25.0.4_7_1.13.0_3.8.4 AS doc-generator

WORKDIR /app

COPY build.sbt .
COPY composer.json .
COPY docs /docs
COPY project project
COPY doc-generator doc-generator
COPY --from=fixer-metadata /app/fixers-dump.json /app/fixers-dump.json

RUN sbt 'doc-generator/runMain codacy.phpcsfixer.docsgen.GeneratorMain'

FROM sbtscala/scala-sbt:graalvm-ce-22.3.3-b1-java17_1.12.11_3.8.4 AS builder

ARG TARGETARCH
RUN ARCH=$([ "$TARGETARCH" = "arm64" ] && echo aarch64 || echo amd64) && \
    curl -fsSL -o /tmp/native-image.jar \
      "https://github.com/graalvm/graalvm-ce-builds/releases/download/vm-22.3.3/native-image-installable-svm-java17-linux-${ARCH}-22.3.3.jar" && \
    gu install -L /tmp/native-image.jar && \
    rm /tmp/native-image.jar

WORKDIR /app
COPY build.sbt .
COPY project project
COPY src src

RUN --mount=type=cache,target=/root/.cache/coursier \
    sbt nativeImage

FROM php:8.5-cli

WORKDIR /app

# Set environment variables
ENV COMPOSER_HOME=/app/.composer
ENV COMPOSER_ALLOW_SUPERUSER=1
ENV PATH=${COMPOSER_HOME}/vendor/bin:${PATH}
ENV GPG_KEYS=""

# Update package manager and install necessary packages
RUN apt-get update && apt-get install -y --no-install-recommends \
    curl \
    unzip \
    zlib1g \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# The php image has no php.ini, so assert() stays on and php-cs-fixer's internal assertions fail whole runs
RUN echo "zend.assertions=-1" > "$PHP_INI_DIR/conf.d/zz-codacy.ini"

# Install Composer and packages
RUN curl -sS https://getcomposer.org/installer | php
COPY composer.* ${COMPOSER_HOME}
RUN php composer.phar global install

# Cleanup and miscellaneous
RUN rm -rf /tmp/* && \
    useradd -m -u 2004 docker

# Copy codacy-php-cs-fixer and docs
COPY --chown=docker:docker --from=builder /app/target/native-image/codacy-php-cs-fixer bin/codacy-php-cs-fixer
COPY --chown=docker:docker --from=doc-generator /docs/ /docs/
COPY --chown=docker:docker --from=doc-generator app/docs/ /docs/

WORKDIR /src

USER docker
ENTRYPOINT ["/app/bin/codacy-php-cs-fixer"]