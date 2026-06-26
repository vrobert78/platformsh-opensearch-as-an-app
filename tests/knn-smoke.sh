#!/usr/bin/env bash
#
# Functional smoke test for opensearch-knn (and a sanity check of analysis-icu
# / analysis-phonetic / neural-search being loaded).
#
# WHY THIS EXISTS
#   The knn plugin can *load* fine yet fail the moment you actually build and
#   search a vector index, because the native JNI libraries (faiss/nmslib) are
#   only loaded at index-build / search time -- not at plugin init. A "plugin
#   listed in _cat/plugins" check is therefore NOT enough. This test creates a
#   real knn_vector index, indexes vectors, force-merges (so the native graph
#   is actually built), and runs a knn query, asserting that hits come back.
#
# USAGE
#   On the OpenSearch container (PORT is set there):
#       bash tests/knn-smoke.sh
#   From your laptop against the deployed app:
#       upsun ssh -- 'bash -s' < tests/knn-smoke.sh
#   Against an arbitrary endpoint:
#       OPENSEARCH_URL=http://user:pass@host:9200 bash tests/knn-smoke.sh
#
# Exits non-zero if any engine fails, so it is safe to use in CI.

set -uo pipefail

B="${OPENSEARCH_URL:-localhost:${PORT:-9200}}"
CT=(-H 'Content-Type: application/json')
fail=0

echo "Target: $B"
echo "===== OpenSearch info ====="
curl -s "$B" | grep -E '"number"|"distribution"' || true
echo
echo "===== loaded plugins (required ones) ====="
curl -s "$B/_cat/plugins?h=component,version" \
  | grep -Ei 'knn|neural|analysis-icu|analysis-phonetic' || echo "  (none matched!)"
echo
echo "===== knn circuit breaker / native stats ====="
curl -s "$B/_plugins/_knn/stats?pretty" | grep -E 'circuit_breaker_triggered|knn_query_requests|script_query_requests' || true
echo

test_engine () {
  local engine="$1" idx="knn-smoke-$1"
  echo "############################################################"
  echo "### ENGINE: $engine"
  echo "############################################################"
  curl -s -X DELETE "$B/$idx" >/dev/null 2>&1

  local code
  code=$(curl -s -o /tmp/knn_create.$$ -w '%{http_code}' -X PUT "$B/$idx" "${CT[@]}" -d '{
    "settings": {"index": {"knn": true}},
    "mappings": {"properties": {"v": {"type":"knn_vector","dimension":3,
      "method":{"name":"hnsw","space_type":"l2","engine":"'"$engine"'"}}}}}')
  echo "create index: HTTP $code"
  if [ "$code" != 200 ]; then
    echo "  -> create failed:"; cat /tmp/knn_create.$$; echo; rm -f /tmp/knn_create.$$
    fail=1; return
  fi
  rm -f /tmp/knn_create.$$

  # Index 3 vectors as individual documents (robust; avoids _bulk ndjson quoting).
  local i vec ok=0
  for i in 1 2 3; do
    case $i in 1) vec='[1.0,1.0,1.0]';; 2) vec='[2.0,2.0,2.0]';; 3) vec='[5.0,5.0,5.0]';; esac
    code=$(curl -s -o /dev/null -w '%{http_code}' -X PUT "$B/$idx/_doc/$i" "${CT[@]}" -d '{"v":'"$vec"'}')
    [ "$code" = 200 ] || [ "$code" = 201 ] && ok=$((ok+1)) || echo "  doc $i index: HTTP $code"
  done
  echo "indexed $ok/3 vectors"

  # Force the native vector graph to be built, then refresh so it is searchable.
  curl -s -o /dev/null -X POST "$B/$idx/_refresh"
  curl -s -o /dev/null -X POST "$B/$idx/_forcemerge?max_num_segments=1"
  curl -s -o /dev/null -X POST "$B/$idx/_refresh"

  # knn query: nearest neighbours of [1,1,1] -- expect doc 1 first.
  local body hits top
  body=$(curl -s -X POST "$B/$idx/_search" "${CT[@]}" -d '{
    "size":2,"query":{"knn":{"v":{"vector":[1.0,1.0,1.0],"k":2}}}}')
  hits=$(echo "$body" | grep -o '"value":[0-9]*' | head -1 | grep -o '[0-9]*')
  top=$(echo "$body" | grep -o '"_id":"[0-9]*"' | head -1)
  echo "knn search: ${hits:-0} hit(s), nearest = ${top:-none}"

  if [ "${hits:-0}" -ge 1 ]; then
    echo "PASS ($engine): knn vector search returned results"
  else
    echo "FAIL ($engine): no hits -- knn search did not work"
    echo "  response: $body"
    fail=1
  fi
  curl -s -X DELETE "$B/$idx" >/dev/null 2>&1
  echo
}

# lucene = pure-Java engine; faiss = native engine (the one that surfaces
# native-library load failures). nmslib is deprecated since OpenSearch 3.0 and
# is intentionally not tested.
for e in lucene faiss; do
  test_engine "$e"
done

if [ "$fail" -eq 0 ]; then
  echo "===== RESULT: ALL KNN ENGINES PASSED ====="
else
  echo "===== RESULT: FAILURES DETECTED (see above) ====="
fi
exit "$fail"
