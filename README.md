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

## opensearch-knn native libraries (important — read this)

> **TL;DR** — `opensearch-knn` looks installed and healthy, then crashes the
> whole node with `UnsatisfiedLinkError` the first time anyone runs a vector
> search. The fix is one line: put the plugin's library folder on
> `LD_LIBRARY_PATH` (done in the `start` command). The native libraries are
> **not** missing — the JVM just isn't told where to find them.

### Symptom

The node dies with a **fatal** error the instant a `knn_vector` index is built
or searched with the `faiss` (or `nmslib`) engine:

```
java.lang.UnsatisfiedLinkError: no opensearchknn_faiss_avx2 in java.library.path:
  /usr/java/packages/lib:/usr/lib64:/lib64:/lib:/usr/lib
```

This is deceptive: the plugin shows up in `_cat/plugins`, indices create
successfully, and the `lucene` engine works — so everything *looks* fine until
the native engine is actually used in anger.

### Cause (plain language)

The fast vector math in knn is done by native C/C++ libraries (the `.so` files
in `plugins/opensearch-knn/lib/`), which Java loads at search time. Those files
are present and complete, but the runtime can't locate them, for two reasons:

1. **The folder they live in isn't on the JVM's library search path.** Java only
   searches `java.library.path`, whose default (above) does not include the
   plugin's `lib/` directory.
2. **The libraries' own built-in search hint points nowhere useful.** Each `.so`
   carries a compiled-in `RPATH` (a "look here for my dependencies" hint), but
   it points at a temporary folder on the *build* machine
   (`/tmp/.../k-NN/jni/build/release`) that does not exist at runtime — so even
   the inter-library dependency (`libopensearchknn_util.so`) can't be resolved.

> Note: this is **not** the same as
> [k-NN#2643](https://github.com/opensearch-project/k-NN/issues/2643), where the
> Maven-published plugin zip was actually *missing* the `.so` files. In the
> official OpenSearch distribution the files are all there; only the search path
> needs fixing. Nothing has to be downloaded manually.

### Fix

The `start` command exports:

```sh
export LD_LIBRARY_PATH="$OPENSEARCH_HOME/plugins/opensearch-knn/lib:$LD_LIBRARY_PATH"
```

The JVM builds `java.library.path` from `LD_LIBRARY_PATH`, so this single setting
fixes **both** problems at once: Java can now find the library by name, and the
dynamic linker can resolve that library's own dependencies.

### How to verify (don't trust `_cat/plugins`)

A plugin-list check is not enough — it passes even when knn is broken. Use the
included functional test, which builds and searches a real vector index per
engine and asserts that results come back:

```sh
# from your machine, against the deployed app:
upsun ssh -- 'bash -s' < tests/knn-smoke.sh
```

It exits non-zero on failure, so run it after any version bump or base-image
change.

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
