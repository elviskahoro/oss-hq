# Issues filed to hotdata-dev

Filed by @elviskahoro. Open ones are in [`watched-issues.json`](https://github.com/elviskahoro/confingy/blob/main/watched-issues.json) (elviskahoro/confingy); ClickStack mirrors are in elviskahoro/ClickStack.

| Repo | # | State | Title | ClickStack mirror |
|---|---|---|---|---|
| hotdata-dev/cli | [#410](https://github.com/hotdata-dev/cli/issues/410) | open | clickhouse dialect: SEMI, ANTI and ASOF joins are unsupported |  |
| hotdata-dev/cli | [#409](https://github.com/hotdata-dev/cli/issues/409) | open | clickhouse dialect: -OrNull/-If/-Array aggregate combinators and sumMap are not mapped |  |
| hotdata-dev/cli | [#408](https://github.com/hotdata-dev/cli/issues/408) | open | clickhouse dialect: array param in IN (...) fails type coercion (Utf8View vs List(Utf8View)) |  |
| hotdata-dev/cli | [#396](https://github.com/hotdata-dev/cli/issues/396) | open | Feature request: PromQL support (query endpoint or ClickHouse-dialect prometheusQuery) | [#26](https://github.com/elviskahoro/ClickStack/issues/26) |
| hotdata-dev/cli | [#395](https://github.com/hotdata-dev/cli/issues/395) | open | clickhouse dialect: array functions used for histogram percentiles are missing (sumForEach, arrayCumSum, array arithmetic, arrayWithConstant, sumMap, arrayFirstIndex lambda) and cityHash64(array) returns a struct | [#24](https://github.com/elviskahoro/ClickStack/issues/24) |
| hotdata-dev/cli | [#394](https://github.com/hotdata-dev/cli/issues/394) | open | clickhouse dialect: indexHint() is not mapped (and _part/_part_offset virtual columns do not exist) | [#10](https://github.com/elviskahoro/ClickStack/issues/10) |
| hotdata-dev/cli | [#393](https://github.com/hotdata-dev/cli/issues/393) | open | databases load: a Parquet column with an empty name returns an opaque 500 'An internal server error occurred' | [#9](https://github.com/elviskahoro/ClickStack/issues/9) |
| hotdata-dev/cli | [#392](https://github.com/hotdata-dev/cli/issues/392) | open | ALIAS and MATERIALIZED computed columns (and views) have no equivalent; ClickStack reads them | [#8](https://github.com/elviskahoro/ClickStack/issues/8) |
| hotdata-dev/cli | [#391](https://github.com/hotdata-dev/cli/issues/391) | open | clickhouse dialect: hasAny/hasAll/hasSubstr and functional operators (divide, plus, minus, multiply, negate) are not mapped | [#7](https://github.com/elviskahoro/ClickStack/issues/7) |
| hotdata-dev/cli | [#390](https://github.com/hotdata-dev/cli/issues/390) | open | clickhouse dialect: parametric aggregate-state combinators fail to parse (quantileMerge(0.95)(x), histogramMerge(20)(x), *MergeIf) | [#6](https://github.com/elviskahoro/ClickStack/issues/6) |
| hotdata-dev/cli | [#389](https://github.com/hotdata-dev/cli/issues/389) | open | clickhouse dialect: tuple positional access (x.1/x.2) and lambdas are unsupported (histogram/percentile metrics) | [#5](https://github.com/elviskahoro/ClickStack/issues/5) |
| hotdata-dev/cli | [#388](https://github.com/hotdata-dev/cli/issues/388) | open | clickhouse dialect: bitAnd/bitOr/bitXor and other bit functions are not mapped (Invalid function 'bitand') | [#4](https://github.com/elviskahoro/ClickStack/issues/4) |
| hotdata-dev/cli | [#387](https://github.com/hotdata-dev/cli/issues/387) | open | Map(K,V): CREATE TABLE type and mapContains() unsupported (Parquet Map columns work) | [#3](https://github.com/elviskahoro/ClickStack/issues/3) |
| hotdata-dev/cli | [#386](https://github.com/hotdata-dev/cli/issues/386) | open | clickhouse dialect: LIMIT n BY loses identifier case | [#2](https://github.com/elviskahoro/ClickStack/issues/2) |
| hotdata-dev/cli | [#385](https://github.com/hotdata-dev/cli/issues/385) | open | clickhouse dialect: ORDER BY ... WITH FILL is unsupported | [#1](https://github.com/elviskahoro/ClickStack/issues/1) |
| hotdata-dev/cli | [#383](https://github.com/hotdata-dev/cli/issues/383) | open | databases fork returns "An internal server error occurred" with no cause or request ID |  |
| hotdata-dev/hotdata-dlt-destination | [#56](https://github.com/hotdata-dev/hotdata-dlt-destination/issues/56) | closed | credentials.api_key stays None following the README quickstart (env-var-only); api_key=/workspace_id= kwargs silently ignored |  |
| hotdata-dev/hotdata-dlt-destination | [#55](https://github.com/hotdata-dev/hotdata-dlt-destination/issues/55) | open | Create/upload/query-scoped API keys can't bootstrap a managed database (resolve-before-create requires read access) |  |
| hotdata-dev/hotdata-ibis | [#18](https://github.com/hotdata-dev/hotdata-ibis/issues/18) | open | README: clarify catalog/schema addressing, upload sync, and entry-point registration |  |
| hotdata-dev/sdk-python | [#56](https://github.com/hotdata-dev/sdk-python/issues/56) | closed | Configuration: add sandbox_id= kwarg → X-Sandbox-Id (sibling to the existing session_id=) |  |
| hotdata-dev/sdk-python | [#44](https://github.com/hotdata-dev/sdk-python/issues/44) | closed | Default host https://app.hotdata.dev 404s on /v1/files — should be https://api.hotdata.dev |  |
| hotdata-dev/sdk-python | [#43](https://github.com/hotdata-dev/sdk-python/issues/43) | closed | No first-class X-Sandbox-Id / X-Session-Id config — callers must manage default headers |  |
| hotdata-dev/sdk-python | [#42](https://github.com/hotdata-dev/sdk-python/issues/42) | closed | Configuration(api_key={"WorkspaceId": ...}) is silently ignored on workspace-scoped ops |  |
| hotdata-dev/sdk-python | [#41](https://github.com/hotdata-dev/sdk-python/issues/41) | closed | UploadsApi.upload_file request_body typed as List[int] — unusable for real files |  |
| hotdata-dev/sdk-python | [#40](https://github.com/hotdata-dev/sdk-python/issues/40) | closed | Sandboxes endpoints (/v1/sandboxes) missing from OpenAPI spec / generated SDK |  |
