# OpenSearch as an app template for Platform.sh

This project provides a starter kit to run **OpenSearch 3.x as an application**
hosted on Platform.sh.

This is **not** a managed service. Platform.sh does not manage, patch, back up or
support it. It is treated as your own code, and **you are responsible for it**.

## Why run OpenSearch as an app?

This template targets a customer that needs the following plugins:

| Plugin              | How it is provided                                   |
| ------------------- | ---------------------------------------------------- |
| `opensearch-knn`    | **Bundled** in the standard OpenSearch distribution  |
| `neural-search`     | **Bundled** in the standard OpenSearch distribution  |
| `analysis-icu`      | Installed at build time (`opensearch-plugin install`)|
| `analysis-phonetic` | Installed at build time (`opensearch-plugin install`)|

Because `opensearch-knn` ships inside the distribution tarball, running
OpenSearch as an app side-steps the current managed-service `opensearch-knn`
issue and unblocks the customer in the meantime.

## How it works

- `.platform.app.yaml`
  - **build hook** downloads and verifies the OpenSearch `3.7.0` Linux x64
    tarball, extracts it into the application root (keeping the bundled JDK),
    installs `analysis-icu` and `analysis-phonetic`, and stages a baseline
    configuration in `config-init`.
  - **deploy hook** copies the baseline config into the writable `/config`
    mount and computes a JVM heap size (~50% of the container memory, capped at
    31 GB) into `config/jvm.options.d/heap.options`.
  - **start command** launches OpenSearch in the foreground, listening on the
    Platform.sh-assigned `$PORT`.
- `.platform/routes.yaml` exposes the OpenSearch HTTP API at the default domain.
- `.platform/services.yaml` is empty — there is no managed service.

The baseline configuration appended to `opensearch.yml` sets single-node
discovery (which skips the production bootstrap checks that cannot be satisfied
on Platform.sh), points `path.data`/`path.logs` at the mounts, and disables the
bundled security plugin.

## Resource requirements

OpenSearch needs a lot of memory. Use an **XLarge plan or larger**. If the
container has less than 768 MB the deploy hook prints a warning.

Raise the `disk` value in `.platform.app.yaml` to match the customer's expected
index size.

## SECURITY

> **This template is not intended for production.**
> The bundled security plugin is disabled (`plugins.security.disabled: true`),
> so there is **no authentication, authorization or TLS** on the OpenSearch HTTP
> layer. OpenSearch is only reachable through the Platform.sh router on the
> internal grid. If you need authentication, enable and configure the OpenSearch
> security plugin (users, roles, and TLS certificates) before exposing it.

## Upgrading the OpenSearch version

Change `OPENSEARCH_VERSION` in the build hook of `.platform.app.yaml`. Plugin
versions are resolved automatically from the distribution.
