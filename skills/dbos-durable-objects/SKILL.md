---
name: dbos-durable-objects
description: Use when designing, building, testing or reviewing DBOS durable objects (long-lived entities such as AI agents, sessions, accounts or per-PR trackers whose key-value state lives in Postgres and whose methods run as durable workflows). Covers the verified Python API, the one-message-at-a-time mailbox queue, schedules, debouncing, deletion, state evolution, testing, and when to choose an object over a plain workflow.
---

# DBOS durable objects

A durable object is a **named, addressable entity**: an object name, an object ID, key-value state in the DBOS system database (Postgres), and methods that run as durable workflows. Objects model **entities** (long-lived identity and memory). Workflows model **processes** (do a task). Use both: the object holds memory, workflows do the work.

Verified against `dbos-inc/dbos-transact-py` `main` (commit `74f9a98`, 2026-12-16: source and `tests/test_durable_objects.py`) and the Python, TypeScript and Go docs pages. Re-verify before relying on it: the feature is new.

## Availability (check first)

- **Not in PyPI `dbos` 1.14.0** (checked 2026-12-17: no `_durable_object.py` in the wheel). It exists on `main` only. Install from git until a release ships it: `pip install "dbos @ git+https://github.com/dbos-inc/dbos-transact-py"`, or pin a commit.
- Python, TypeScript and Go have it. Rust and Java are "coming soon".
- **Refused on a sharded system database.** Postgres is the documented backend. Upstream's test fixture builds the default config on a SQLite file (`tests/conftest.py`: `default_config(sqlite_path)`) and the durable-object tests branch on `using_sqlite()`, so SQLite appears to work in dev, but the docs only promise Postgres.

## Choose object or workflow

| Use an object when | Use a plain workflow when |
| --- | --- |
| The thing has an identity that outlives any one task (a user's agent, a channel, a PR) | The thing is one bounded task |
| Many short interactions share memory | Inputs fully describe the work |
| You'd otherwise run one workflow for months | Run-to-completion is the natural shape |

Why not one months-long workflow: it is hard to message, its history grows and is replayed on recovery, and it spans many code versions. An object makes each interaction one short workflow instead.

## Minimal example (Python)

```python
from dbos import DBOS, DurableObject

@DBOS.durable_object("Agent")            # name: unique, never rename
class Agent(DurableObject):               # base class is required
    def __init__(self) -> None:           # self only; live deps, no data
        self.llm = make_llm_client()

    @DBOS.workflow()                      # one turn = one short workflow
    def on_message(self, text: str) -> str:
        history = self.state.get("history", default=[])
        reply = self.call_llm(history + [text])
        self.state.set("history", history + [text, reply])
        return reply

    @DBOS.step()
    def call_llm(self, messages: list[str]) -> str:
        return self.llm.complete(messages)

agent = Agent.ref("user-42")             # reads no database
agent.on_message("hello")                # run and wait
```

## Rules that bite

1. **No locking.** Concurrent workflows on one instance overwrite each other's read-modify-write. Serialize with a partitioned queue (`partition_concurrency=1`, key = object ID). A plain concurrency-1 queue serializes the whole queue, not each object. See `references/patterns.md`.
2. **Never construct directly.** `Agent()` raises. Use `Agent.ref(object_id)`. IDs are non-empty strings.
3. **`__init__(self)` only.** DBOS re-runs it on every ref, including crash recovery and dequeue. Build live dependencies (clients) there. Never store data there.
4. **Object name is permanent.** It must be unique, non-empty and stable across versions, because recovery uses it to find the class.
5. **Workflows are instance methods.** Static and class methods can be steps, not workflows. A workflow inherited from an undecorated base class is rejected: decorate the base too. Kafka consumers on object methods are rejected.
6. **Cannot combine** with `DBOSConfiguredInstance` or `@DBOS.dbos_class`.
7. **State keys are non-empty strings.** Values must be serializable by your serializer. `get_many` omits unset keys. `get_many` takes an iterable, not a string.
8. **Each state call inside a workflow is one checkpointed step.** On replay, reads return the recorded value and writes are skipped, so replay never sees later changes. Outside a workflow, state calls are plain reads and writes.
9. **Sync state methods fail in async code.** In coroutines use `get_async`, `set_async`, `get_many_async`, `set_many_async`, `clear_async`, `clear_all_async`, `keys_async`.
10. **No delete API, and deleting workflows does not delete state.** Write a workflow that cancels pending work and calls `state.clear_all()`. See `references/patterns.md`.
11. **State is per application.** Renaming the application moves state with it (covered by upstream tests).
12. **Workflow ID reuse across objects conflicts.** A workflow ID bound to one object cannot be reused on another.

## State API

`get(key, default=None)`, `get_many(keys)`, `set(key, value)`, `set_many(values)` (one transaction: readers see all or none), `clear(key)`, `clear_all()`, `keys()` (sorted). Reachable as `self.state` inside methods and `Agent.ref(id).state` from HTTP handlers.

## Calling, scheduling, listing

- Run and wait: `ref.method(args)`. Background: `DBOS.start_workflow(ref.method, args)`. Queued: `DBOS.enqueue_workflow("queue", ref.method, args)`.
- List an instance's workflows: `DBOS.list_workflows(object_name="Agent", object_id="user-42")` (indexed).
- `DBOS.fork_workflow` keeps the object.
- From another process, `DBOSClient.enqueue({... "object_name", "object_id", "queue_partition_key"})` with `workflow_name` `"Agent.on_message"`.

Schedules, debouncing, the mailbox pattern and deletion: `references/patterns.md`. Testing, state evolution and operations: `references/testing-and-ops.md`. TypeScript and Go differences: `references/other-languages.md`.

## Not documented (don't assume)

- Waiting on events, timers or human input inside object methods. Normal workflow primitives (`DBOS.sleep`, `recv`, `set_event`) should apply because methods are workflows, but the object docs don't cover it. Test it before depending on it.
- Behavior on a SQLite system database in production.
- A release version that includes the feature.

## Sources

- https://www.dbos.dev/blog/intro-durable-objects
- https://docs.dbos.dev/python/tutorials/durable-objects (also `/typescript/` and `/golang/`)
- https://github.com/dbos-inc/dbos-transact-py: `dbos/_durable_object.py`, `dbos/_dbos.py` (`register_durable_object`), `tests/test_durable_objects.py`
